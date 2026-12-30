import SwiftUI
import Charts
import WatchKit
import HealthKit
import StressCore

/// Apple Watch 主畫面：零背景常駐，僅在點開畫面時按需讀取本機 HealthKit 計算並渲染。
public struct WatchRootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var currentState: StressState = .calm
    @State private var todayPoints: [TimelinePoint] = []
    @State private var energySummary: EnergySummary?
    @State private var syncedSnapshot: WatchDailySnapshot?
    @State private var debugTag: String = ""
    @State private var currentHP: Double?
    @State private var sevenDayStats: [DailyTrendStat] = []
    @State private var sevenDayLoadedDate: Date?
    @State private var isLoading = false
    @State private var isLoadingSevenDay = false
    @State private var refreshGeneration = 0
    @State private var typicalUpper: Double = AppGroupStore.shared.loadConfig().elevatedScoreThreshold

    private let store = AppGroupStore.shared
    private let healthKit = HealthKitManager.shared

    // MARK: - watchOS 26 Vitals / Mindfulness 色票
    private let vitalsBlue = Color(red: 0x59 / 255.0, green: 0xB3 / 255.0, blue: 0xFF / 255.0)
    private let vitalsBandBlue = Color(red: 0x23 / 255.0, green: 0x5A / 255.0, blue: 0x94 / 255.0)
    private let amberOrange = Color(red: 0xFF / 255.0, green: 0x9F / 255.0, blue: 0x0A / 255.0)
    private let heartRed = Color(red: 0xFF / 255.0, green: 0x37 / 255.0, blue: 0x5F / 255.0)
    private let mindTeal = Color(red: 0x00 / 255.0, green: 0xE5 / 255.0, blue: 0xC4 / 255.0)
    private let secondaryLabel = Color(red: 0x8E / 255.0, green: 0x8E / 255.0, blue: 0x93 / 255.0)

    public init() {}

    public var body: some View {
        TabView {
            todayOverviewPage
            WatchEnergyPageView(energySummary: energySummary, syncedSnapshot: syncedSnapshot)
            sevenDayTrendPage
            breathingVerificationPage
        }
        .tabViewStyle(.verticalPage)
        .onAppear {
            WatchBackgroundCoordinator.shared.requestAuthorizationIfNeeded()
            applyValidSnapshotIfAvailable()
            WatchConfigSync.shared.requestLatestSnapshotFromPhone()
            Task { await loadOnDemand() }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                applyValidSnapshotIfAvailable()
                WatchConfigSync.shared.requestLatestSnapshotFromPhone()
                Task { await loadOnDemand() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: WatchConfigSync.didReceiveConfigNotification)) { _ in
            sevenDayLoadedDate = nil
            Task { await loadOnDemand(forceRecalcBaseline: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: WatchConfigSync.didReceiveSnapshotNotification)) { _ in
            applyValidSnapshotIfAvailable()
        }
    }

    // MARK: - 第 1 頁：當下自律神經狀態 + 今日 00:00 至今平滑壓力曲線

    private var todayOverviewPage: some View {
        let validSnap = (syncedSnapshot?.isValidForDisplay() == true) ? syncedSnapshot : nil
        let validPoints = todayPoints.filter { $0.state != .activeFiltered }
        let chartPoints: [(timestamp: Date, stressScore: Double)] = {
            if let validSnap, !validSnap.stressCurve.isEmpty {
                return validSnap.stressCurve.map { ($0.timestamp, $0.value) }
            }
            return validPoints.map { ($0.timestamp, $0.stressScore) }
        }()
        let latestChartPoint = chartPoints.last
        let displayState = validSnap?.stressState ?? currentState
        let accent = stateColor(displayState)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("今日節律")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(accent)
                Spacer()
                if isLoading {
                    ProgressView()
                        .scaleEffect(0.6)
                } else {
                    Button {
                        WatchConfigSync.shared.requestLatestSnapshotFromPhone()
                        Task { await loadOnDemand() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(accent.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                }
            }

            if chartPoints.isEmpty {
                Text("等待今日靜止樣本")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(secondaryLabel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                Chart {
                    RectangleMark(
                        yStart: .value("Lower", 0.0),
                        yEnd: .value("Upper", typicalUpper)
                    )
                    .foregroundStyle(vitalsBandBlue.opacity(0.35))

                    ForEach(chartPoints, id: \.timestamp) { point in
                        AreaMark(
                            x: .value("時間", point.timestamp),
                            y: .value("壓力", point.stressScore)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [accent.opacity(0.28), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        LineMark(
                            x: .value("時間", point.timestamp),
                            y: .value("壓力", point.stressScore)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(accent)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    }

                    if let latestChartPoint {
                        PointMark(
                            x: .value("時間", latestChartPoint.timestamp),
                            y: .value("壓力", latestChartPoint.stressScore)
                        )
                        .symbol {
                            Circle()
                                .fill(Color.black)
                                .stroke(accent, lineWidth: 2.2)
                                .frame(width: 8, height: 8)
                                .shadow(color: accent.opacity(0.55), radius: 3)
                        }
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartYScale(domain: 0...1)
                .frame(maxHeight: .infinity)
            }

            // 底部半透明生命徵象風格摘要卡
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("摘要")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    if let currentHP {
                        let hpColor = energyColor(for: currentHP)
                        Text("HP \(Int(currentHP.rounded()))%")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(hpColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(hpColor.opacity(0.18), in: Capsule())
                    }
                }
                Text(stateTitle(displayState))
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundStyle(accent)
                if let validSnap {
                    Text("同步於 \(validSnap.syncedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(accent.opacity(0.85))
                } else if let latestChartPoint {
                    let timeStr = latestChartPoint.timestamp.formatted(date: .omitted, time: .shortened)
                    Text(debugTag.isEmpty ? "更新於 \(timeStr)" : "更新於 \(timeStr) · \(debugTag)")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(accent.opacity(0.85))
                } else if !debugTag.isEmpty {
                    Text(debugTag)
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(accent.opacity(0.85))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
                    )
            )
        }
        .padding(.leading, 6)
        .padding(.trailing, 12)
        .containerBackground(backgroundGradient(for: displayState), for: .tabView)
    }

    // MARK: - 第 2 頁：近 7 日壓力波動與高緊繃累積時數（滑到此頁才延遲載入）

    private var sevenDayTrendPage: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("近 7 日緊繃時數")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(vitalsBlue)
                Spacer()
                if isLoadingSevenDay {
                    ProgressView()
                        .scaleEffect(0.6)
                }
            }

            if sevenDayStats.isEmpty {
                Text(isLoadingSevenDay ? "讀取近 7 日數據中..." : "累積數據中")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(secondaryLabel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Chart(sevenDayStats, id: \.date) { stat in
                    BarMark(
                        x: .value("日期", stat.shortLabel),
                        y: .value("緊繃小時", stat.strainedHours)
                    )
                    .foregroundStyle(stat.strainedHours >= 1.5 ? heartRed : vitalsBlue)
                    .cornerRadius(4)
                }
                .chartYAxis {
                    AxisMarks(position: .trailing) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(Color.white.opacity(0.09))
                        AxisValueLabel()
                            .font(.system(size: 10, design: .rounded))
                            .foregroundStyle(secondaryLabel)
                    }
                }
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 12)
        .containerBackground(backgroundGradient(for: .calm), for: .tabView)
        .onAppear {
            Task { await loadSevenDayTrendIfNeeded() }
        }
    }

    // MARK: - 第 3 頁：1 分鐘減壓呼吸引導（吸 4 秒、吐 6 秒 × 6 循環）

    private var breathingVerificationPage: some View {
        BreathingGuideView(accentColor: mindTeal)
            .padding(.leading, 6)
            .padding(.trailing, 12)
            .containerBackground(
                LinearGradient(
                    colors: [
                        Color(red: 0x06 / 255.0, green: 0x2E / 255.0, blue: 0x29 / 255.0),
                        Color(red: 0x02 / 255.0, green: 0x12 / 255.0, blue: 0x10 / 255.0),
                        .black,
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                for: .tabView
            )
    }

    // MARK: - 按需資料載入（僅載入今日曲線與基準線快取）

    @MainActor
    private func loadOnDemand(forceRecalcBaseline: Bool = false) async {
        guard forceRecalcBaseline || !isLoading else { return }
        refreshGeneration += 1
        let token = refreshGeneration
        isLoading = true
        defer {
            if token == refreshGeneration {
                isLoading = false
            }
        }

        let config = store.loadConfig()
        self.typicalUpper = config.elevatedScoreThreshold

        do {
            try await healthKit.requestAuthorization()
            let engine = StressEngine(config: config)
            let biometrics = store.loadUserBiometrics()
            let preferences = store.loadUserPreferences()
            let baseline = try await resolveTodayBaseline(
                engine: engine,
                config: config,
                forceRecalc: forceRecalcBaseline
            )
            let learnedSchedule = ScheduleLearner.resolveSchedule(
                existing: store.loadLearnedSchedule(),
                preferences: preferences,
                biometrics: biometrics
            )

            let todayInput = try await healthKit.fetchDaytimeInput(for: Date())
            let readiness = store.loadReadiness()
            let result = engine.evaluateTimeline(
                input: todayInput,
                baseline: baseline,
                readiness: readiness,
                schedule: learnedSchedule
            )
            guard token == refreshGeneration else { return }
            self.todayPoints = result.points
            let activityMultiplier = ScheduleLearner.combinedActivityMultiplier(
                biometrics: biometrics,
                sensitivity: preferences.activityDrainSensitivity
            )
            let computedEnergy = result.points.isEmpty ? nil : EnergyBatteryEngine(config: config).evaluateDailyEnergy(
                timeline: result.points,
                readiness: readiness,
                baseline: baseline,
                napIntervals: todayInput.napIntervals,
                activityMultiplier: activityMultiplier,
                unwornFallbackHP: 80.0
            )
            self.energySummary = computedEnergy
            if let validSnap = store.loadWatchDailySnapshot(), validSnap.isValidForDisplay() {
                self.syncedSnapshot = validSnap
                self.currentHP = validSnap.currentHP
                self.currentState = validSnap.stressState
            } else {
                self.syncedSnapshot = nil
                self.currentHP = computedEnergy?.currentHP
                if let lastValid = result.points.last(where: { $0.state != .activeFiltered }) {
                    self.currentState = lastValid.state
                }
            }
            #if DEBUG && targetEnvironment(simulator)
            if self.todayPoints.isEmpty {
                MockDataSeeder.seedIfNeeded(into: store)
                self.todayPoints = store.loadTodayTimeline()
                if !self.todayPoints.isEmpty {
                    let mockInput = MockDataSeeder.makeMockDaytimeInput()
                    let mockEnergy = EnergyBatteryEngine(config: config).evaluateDailyEnergy(
                        timeline: self.todayPoints,
                        readiness: store.loadReadiness(),
                        baseline: store.loadBaseline(),
                        napIntervals: mockInput.napIntervals
                    )
                    self.energySummary = mockEnergy
                    self.currentHP = mockEnergy.currentHP
                }
                if let last = self.todayPoints.last(where: { $0.state != .activeFiltered }) {
                    self.currentState = last.state
                }
            }
            #endif
            applyValidSnapshotIfAvailable()
        } catch {
            guard token == refreshGeneration else { return }
            #if DEBUG && targetEnvironment(simulator)
            MockDataSeeder.seedIfNeeded(into: store)
            #endif
            self.todayPoints = store.loadTodayTimeline()
            if !self.todayPoints.isEmpty {
                let fallbackEnergy = EnergyBatteryEngine(config: config).evaluateDailyEnergy(
                    timeline: self.todayPoints,
                    readiness: store.loadReadiness(),
                    baseline: store.loadBaseline()
                )
                self.energySummary = fallbackEnergy
                self.currentHP = fallbackEnergy.currentHP
            }
            if let last = todayPoints.last(where: { $0.state != .activeFiltered }) {
                self.currentState = last.state
            }
            applyValidSnapshotIfAvailable()
        }
    }

    @MainActor
    private func applyValidSnapshotIfAvailable() {
        self.debugTag = WatchConfigSync.shared.lastDebugTag
        if let validSnap = store.loadWatchDailySnapshot(), validSnap.isValidForDisplay() {
            self.syncedSnapshot = validSnap
            self.currentHP = validSnap.currentHP
            self.currentState = validSnap.stressState
        } else {
            self.syncedSnapshot = nil
            self.currentHP = energySummary?.currentHP
            if let last = todayPoints.last(where: { $0.state != .activeFiltered }) {
                self.currentState = last.state
            }
        }
    }

    /// 僅在滑到第 2 頁時觸發，同一天內已有快取資料就不再重算。
    @MainActor
    private func loadSevenDayTrendIfNeeded() async {
        if let loadedDate = sevenDayLoadedDate,
           Calendar.current.isDateInToday(loadedDate),
           !sevenDayStats.isEmpty {
            return
        }
        guard !isLoadingSevenDay else { return }
        isLoadingSevenDay = true
        defer { isLoadingSevenDay = false }

        do {
            let config = store.loadConfig()
            let engine = StressEngine(config: config)
            let baseline = try await resolveTodayBaseline(engine: engine, config: config)

            var stats: [DailyTrendStat] = []
            let calendar = Calendar.current
            let wrapUp = WrapUpGenerator()
            let learnedSchedule = ScheduleLearner.resolveSchedule(
                existing: store.loadLearnedSchedule(),
                preferences: store.loadUserPreferences(),
                biometrics: store.loadUserBiometrics()
            )
            for offset in (0..<7).reversed() {
                guard let day = calendar.date(byAdding: .day, value: -offset, to: Date()) else { continue }
                let dayStart = calendar.startOfDay(for: day)
                let bedtimeDate = calendar.date(
                    bySettingHour: learnedSchedule.effectiveSettleMinutes / 60,
                    minute: learnedSchedule.effectiveSettleMinutes % 60,
                    second: 0,
                    of: dayStart
                ) ?? dayStart.addingTimeInterval(23.5 * 3600.0)
                let input = try await healthKit.fetchDaytimeInput(for: day)
                let dayPoints = engine.evaluateTimeline(
                    input: input,
                    baseline: baseline,
                    schedule: learnedSchedule
                ).points
                let summary = wrapUp.generateBedtimeSummary(points: dayPoints, bedtimeDate: bedtimeDate)
                stats.append(DailyTrendStat(
                    date: day,
                    shortLabel: day.formatted(.dateTime.weekday(.narrow)),
                    strainedHours: Double(summary.totalStrainedMinutes) / 60.0
                ))
            }
            self.sevenDayStats = stats
            self.sevenDayLoadedDate = Date()
        } catch {
            // 維持既有資料或空狀態
        }
    }

    private func resolveTodayBaseline(
        engine: StressEngine,
        config: AlgorithmConfig,
        forceRecalc: Bool = false
    ) async throws -> PersonalBaseline {
        let calibrationKey = "stress.algorithm.calibration.version"
        let currentVersion = "v4.3"
        let isOutdated = UserDefaults.standard.string(forKey: calibrationKey) != currentVersion

        if !forceRecalc,
           !isOutdated,
           let cached = store.loadBaseline(),
           Calendar.current.isDateInToday(cached.computedAt),
           let cachedReadiness = store.loadReadiness(),
           Calendar.current.isDateInToday(cachedReadiness.date) {
            return cached
        }
        async let sdnn = healthKit.fetchHistoricalSDNN(days: config.baselineWindowDays)
        async let steps = healthKit.fetchHistoricalSteps(days: config.baselineWindowDays)
        async let nights = healthKit.fetchNightlyVitals(
            days: config.baselineWindowDays,
            includeNightmareAnalysis: false
        )
        let (sdnnSamples, stepSamples, nightlyVitals) = try await (sdnn, steps, nights)
        let biometrics = store.loadUserBiometrics()
        let preferences = store.loadUserPreferences()
        let targetSleepHours = preferences.targetSleepHoursOverride
            ?? ScheduleLearner.defaultTargetSleepHours(for: biometrics)
        let schedule = ScheduleLearner.learnSchedule(
            nights: nightlyVitals,
            preferences: preferences,
            biometrics: biometrics
        )
        store.saveLearnedSchedule(schedule)
        let computed = engine.calculateBaseline(
            daytimeSDNN: sdnnSamples,
            daytimeSteps: stepSamples,
            nightlyVitals: nightlyVitals,
            biometrics: biometrics
        )
        let latestNight = nightlyVitals.last.flatMap { Calendar.current.isDateInToday($0.date) ? $0 : nil }
        let readiness = engine.evaluateMorningReadiness(
            latestNight: latestNight,
            baseline: computed,
            schedule: schedule,
            targetSleepHours: targetSleepHours
        )
        store.saveBaseline(computed)
        store.saveReadiness(readiness)
        UserDefaults.standard.set(currentVersion, forKey: calibrationKey)
        return computed
    }

    private func energyColor(for hp: Double) -> Color {
        switch hp {
        case 80.0...: return mindTeal
        case 40.0..<80.0: return vitalsBlue
        case 20.0..<40.0: return amberOrange
        default: return heartRed
        }
    }

    private func stateTitle(_ state: StressState) -> String {
        switch state {
        case .calm: "平穩"
        case .elevated: "微幅波動"
        case .strained: "緊繃"
        case .activeFiltered: "活動中"
        }
    }

    private func stateColor(_ state: StressState) -> Color {
        switch state {
        case .calm: vitalsBlue
        case .elevated: amberOrange
        case .strained: heartRed
        case .activeFiltered: secondaryLabel
        }
    }

    private func backgroundGradient(for state: StressState) -> LinearGradient {
        let topColors: [Color] = switch state {
        case .calm, .activeFiltered:
            [
                Color(red: 0x14 / 255.0, green: 0x3B / 255.0, blue: 0x64 / 255.0),
                Color(red: 0x07 / 255.0, green: 0x15 / 255.0, blue: 0x24 / 255.0),
                .black,
            ]
        case .elevated:
            [
                Color(red: 0x52 / 255.0, green: 0x30 / 255.0, blue: 0x07 / 255.0),
                Color(red: 0x1E / 255.0, green: 0x11 / 255.0, blue: 0x03 / 255.0),
                .black,
            ]
        case .strained:
            [
                Color(red: 0x59 / 255.0, green: 0x12 / 255.0, blue: 0x22 / 255.0),
                Color(red: 0x21 / 255.0, green: 0x06 / 255.0, blue: 0x0C / 255.0),
                .black,
            ]
        }
        return LinearGradient(colors: topColors, startPoint: .top, endPoint: .bottom)
    }
}

private struct DailyTrendStat: Sendable {
    let date: Date
    let shortLabel: String
    let strainedHours: Double
}
