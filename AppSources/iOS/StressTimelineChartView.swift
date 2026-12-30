import SwiftUI
import Charts
import StressCore

/// 共用壓力曲線圖表元件：供主頁卡片與壓力細節頁共同複用。
struct StressTimelineChartView: View {
    let points: [TimelinePoint]
    let baselineRHR: Double
    let typicalUpper: Double
    let xAxisCount: Int
    let height: CGFloat
    let focusPoint: TimelinePoint?
    @Binding var isScrubbing: Bool
    let onScrubDate: ((Date) -> Void)?
    let onScrubEnded: (() -> Void)?

    init(
        points: [TimelinePoint],
        baselineRHR: Double,
        typicalUpper: Double,
        xAxisCount: Int = 4,
        height: CGFloat = 190,
        focusPoint: TimelinePoint? = nil,
        isScrubbing: Binding<Bool> = .constant(false),
        onScrubDate: ((Date) -> Void)? = nil,
        onScrubEnded: (() -> Void)? = nil
    ) {
        self.points = points
        self.baselineRHR = baselineRHR
        self.typicalUpper = typicalUpper
        self.xAxisCount = xAxisCount
        self.height = height
        self.focusPoint = focusPoint
        self._isScrubbing = isScrubbing
        self.onScrubDate = onScrubDate
        self.onScrubEnded = onScrubEnded
    }

    var body: some View {
        let renderData = StressChartHelper.buildSeamlessRenderData(from: points, baselineRHR: baselineRHR)

        Chart {
            RectangleMark(
                yStart: .value("Lower", 0.0),
                yEnd: .value("Upper", typicalUpper)
            )
            .foregroundStyle(AppTheme.vitalsBandBlue.opacity(0.32))

            RuleMark(y: .value("UpperBound", typicalUpper))
                .foregroundStyle(Color.white.opacity(0.14))
                .lineStyle(StrokeStyle(lineWidth: 1))

            // 長感測器空窗（> 45 分鐘）低調細實線橋接（無 dash、無 AreaMark）
            ForEach(renderData.gapBridges) { bridge in
                ForEach(bridge.endpoints) { pt in
                    LineMark(
                        x: .value("時間", pt.timestamp),
                        y: .value("壓力", pt.yValue),
                        series: .value("Series", "gap-\(bridge.id)")
                    )
                    .interpolationMethod(.linear)
                    .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    .foregroundStyle(Color.white.opacity(0.20))
                }
            }

            // 連續實測主線（靜止分色漸層段 + 純淨墨綠活動段）
            ForEach(renderData.continuousSegments) { segment in
                let isActivity = segment.kind == .activity
                let lineStyle: AnyShapeStyle = isActivity
                    ? AnyShapeStyle(AppTheme.activityGreen)
                    : StressChartHelper.stressLineStyle(forMinY: segment.minY, maxY: segment.maxY)

                ForEach(segment.points) { pt in
                    if !isActivity {
                        AreaMark(
                            x: .value("時間", pt.timestamp),
                            y: .value("壓力", pt.yValue),
                            series: .value("Series", "seg-\(segment.id)")
                        )
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [AppTheme.vitalsBlue.opacity(0.15), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }

                    LineMark(
                        x: .value("時間", pt.timestamp),
                        y: .value("壓力", pt.yValue),
                        series: .value("Series", "seg-\(segment.id)")
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(lineStyle)
                    .lineStyle(StrokeStyle(lineWidth: isActivity ? 2.3 : 2.5, lineCap: .round))
                }
            }

            // 孤立測量點
            ForEach(renderData.isolatedPoints) { isolatedPoint in
                PointMark(
                    x: .value("時間", isolatedPoint.timestamp),
                    y: .value("壓力", isolatedPoint.yValue)
                )
                .foregroundStyle(AppTheme.color(for: isolatedPoint.originalPoint.state))
                .symbolSize(26)
                .shadow(color: Color.white.opacity(0.35), radius: 2)
            }

            if let focusPoint {
                if isScrubbing {
                    RuleMark(
                        x: .value("選取", focusPoint.timestamp),
                        yStart: .value("InspectY0", 0.0),
                        yEnd: .value("InspectY1", 1.0)
                    )
                    .foregroundStyle(Color.white.opacity(0.65))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                }

                let accent = AppTheme.color(for: focusPoint.state)
                let anchorY = renderData.yByTimestamp[focusPoint.timestamp] ?? focusPoint.stressScore
                PointMark(
                    x: .value("時間", focusPoint.timestamp),
                    y: .value("壓力", anchorY)
                )
                .symbol {
                    Circle()
                        .fill(Color.black)
                        .stroke(accent, lineWidth: 2.5)
                        .frame(width: 11, height: 11)
                        .shadow(color: accent.opacity(0.6), radius: 4)
                }
            }
        }
        .chartYScale(domain: 0...1)
        .chartPlotStyle { plot in
            plot.clipped()
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0.0, typicalUpper, 1.0]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.white.opacity(0.09))
                AxisValueLabel {
                    if let val = value.as(Double.self) {
                        Text("\(Int((val * 100).rounded()))")
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: xAxisCount)) {
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                    .foregroundStyle(Color.white.opacity(0.08))
                AxisValueLabel(format: .dateTime.hour(.defaultDigits(amPM: .narrow)))
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
        }
        .chartOverlay { proxy in
            if let onScrubDate {
                ChartScrubOverlay(
                    proxy: proxy,
                    isScrubbing: $isScrubbing,
                    onDateChanged: onScrubDate,
                    onEnded: { onScrubEnded?() }
                )
            }
        }
        .frame(height: height)
    }
}
