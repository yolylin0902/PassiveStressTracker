import SwiftUI
import StressCore

/// 「今日壓力曲線」詳細分析子頁：支援長按查值、全天狀態分佈、關鍵時段解讀與近 7 日趨勢。
public struct StressDetailView: View {
    public let timelinePoints: [TimelinePoint]
    public let baseline: PersonalBaseline?
    public let readiness: MorningReadiness?
    @ObservedObject public var historyCache: DailyHistoryCache

    @State private var scope: Scope = .today
    @State private var dayOffset: Int = 0
    @State private var selectedDate: Date?
    @State private var isScrubbingStress = false
    @State private var lastHapticPointTimestamp: Date?
    @State private var settlementRevision: Int = 0

    private enum Scope: String, CaseIterable {
        case today = "單日"
        case sevenDays = "近 7 日"
    }

    private struct KeyStressSegment: Identifiable {
        let id = UUID()
        let startTime: Date
        let endTime: Date
        let peakScore: Double
        let peakHR: Double?
        let summary: String
    }

    public init(
        timelinePoints: [TimelinePoint],
        baseline: PersonalBaseline?,
        readiness: MorningReadiness?,
        historyCache: DailyHistoryCache
    ) {
        self.timelinePoints = timelinePoints
        self.baseline = baseline
        self.readiness = readiness
        self.historyCache = historyCache
    }

    private var activeTimelinePoints: [TimelinePoint] {
        if dayOffset == 0 {
            return historyCache.snapshot(for: 0)?.timelinePoints ?? timelinePoints
        }
        return historyCache.snapshot(for: dayOffset)?.timelinePoints ?? []
    }

    private var activeReadinessForDay: MorningReadiness? {
        if dayOffset == 0 {
            return historyCache.snapshot(for: 0)?.readiness ?? readiness
        }
        return historyCache.snapshot(for: dayOffset)?.readiness
    }

    private var hasValidAwakeRestingPoints: Bool {
        let wakeCutoff = activeReadinessForDay?.wakeDate
        return activeTimelinePoints.contains { point in
            guard point.state != .activeFiltered else { return false }
            if let wakeCutoff, point.timestamp < wakeCutoff { return false }
            return true
        }
    }

    private var activeDailySummary: BedtimeSummary? {
        guard hasValidAwakeRestingPoints else { return nil }
        if let cached = historyCache.snapshot(for: dayOffset)?.dailySummary {
            return cached
        }
        let targetDate = Calendar.current.date(
            byAdding: .day,
            value: dayOffset,
            to: Calendar.current.startOfDay(for: Date())
        ) ?? Date()
        let schedule = ScheduleLearner.resolveSchedule(
            existing: AppGroupStore.shared.loadLearnedSchedule(),
            preferences: AppGroupStore.shared.loadUserPreferences(),
            biometrics: AppGroupStore.shared.loadUserBiometrics()
        )
        let bedtimeDate = Calendar.current.date(
            bySettingHour: schedule.effectiveSettleMinutes / 60,
            minute: schedule.effectiveSettleMinutes % 60,
            second: 0,
            of: targetDate
        ) ?? targetDate
        return WrapUpGenerator().generateBedtimeSummary(
            points: activeTimelinePoints,
            bedtimeDate: bedtimeDate,
            readiness: activeReadinessForDay
        )
    }

    private func resetScrubState() {
        selectedDate = nil
        isScrubbingStress = false
        lastHapticPointTimestamp = nil
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Picker("檢視範圍", selection: $scope) {
                    ForEach(Scope.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                if scope == .today {
                    DatePagerHeader(dayOffset: $dayOffset)

                    dailyStressScoreCard

                    todayChartCard

                    stateDistributionCard

                    keySegmentsCard
                } else {
                    SevenDayStressSection(baseline: baseline, readiness: readiness)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .daySwipePaging(dayOffset: $dayOffset, isEnabled: scope == .today, onChanged: resetScrubState)
        .background(AppTheme.canvasBlack.ignoresSafeArea())
        .navigationTitle("壓力節律分析")
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(.dark)
        .task(id: dayOffset) {
            resetScrubState()
            if dayOffset < 0 && historyCache.snapshot(for: dayOffset) == nil {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
            }
            await historyCache.loadDay(offset: dayOffset, baseline: baseline)
        }
        .onReceive(NotificationCenter.default.publisher(for: AppGroupStore.didUpdateEarlySettlementNotification)) { _ in
            settlementRevision += 1
        }
    }

    // MARK: - 該日綜合壓力評分卡

    private var dailyStressScoreCard: some View {
        let _ = settlementRevision
        let targetDate = Calendar.current.date(
            byAdding: .day,
            value: dayOffset,
            to: Calendar.current.startOfDay(for: Date())
        ) ?? Date()
        let isSettled = AppGroupStore.shared.isDailyScoreSettled(for: targetDate)
        let schedule = ScheduleLearner.resolveSchedule(
            existing: AppGroupStore.shared.loadLearnedSchedule(),
            preferences: AppGroupStore.shared.loadUserPreferences(),
            biometrics: AppGroupStore.shared.loadUserBiometrics()
        )
        let settleTimeLabel = schedule.effectiveSettleFormatted
        let summary = isSettled ? activeDailySummary : nil
        let canSettleEarly = (dayOffset == 0) && (activeDailySummary?.hasSufficientDailyData == true)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Label("當日節律評分", systemImage: "gauge.with.dots.needle.33percent")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppTheme.vitalsBlue)
                Spacer()
                if isSettled, let summary, summary.hasSufficientDailyData, let peakTime = summary.peakStressTime {
                    Text("峰值 \(summary.peakStressScore)% · \(peakTime.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.secondaryLabel)
                }
            }

            if !isSettled {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("--")
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                        Text("分")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }

                    Text("\(settleTimeLabel) 結算")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.08), in: Capsule())

                    if dayOffset == 0 {
                        if canSettleEarly {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    AppGroupStore.shared.markTodayScoreSettledEarly()
                                }
                                NotificationManager.shared.cancelBedtimeWrapUp()
                            } label: {
                                Label("立即結算", systemImage: "checkmark.circle")
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .foregroundStyle(AppTheme.vitalsBlue)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(AppTheme.vitalsBlue.opacity(0.16), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text("靜止未滿 60 分")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(AppTheme.secondaryLabel.opacity(0.75))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.05), in: Capsule())
                        }
                    }

                    Spacer()
                }
                Text(dayOffset == 0 && !canSettleEarly
                     ? "累積滿 60 分鐘清醒靜止資料後可提早結算，否則將於 \(settleTimeLabel) 統一結算"
                     : "每日壓力評分將於 \(settleTimeLabel) 統一結算，白天不提前動態打分")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            } else if let summary, summary.hasSufficientDailyData {
                let gradeColor = AppTheme.dailyScoreColor(for: summary.dailyStressScore)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("\(summary.dailyStressScore)")
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                        Text("分")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }

                    Text(summary.dailyStressGrade)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(gradeColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(gradeColor.opacity(0.16), in: Capsule())

                    Spacer()
                }

                Text("滿分 100 分，清醒靜止時段壓力越高扣分越多（已排除睡眠與運動偽影）")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("--")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                    Text("分")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                    Spacer()
                }
                Text("當日清醒靜止數據不足（未滿 1 小時）")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
        }
        .healthCardStyle()
    }

    // MARK: - 今日放大互動圖表（支援長按檢視）

    private var todayChartCard: some View {
        let validPoints = activeTimelinePoints.filter { $0.state != .activeFiltered }
        let activePoint = (isScrubbingStress ? nearestPoint(to: selectedDate) : nil) ?? validPoints.last ?? activeTimelinePoints.last
        let typicalUpper = AppGroupStore.shared.loadConfig().elevatedScoreThreshold
        let baselineRHR = baseline?.restingHeartRateRange.median ?? 60.0

        return VStack(alignment: .leading, spacing: 12) {
            if let activePoint {
                let accent = AppTheme.color(for: activePoint.state)
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(isScrubbingStress ? "選取時間點 · \(activePoint.timestamp.formatted(date: .omitted, time: .shortened))" : "最新狀態 · \(activePoint.timestamp.formatted(date: .omitted, time: .shortened))")
                            .font(.system(size: 13, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)

                        if activePoint.state == .activeFiltered {
                            Text("活動中（已過濾）")
                                .font(.system(size: 24, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        } else {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(AppTheme.label(for: activePoint.state))
                                    .font(.system(size: 28, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                HStack(alignment: .firstTextBaseline, spacing: 2) {
                                    Text("\(Int((activePoint.stressScore * 100).rounded()))")
                                        .font(.system(size: 22, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(accent)
                                    Text("%")
                                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                                        .foregroundStyle(AppTheme.secondaryLabel)
                                }
                            }
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 4) {
                        if let hr = activePoint.audit.heartRateBPM {
                            Text("心率 \(Int(hr.rounded())) bpm")
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                        }
                        Text(signalSourceBadge(for: activePoint))
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(accent.opacity(0.16), in: Capsule())
                            .foregroundStyle(accent)
                        Text(signalSourceDescription(for: activePoint))
                            .font(.system(size: 10, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .frame(minHeight: 58, alignment: .top)
            }

            if activeTimelinePoints.isEmpty {
                ContentUnavailableView(
                    dayOffset == 0 ? "尚無今日曲線資料" : "當日無壓力曲線資料",
                    systemImage: "waveform.path.ecg"
                )
                .frame(height: 220)
            } else {
                StressTimelineChartView(
                    points: activeTimelinePoints,
                    baselineRHR: baselineRHR,
                    typicalUpper: typicalUpper,
                    xAxisCount: 5,
                    height: 240,
                    focusPoint: activePoint,
                    isScrubbing: $isScrubbingStress,
                    onScrubDate: { rawDate in
                        guard let nearest = nearestPoint(to: rawDate) else { return }
                        selectedDate = nearest.timestamp
                        if nearest.timestamp != lastHapticPointTimestamp {
                            lastHapticPointTimestamp = nearest.timestamp
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                    },
                    onScrubEnded: resetScrubState
                )

                Text("長按圖表並左右拖曳可查單點數值；墨綠色實線為活動時段（不計入壓力）")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
        }
        .healthCardStyle()
    }

    // MARK: - 全天狀態分佈卡片

    private var stateDistributionCard: some View {
        let dist = computeDistribution()
        let total = max(1, dist.calm + dist.elevated + dist.strained + dist.filtered)

        return VStack(alignment: .leading, spacing: 12) {
            Label("全天狀態分佈", systemImage: "chart.bar.xaxis")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(AppTheme.vitalsBlue)

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                HStack(spacing: 2) {
                    if dist.calm > 0 {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(AppTheme.vitalsBlue)
                            .frame(width: w * CGFloat(dist.calm) / CGFloat(total))
                    }
                    if dist.elevated > 0 {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(AppTheme.amberOrange)
                            .frame(width: w * CGFloat(dist.elevated) / CGFloat(total))
                    }
                    if dist.strained > 0 {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(AppTheme.heartRed)
                            .frame(width: w * CGFloat(dist.strained) / CGFloat(total))
                    }
                    if dist.filtered > 0 {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(AppTheme.activityGreen)
                            .frame(width: w * CGFloat(dist.filtered) / CGFloat(total))
                    }
                }
            }
            .frame(height: 12)
            .clipShape(Capsule())

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                distRow(title: "平穩", subtitle: "放鬆日常區間", minutes: dist.calm, total: total, color: AppTheme.vitalsBlue)
                distRow(title: "微幅波動", subtitle: "專注／咖啡因輕度上升", minutes: dist.elevated, total: total, color: AppTheme.amberOrange)
                distRow(title: "緊繃", subtitle: "靜止高負荷建議放鬆", minutes: dist.strained, total: total, color: AppTheme.heartRed)
                distRow(title: "活動過濾", subtitle: "走路或運動步數自動排除", minutes: dist.filtered, total: total, color: AppTheme.activityGreen)
            }
        }
        .healthCardStyle()
    }

    private func distRow(title: String, subtitle: String, minutes: Int, total: Int, color: Color) -> some View {
        let pct = Int((Double(minutes) / Double(total) * 100.0).rounded())
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                Text(title)
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(.white.opacity(0.88))
                Spacer()
                Text("\(minutes)分 (\(pct)%)")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
            Text(subtitle)
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(AppTheme.secondaryLabel.opacity(0.85))
                .lineLimit(1)
        }
    }

    // MARK: - 關鍵時段解讀卡片

    private var keySegmentsCard: some View {
        let segments = extractKeySegments()

        return VStack(alignment: .leading, spacing: 12) {
            Label("關鍵時段解讀", systemImage: "sparkles")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(AppTheme.mindTeal)

            if segments.isEmpty {
                Text("今日多數靜止時段皆維持在個人典型區間內，未出現顯著高壓波峰。")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            } else {
                ForEach(Array(segments.enumerated()), id: \.element.id) { idx, seg in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("\(seg.startTime.formatted(date: .omitted, time: .shortened)) – \(seg.endTime.formatted(date: .omitted, time: .shortened))")
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                            Spacer()
                            Text("峰值 \(Int((seg.peakScore * 100).rounded()))%")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(AppTheme.heartRed.opacity(0.18), in: Capsule())
                                .foregroundStyle(AppTheme.heartRed)
                        }
                        Text(seg.summary)
                            .font(.system(size: 13, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }
                    if idx < segments.count - 1 {
                        Divider()
                            .overlay(Color.white.opacity(0.08))
                    }
                }
            }
        }
        .healthCardStyle()
    }

    // MARK: - 輔助邏輯

    private func nearestPoint(to date: Date?) -> TimelinePoint? {
        guard let date, !activeTimelinePoints.isEmpty else { return nil }
        return activeTimelinePoints.min(by: {
            abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date))
        })
    }

    private func signalSourceBadge(for point: TimelinePoint) -> String {
        if point.state == .activeFiltered {
            return "走路／運動時段，不計入壓力"
        }
        if point.audit.reason.contains("活動後心率恢復緩衝") {
            return "活動後冷卻緩衝"
        }
        if point.audit.sdnnWeight > point.audit.hrWeight {
            return "SDNN 錨點主導"
        }
        return "心率偏移推算"
    }

    private func signalSourceDescription(for point: TimelinePoint) -> String {
        if point.state == .activeFiltered {
            return "步數 \(point.audit.stepsInWindow) 步 · 呈現相對基準活動強度"
        }
        if point.audit.reason.contains("活動後心率恢復緩衝") {
            return "剛結束活動自動扣除心率降溫幅度"
        }
        if point.audit.sdnnWeight > point.audit.hrWeight {
            return "近期有 HRV 以 HRV 為主"
        }
        return "HRV 空窗改由靜止心率高出基準幅度推算"
    }

    private func computeDistribution() -> (calm: Int, elevated: Int, strained: Int, filtered: Int) {
        let sleepStart = activeReadinessForDay?.sleepStartDate
        let sleepEnd = activeReadinessForDay?.wakeDate
        let sorted = activeTimelinePoints
            .filter { pt in
                guard let s = sleepStart, let e = sleepEnd, e > s else { return true }
                return pt.timestamp < s || pt.timestamp >= e
            }
            .sorted { $0.timestamp < $1.timestamp }
        var calmSec = 0.0, elevSec = 0.0, strainSec = 0.0, filtSec = 0.0
        for idx in sorted.indices {
            let delta = idx + 1 < sorted.count
                ? min(900.0, max(60.0, sorted[idx + 1].timestamp.timeIntervalSince(sorted[idx].timestamp)))
                : 300.0
            switch sorted[idx].state {
            case .calm: calmSec += delta
            case .elevated: elevSec += delta
            case .strained: strainSec += delta
            case .activeFiltered: filtSec += delta
            }
        }
        return (
            Int((calmSec / 60.0).rounded()),
            Int((elevSec / 60.0).rounded()),
            Int((strainSec / 60.0).rounded()),
            Int((filtSec / 60.0).rounded())
        )
    }

    private func extractKeySegments() -> [KeyStressSegment] {
        let sorted = activeTimelinePoints.sorted { $0.timestamp < $1.timestamp }
        var segments: [KeyStressSegment] = []
        var currentRun: [TimelinePoint] = []

        func flush() {
            guard let first = currentRun.first, let last = currentRun.last else { return }
            let peakPoint = currentRun.max(by: { $0.stressScore < $1.stressScore }) ?? last
            let hrText = peakPoint.audit.heartRateBPM.map { "心率最高約 \(Int($0.rounded())) bpm" } ?? "心率上升"
            let hrvText: String
            if peakPoint.audit.sdnnWeight > 0, let sdnn = peakPoint.audit.sdnnMs {
                if sdnn < (baseline?.sdnnRange.median ?? .infinity) {
                    hrvText = "期間 SDNN 降至 \(Int(sdnn.rounded())) ms"
                } else {
                    hrvText = "參考 SDNN 約 \(Int(sdnn.rounded())) ms"
                }
            } else {
                hrvText = "處於 HRV 採樣空窗，由靜止心率偏移偵測"
            }
            let endDisplay = last.timestamp == first.timestamp
                ? first.timestamp.addingTimeInterval(300)
                : last.timestamp
            segments.append(KeyStressSegment(
                startTime: first.timestamp,
                endTime: endDisplay,
                peakScore: peakPoint.stressScore,
                peakHR: peakPoint.audit.heartRateBPM,
                summary: "靜止狀態下\(hrText)，\(hrvText)。"
            ))
            currentRun = []
        }

        for point in sorted {
            if point.state == .elevated || point.state == .strained {
                currentRun.append(point)
            } else {
                flush()
            }
        }
        flush()

        return Array(segments.sorted { $0.peakScore > $1.peakScore }.prefix(3))
    }
}
