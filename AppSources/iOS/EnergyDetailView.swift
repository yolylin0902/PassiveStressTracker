import SwiftUI
import Charts
import StressCore

/// 「今日能量血量」詳細分析子頁：支援跨日切換、長按查值曲線、午睡回血標示與 2×2 收支明細。
public struct EnergyDetailView: View {
    public let initialEnergySummary: EnergySummary?
    public let baseline: PersonalBaseline?
    public let readiness: MorningReadiness?
    @ObservedObject public var historyCache: DailyHistoryCache

    @State private var dayOffset: Int = 0
    @State private var isMovingBackward: Bool = true
    @State private var selectedDate: Date?
    @State private var isScrubbing = false
    @State private var lastHapticTimestamp: Date?

    public init(
        energySummary: EnergySummary?,
        baseline: PersonalBaseline?,
        readiness: MorningReadiness?,
        historyCache: DailyHistoryCache
    ) {
        self.initialEnergySummary = energySummary
        self.baseline = baseline
        self.readiness = readiness
        self.historyCache = historyCache
    }

    private var activeSummary: EnergySummary? {
        if dayOffset == 0 {
            return historyCache.snapshot(for: 0)?.energySummary ?? initialEnergySummary
        }
        return historyCache.snapshot(for: dayOffset)?.energySummary
    }

    private func resetScrubState() {
        selectedDate = nil
        isScrubbing = false
        lastHapticTimestamp = nil
    }

    private var dayOffsetBinding: Binding<Int> {
        Binding(
            get: { dayOffset },
            set: { switchDay(to: $0) }
        )
    }

    private func switchDay(to newOffset: Int) {
        let clamped = min(0, max(-13, newOffset))
        guard clamped != dayOffset else { return }
        let movingBackward = clamped < dayOffset

        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            isMovingBackward = movingBackward
        }

        DispatchQueue.main.async {
            resetScrubState()
            withAnimation(.snappy(duration: 0.25)) {
                dayOffset = clamped
            }
        }
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                DatePagerHeader(dayOffset: dayOffsetBinding)

                VStack(spacing: 14) {
                    if let summary = activeSummary, !summary.points.isEmpty {
                        energyCurveCard(summary: summary)
                        energyBreakdownCard(summary: summary)

                        if !summary.napIntervals.isEmpty {
                            napIntervalsCard(naps: summary.napIntervals)
                        }
                    } else {
                        emptyStateCard
                    }
                }
                .id(dayOffset)
                .transition(
                    .asymmetric(
                        insertion: .move(edge: isMovingBackward ? .leading : .trailing).combined(with: .opacity),
                        removal: .move(edge: isMovingBackward ? .trailing : .leading).combined(with: .opacity)
                    )
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .clipped()
        }
        .daySwipePaging(dayOffset: dayOffsetBinding, onChanged: resetScrubState)
        .background(AppTheme.canvasBlack.ignoresSafeArea())
        .navigationTitle("能量血量分析")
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
    }

    // MARK: - 摘要與互動曲線卡

    private func energyChartXDomain(for points: [EnergyPoint]) -> ClosedRange<Date> {
        guard let first = points.first?.timestamp, let last = points.last?.timestamp, last > first else {
            let base = points.first?.timestamp ?? Date()
            return base...base.addingTimeInterval(600.0)
        }
        let span = last.timeIntervalSince(first)
        let rightPad = max(10.0 * 60.0, span * 0.02)
        return first...last.addingTimeInterval(rightPad)
    }

    private func energyCurveCard(summary: EnergySummary) -> some View {
        let inspectedPoint = nearestPoint(to: selectedDate, in: summary.points)
        let displayPoint = inspectedPoint ?? summary.points.last
        let displayHP = displayPoint?.hp ?? summary.currentHP
        let statusColor = AppTheme.energyColor(for: displayHP)
        let focusPoint = inspectedPoint ?? summary.points.last

        return VStack(alignment: .leading, spacing: 14) {
            // 固定高度頂部狀態列
            Group {
                if let inspected = inspectedPoint {
                    let rateColor = rateBadgeColor(for: inspected.phase)
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(TimeFormatHelper.hhmm(inspected.timestamp))
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(AppTheme.secondaryLabel)
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text("\(Int(inspected.hp.rounded()))%")
                                    .font(.system(size: 28, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.white)
                                Text(EnergyBatteryEngine.statusGrade(for: inspected.hp))
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .foregroundStyle(statusColor)
                            }
                        }
                        Spacer()
                        Text(phaseRateLabel(for: inspected))
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(rateColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(rateColor.opacity(0.14), in: Capsule())
                    }
                } else {
                    HStack(alignment: .center, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(Int(summary.currentHP.rounded()))%")
                                .font(.system(size: 32, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                            Text(summary.statusGrade)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundStyle(statusColor)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(statusColor.opacity(0.16), in: Capsule())
                        }
                        Spacer()
                        let startText: String = {
                            let recoveryInt = Int(summary.totalRecoveryGain.rounded())
                            let recoverySuffix = recoveryInt > 0 ? " · 放鬆 +\(recoveryInt)%" : ""
                            if summary.isOvernightCarryOver {
                                return "跨夜延續 \(Int(summary.wakeStartHP.rounded()))%\(recoverySuffix)"
                            } else if summary.isUnwornSleepFallback {
                                return "預設推估 \(Int(summary.wakeStartHP.rounded()))%\(recoverySuffix)"
                            } else {
                                return "起床起點 \(Int(summary.wakeStartHP.rounded()))%\(recoverySuffix)"
                            }
                        }()
                        Text(startText)
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }
                }
            }
            .frame(minHeight: 44, alignment: .center)

            // Swift Charts 能量血量曲線
            Chart {
                ForEach(summary.points) { pt in
                    AreaMark(
                        x: .value("時間", pt.timestamp),
                        yStart: .value("底線", 0.0),
                        yEnd: .value("血量", pt.hp)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [statusColor.opacity(0.22), statusColor.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value("時間", pt.timestamp),
                        y: .value("血量", pt.hp)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(AppTheme.energyColor(for: summary.currentHP))
                    .lineStyle(StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                }

                // 午睡回血區段以青綠色疊加標示
                ForEach(summary.napIntervals) { nap in
                    let napPoints = summary.points.filter {
                        $0.timestamp >= nap.startDate && $0.timestamp <= nap.endDate
                    }
                    if napPoints.count >= 2 {
                        ForEach(napPoints) { pt in
                            LineMark(
                                x: .value("時間", pt.timestamp),
                                y: .value("血量", pt.hp),
                                series: .value("Nap", nap.id)
                            )
                            .interpolationMethod(.monotone)
                            .foregroundStyle(AppTheme.mindTeal)
                            .lineStyle(StrokeStyle(lineWidth: 3.4, lineCap: .round))
                        }
                    }
                }

                if let focus = focusPoint {
                    if inspectedPoint != nil {
                        RuleMark(x: .value("Inspect", focus.timestamp))
                            .lineStyle(StrokeStyle(lineWidth: 1.3))
                            .foregroundStyle(Color.white.opacity(0.55))
                    }

                    PointMark(
                        x: .value("Focus", focus.timestamp),
                        y: .value("HP", focus.hp)
                    )
                    .symbol {
                        let dotColor = AppTheme.energyColor(for: focus.hp)
                        Circle()
                            .fill(Color.black)
                            .stroke(dotColor, lineWidth: 2.5)
                            .frame(width: 10, height: 10)
                            .shadow(color: dotColor.opacity(0.65), radius: 4)
                    }
                }
            }
            .chartXScale(domain: energyChartXDomain(for: summary.points))
            .chartYScale(domain: 0...100)
            .chartPlotStyle { plotArea in
                plotArea.clipped()
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, 50, 100]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.white.opacity(0.09))
                    AxisValueLabel {
                        if let v = value.as(Int.self) {
                            Text("\(v)")
                                .font(.system(size: 11, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(AppTheme.secondaryLabel)
                        }
                    }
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
            .chartOverlay { proxy in
                ChartScrubOverlay(
                    proxy: proxy,
                    isScrubbing: $isScrubbing,
                    onDateChanged: { rawDate in
                        selectedDate = rawDate
                        if let hit = nearestPoint(to: rawDate, in: summary.points),
                           hit.timestamp != lastHapticTimestamp {
                            lastHapticTimestamp = hit.timestamp
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                    },
                    onEnded: {
                        resetScrubState()
                    }
                )
            }
            .frame(height: 210)

            Text("長按曲線並左右拖曳可檢視各時刻剩餘血量與耗損／回血速率。")
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(AppTheme.secondaryLabel)
        }
        .healthCardStyle()
    }

    // MARK: - 血量收支明細卡（2×2 網格）

    private func energyBreakdownCard(summary: EnergySummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("今日血量收支明細", systemImage: "battery.100.bolt")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(AppTheme.mindTeal)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                breakdownCell(
                    title: "起床初始電量",
                    value: "\(Int(summary.wakeStartHP.rounded()))%",
                    color: AppTheme.energyColor(for: summary.wakeStartHP)
                )
                breakdownCell(
                    title: "精神壓力耗損",
                    value: "-\(Int(summary.totalStressDrain.rounded()))%",
                    color: summary.totalStressDrain >= 10 ? AppTheme.heartRed : AppTheme.amberOrange
                )
                breakdownCell(
                    title: "活動體能消耗",
                    value: "-\(Int(summary.totalActivityDrain.rounded()))%",
                    color: AppTheme.activityGreen
                )
                breakdownCell(
                    title: "午睡／放鬆回血",
                    value: "+\(Int(summary.totalRecoveryGain.rounded()))%",
                    color: AppTheme.mindTeal
                )
            }

            Text("睡眠決定今日滿電上限，壓力與活動持續耗血，午睡與深度放鬆可回血。")
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(AppTheme.secondaryLabel)
        }
        .healthCardStyle()
    }

    private func breakdownCell(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(AppTheme.secondaryLabel)
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 午睡時段明細

    private func napIntervalsCard(naps: [NapInterval]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("偵測到日間小睡／午睡", systemImage: "powersleep")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(AppTheme.mindTeal)

            ForEach(naps) { nap in
                HStack {
                    Text("\(TimeFormatHelper.hhmm(nap.startDate)) – \(TimeFormatHelper.hhmm(nap.endDate))")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                    Spacer()
                    Text("\(nap.durationMinutes) 分鐘")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.mindTeal)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(AppTheme.mindTeal.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .healthCardStyle()
    }

    private var emptyStateCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "bolt.heart")
                .font(.system(size: 32))
                .foregroundStyle(AppTheme.secondaryLabel)
            Text(historyCache.isLoading(offset: dayOffset) ? "載入該日能量資料中..." : "該日尚無足夠生理樣本計算能量血量")
                .font(.system(size: 14, design: .rounded))
                .foregroundStyle(AppTheme.secondaryLabel)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .healthCardStyle()
    }

    // MARK: - 輔助函式

    private func nearestPoint(to date: Date?, in points: [EnergyPoint]) -> EnergyPoint? {
        guard let date, !points.isEmpty else { return nil }
        return points.min(by: { abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date)) })
    }

    private func phaseRateLabel(for point: EnergyPoint) -> String {
        let rateInt = Int(point.ratePerHour.rounded())
        switch point.phase {
        case .wakeStart:
            return "起床起始電量"
        case .deepRestRecovery:
            return "深層放鬆 +\(max(1, rateInt))%/時"
        case .calmDrain:
            return "基礎代謝 \(rateInt)%/時"
        case .elevatedDrain:
            return "微幅波動 \(rateInt)%/時"
        case .strainedDrain:
            return "高壓耗損 \(rateInt)%/時"
        case .activityDrain:
            return "活動消耗 \(rateInt)%/時"
        case .napRecovery:
            return "午睡回血 +\(max(1, rateInt))%/時"
        }
    }

    private func rateBadgeColor(for phase: EnergyPhase) -> Color {
        switch phase {
        case .wakeStart, .deepRestRecovery, .napRecovery: AppTheme.mindTeal
        case .calmDrain: AppTheme.vitalsBlue
        case .elevatedDrain: AppTheme.amberOrange
        case .strainedDrain: AppTheme.heartRed
        case .activityDrain: AppTheme.activityGreen
        }
    }
}
