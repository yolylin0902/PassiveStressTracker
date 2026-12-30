import SwiftUI
import Charts
import StressCore

/// 晨間恢復度子頁之「睡眠階段四軌甘特圖」卡片：支援上下連接影線、24 小時制刻度尺、長按檢視與 2×2 階段篩選。
struct SleepStagesChartCard: View {
    let night: NightlyVitalsSample?
    @Binding var highlightedStage: SleepStageKind?
    @Binding var inspectedDate: Date?
    @Binding var inspectedSegment: SleepStageInterval?
    @Binding var lastHapticSegmentID: String?
    @State private var isScrubbingSleep = false

    private struct SleepStageTransition: Identifiable {
        let id: String
        let time: Date
        let fromStage: SleepStageKind
        let toStage: SleepStageKind
    }

    private struct StageSummaryItem {
        let stage: SleepStageKind
        let hours: Double
        let percentage: Int
    }

    var body: some View {
        let detailedStages = (night?.sleepStageSegments ?? [])
            .filter { $0.stage == .awake || $0.stage == .rem || $0.stage == .core || $0.stage == .deep }
            .sorted { $0.startDate < $1.startDate }
        let hasDetailed = detailedStages.contains { $0.stage == .rem || $0.stage == .core || $0.stage == .deep }
        let transitions = buildStageTransitions(from: detailedStages)

        let primaryStart = night?.sleepStartDate ?? detailedStages.map(\.startDate).min() ?? Date()
        let primaryEnd = night?.wakeDate ?? detailedStages.map(\.endDate).max() ?? primaryStart.addingTimeInterval(3600)
        let totalSleepHours = night?.sleepDurationHours ?? max(0, primaryEnd.timeIntervalSince(primaryStart) / 3600.0)
        let nightmares = night?.suspectedNightmares ?? []

        return VStack(alignment: .leading, spacing: 13) {
            sleepStagesHeader(
                hasDetailed: hasDetailed,
                totalSleepHours: totalSleepHours,
                nightmares: nightmares
            )
            .frame(height: 22)

            if !hasDetailed {
                Text("當晚無細分睡眠階段紀錄（僅記錄總睡眠時長，或未配戴手錶進入睡眠追蹤模式）。")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .padding(.vertical, 8)
            } else {
                let paddedStart = primaryStart.addingTimeInterval(-300)
                let paddedEnd = primaryEnd.addingTimeInterval(300)
                let spanHours = max(0.5, primaryEnd.timeIntervalSince(primaryStart) / 3600.0)
                let axisTicks = buildTimeAxisTicks(paddedStart: paddedStart, paddedEnd: paddedEnd)
                let labelStepHours = spanHours > 8.0 ? 2 : 1
                let isInspecting = inspectedDate != nil

                Chart {
                    RuleMark(y: .value("Base", -0.55))
                        .lineStyle(StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.white.opacity(0.14))

                    ForEach(transitions) { transition in
                        let y1 = stageY(for: transition.fromStage)
                        let y2 = stageY(for: transition.toStage)
                        let topStage = y1 > y2 ? transition.fromStage : transition.toStage
                        let bottomStage = y1 > y2 ? transition.toStage : transition.fromStage
                        let isDimmedByFilter = highlightedStage != nil
                            && transition.fromStage != highlightedStage
                            && transition.toStage != highlightedStage
                        let alpha: Double = isInspecting ? 0.15 : (isDimmedByFilter ? 0.18 : 0.38)

                        RuleMark(
                            x: .value("Transition", transition.time),
                            yStart: .value("Low", min(y1, y2)),
                            yEnd: .value("High", max(y1, y2))
                        )
                        .lineStyle(StrokeStyle(lineWidth: 2.0, lineCap: .round))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [
                                    AppTheme.stageColor(for: topStage).opacity(alpha),
                                    AppTheme.stageColor(for: bottomStage).opacity(alpha)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }

                    ForEach(detailedStages) { seg in
                        let y = stageY(for: seg.stage)
                        let alpha: Double = {
                            if isInspecting {
                                return (inspectedSegment?.id == seg.id) ? 1.0 : 0.32
                            }
                            if let highlightedStage, highlightedStage != seg.stage {
                                return 0.18
                            }
                            return 1.0
                        }()
                        RectangleMark(
                            xStart: .value("Start", seg.startDate),
                            xEnd: .value("End", seg.endDate),
                            yStart: .value("Y0", y - 0.24),
                            yEnd: .value("Y1", y + 0.24)
                        )
                        .foregroundStyle(AppTheme.stageColor(for: seg.stage).opacity(alpha))
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }

                    if let inspectedDate {
                        RuleMark(
                            x: .value("Inspect", inspectedDate),
                            yStart: .value("InspectY0", -0.55),
                            yEnd: .value("InspectY1", 3.55)
                        )
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                        .foregroundStyle(Color.white.opacity(0.65))
                    }

                    ForEach(nightmares) { event in
                        RuleMark(
                            x: .value("NightmareLine", event.timestamp),
                            yStart: .value("NY0", -0.55),
                            yEnd: .value("NY1", 3.55)
                        )
                        .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                        .foregroundStyle(AppTheme.amberOrange.opacity(0.32))

                        PointMark(
                            x: .value("Nightmare", event.timestamp),
                            y: .value("NightmareY", event.followedByAwake ? 2.5 : 2.0)
                        )
                        .symbol {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(Color.black)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .stroke(AppTheme.amberOrange, lineWidth: 2.0)
                                )
                                .frame(width: 10, height: 10)
                                .rotationEffect(.degrees(45))
                                .shadow(color: AppTheme.amberOrange.opacity(0.65), radius: 4)
                        }
                    }
                }
                .chartYScale(domain: -0.55...3.55)
                .chartXScale(domain: paddedStart...paddedEnd)
                .chartYAxis {
                    AxisMarks(position: .leading, values: [3.0, 2.0, 1.0, 0.0]) { value in
                        AxisValueLabel {
                            if let val = value.as(Double.self),
                               let stage = stageKind(forY: val) {
                                Text(stage.displayTitle)
                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                                    .foregroundStyle(AppTheme.secondaryLabel)
                                    .lineLimit(1)
                                    .frame(width: 48, alignment: .trailing)
                            }
                        }
                    }

                    AxisMarks(values: [0.5, 1.5, 2.5]) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(Color.white.opacity(0.08))
                    }
                }
                .chartXAxis {
                    AxisMarks(values: axisTicks.hourly) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                            .foregroundStyle(Color.white.opacity(0.09))
                        AxisTick(length: 5, stroke: StrokeStyle(lineWidth: 0.8))
                            .foregroundStyle(Color.white.opacity(0.30))
                        AxisValueLabel {
                            if let date = value.as(Date.self),
                               shouldShowHourLabel(date, stepHours: labelStepHours) {
                                Text(TimeFormatHelper.hourLabel(date))
                                    .font(.system(size: 10, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(AppTheme.secondaryLabel)
                            }
                        }
                    }

                    AxisMarks(values: axisTicks.halfHourly) { _ in
                        if spanHours <= 5.5 {
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 4]))
                                .foregroundStyle(Color.white.opacity(0.04))
                        }
                        AxisTick(length: 2.5, stroke: StrokeStyle(lineWidth: 0.6))
                            .foregroundStyle(Color.white.opacity(0.16))
                    }
                }
                .chartOverlay { proxy in
                    ChartScrubOverlay(
                        proxy: proxy,
                        isScrubbing: $isScrubbingSleep,
                        onDateChanged: { rawDate in
                            let clampedDate = min(max(rawDate, primaryStart), primaryEnd)
                            inspectedDate = clampedDate
                            let matched = findInspectedSegment(at: clampedDate, in: detailedStages)
                            inspectedSegment = matched
                            if let matched, matched.id != lastHapticSegmentID {
                                lastHapticSegmentID = matched.id
                                UISelectionFeedbackGenerator().selectionChanged()
                            } else if matched == nil {
                                lastHapticSegmentID = nil
                            }
                        },
                        onEnded: {
                            inspectedDate = nil
                            inspectedSegment = nil
                            lastHapticSegmentID = nil
                        }
                    )
                }
                .frame(height: 190)

                HStack {
                    Text("入睡 \(TimeFormatHelper.hhmm(primaryStart))")
                    Spacer()
                    Text("起床 \(TimeFormatHelper.hhmm(primaryEnd))")
                }
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(AppTheme.secondaryLabel)
                .padding(.leading, 56)

                let summaryItems = buildStageSummaries(night: night, segments: detailedStages)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(summaryItems, id: \.stage) { item in
                        let isSelected = highlightedStage == item.stage
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                highlightedStage = isSelected ? nil : item.stage
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(AppTheme.stageColor(for: item.stage))
                                    .frame(width: 8, height: 8)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.stage.displayTitle)
                                        .font(.system(size: 12, weight: .medium, design: .rounded))
                                        .foregroundStyle(.white.opacity(0.9))
                                        .lineLimit(1)
                                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                                        Text(TimeFormatHelper.durationCompact(hours: item.hours))
                                            .font(.system(size: 13, weight: .bold, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                        Text("\(item.percentage)%")
                                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(AppTheme.secondaryLabel)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(isSelected ? AppTheme.stageColor(for: item.stage).opacity(0.18) : Color.white.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(isSelected ? AppTheme.stageColor(for: item.stage).opacity(0.65) : Color.clear, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !nightmares.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(nightmares) { event in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(AppTheme.amberOrange)
                                .frame(width: 7, height: 7)
                            Text("疑似 REM 驚醒 · \(TimeFormatHelper.hhmm(event.timestamp))")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                            Text("+\(Int(event.deltaBPM.rounded())) bpm")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(AppTheme.amberOrange)
                            Spacer()
                            Text(event.confidence == .high ? "高信度" : "中信度")
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(AppTheme.amberOrange)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(AppTheme.amberOrange.opacity(0.16), in: Capsule())
                        }
                    }
                    Text("依 REM 期心率突升與靜止驚醒特徵標記，僅供自我覺察參考")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                }
                .padding(10)
                .background(AppTheme.amberOrange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Text("長按圖表並左右拖曳可檢視各時段睡眠階段；點擊下方卡片可篩選單一階段。深層睡眠負責體力修復，快速動眼期負責情緒與記憶整理。")
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(AppTheme.secondaryLabel)
        }
        .healthCardStyle()
    }

    @ViewBuilder
    private func sleepStagesHeader(
        hasDetailed: Bool,
        totalSleepHours: Double,
        nightmares: [SuspectedNightmareEvent]
    ) -> some View {
        if let inspectedDate {
            if let matchedNightmare = nightmares.first(where: { abs($0.timestamp.timeIntervalSince(inspectedDate)) <= 300.0 }) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(AppTheme.amberOrange)
                        .frame(width: 8, height: 8)
                    Text("疑似 REM 驚醒 · +\(Int(matchedNightmare.deltaBPM.rounded())) bpm")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.amberOrange)
                    Spacer()
                    Text("\(TimeFormatHelper.hhmm(matchedNightmare.timestamp)) · 峰值 \(Int(matchedNightmare.peakHeartRateBPM.rounded())) bpm")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
                .lineLimit(1)
            } else if let seg = inspectedSegment {
                HStack(spacing: 6) {
                    Circle()
                        .fill(AppTheme.stageColor(for: seg.stage))
                        .frame(width: 8, height: 8)
                    Text(seg.stage.displayTitle)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("·")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                    Text(TimeFormatHelper.durationSpaced(seconds: seg.endDate.timeIntervalSince(seg.startDate)))
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.secondaryLabel)
                    Spacer()
                    Text("\(TimeFormatHelper.hhmm(seg.startDate)) – \(TimeFormatHelper.hhmm(seg.endDate))")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
                .lineLimit(1)
            } else {
                HStack {
                    Text("未記錄階段")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                    Spacer()
                    Text(TimeFormatHelper.hhmm(inspectedDate))
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
                .lineLimit(1)
            }
        } else {
            HStack {
                Label("睡眠階段", systemImage: "bed.double.fill")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppTheme.sleepViolet)
                Spacer()
                if hasDetailed, totalSleepHours > 0 {
                    Text(TimeFormatHelper.durationSpaced(seconds: totalSleepHours * 3600.0))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.secondaryLabel)
                }
            }
            .lineLimit(1)
        }
    }

    private func findInspectedSegment(at date: Date, in sortedStages: [SleepStageInterval]) -> SleepStageInterval? {
        if let direct = sortedStages.first(where: { date >= $0.startDate && date <= $0.endDate }) {
            return direct
        }
        var nearest: SleepStageInterval?
        var minDistance = TimeInterval.greatestFiniteMagnitude
        for seg in sortedStages {
            let dist = min(abs(date.timeIntervalSince(seg.startDate)), abs(date.timeIntervalSince(seg.endDate)))
            if dist <= 300.0 && dist < minDistance {
                minDistance = dist
                nearest = seg
            }
        }
        return nearest
    }

    private func buildTimeAxisTicks(paddedStart: Date, paddedEnd: Date) -> (hourly: [Date], halfHourly: [Date]) {
        let calendar = Calendar.current
        var comps = calendar.dateComponents([.year, .month, .day, .hour], from: paddedStart)
        comps.minute = 0
        comps.second = 0
        guard var cursor = calendar.date(from: comps) else { return ([], []) }

        var hourly: [Date] = []
        var halfHourly: [Date] = []
        while cursor <= paddedEnd {
            if cursor >= paddedStart {
                hourly.append(cursor)
            }
            if let half = calendar.date(byAdding: .minute, value: 30, to: cursor),
               half >= paddedStart, half <= paddedEnd {
                halfHourly.append(half)
            }
            guard let next = calendar.date(byAdding: .hour, value: 1, to: cursor) else { break }
            cursor = next
        }
        return (hourly, halfHourly)
    }

    private func shouldShowHourLabel(_ date: Date, stepHours: Int) -> Bool {
        guard stepHours > 1 else { return true }
        return Calendar.current.component(.hour, from: date) % stepHours == 0
    }

    private func buildStageTransitions(from sortedStages: [SleepStageInterval]) -> [SleepStageTransition] {
        guard sortedStages.count >= 2 else { return [] }
        var result: [SleepStageTransition] = []
        for idx in 0..<(sortedStages.count - 1) {
            let prev = sortedStages[idx]
            let next = sortedStages[idx + 1]
            let gap = next.startDate.timeIntervalSince(prev.endDate)
            guard prev.stage != next.stage, gap <= 300.0 else { continue }
            let midTimestamp = (prev.endDate.timeIntervalSince1970 + next.startDate.timeIntervalSince1970) / 2.0
            let midTime = Date(timeIntervalSince1970: midTimestamp)
            result.append(
                SleepStageTransition(
                    id: "\(idx)-\(prev.stage.rawValue)-\(next.stage.rawValue)-\(Int(midTimestamp))",
                    time: midTime,
                    fromStage: prev.stage,
                    toStage: next.stage
                )
            )
        }
        return result
    }

    private func stageY(for stage: SleepStageKind) -> Double {
        switch stage {
        case .deep: 0.0
        case .core: 1.0
        case .rem: 2.0
        case .awake: 3.0
        case .asleepUnspecified: 1.0
        }
    }

    private func stageKind(forY y: Double) -> SleepStageKind? {
        switch Int(y.rounded()) {
        case 0: .deep
        case 1: .core
        case 2: .rem
        case 3: .awake
        default: nil
        }
    }

    private func buildStageSummaries(night: NightlyVitalsSample?, segments: [SleepStageInterval]) -> [StageSummaryItem] {
        let awakeHours = night?.awakeDurationHours ?? (StressEngine.mergedDurationSeconds(for: segments.filter { $0.stage == .awake }.map { ($0.startDate, $0.endDate) }) / 3600.0)
        let remHours = night?.remDurationHours ?? (StressEngine.mergedDurationSeconds(for: segments.filter { $0.stage == .rem }.map { ($0.startDate, $0.endDate) }) / 3600.0)
        let coreHours = night?.coreDurationHours ?? (StressEngine.mergedDurationSeconds(for: segments.filter { $0.stage == .core }.map { ($0.startDate, $0.endDate) }) / 3600.0)
        let deepHours = night?.deepDurationHours ?? (StressEngine.mergedDurationSeconds(for: segments.filter { $0.stage == .deep }.map { ($0.startDate, $0.endDate) }) / 3600.0)

        let totalBase = max(0.01, awakeHours + remHours + coreHours + deepHours)
        let rawList: [(SleepStageKind, Double)] = [
            (.awake, awakeHours),
            (.rem, remHours),
            (.core, coreHours),
            (.deep, deepHours)
        ]

        return rawList.map { stage, hrs in
            StageSummaryItem(
                stage: stage,
                hours: hrs,
                percentage: Int(((hrs / totalBase) * 100.0).rounded())
            )
        }
    }
}
