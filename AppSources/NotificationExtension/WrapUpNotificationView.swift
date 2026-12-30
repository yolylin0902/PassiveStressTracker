import SwiftUI
import Charts
import StressCore

/// 睡前整理通知長按展開預覽視圖（供 Notification Content Extension 嵌入使用）。
public struct WrapUpNotificationView: View {
    private let points: [TimelinePoint]
    private let summary: BedtimeSummary?
    private let readiness: MorningReadiness?
    private let typicalUpper: Double

    private let vitalsBlue = Color(red: 0x59 / 255.0, green: 0xB3 / 255.0, blue: 0xFF / 255.0)
    private let vitalsBandBlue = Color(red: 0x23 / 255.0, green: 0x5A / 255.0, blue: 0x94 / 255.0)
    private let amberOrange = Color(red: 0xFF / 255.0, green: 0x9F / 255.0, blue: 0x0A / 255.0)
    private let heartRed = Color(red: 0xFF / 255.0, green: 0x37 / 255.0, blue: 0x5F / 255.0)
    private let cardSurface = Color(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0)
    private let secondaryLabel = Color(red: 0x8E / 255.0, green: 0x8E / 255.0, blue: 0x93 / 255.0)

    public init(store: AppGroupStore = .shared) {
        self.points = store.loadTodayTimeline()
        self.summary = store.loadBedtimeSummary()
        self.readiness = store.loadReadiness()
        self.typicalUpper = store.loadConfig().elevatedScoreThreshold
    }

    public var body: some View {
        let validPoints = points.filter { $0.state != .activeFiltered }
        let latestPoint = validPoints.last

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("今日壓力節律縮圖", systemImage: "waveform.path.ecg")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(vitalsBlue)
                Spacer()
                if let readiness {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("晨間恢復")
                            .font(.system(size: 12, design: .rounded))
                            .foregroundStyle(secondaryLabel)
                        Text("\(Int(readiness.score.rounded()))")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                        Text("分")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(secondaryLabel)
                    }
                }
            }

            if let summary {
                HStack(spacing: 8) {
                    Text("今日節律評分")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(secondaryLabel)
                    Text("\(summary.dailyStressScore) 分")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                    Text(summary.dailyStressGrade)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(gradeColor(for: summary.dailyStressScore))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(gradeColor(for: summary.dailyStressScore).opacity(0.16), in: Capsule())
                    Spacer()
                }
            }

            if validPoints.isEmpty {
                Text("今日尚無足夠曲線資料可供預覽。")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(secondaryLabel)
                    .frame(height: 110)
            } else {
                Chart {
                    RectangleMark(
                        yStart: .value("Lower", 0.0),
                        yEnd: .value("Upper", typicalUpper)
                    )
                    .foregroundStyle(vitalsBandBlue.opacity(0.32))

                    RuleMark(y: .value("UpperBound", typicalUpper))
                        .foregroundStyle(Color.white.opacity(0.14))
                        .lineStyle(StrokeStyle(lineWidth: 1))

                    ForEach(validPoints, id: \.timestamp) { point in
                        AreaMark(
                            x: .value("時間", point.timestamp),
                            y: .value("壓力", point.stressScore)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [vitalsBlue.opacity(0.26), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        LineMark(
                            x: .value("時間", point.timestamp),
                            y: .value("壓力", point.stressScore)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(vitalsBlue)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    }

                    if let latestPoint {
                        let accent = accentColor(for: latestPoint.state)
                        PointMark(
                            x: .value("時間", latestPoint.timestamp),
                            y: .value("壓力", latestPoint.stressScore)
                        )
                        .symbol {
                            Circle()
                                .fill(Color.black)
                                .stroke(accent, lineWidth: 2.2)
                                .frame(width: 9, height: 9)
                                .shadow(color: accent.opacity(0.55), radius: 4)
                        }
                    }
                }
                .chartYScale(domain: 0...1)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: [0.0, typicalUpper, 1.0]) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(Color.white.opacity(0.09))
                        AxisValueLabel {
                            if let val = value.as(Double.self) {
                                Text("\(Int((val * 100).rounded()))")
                                    .font(.system(size: 10, design: .rounded))
                                    .foregroundStyle(secondaryLabel)
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                            .foregroundStyle(Color.white.opacity(0.08))
                        AxisValueLabel(format: .dateTime.hour(.defaultDigits(amPM: .narrow)))
                            .font(.system(size: 10, design: .rounded))
                            .foregroundStyle(secondaryLabel)
                    }
                }
                .frame(height: 125)
            }

            if let summary {
                HStack(spacing: 10) {
                    metricPill(title: "緊繃累積", value: "\(summary.totalStrainedMinutes)", unit: "分")
                    metricPill(title: "活動過濾", value: "\(summary.activeFilteredMinutes)", unit: "分")
                    metricPill(title: "睡前狀態", value: summary.isPreBedtimeCalm ? "已回穩" : "待沉澱", unit: "")
                }

                Text(summary.summaryText)
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .background(Color.black)
        .preferredColorScheme(.dark)
    }

    private func metricPill(title: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(secondaryLabel)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(secondaryLabel)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func accentColor(for state: StressState) -> Color {
        switch state {
        case .calm: vitalsBlue
        case .elevated: amberOrange
        case .strained: heartRed
        case .activeFiltered: secondaryLabel
        }
    }

    private func gradeColor(for score: Int) -> Color {
        switch score {
        case 75...100: vitalsBlue
        case 60...74: Color(red: 0xFF / 255.0, green: 0xC4 / 255.0, blue: 0x4D / 255.0)
        case 40...59: amberOrange
        default: heartRed
        }
    }
}
