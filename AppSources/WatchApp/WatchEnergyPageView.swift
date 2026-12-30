import SwiftUI
import Charts
import StressCore

/// Apple Watch 第 2 頁：「今日能量血量」專屬分頁，優先顯示 iPhone 同步快照，過期或無快照時退回本機 `EnergySummary`。
struct WatchEnergyPageView: View {
    let energySummary: EnergySummary?
    var syncedSnapshot: WatchDailySnapshot? = nil

    private let vitalsBlue = Color(red: 0x59 / 255.0, green: 0xB3 / 255.0, blue: 0xFF / 255.0)
    private let amberOrange = Color(red: 0xFF / 255.0, green: 0x9F / 255.0, blue: 0x0A / 255.0)
    private let heartRed = Color(red: 0xFF / 255.0, green: 0x37 / 255.0, blue: 0x5F / 255.0)
    private let mindTeal = Color(red: 0x00 / 255.0, green: 0xE5 / 255.0, blue: 0xC4 / 255.0)
    private let secondaryLabel = Color(red: 0x8E / 255.0, green: 0x8E / 255.0, blue: 0x93 / 255.0)

    private var activeSnapshot: WatchDailySnapshot? {
        guard let syncedSnapshot, syncedSnapshot.isValidForDisplay() else { return nil }
        return syncedSnapshot
    }

    var body: some View {
        let snap = activeSnapshot
        let localSummary = (energySummary?.points.isEmpty == false) ? energySummary : nil
        let hp: Double? = snap?.currentHP ?? localSummary?.currentHP
        let grade: String? = snap?.statusGrade ?? localSummary?.statusGrade
        let accent = hp.map { energyColor(for: $0) } ?? mindTeal

        VStack(alignment: .leading, spacing: 6) {
            // 頂部主指標
            HStack(alignment: .firstTextBaseline) {
                Text("能量血量")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(accent)
                Spacer()
                if let grade {
                    Text(grade)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.18), in: Capsule())
                }
            }

            if let hp {
                Text("\(Int(hp.rounded()))%")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)

                // 中段趨勢曲線（優先使用快照同源曲線；無快照曲線時退回本機曲線或精簡血量條）
                let curvePoints: [(timestamp: Date, hp: Double)] = {
                    if let snap, !snap.energyCurve.isEmpty {
                        return snap.energyCurve.map { ($0.timestamp, $0.value) }
                    }
                    if let summary = localSummary {
                        return summary.points.map { ($0.timestamp, $0.hp) }
                    }
                    return []
                }()
                if !curvePoints.isEmpty {
                    Chart {
                        ForEach(curvePoints, id: \.timestamp) { pt in
                            AreaMark(
                                x: .value("時間", pt.timestamp),
                                yStart: .value("底線", 0.0),
                                yEnd: .value("血量", pt.hp)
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
                                x: .value("時間", pt.timestamp),
                                y: .value("血量", pt.hp)
                            )
                            .interpolationMethod(.monotone)
                            .foregroundStyle(accent)
                            .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                        }

                        if let first = curvePoints.first {
                            PointMark(
                                x: .value("起點", first.timestamp),
                                y: .value("起點血量", first.hp)
                            )
                            .symbol {
                                Circle()
                                    .fill(accent.opacity(0.6))
                                    .frame(width: 5, height: 5)
                            }
                        }

                        if let last = curvePoints.last {
                            PointMark(
                                x: .value("最新", last.timestamp),
                                y: .value("最新血量", last.hp)
                            )
                            .symbol {
                                Circle()
                                    .fill(Color.black)
                                    .stroke(accent, lineWidth: 2.0)
                                    .frame(width: 7, height: 7)
                            }
                        }
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                    .chartYScale(domain: 0...100)
                    .frame(maxHeight: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.white.opacity(0.12))
                                Capsule()
                                    .fill(accent)
                                    .frame(width: max(6, geo.size.width * min(1.0, max(0.0, hp / 100.0))))
                            }
                        }
                        .frame(height: 8)

                        if let snap {
                            Text("已與 iPhone 同步 · \(snap.syncedAt.formatted(date: .omitted, time: .shortened))")
                                .font(.system(size: 10, design: .rounded))
                                .foregroundStyle(secondaryLabel)
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .center)
                }

                // 底部收支摘要列（1～2 行精簡呈現）
                VStack(alignment: .leading, spacing: 2) {
                    Text(startLabel(
                        startingHP: snap?.startingHP ?? localSummary?.wakeStartHP ?? hp,
                        isCarryOver: snap?.isOvernightCarryOver ?? localSummary?.isOvernightCarryOver ?? false,
                        isUnwornFallback: snap?.isUnwornSleepFallback ?? localSummary?.isUnwornSleepFallback ?? false
                    ))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)

                    Text(breakdownLabel(
                        stressDrain: snap?.pressureDrain ?? localSummary?.totalStressDrain ?? 0,
                        activityDrain: snap?.activityDrain ?? localSummary?.totalActivityDrain ?? 0,
                        recoveryGain: snap?.recoveryGain ?? localSummary?.totalRecoveryGain ?? 0
                    ))
                    .font(.system(size: 10, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(secondaryLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
            } else {
                Text("等待今日血量數據")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(secondaryLabel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 12)
        .containerBackground(backgroundGradient(for: hp), for: .tabView)
    }

    private func startLabel(startingHP: Double, isCarryOver: Bool, isUnwornFallback: Bool) -> String {
        let startInt = Int(startingHP.rounded())
        if isCarryOver {
            return "跨夜 \(startInt)%"
        } else if isUnwornFallback {
            return "推估 \(startInt)%"
        } else {
            return "起床 \(startInt)%"
        }
    }

    private func breakdownLabel(stressDrain: Double, activityDrain: Double, recoveryGain: Double) -> String {
        let stressInt = Int(stressDrain.rounded())
        let actInt = Int(activityDrain.rounded())
        let recInt = Int(recoveryGain.rounded())
        if recInt > 0 {
            return "壓力 -\(stressInt)% · 活動 -\(actInt)% · 回血 +\(recInt)%"
        }
        return "壓力 -\(stressInt)% · 活動 -\(actInt)%"
    }

    private func energyColor(for hp: Double) -> Color {
        switch hp {
        case 80.0...: return mindTeal
        case 40.0..<80.0: return vitalsBlue
        case 20.0..<40.0: return amberOrange
        default: return heartRed
        }
    }

    private func backgroundGradient(for hp: Double?) -> LinearGradient {
        let topColors: [Color]
        switch hp ?? 75.0 {
        case 80.0...:
            topColors = [
                Color(red: 0x06 / 255.0, green: 0x2E / 255.0, blue: 0x29 / 255.0),
                Color(red: 0x02 / 255.0, green: 0x12 / 255.0, blue: 0x10 / 255.0),
                .black,
            ]
        case 40.0..<80.0:
            topColors = [
                Color(red: 0x14 / 255.0, green: 0x3B / 255.0, blue: 0x64 / 255.0),
                Color(red: 0x07 / 255.0, green: 0x15 / 255.0, blue: 0x24 / 255.0),
                .black,
            ]
        case 20.0..<40.0:
            topColors = [
                Color(red: 0x52 / 255.0, green: 0x30 / 255.0, blue: 0x07 / 255.0),
                Color(red: 0x1E / 255.0, green: 0x11 / 255.0, blue: 0x03 / 255.0),
                .black,
            ]
        default:
            topColors = [
                Color(red: 0x59 / 255.0, green: 0x12 / 255.0, blue: 0x22 / 255.0),
                Color(red: 0x21 / 255.0, green: 0x06 / 255.0, blue: 0x0C / 255.0),
                .black,
            ]
        }
        return LinearGradient(colors: topColors, startPoint: .top, endPoint: .bottom)
    }
}
