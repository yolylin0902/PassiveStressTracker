import SwiftUI
import StressCore

/// 晨間恢復度子頁之「昨晚生命徵象與 14 天基準」IQR 典型帶膠囊列表卡片。
struct NightlyVitalsComparisonCard: View {
    let night: NightlyVitalsSample?
    let readiness: MorningReadiness?
    let baseline: PersonalBaseline?

    private struct VitalRowData {
        let title: String
        let icon: String
        let valueText: String?
        let unit: String
        let normalizedPosition: Double?
        let isInRange: Bool
        let rangeLabel: String?
        let footnote: String?
    }

    var body: some View {
        let rows = buildVitalRows(night: night)

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label("昨晚生命徵象與 14 天基準", systemImage: "waveform.path.ecg")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(AppTheme.vitalsBlue)
                    Spacer()
                    Text("IQR 典型帶")
                        .font(.system(size: 12, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                }
                Text("藍色區間帶代表你過去 14 天最常見的正常範圍，圓點落在帶內即屬正常")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            }

            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(row.title, systemImage: row.icon)
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                        Spacer()
                        if let valueText = row.valueText {
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text(valueText)
                                    .font(.system(size: 18, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(row.isInRange ? .white : AppTheme.amberOrange)
                                if !row.unit.isEmpty {
                                    Text(row.unit)
                                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                                        .foregroundStyle(AppTheme.secondaryLabel)
                                }
                            }
                        } else {
                            Text("無資料")
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .foregroundStyle(AppTheme.secondaryLabel)
                        }
                    }

                    vitalRangeCapsuleBar(row: row)

                    if let rangeLabel = row.rangeLabel {
                        Text(rangeLabel)
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }
                    if let footnote = row.footnote {
                        Text(footnote)
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel.opacity(0.85))
                    }
                }

                if index < rows.count - 1 {
                    Divider()
                        .overlay(Color.white.opacity(0.08))
                }
            }
        }
        .healthCardStyle()
    }

    private func vitalRangeCapsuleBar(row: VitalRowData) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 10)

                Capsule()
                    .fill(AppTheme.vitalsBlue.opacity(0.28))
                    .frame(width: w * 0.50, height: 10)
                    .offset(x: w * 0.25)

                if let normalized = row.normalizedPosition {
                    let clamped = max(0.04, min(0.96, normalized))
                    let dotColor = row.isInRange ? AppTheme.mindTeal : AppTheme.amberOrange
                    Circle()
                        .fill(Color.black)
                        .stroke(dotColor, lineWidth: 2.5)
                        .frame(width: 12, height: 12)
                        .shadow(color: dotColor.opacity(0.55), radius: 3)
                        .offset(x: w * clamped - 6)
                }
            }
        }
        .frame(height: 12)
    }

    private func buildVitalRows(night: NightlyVitalsSample?) -> [VitalRowData] {
        let config = AppGroupStore.shared.loadConfig()

        let sleepHours = night?.sleepDurationHours ?? readiness?.sleepDurationHours
        let sleepMedian = baseline?.sleepDurationMedianHours ?? config.targetSleepHours
        let sleepRow = VitalRowData(
            title: "睡眠時長",
            icon: "bed.double.fill",
            valueText: sleepHours.map { String(format: "%.1f", $0) },
            unit: "小時",
            normalizedPosition: sleepHours.map { normalize($0, low: sleepMedian - 1.0, high: sleepMedian + 1.0) },
            isInRange: sleepHours.map { $0 >= config.targetSleepHours - 0.5 } ?? true,
            rangeLabel: "14 天中位數 \(String(format: "%.1f", sleepMedian)) 小時（目標 \(String(format: "%.1f", config.targetSleepHours)) 小時）",
            footnote: "總入睡時間；睡眠不足會讓隔天自律神經更容易緊繃"
        )

        let nightSDNN = night?.nightSDNNMs
        let sdnnRange = baseline?.nightSDNNRange ?? baseline?.sdnnRange
        let sdnnRow = VitalRowData(
            title: "夜間 HRV (SDNN)",
            icon: "waveform.path",
            valueText: nightSDNN.map { "\(Int($0.rounded()))" },
            unit: "ms",
            normalizedPosition: normalizedInTypicalRange(value: nightSDNN, range: sdnnRange),
            isInRange: nightSDNN.flatMap { v in sdnnRange.map { v >= $0.q25 } } ?? true,
            rangeLabel: sdnnRange.map { "典型區間 \(Int($0.q25.rounded()))–\(Int($0.q75.rounded())) ms" },
            footnote: "心跳間隔變化度；數值越高代表副交感神經修復越好"
        )

        let useSleepHR = night?.sleepingHeartRateMedian != nil && (baseline?.sleepingHeartRateRange?.sampleCount ?? 0) >= 3
        let rhr = useSleepHR ? night?.sleepingHeartRateMedian : night?.restingHeartRateBPM
        let rhrRange = useSleepHR ? baseline?.sleepingHeartRateRange : baseline?.restingHeartRateRange
        let rhrRow = VitalRowData(
            title: useSleepHR ? "睡眠心率" : "當日靜息心率",
            icon: "heart.fill",
            valueText: rhr.map { "\(Int($0.rounded()))" },
            unit: "bpm",
            normalizedPosition: normalizedInTypicalRange(value: rhr, range: rhrRange),
            isInRange: rhr.flatMap { v in rhrRange.map { abs(v - $0.median) <= max(4.0, $0.iqr) } } ?? true,
            rangeLabel: rhrRange.map { "典型區間 \(Int($0.q25.rounded()))–\(Int($0.q75.rounded())) bpm" },
            footnote: useSleepHR ? "主睡眠期間心率中位數；偏高代表身體仍在負荷" : "深層休息時的基準心跳；偏高代表身體仍在負荷"
        )

        let temp = night?.wristTemperatureCelsius
        let tempRange = baseline?.wristTemperatureRange
        let tempDelta: Double? = (temp != nil && tempRange != nil) ? (temp! - tempRange!.median) : nil
        let tempRow = VitalRowData(
            title: "手腕溫度偏差",
            icon: "thermometer.medium",
            valueText: tempRange == nil ? "基準校準中" : tempDelta.map { String(format: "%+.2f", $0) },
            unit: tempRange == nil ? "" : "°C",
            normalizedPosition: tempDelta.map { normalize($0, low: -config.wristTempDeviationThresholdC, high: config.wristTempDeviationThresholdC) },
            isInRange: tempDelta.map { abs($0) < config.wristTempDeviationThresholdC } ?? true,
            rangeLabel: tempRange != nil ? "正常偏差 ±\(String(format: "%.2f", config.wristTempDeviationThresholdC)) °C" : "需累積多日睡眠腕溫",
            footnote: "與個人基準的夜間體溫差；偏高常與熬夜、飲酒或生病有關"
        )

        let resp = night?.respiratoryRateBrPM
        let respRange = baseline?.respiratoryRateRange
        let respRow = VitalRowData(
            title: "呼吸速率",
            icon: "lungs.fill",
            valueText: resp.map { String(format: "%.1f", $0) },
            unit: "次/分",
            normalizedPosition: normalizedInTypicalRange(value: resp, range: respRange),
            isInRange: resp.flatMap { v in respRange.map { (v - $0.median) < config.respiratoryRateDeviationThreshold } } ?? true,
            rangeLabel: respRange.map { "典型區間 \(String(format: "%.1f", $0.q25))–\(String(format: "%.1f", $0.q75)) 次/分" },
            footnote: "每分鐘呼吸次數；異常偏快可能是疲勞或身體發炎前兆"
        )

        let spo2 = night?.oxygenSaturation
        let spo2Pct = spo2.map { $0 <= 1.0 ? $0 * 100.0 : $0 }
        let spo2Row = VitalRowData(
            title: "血氧飽和度",
            icon: "drop.fill",
            valueText: spo2Pct.map { "\(Int($0.rounded()))" },
            unit: "%",
            normalizedPosition: spo2Pct.map { normalize($0, low: 95.0, high: 100.0) },
            isInRange: spo2.map { ($0 <= 1.0 ? $0 : $0 / 100.0) >= config.oxygenSaturationLowThreshold } ?? true,
            rangeLabel: "正常下界 \(Int((config.oxygenSaturationLowThreshold * 100).rounded()))%",
            footnote: "血液含氧比例；正常睡眠多維持在 95% 以上"
        )

        return [sleepRow, sdnnRow, rhrRow, tempRow, respRow, spo2Row]
    }

    private func normalizedInTypicalRange(value: Double?, range: TypicalRange?) -> Double? {
        guard let value, let range else { return nil }
        let low = range.q25
        let high = max(range.q75, low + 0.01)
        return normalize(value, low: low, high: high)
    }

    private func normalize(_ value: Double, low: Double, high: Double) -> Double {
        let span = max(0.01, high - low)
        let ratio = (value - low) / span
        return 0.25 + ratio * 0.50
    }
}
