import SwiftUI
import Charts
import StressCore

/// iPhone 主畫面：視覺對標 Apple「健康」與「生命徵象」App，標題連點三下開啟施工鷹架工程面板。
public struct IOSDashboardView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var baseline: PersonalBaseline?
    @State private var readiness: MorningReadiness?
    @State private var latestNight: NightlyVitalsSample?
    @State private var timelinePoints: [TimelinePoint] = []
    @State private var todayInput: DaytimePhysiologyInput?
    @State private var isLoading = false
    @State private var lastRefreshDate: Date?
    @State private var refreshGeneration = 0
    @State private var delayedRefreshTask: Task<Void, Never>?
    @State private var showDeveloperHarness = false
    @State private var showSettings = false
    @State private var copyFeedbackToken: UUID?
    @State private var copyStatusMessage: String?
    @State private var copyFeedbackIsWarning = false
    @State private var exportDayOffset: Int = 0
    @State private var isExportingPrompt = false
    @State private var settlementRevision: Int = 0
    private var fallbackBaselineRHR: Double {
        ScheduleLearner.priorRHR(for: store.loadUserBiometrics())
    }
    @ObservedObject private var historyCache = DailyHistoryCache.shared
    #if DEBUG && targetEnvironment(simulator)
    @State private var debugRouteApplied = false
    @State private var previewTarget: PreviewRoute?
    private enum PreviewRoute: String, Hashable {
        case energy, recovery, stress, hr
    }
    #endif

    private let store = AppGroupStore.shared
    private let syncCoordinator = StressSyncCoordinator.shared

    public init() {}

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let baseline, baseline.validDayCount < 7 {
                        calibrationProgressPill(validDays: baseline.validDayCount)
                    } else if let baseline, baseline.sdnnRange.sampleCount < 3 {
                        calibrationBanner
                    }

                    NavigationLink {
                        EnergyDetailView(
                            energySummary: currentEnergySummary,
                            baseline: baseline,
                            readiness: readiness,
                            historyCache: historyCache
                        )
                    } label: {
                        energyBatteryCard
                    }
                    .buttonStyle(.plain)

                    NavigationLink {
                        RecoveryDetailView(
                            readiness: readiness,
                            baseline: baseline,
                            latestNight: latestNight,
                            historyCache: historyCache
                        )
                    } label: {
                        morningReadinessCard
                    }
                    .buttonStyle(.plain)

                    NavigationLink {
                        StressDetailView(
                            timelinePoints: timelinePoints,
                            baseline: baseline,
                            readiness: readiness,
                            historyCache: historyCache
                        )
                    } label: {
                        todayStressChartCard
                    }
                    .buttonStyle(.plain)

                    NavigationLink {
                        HeartRateDetailView(
                            todayInput: todayInput,
                            baseline: baseline,
                            historyCache: historyCache
                        )
                    } label: {
                        heartRateComparisonCard
                    }
                    .buttonStyle(.plain)

                    copyPromptButton
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(AppTheme.canvasBlack.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("今日自律神經節律")
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(.white)
                        .onTapGesture(count: 3) {
                            showDeveloperHarness = true
                        }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }
                    .accessibilityLabel("設定")
                }
            }
            .task {
                await refreshAllData(forceBaselineRecalc: false)
                #if DEBUG && targetEnvironment(simulator)
                if !debugRouteApplied {
                    debugRouteApplied = true
                    if let routeName = UserDefaults.standard.string(forKey: "previewRoute") {
                        previewTarget = PreviewRoute(rawValue: routeName)
                    } else if let idx = ProcessInfo.processInfo.arguments.firstIndex(of: "-previewRoute"),
                              idx + 1 < ProcessInfo.processInfo.arguments.count {
                        previewTarget = PreviewRoute(rawValue: ProcessInfo.processInfo.arguments[idx + 1])
                    }
                }
                #endif
            }
            #if DEBUG && targetEnvironment(simulator)
            .navigationDestination(item: $previewTarget) { route in
                switch route {
                case .energy:
                    EnergyDetailView(energySummary: currentEnergySummary, baseline: baseline, readiness: readiness, historyCache: historyCache)
                case .recovery:
                    RecoveryDetailView(readiness: readiness, baseline: baseline, latestNight: latestNight, historyCache: historyCache)
                case .stress:
                    StressDetailView(timelinePoints: timelinePoints, baseline: baseline, readiness: readiness, historyCache: historyCache)
                case .hr:
                    HeartRateDetailView(todayInput: todayInput, baseline: baseline, historyCache: historyCache)
                }
            }
            #endif
            .refreshable {
                await refreshAllData(forceBaselineRecalc: false, forceSync: true)
            }
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .active else {
                    delayedRefreshTask?.cancel()
                    delayedRefreshTask = nil
                    return
                }
                let now = Date()
                let latestKnownSync: Date? = {
                    switch (store.loadLastSuccessfulSyncDate(), lastRefreshDate) {
                    case let (s?, l?): return max(s, l)
                    case let (s?, nil): return s
                    case let (nil, l?): return l
                    case (nil, nil): return nil
                    }
                }()
                let isStale = latestKnownSync.map { now.timeIntervalSince($0) > 5.0 } ?? true
                let crossedMidnight = latestKnownSync.map { !Calendar.current.isDate($0, inSameDayAs: now) } ?? false
                if isStale || crossedMidnight || latestNight == nil {
                    delayedRefreshTask?.cancel()
                    delayedRefreshTask = Task { @MainActor in
                        await refreshAllData(forceBaselineRecalc: false)
                        try? await Task.sleep(for: .seconds(3.5))
                        guard !Task.isCancelled, scenePhase == .active, !isLoading else { return }
                        await refreshAllData(forceBaselineRecalc: false)
                    }
                }
            }
            .sheet(isPresented: $showDeveloperHarness) {
                DeveloperHarnessView(
                    todayInput: todayInput,
                    baseline: baseline,
                    readiness: readiness,
                    onAppliedConfig: {
                        Task { await refreshAllData(forceBaselineRecalc: true) }
                    }
                )
            }
            .onReceive(NotificationCenter.default.publisher(for: AppGroupStore.didUpdateEarlySettlementNotification)) { _ in
                settlementRevision += 1
            }
            .sheet(isPresented: $showSettings) {
                SettingsView {
                    Task { await refreshAllData(forceBaselineRecalc: true, forceSync: true) }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - 元件卡片

    private func syncWatchSnapshotIfPossible() {
        guard let energySummary = currentEnergySummary else { return }
        let now = Date()
        let latestValid = timelinePoints.last(where: { $0.state != .activeFiltered })
        let isPendingSleep = readiness?.isPendingSleep ?? true
        guard !(isPendingSleep && energySummary.isUnwornSleepFallback && !energySummary.isOvernightCarryOver) else { return }
        let watchSnapshot = WatchDailySnapshot(
            dateKey: WatchDailySnapshot.dateKey(for: now),
            syncedAt: now,
            currentHP: energySummary.currentHP,
            startingHP: energySummary.wakeStartHP,
            statusGrade: energySummary.statusGrade,
            pressureDrain: energySummary.totalStressDrain,
            activityDrain: energySummary.totalActivityDrain,
            recoveryGain: energySummary.totalRecoveryGain,
            isUnwornSleepFallback: energySummary.isUnwornSleepFallback,
            isOvernightCarryOver: energySummary.isOvernightCarryOver,
            stressScore: latestValid?.stressScore,
            stressState: latestValid?.state ?? .calm,
            morningReadinessScore: isPendingSleep ? nil : readiness?.score,
            readinessLevel: isPendingSleep ? nil : readiness?.level,
            isPendingSleep: isPendingSleep,
            stressCurve: WatchDailySnapshot.downsampleCurve(
                timelinePoints.filter { $0.state != .activeFiltered }.map { ($0.timestamp, $0.stressScore) },
                maxPoints: 24
            ),
            energyCurve: WatchDailySnapshot.downsampleCurve(
                energySummary.points.map { ($0.timestamp, $0.hp) },
                maxPoints: 24
            ),
            baseline: baseline
        )
        store.saveWatchDailySnapshot(watchSnapshot)
        WatchConfigSync.shared.pushSnapshotToWatch(watchSnapshot, now: now)
    }

    private var currentEnergySummary: EnergySummary? {
        if let cached = historyCache.snapshot(for: 0)?.energySummary {
            return cached
        }
        return historyCache.buildEnergySummary(
            forOffset: 0,
            timeline: timelinePoints,
            readiness: readiness,
            latestNight: latestNight,
            daytimeInput: todayInput,
            baseline: baseline
        )
    }

    private var energyBatteryCard: some View {
        let summary = currentEnergySummary
        let hp = summary?.currentHP
        let statusColor = hp.map { AppTheme.energyColor(for: $0) } ?? AppTheme.mindTeal
        let latestTime = summary?.points.last?.timestamp

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("今日能量血量", systemImage: "bolt.heart.fill")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(statusColor)
                Spacer()
                if let latestTime {
                    HStack(spacing: 4) {
                        Text(latestTime.formatted(date: .omitted, time: .shortened))
                            .font(.system(size: 13, weight: .regular, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                        AppTheme.cardChevron
                    }
                } else {
                    AppTheme.cardChevron
                }
            }

            if let summary, !summary.points.isEmpty {
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(Int(summary.currentHP.rounded()))%")
                                .font(.system(size: 32, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                            Text(summary.statusGrade)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(statusColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(statusColor.opacity(0.16), in: Capsule())
                        }

                        let startLabel: String = {
                            if summary.isOvernightCarryOver {
                                return "跨夜延續 \(Int(summary.wakeStartHP.rounded()))%"
                            } else if summary.isUnwornSleepFallback {
                                return "預設推估 \(Int(summary.wakeStartHP.rounded()))%（未偵測到睡眠）"
                            } else {
                                return "起床 \(Int(summary.wakeStartHP.rounded()))%"
                            }
                        }()
                        let recoveryInt = Int(summary.totalRecoveryGain.rounded())
                        let recoveryPart: String = {
                            guard recoveryInt > 0 else { return "" }
                            return summary.napIntervals.isEmpty ? " · 放鬆 +\(recoveryInt)%" : " · 午睡 +\(recoveryInt)%"
                        }()
                        Text("\(startLabel) · 壓力 -\(Int(summary.totalStressDrain.rounded()))% · 活動 -\(Int(summary.totalActivityDrain.rounded()))%\(recoveryPart)")
                            .font(.system(size: 12, weight: .regular, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(AppTheme.secondaryLabel)
                            .lineLimit(1)
                            .minimumScaleFactor(0.70)
                    }

                    Spacer(minLength: 8)

                    // 極簡水平膠囊電量條
                    let ratio = max(0.04, min(1.0, summary.currentHP / 100.0))
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.10))
                            .frame(width: 82, height: 14)
                        Capsule()
                            .fill(statusColor)
                            .frame(width: 82 * ratio, height: 14)
                    }
                }
            } else {
                Text("等待今日生理樣本以計算能量血量")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
        }
        .healthCardStyle()
    }

    private func calibrationProgressPill(validDays: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform.path.ecg")
                .font(.caption)
                .foregroundStyle(AppTheme.vitalsBlue)
            Text("基準線校準中 · 第 \(max(0, min(6, validDays)))/7 天")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(AppTheme.secondaryLabel)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AppTheme.cardSurface, in: Capsule())
    }

    private var calibrationBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.path.ecg")
                .font(.title3)
                .foregroundStyle(AppTheme.amberOrange)
            VStack(alignment: .leading, spacing: 2) {
                Text("個人基準線校準中")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Text("目前靜止 HRV 樣本尚未滿 3 筆，系統暫以通用區間推算，持續配戴將自動個人化。")
                    .font(.system(size: 13, weight: .regular, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
            Spacer()
        }
        .healthCardStyle()
    }

    private var morningReadinessCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("晨間恢復度", systemImage: "moon.stars.fill")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppTheme.sleepViolet)
                Spacer()
                if let readiness {
                    HStack(spacing: 4) {
                        Text(readiness.date.formatted(.dateTime.month().day()))
                            .font(.system(size: 13, weight: .regular, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                        AppTheme.cardChevron
                    }
                } else {
                    AppTheme.cardChevron
                }
            }

            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    if let readiness {
                        if readiness.isPendingSleep {
                            Text("待結算")
                                .font(.system(size: 28, weight: .bold, design: .rounded))
                                .foregroundStyle(AppTheme.secondaryLabel)

                            Text("--")
                                .font(.system(size: 30, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(AppTheme.secondaryLabel)
                        } else {
                            Text(AppTheme.title(for: readiness.level))
                                .font(.system(size: 28, weight: .bold, design: .rounded))
                                .foregroundStyle(readiness.level == .critical ? AppTheme.heartRed : .white)

                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text("\(Int(readiness.score.rounded()))")
                                    .font(.system(size: 30, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(AppTheme.color(for: readiness.level))
                                Text("分")
                                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                                    .foregroundStyle(AppTheme.secondaryLabel)
                            }
                        }
                    } else {
                        Text("--")
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                        Text("尚無昨晚完整睡眠與生命徵象紀錄")
                            .font(.system(size: 13, weight: .regular, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }
                }

                Spacer()

                if let readiness {
                    readinessGaugeRing(
                        score: readiness.score,
                        level: readiness.level,
                        isPending: readiness.isPendingSleep
                    )
                }
            }

            if let readiness {
                Divider()
                    .overlay(Color.white.opacity(0.08))

                if readiness.isPendingSleep {
                    Text("尚未偵測到昨晚睡眠紀錄，待睡醒後自動結算。")
                        .font(.system(size: 13, weight: .regular, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                } else if readiness.contributingFactors.isEmpty {
                    Text("昨晚睡眠與各項生命徵象均在個人典型區間內，今日維持標準偵測靈敏度。")
                        .font(.system(size: 13, weight: .regular, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(readiness.contributingFactors, id: \.self) { factor in
                            Text("• \(factor)")
                                .font(.system(size: 13, weight: .regular, design: .rounded))
                                .foregroundStyle(AppTheme.secondaryLabel)
                        }
                    }
                }
            }
        }
        .healthCardStyle()
    }

    private func readinessGaugeRing(score: Double, level: ReadinessLevel, isPending: Bool = false) -> some View {
        let progress = isPending ? 0.0 : max(0.0, min(1.0, score / 100.0))
        return ZStack {
            Circle()
                .stroke(Color.white.opacity(0.10), style: StrokeStyle(lineWidth: 9, lineCap: .round))
            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    AngularGradient(
                        colors: AppTheme.ringColors(for: level),
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: 9, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            Text(isPending ? "--" : "\(Int(score.rounded()))")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(isPending ? AppTheme.secondaryLabel : .white)
        }
        .frame(width: 72, height: 72)
    }

    private var todayStressChartCard: some View {
        let _ = settlementRevision
        let validPoints = timelinePoints.filter { $0.state != .activeFiltered }
        let latestPoint = validPoints.last
        let accent = latestPoint.map { AppTheme.color(for: $0.state) } ?? AppTheme.vitalsBlue
        let typicalUpper = store.loadConfig().elevatedScoreThreshold
        let schedule = ScheduleLearner.resolveSchedule(
            existing: store.loadLearnedSchedule(),
            preferences: store.loadUserPreferences(),
            biometrics: store.loadUserBiometrics()
        )
        let isDailySettled = store.isDailyScoreSettled(for: Date())
        let scheduledBedtime = Calendar.current.date(
            bySettingHour: schedule.effectiveSettleMinutes / 60,
            minute: schedule.effectiveSettleMinutes % 60,
            second: 0,
            of: Date()
        ) ?? Date()
        let dailySummary = (isDailySettled && !validPoints.isEmpty) ? WrapUpGenerator().generateBedtimeSummary(
            points: timelinePoints,
            bedtimeDate: scheduledBedtime,
            readiness: readiness
        ) : nil
        let baselineRHR = baseline?.restingHeartRateRange.median ?? fallbackBaselineRHR

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("今日壓力曲線", systemImage: "waveform.path.ecg")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppTheme.vitalsBlue)
                Spacer()
                if let latestPoint {
                    HStack(spacing: 4) {
                        Text(latestPoint.timestamp.formatted(date: .omitted, time: .shortened))
                            .font(.system(size: 13, weight: .regular, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                        AppTheme.cardChevron
                    }
                } else {
                    AppTheme.cardChevron
                }
            }

            if let latestPoint {
                HStack(alignment: .firstTextBaseline) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(AppTheme.label(for: latestPoint.state))
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text("\(Int((latestPoint.stressScore * 100).rounded()))")
                                .font(.system(size: 20, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(accent)
                            Text("%")
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundStyle(AppTheme.secondaryLabel)
                        }
                    }

                    Spacer()

                    if !isDailySettled {
                        Text("節律評分 · \(schedule.effectiveSettleFormatted) 結算")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.07), in: Capsule())
                    } else if let dailySummary, dailySummary.hasSufficientDailyData {
                        Text("今日節律評分 \(dailySummary.dailyStressScore) 分（\(dailySummary.dailyStressGrade)）")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(AppTheme.dailyScoreColor(for: dailySummary.dailyStressScore))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.07), in: Capsule())
                    } else {
                        Text("今日數據不足")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.07), in: Capsule())
                    }
                }
            }

            if timelinePoints.isEmpty {
                ContentUnavailableView("等待今日生理樣本", systemImage: "applewatch")
                    .frame(height: 180)
            } else {
                StressTimelineChartView(
                    points: timelinePoints,
                    baselineRHR: baselineRHR,
                    typicalUpper: typicalUpper,
                    xAxisCount: 4,
                    height: 190,
                    focusPoint: latestPoint
                )

                Text("深藍底帶為平穩區間；墨綠色實線代表走路或運動等活動時段（不計入精神壓力）。")
                    .font(.system(size: 12, weight: .regular, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
        }
        .healthCardStyle()
    }

    private var heartRateComparisonCard: some View {
        let hrSamples = todayInput?.heartRates ?? []
        let latestHR = hrSamples.last

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("心率 vs. 靜息心率基準", systemImage: "heart.fill")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppTheme.heartRed)
                Spacer()
                if let latestHR {
                    HStack(spacing: 4) {
                        Text(latestHR.timestamp.formatted(date: .omitted, time: .shortened))
                            .font(.system(size: 13, weight: .regular, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                        AppTheme.cardChevron
                    }
                } else {
                    AppTheme.cardChevron
                }
            }

            if let latestHR {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(Int(latestHR.bpm.rounded()))")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                    Text("下/分")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                }
            }

            if hrSamples.isEmpty {
                Text("今日尚無被動心率樣本。")
                    .font(.system(size: 13, weight: .regular, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            } else {
                let rhr = baseline?.restingHeartRateRange.median ?? fallbackBaselineRHR
                Chart {
                    RuleMark(y: .value("個人 RHR", rhr))
                        .foregroundStyle(AppTheme.secondaryLabel.opacity(0.75))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                        .annotation(position: .top, alignment: .leading) {
                            Text("RHR \(Int(rhr.rounded())) bpm")
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                .foregroundStyle(AppTheme.secondaryLabel)
                        }

                    ForEach(hrSamples, id: \.timestamp) { sample in
                        LineMark(
                            x: .value("時間", sample.timestamp),
                            y: .value("心率", sample.bpm)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(AppTheme.heartRed)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .trailing) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(Color.white.opacity(0.09))
                        AxisValueLabel()
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                            .foregroundStyle(Color.white.opacity(0.08))
                        AxisValueLabel(format: .dateTime.hour(.defaultDigits(amPM: .narrow)))
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }
                }
                .frame(height: 165)
                .padding(.bottom, 16)

                Text("紅色折線為全天被動心率，虛線為個人 14 天靜息基準")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
        }
        .healthCardStyle()
    }

    private var copyPromptButton: some View {
        let isCopied = copyFeedbackToken != nil
        let isWarning = isCopied && copyFeedbackIsWarning
        let strokeColor: Color = isWarning
            ? AppTheme.amberOrange.opacity(0.45)
            : (isCopied ? AppTheme.successGreen.opacity(0.45) : Color.white.opacity(0.10))

        return VStack(spacing: 12) {
            HStack(spacing: 8) {
                Text("AI 分析報告匯出")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)

                Spacer()

                HStack(spacing: 6) {
                    Button {
                        if exportDayOffset > -13 {
                            exportDayOffset -= 1
                            copyFeedbackToken = nil
                            copyStatusMessage = nil
                        }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(exportDayOffset > -13 ? .white : AppTheme.secondaryLabel.opacity(0.35))
                            .frame(width: 26, height: 26)
                            .background(Color.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(exportDayOffset <= -13 || isExportingPrompt)

                    Menu {
                        ForEach(((-13)...0).reversed(), id: \.self) { off in
                            Button {
                                exportDayOffset = off
                                copyFeedbackToken = nil
                                copyStatusMessage = nil
                            } label: {
                                if off == exportDayOffset {
                                    Label(exportDateLabel(for: off), systemImage: "checkmark")
                                } else {
                                    Text(exportDateLabel(for: off))
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(exportDateLabel(for: exportDayOffset))
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.08), in: Capsule())
                    }
                    .disabled(isExportingPrompt)

                    Button {
                        if exportDayOffset < 0 {
                            exportDayOffset += 1
                            copyFeedbackToken = nil
                            copyStatusMessage = nil
                        }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(exportDayOffset < 0 ? .white : AppTheme.secondaryLabel.opacity(0.35))
                            .frame(width: 26, height: 26)
                            .background(Color.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(exportDayOffset >= 0 || isExportingPrompt)
                }
            }

            Button {
                Task { await copyDailyPromptToClipboard() }
            } label: {
                Group {
                    if isExportingPrompt {
                        HStack(spacing: 8) {
                            ProgressView()
                                .tint(.white)
                            Text("正在載入該日數據...")
                        }
                        .foregroundStyle(.white)
                    } else if let msg = copyStatusMessage, isCopied {
                        Label(msg, systemImage: isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(isWarning ? AppTheme.amberOrange : AppTheme.successGreen)
                    } else {
                        let btnTitle = exportDayOffset == 0
                            ? "複製今日數據 Prompt（供 AI 深度分析）"
                            : "複製 \(exportDateLabel(for: exportDayOffset)) 數據 Prompt"
                        Label(btnTitle, systemImage: "doc.on.doc")
                            .foregroundStyle(.white)
                    }
                }
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(isExportingPrompt)
        }
        .padding(14)
        .background(AppTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(strokeColor, lineWidth: 1)
        )
        .animation(.easeInOut(duration: 0.2), value: isCopied)
    }

    private func exportDateLabel(for offset: Int) -> String {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        let targetDate = cal.date(byAdding: .day, value: offset, to: todayStart) ?? todayStart
        let md = targetDate.formatted(.dateTime.month(.defaultDigits).day(.defaultDigits))
        if offset == 0 {
            return "今天 · \(md)"
        } else if offset == -1 {
            return "昨天 · \(md)"
        } else {
            let wk = targetDate.formatted(.dateTime.weekday(.abbreviated))
            return "\(md) \(wk)"
        }
    }

    @MainActor
    private func copyDailyPromptToClipboard() async {
        guard !isExportingPrompt else { return }
        let _ = settlementRevision
        let selectedOffset = exportDayOffset
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        let targetDate = cal.date(byAdding: .day, value: selectedOffset, to: todayStart) ?? todayStart

        let targetTimeline: [TimelinePoint]
        let targetNight: NightlyVitalsSample?
        let targetReadiness: MorningReadiness?
        let targetSDNN: [SDNNSample]
        let targetEnergy: EnergySummary?
        let targetBaseline: PersonalBaseline?

        if selectedOffset == 0 {
            targetTimeline = timelinePoints
            targetNight = latestNight
            targetReadiness = readiness
            targetSDNN = todayInput?.sdnnSamples ?? []
            targetEnergy = currentEnergySummary
            targetBaseline = baseline
        } else {
            if historyCache.snapshot(for: selectedOffset) == nil {
                isExportingPrompt = true
                await historyCache.loadDay(offset: selectedOffset, baseline: baseline)
                isExportingPrompt = false
            }
            let snap = historyCache.snapshot(for: selectedOffset)
            targetTimeline = snap?.timelinePoints ?? []
            targetNight = snap?.latestNight
            targetReadiness = snap?.readiness
            targetSDNN = snap?.daytimeInput?.sdnnSamples ?? []
            targetEnergy = snap?.energySummary
            targetBaseline = snap?.baseline ?? baseline
        }

        if targetTimeline.isEmpty && targetNight == nil && targetReadiness == nil {
            showCopyFeedback(message: "該日無可匯出資料", isWarning: true)
            return
        }

        let schedule = ScheduleLearner.resolveSchedule(
            existing: store.loadLearnedSchedule(),
            preferences: store.loadUserPreferences(),
            biometrics: store.loadUserBiometrics()
        )
        let settleHour = schedule.effectiveSettleMinutes / 60
        let settleMinute = schedule.effectiveSettleMinutes % 60
        let isSettled = selectedOffset < 0 ? true : store.isDailyScoreSettled(for: Date())
        let bedtimeDate = cal.date(
            bySettingHour: settleHour,
            minute: settleMinute,
            second: 0,
            of: targetDate
        ) ?? targetDate
        let summary = targetTimeline.isEmpty ? nil : WrapUpGenerator().generateBedtimeSummary(
            points: targetTimeline,
            bedtimeDate: bedtimeDate,
            readiness: targetReadiness
        )
        let prompt = DailyAnalysisPromptBuilder.buildDailyPrompt(
            date: selectedOffset == 0 ? Date() : targetDate,
            baseline: targetBaseline,
            latestNight: targetNight,
            readiness: targetReadiness,
            timeline: targetTimeline,
            sdnnSamples: targetSDNN,
            bedtimeSummary: summary,
            isDailyScoreSettled: isSettled,
            bedtimeHour: settleHour,
            bedtimeMinute: settleMinute,
            energySummary: targetEnergy
        )

        UIPasteboard.general.string = prompt
        showCopyFeedback(message: "已複製到剪貼簿", isWarning: false)
    }

    @MainActor
    private func showCopyFeedback(message: String, isWarning: Bool) {
        UINotificationFeedbackGenerator().notificationOccurred(isWarning ? .warning : .success)
        let token = UUID()
        withAnimation(.easeInOut(duration: 0.2)) {
            copyStatusMessage = message
            copyFeedbackIsWarning = isWarning
            copyFeedbackToken = token
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if copyFeedbackToken == token {
                withAnimation(.easeInOut(duration: 0.2)) {
                    copyFeedbackToken = nil
                    copyStatusMessage = nil
                }
            }
        }
    }

    // MARK: - 資料重算與同步

    @MainActor
    private func refreshAllData(forceBaselineRecalc: Bool = false, forceSync: Bool = false) async {
        guard forceSync || !isLoading else { return }
        isLoading = true
        refreshGeneration += 1
        let token = refreshGeneration
        defer {
            if token == refreshGeneration {
                isLoading = false
                DailyHistoryCache.shared.seedToday(
                    daytimeInput: todayInput,
                    timelinePoints: timelinePoints,
                    latestNight: latestNight,
                    readiness: readiness
                )
                syncWatchSnapshotIfPossible()
            }
        }

        #if DEBUG && targetEnvironment(simulator)
        if !forceBaselineRecalc {
            MockDataSeeder.seedIfNeeded(into: store)
            if !store.loadTodayTimeline().isEmpty {
                guard token == refreshGeneration else { return }
                self.baseline = store.loadBaseline()
                self.readiness = store.loadReadiness()
                self.latestNight = MockDataSeeder.makeMockLatestNight()
                self.todayInput = MockDataSeeder.makeMockDaytimeInput()
                self.timelinePoints = store.loadTodayTimeline()
                self.lastRefreshDate = Date()
                return
            }
        }
        #endif

        let isCrossedDayBeforeSync = lastRefreshDate.map { !Calendar.current.isDateInToday($0) } ?? false
        if isCrossedDayBeforeSync {
            exportDayOffset = 0
        }

        if let snapshot = await syncCoordinator.syncNow(
            isBackground: false,
            forceBaselineRecalc: forceBaselineRecalc,
            bypassThrottle: forceSync,
            force: forceSync,
            source: "foreground"
        ), !snapshot.timelinePoints.isEmpty {
            guard token == refreshGeneration else { return }
            self.baseline = snapshot.baseline
            self.readiness = snapshot.readiness
            self.latestNight = snapshot.latestNight ?? store.loadLatestNight()
            self.todayInput = snapshot.todayInput
            self.timelinePoints = snapshot.timelinePoints
            self.lastRefreshDate = Date()
        } else {
            guard token == refreshGeneration else { return }
            #if DEBUG && targetEnvironment(simulator)
            MockDataSeeder.seedIfNeeded(into: store)
            self.latestNight = MockDataSeeder.makeMockLatestNight()
            self.todayInput = MockDataSeeder.makeMockDaytimeInput()
            #else
            let storedTimeline = store.loadTodayTimeline().filter { Calendar.current.isDateInToday($0.timestamp) }
            let isCrossedDay = lastRefreshDate.map { !Calendar.current.isDateInToday($0) } ?? false
            let todayReadiness = store.loadReadiness().flatMap { Calendar.current.isDateInToday($0.date) ? $0 : nil }
            if isCrossedDay && storedTimeline.isEmpty {
                self.latestNight = nil
                self.todayInput = nil
                self.timelinePoints = []
                self.readiness = todayReadiness
            } else {
                if !storedTimeline.isEmpty {
                    self.timelinePoints = storedTimeline
                }
                if let todayReadiness {
                    self.readiness = todayReadiness
                }
            }
            self.baseline = store.loadBaseline() ?? self.baseline
            #endif
        }
    }
}
