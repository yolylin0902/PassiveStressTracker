import SwiftUI
import Charts
import StressCore

/// 「心率 vs. 靜息心率基準」詳細分析子頁：支援長按心率查值與今日稀疏 SDNN 採樣紀錄列表。
public struct HeartRateDetailView: View {
    public let todayInput: DaytimePhysiologyInput?
    public let baseline: PersonalBaseline?
    @ObservedObject public var historyCache: DailyHistoryCache

    @State private var dayOffset: Int = 0
    @State private var selectedDate: Date?
    @State private var isScrubbingHR = false
    @State private var lastHapticHRTimestamp: Date?

    public init(
        todayInput: DaytimePhysiologyInput?,
        baseline: PersonalBaseline?,
        historyCache: DailyHistoryCache
    ) {
        self.todayInput = todayInput
        self.baseline = baseline
        self.historyCache = historyCache
    }

    private var activeDayInput: DaytimePhysiologyInput? {
        if dayOffset == 0 {
            return historyCache.snapshot(for: 0)?.daytimeInput ?? todayInput
        }
        return historyCache.snapshot(for: dayOffset)?.daytimeInput
    }

    private func resetScrubState() {
        selectedDate = nil
        isScrubbingHR = false
        lastHapticHRTimestamp = nil
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                DatePagerHeader(dayOffset: $dayOffset)

                kpiSummaryGrid

                enlargedHeartRateChartCard

                sdnnSamplesCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .daySwipePaging(dayOffset: $dayOffset, onChanged: resetScrubState)
        .background(AppTheme.canvasBlack.ignoresSafeArea())
        .navigationTitle("心率與 HRV 細節")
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

    // MARK: - 頂部 3 格關鍵數據摘要

    private var kpiSummaryGrid: some View {
        let samples = activeDayInput?.heartRates ?? []
        let avgHR = samples.isEmpty ? nil : samples.map(\.bpm).reduce(0.0, +) / Double(samples.count)
        let minHR = samples.map(\.bpm).min()
        let maxHR = samples.map(\.bpm).max()
        let rhrMedian = baseline?.restingHeartRateRange.median

        return HStack(spacing: 10) {
            kpiCell(
                title: "當日平均",
                value: avgHR.map { "\(Int($0.rounded()))" } ?? "--",
                unit: "bpm",
                subtitle: "全天平均心跳"
            )
            kpiCell(
                title: "當日範圍",
                value: (minHR != nil && maxHR != nil)
                    ? "\(Int(minHR!.rounded()))–\(Int(maxHR!.rounded()))"
                    : "--",
                unit: "bpm",
                subtitle: "最低至最高心跳"
            )
            kpiCell(
                title: "14 天 RHR",
                value: rhrMedian.map { "\(Int($0.rounded()))" } ?? "--",
                unit: baseline.map { "(\(Int($0.restingHeartRateRange.q25.rounded()))–\(Int($0.restingHeartRateRange.q75.rounded())))" } ?? "bpm",
                subtitle: "兩週休息中位數"
            )
        }
    }

    private func kpiCell(title: String, value: String, unit: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(AppTheme.secondaryLabel)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text(unit)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            Text(subtitle)
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(AppTheme.secondaryLabel.opacity(0.85))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .background(AppTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - 放大版心率折線圖（支援長按互動＋雙層觸覺震動）

    private var enlargedHeartRateChartCard: some View {
        let hrSamples = (activeDayInput?.heartRates ?? []).sorted { $0.timestamp < $1.timestamp }
        let rhr = baseline?.restingHeartRateRange.median ?? 60.0
        let rhrLow = baseline?.restingHeartRateRange.q25 ?? (rhr - 3.0)
        let rhrHigh = baseline?.restingHeartRateRange.q75 ?? (rhr + 3.0)
        let activeSample = (isScrubbingHR ? nearestHR(to: selectedDate, from: hrSamples) : nil) ?? hrSamples.last

        return VStack(alignment: .leading, spacing: 12) {
            if let activeSample {
                let offset = activeSample.bpm - rhr
                let offsetInt = Int(offset.rounded())
                let offsetStr = offsetInt >= 0 ? "+\(offsetInt)" : "\(offsetInt)"
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isScrubbingHR ? "選取時間 · \(TimeFormatHelper.hhmm(activeSample.timestamp))" : "最新心率 · \(TimeFormatHelper.hhmm(activeSample.timestamp))")
                            .font(.system(size: 13, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(AppTheme.secondaryLabel)

                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(Int(activeSample.bpm.rounded()))")
                                .font(.system(size: 32, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                            Text("bpm")
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .foregroundStyle(AppTheme.secondaryLabel)
                            Text("· 基準 \(offsetStr) bpm")
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(offset >= 18 ? AppTheme.amberOrange : AppTheme.heartRed)
                        }
                    }
                    Spacer()
                }
                .frame(minHeight: 56, alignment: .top)
            }

            if hrSamples.isEmpty {
                ContentUnavailableView("尚無今日心率資料", systemImage: "heart.fill")
                    .frame(height: 210)
            } else {
                let minHR = hrSamples.map(\.bpm).min() ?? rhrLow
                let maxHR = hrSamples.map(\.bpm).max() ?? rhrHigh
                let yLow = max(40.0, floor((min(minHR, rhrLow) - 8.0) / 10.0) * 10.0)
                let yHigh = max(yLow + 20.0, ceil((max(maxHR, rhrHigh) + 10.0) / 10.0) * 10.0)

                Chart {
                    RectangleMark(
                        yStart: .value("RHR Low", rhrLow),
                        yEnd: .value("RHR High", rhrHigh)
                    )
                    .foregroundStyle(AppTheme.vitalsBlue.opacity(0.16))

                    RuleMark(y: .value("個人 RHR", rhr))
                        .foregroundStyle(AppTheme.secondaryLabel.opacity(0.8))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 4]))

                    ForEach(hrSamples, id: \.timestamp) { sample in
                        LineMark(
                            x: .value("時間", sample.timestamp),
                            y: .value("心率", sample.bpm)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(AppTheme.heartRed)
                        .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round))
                    }

                    if let activeSample {
                        if isScrubbingHR {
                            RuleMark(
                                x: .value("選取", activeSample.timestamp),
                                yStart: .value("InspectY0", yLow),
                                yEnd: .value("InspectY1", yHigh)
                            )
                            .foregroundStyle(Color.white.opacity(0.65))
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                        }
                        PointMark(
                            x: .value("時間", activeSample.timestamp),
                            y: .value("心率", activeSample.bpm)
                        )
                        .symbol {
                            Circle()
                                .fill(Color.black)
                                .stroke(AppTheme.heartRed, lineWidth: 2.5)
                                .frame(width: 11, height: 11)
                                .shadow(color: AppTheme.heartRed.opacity(0.6), radius: 4)
                        }
                    }
                }
                .chartYScale(domain: yLow...yHigh)
                .chartPlotStyle { plot in
                    plot.clipped()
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
                    AxisMarks(values: .automatic(desiredCount: 5)) {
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
                        isScrubbing: $isScrubbingHR,
                        onDateChanged: { rawDate in
                            guard let nearest = nearestHR(to: rawDate, from: hrSamples) else { return }
                            selectedDate = nearest.timestamp
                            if nearest.timestamp != lastHapticHRTimestamp {
                                lastHapticHRTimestamp = nearest.timestamp
                                UISelectionFeedbackGenerator().selectionChanged()
                            }
                        },
                        onEnded: resetScrubState
                    )
                }
                .frame(height: 230)
                .padding(.bottom, 8)

                Text("長按圖表並左右拖曳可查單點心率與基準差；在日期列或下方卡片左右滑可切換前一日／隔日")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
        }
        .healthCardStyle()
    }

    // MARK: - 當日被動 HRV（SDNN）採樣紀錄卡片

    private var sdnnSamplesCard: some View {
        let sdnnList = (activeDayInput?.sdnnSamples ?? []).sorted { $0.timestamp > $1.timestamp }
        let sdnnRange = baseline?.sdnnRange

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label("當日被動 HRV (SDNN) 採樣紀錄", systemImage: "waveform.path")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(AppTheme.vitalsBlue)
                    Spacer()
                    Text("共 \(sdnnList.count) 筆")
                        .font(.system(size: 12, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                }
                Text("單位 ms，數值越高代表副交感神經越放鬆；未開房顫紀錄時約 2～4 小時採樣一次")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            }

            if sdnnList.isEmpty {
                Text("今日尚未收到背景 HRV（SDNN）採樣（未開啟心房顫動記錄時約每 2～4 小時一筆）。")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            } else {
                ForEach(Array(sdnnList.enumerated()), id: \.offset) { index, sample in
                    HStack {
                        Text(sample.timestamp.formatted(date: .omitted, time: .shortened))
                            .font(.system(size: 14, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.85))

                        Spacer()

                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text("\(Int(sample.sdnnMs.rounded()))")
                                .font(.system(size: 18, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                            Text("ms")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(AppTheme.secondaryLabel)
                        }

                        if let sdnnRange {
                            let status = hrvBadge(value: sample.sdnnMs, range: sdnnRange)
                            Text(status.label)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(status.color.opacity(0.16), in: Capsule())
                                .foregroundStyle(status.color)
                        }
                    }

                    if index < sdnnList.count - 1 {
                        Divider()
                            .overlay(Color.white.opacity(0.08))
                    }
                }
            }
        }
        .healthCardStyle()
    }

    private func nearestHR(to date: Date?, from samples: [HeartRateSample]) -> HeartRateSample? {
        guard let date, !samples.isEmpty else { return nil }
        return samples.min(by: {
            abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date))
        })
    }

    private func hrvBadge(value: Double, range: TypicalRange) -> (label: String, color: Color) {
        if value < range.q25 {
            return ("低於基準", AppTheme.amberOrange)
        } else if value > range.q75 {
            return ("高於基準", AppTheme.mindTeal)
        } else {
            return ("典型區間", AppTheme.vitalsBlue)
        }
    }
}
