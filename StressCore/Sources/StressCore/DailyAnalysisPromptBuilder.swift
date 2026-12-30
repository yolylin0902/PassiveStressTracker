import Foundation

/// 將當日生理數據與睡眠生命徵象彙整為結構化繁體中文 Markdown Prompt，供貼給大型語言模型深度分析。
public struct DailyAnalysisPromptBuilder: Sendable {
    public init() {}

    public static func buildDailyPrompt(
        date: Date = Date(),
        baseline: PersonalBaseline?,
        latestNight: NightlyVitalsSample?,
        readiness: MorningReadiness?,
        timeline: [TimelinePoint],
        sdnnSamples: [SDNNSample],
        bedtimeSummary: BedtimeSummary?,
        isDailyScoreSettled: Bool,
        bedtimeHour: Int,
        bedtimeMinute: Int,
        energySummary: EnergySummary? = nil
    ) -> String {
        DailyAnalysisPromptBuilder().buildDailyPrompt(
            date: date,
            baseline: baseline,
            latestNight: latestNight,
            readiness: readiness,
            timeline: timeline,
            sdnnSamples: sdnnSamples,
            bedtimeSummary: bedtimeSummary,
            isDailyScoreSettled: isDailyScoreSettled,
            bedtimeHour: bedtimeHour,
            bedtimeMinute: bedtimeMinute,
            energySummary: energySummary
        )
    }

    public func buildDailyPrompt(
        date: Date = Date(),
        baseline: PersonalBaseline?,
        latestNight: NightlyVitalsSample?,
        readiness: MorningReadiness?,
        timeline: [TimelinePoint],
        sdnnSamples: [SDNNSample],
        bedtimeSummary: BedtimeSummary?,
        isDailyScoreSettled: Bool,
        bedtimeHour: Int,
        bedtimeMinute: Int,
        energySummary: EnergySummary? = nil
    ) -> String {
        var lines: [String] = []

        // 1. 分析指令前導
        let titlePrefix = Calendar.current.isDateInToday(date) ? "今日" : "每日"
        lines.append("# \(titlePrefix)自律神經與生理節律數據報告（\(formatDate(date))）")
        lines.append("")
        lines.append("## 0. 分析指令與數據採集背景")
        lines.append("- 數據來源：Apple Watch 全被動背景採集（無手動問卷）。")
        lines.append("- 量測特性：日間 HRV（SDNN）約每 2–4 小時稀疏採樣一次，HRV 空窗期由「靜止心率高出個人 RHR 基準幅度」推算；走路或運動時段已透過步數過濾標記為活動期，不計入精神壓力評分。")
        lines.append("- 請求任務：請根據以下個人 14 天基準線、昨晚睡眠與生命徵象、今日壓力節律與心率／HRV 原始採樣，進行跨維度生理與作息深度解讀。")
        lines.append("")

        // 2. 14 天個人基準線
        lines.append("## 1. 14 天個人基準線")
        if let baseline {
            let rhr = baseline.restingHeartRateRange
            let sdnn = baseline.sdnnRange
            lines.append("- 靜息心率（RHR）：中位數 \(Int(rhr.median.rounded())) bpm（Q25–Q75：\(Int(rhr.q25.rounded()))–\(Int(rhr.q75.rounded())) bpm，樣本 \(rhr.sampleCount) 筆）")
            if let sleepHRRange = baseline.sleepingHeartRateRange {
                lines.append("- 睡眠心率基準：中位數 \(Int(sleepHRRange.median.rounded())) bpm（Q25–Q75：\(Int(sleepHRRange.q25.rounded()))–\(Int(sleepHRRange.q75.rounded())) bpm，樣本 \(sleepHRRange.sampleCount) 筆）")
            }
            lines.append("- 日間靜止 HRV（SDNN）：中位數 \(Int(sdnn.median.rounded())) ms（Q25–Q75：\(Int(sdnn.q25.rounded()))–\(Int(sdnn.q75.rounded())) ms，樣本 \(sdnn.sampleCount) 筆）")
            if let nightSDNN = baseline.nightSDNNRange {
                lines.append("- 夜間 HRV（SDNN）：中位數 \(Int(nightSDNN.median.rounded())) ms（Q25–Q75：\(Int(nightSDNN.q25.rounded()))–\(Int(nightSDNN.q75.rounded())) ms）")
            } else {
                lines.append("- 夜間 HRV（SDNN）：暫無資料")
            }
            if let temp = baseline.wristTemperatureRange {
                lines.append("- 夜間手腕溫度基準：\(String(format: "%.2f", temp.median)) °C")
            } else {
                lines.append("- 夜間手腕溫度基準：暫無資料")
            }
            if let resp = baseline.respiratoryRateRange {
                lines.append("- 夜間呼吸速率基準：\(String(format: "%.1f", resp.median)) 次/分（Q25–Q75：\(String(format: "%.1f", resp.q25))–\(String(format: "%.1f", resp.q75))）")
            } else {
                lines.append("- 夜間呼吸速率基準：暫無資料")
            }
            if let sleepMed = baseline.sleepDurationMedianHours {
                lines.append("- 14 天睡眠時長中位數：\(formatHoursMinutes(sleepMed))")
            } else {
                lines.append("- 14 天睡眠時長中位數：暫無資料")
            }
        } else {
            lines.append("- 暫無資料（基準線尚在建立中）")
        }
        lines.append("")

        // 3. 昨晚睡眠與晨間恢復度
        lines.append("## 2. 昨晚睡眠與晨間恢復度")
        if let readiness {
            if readiness.isPendingSleep {
                lines.append("- 晨間恢復度：尚未入睡／待結算（尚未偵測到昨晚睡眠紀錄，靈敏度維持 ×1.00）")
            } else {
                lines.append("- 晨間恢復度：\(Int(readiness.score.rounded())) 分（\(readinessLevelTitle(readiness.level))），日間偵測靈敏度倍率：×\(String(format: "%.2f", readiness.sensitivityMultiplier))")
                if readiness.contributingFactors.isEmpty {
                    lines.append("- 恢復評估因子：各項夜間生命徵象與作息皆落於個人典型區間")
                } else {
                    lines.append("- 恢復扣分／調整因子：\(readiness.contributingFactors.joined(separator: "；"))")
                }
            }
        } else {
            lines.append("- 晨間恢復度：暫無資料")
        }

        if let night = latestNight {
            let sleepStartStr = night.sleepStartDate.map { formatTime($0) } ?? "暫無資料"
            let wakeStr = night.wakeDate.map { formatTime($0) } ?? "暫無資料"
            let efficiencyStr: String
            if let inBed = night.inBedDurationHours, inBed > 0 {
                let pct = min(100.0, max(0.0, (night.sleepDurationHours / inBed) * 100.0))
                efficiencyStr = String(format: "%.1f%%", pct)
            } else if night.sleepDurationHours > 0 {
                let fallbackSpan = night.sleepDurationHours + (night.awakeDurationHours ?? 0.0)
                let pct = min(100.0, max(0.0, (night.sleepDurationHours / fallbackSpan) * 100.0))
                efficiencyStr = String(format: "%.1f%%", pct)
            } else {
                efficiencyStr = "暫無資料"
            }
            lines.append("- 主睡眠時段：\(sleepStartStr) – \(wakeStr)｜總睡眠時長：\(formatHoursMinutes(night.sleepDurationHours))｜睡眠效率：\(efficiencyStr)")

            let stageSummary = buildSleepStageSummaryLine(night: night)
            lines.append("- 睡眠四階段分佈：\(stageSummary)")

            var vitalsParts: [String] = []
            if let nHRV = night.nightSDNNMs {
                vitalsParts.append("夜間 HRV \(Int(nHRV.rounded())) ms")
            }
            if let sleepHR = night.sleepingHeartRateMedian {
                if let sleepHRRange = baseline?.sleepingHeartRateRange, sleepHRRange.sampleCount >= 3 {
                    let delta = Int((sleepHR - sleepHRRange.median).rounded())
                    let sign = delta >= 0 ? "+\(delta)" : "\(delta)"
                    vitalsParts.append("睡眠心率 \(Int(sleepHR.rounded())) bpm（較基準 \(sign)）")
                } else {
                    vitalsParts.append("睡眠心率 \(Int(sleepHR.rounded())) bpm")
                }
            }
            if let nRHR = night.restingHeartRateBPM {
                if let rhrMed = baseline?.restingHeartRateRange.median {
                    let delta = Int((nRHR - rhrMed).rounded())
                    let sign = delta >= 0 ? "+\(delta)" : "\(delta)"
                    vitalsParts.append("當日 RHR \(Int(nRHR.rounded())) bpm（較基準 \(sign)）")
                } else {
                    vitalsParts.append("當日 RHR \(Int(nRHR.rounded())) bpm")
                }
            } else {
                vitalsParts.append("當日 RHR 待系統結算")
            }
            if let temp = night.wristTemperatureCelsius, let tempBase = baseline?.wristTemperatureRange?.median {
                vitalsParts.append("腕溫偏差 \(String(format: "%+.2f", temp - tempBase)) °C")
            }
            if let resp = night.respiratoryRateBrPM {
                vitalsParts.append("呼吸速率 \(String(format: "%.1f", resp)) 次/分")
            }
            if let spo2 = night.oxygenSaturation {
                let pct = spo2 <= 1.0 ? spo2 * 100.0 : spo2
                vitalsParts.append("血氧 \(Int(pct.rounded()))%")
            }
            lines.append("- 夜間生命徵象：\(vitalsParts.isEmpty ? "暫無資料" : vitalsParts.joined(separator: "｜"))")

            let mergedStages = mergeAdjacentSleepStages(night.sleepStageSegments)
            if !mergedStages.isEmpty {
                lines.append("- 睡眠階段時間軸簡表（共 \(mergedStages.count) 段）：")
                for seg in mergedStages.prefix(24) {
                    let mins = max(1, Int((seg.endDate.timeIntervalSince(seg.startDate) / 60.0).rounded()))
                    lines.append("  - \(formatTime(seg.startDate))–\(formatTime(seg.endDate))｜\(seg.stage.displayTitle)（\(mins) 分）")
                }
                if mergedStages.count > 24 {
                    lines.append("  - （其餘 \(mergedStages.count - 24) 段細碎切換已省略）")
                }
            }

            if night.suspectedNightmares.isEmpty {
                lines.append("- 疑似惡夢／REM 驚醒偵測：未偵測到疑似 REM 驚醒心率突升")
            } else {
                let items = night.suspectedNightmares.map { ev in
                    let confStr = ev.confidence == .high ? "高信度" : "中信度"
                    return "\(formatTime(ev.timestamp))（峰值 \(Int(ev.peakHeartRateBPM.rounded())) bpm，較睡眠中位數 +\(Int(ev.deltaBPM.rounded())) bpm，\(confStr)）"
                }
                lines.append("- 疑似惡夢／REM 驚醒偵測：\(items.joined(separator: "；"))")
            }
        } else {
            lines.append("- 昨晚睡眠與生命徵象：暫無資料")
        }
        lines.append("")

        // 3.5 今日能量血量（HP）續航評估
        lines.append("## 2.5 今日能量血量（HP）續航評估")
        if let energy = energySummary {
            let startLabel: String
            if energy.isOvernightCarryOver {
                startLabel = "跨夜延續昨日血量：\(Int(energy.wakeStartHP.rounded()))%"
            } else if energy.isUnwornSleepFallback {
                startLabel = "預設推估初始血量：\(Int(energy.wakeStartHP.rounded()))%（未偵測到睡眠）"
            } else {
                startLabel = "起床初始血量：\(Int(energy.wakeStartHP.rounded()))%"
            }
            lines.append("- \(startLabel)｜目前剩餘血量：\(Int(energy.currentHP.rounded()))%（\(energy.statusGrade)）")
            lines.append("- 能量收支：精神壓力耗損 -\(Int(energy.totalStressDrain.rounded()))%｜活動體能消耗 -\(Int(energy.totalActivityDrain.rounded()))%｜基礎代謝 -\(Int(energy.totalBasalDrain.rounded()))%｜午睡／放鬆回血 +\(Int(energy.totalRecoveryGain.rounded()))%")
            if energy.napIntervals.isEmpty {
                lines.append("- 午睡紀錄：無")
            } else {
                let napStrs = energy.napIntervals.map { "\(formatTime($0.startDate))–\(formatTime($0.endDate))（\($0.durationMinutes) 分）" }
                lines.append("- 午睡紀錄：\(napStrs.joined(separator: "；"))")
            }
        } else {
            lines.append("- 今日能量血量：暫無資料")
        }
        lines.append("")

        // 4. 今日壓力節律與狀態分佈
        lines.append("## 3. 今日壓力節律與狀態分佈")
        let settleStr = String(format: "%02d:%02d", bedtimeHour, bedtimeMinute)
        if !isDailyScoreSettled {
            lines.append("- 當日節律評分：尚未結算（將於 \(settleStr) 統一結算）")
        } else if let summary = bedtimeSummary, summary.hasSufficientDailyData {
            lines.append("- 當日節律評分：\(summary.dailyStressScore) 分（\(summary.dailyStressGrade)）")
        } else {
            lines.append("- 當日節律評分：數據不足（清醒靜止有效時長未滿 60 分鐘）")
        }

        let sortedTimeline = timeline.sorted { $0.timestamp < $1.timestamp }
        let sleepStart = readiness?.sleepStartDate
        let sleepEnd = readiness?.wakeDate
        let awakeTimeline = sortedTimeline.filter { pt in
            guard let s = sleepStart, let e = sleepEnd, e > s else { return true }
            return pt.timestamp < s || pt.timestamp >= e
        }
        let dist = computeDistribution(from: awakeTimeline)
        let totalMins = max(1, dist.calm + dist.elevated + dist.strained + dist.filtered)
        if awakeTimeline.isEmpty {
            lines.append("- 四狀態時間分佈：暫無資料")
        } else {
            let calmPct = Int((Double(dist.calm) / Double(totalMins) * 100.0).rounded())
            let elevPct = Int((Double(dist.elevated) / Double(totalMins) * 100.0).rounded())
            let strainPct = Int((Double(dist.strained) / Double(totalMins) * 100.0).rounded())
            let actPct = Int((Double(dist.filtered) / Double(totalMins) * 100.0).rounded())
            lines.append("- 四狀態時間分佈：平穩 \(dist.calm)分(\(calmPct)%)｜微幅波動 \(dist.elevated)分(\(elevPct)%)｜緊繃 \(dist.strained)分(\(strainPct)%)｜活動過濾 \(dist.filtered)分(\(actPct)%)")
        }

        let restingPoints = sortedTimeline.filter { $0.state != .activeFiltered }
        if let peak = restingPoints.max(by: { $0.stressScore < $1.stressScore }) {
            lines.append("- 今日靜止壓力峰值：\(Int((peak.stressScore * 100).rounded()))%（發生於 \(formatTime(peak.timestamp))）")
        } else {
            lines.append("- 今日靜止壓力峰值：暫無資料")
        }

        if let latest = restingPoints.last {
            lines.append("- 最新靜止狀態：\(stateTitle(latest.state)) \(Int((latest.stressScore * 100).rounded()))%（\(formatTime(latest.timestamp))）")
        } else {
            lines.append("- 最新靜止狀態：暫無資料")
        }
        lines.append("")

        // 5. 關鍵波動與緊繃時段明細
        lines.append("## 4. 關鍵波動與緊繃時段明細")
        let keyRuns = extractElevatedAndStrainedRuns(from: sortedTimeline)
        if keyRuns.isEmpty {
            lines.append("- 暫無顯著波動或緊繃區段")
        } else {
            for run in keyRuns {
                guard let first = run.first, let last = run.last else { continue }
                let peakScore = Int(((run.map(\.stressScore).max() ?? 0) * 100).rounded())
                let hrs = run.compactMap(\.audit.heartRateBPM)
                let hrRangeStr: String
                if let minHR = hrs.min(), let maxHR = hrs.max() {
                    hrRangeStr = minHR == maxHR ? "心率 \(Int(minHR.rounded())) bpm" : "心率 \(Int(minHR.rounded()))–\(Int(maxHR.rounded())) bpm"
                } else {
                    hrRangeStr = "心率暫無資料"
                }
                let hasNocturnal = run.contains { $0.audit.reason.contains("夜間靜臥基準") }
                let hasSDNN = run.contains { $0.audit.sdnnWeight > 0 }
                var flags: [String] = []
                if hasNocturnal { flags.append("命中夜間靜臥基準") }
                if hasSDNN { flags.append("含 SDNN 錨點") }
                let flagStr = flags.isEmpty ? "純心率偏移推算" : flags.joined(separator: "、")
                lines.append("- \(formatTime(first.timestamp))–\(formatTime(last.timestamp))｜最高 \(peakScore)%｜\(hrRangeStr)｜\(flagStr)")
            }
        }
        lines.append("")

        // 6. 今日時序摘要（精簡版）
        lines.append("## 5. 今日時序摘要（精簡版：每 30 分鐘＋轉折與峰值點）")
        let compactPoints = sampleCompactTimeline(sortedTimeline)
        if compactPoints.isEmpty {
            lines.append("- 暫無資料")
        } else {
            for pt in compactPoints {
                let hrStr = pt.audit.heartRateBPM.map { "\(Int($0.rounded())) bpm" } ?? "--"
                let isInSleep: Bool = {
                    guard let s = sleepStart, let e = sleepEnd, e > s else { return false }
                    return pt.timestamp >= s && pt.timestamp < e
                }()
                let scoreStr = isInSleep ? "睡眠中" : (pt.state == .activeFiltered ? "活動過濾" : "\(Int((pt.stressScore * 100).rounded()))%")
                let labelStr = isInSleep ? "睡眠中" : stateTitle(pt.state)
                lines.append("- \(formatTime(pt.timestamp))｜\(hrStr)｜\(scoreStr)｜\(labelStr)")
            }
        }
        lines.append("")

        // 7. 今日心率統計與被動 HRV 採樣紀錄
        lines.append("## 6. 今日心率統計與被動 HRV (SDNN) 採樣紀錄")
        let allHRs = sortedTimeline.compactMap(\.audit.heartRateBPM)
        if !allHRs.isEmpty {
            let avgHR = allHRs.reduce(0.0, +) / Double(allHRs.count)
            let minHR = allHRs.min() ?? avgHR
            let maxHR = allHRs.max() ?? avgHR
            lines.append("- 心率統計：平均 \(Int(avgHR.rounded())) bpm｜最低 \(Int(minHR.rounded())) bpm｜最高 \(Int(maxHR.rounded())) bpm（共 \(allHRs.count) 筆）")
        } else {
            lines.append("- 心率統計：暫無資料")
        }

        let sortedSDNN = sdnnSamples.sorted { $0.timestamp < $1.timestamp }
        if sortedSDNN.isEmpty {
            lines.append("- 被動 HRV (SDNN) 採樣：暫無資料")
        } else {
            let items = sortedSDNN.map { "\(formatTime($0.timestamp)) (\(Int($0.sdnnMs.rounded())) ms)" }
            lines.append("- 被動 HRV (SDNN) 採樣（共 \(sortedSDNN.count) 筆）：\(items.joined(separator: "、"))")
        }
        lines.append("")

        // 8. 深度分析提問與補充欄
        lines.append("## 7. 深度分析提問")
        lines.append("1. **睡眠修復評估**：結合四階段比例、夜間 HRV 與 RHR 偏差，昨晚身體修復品質如何？是否有睡眠債或深睡／REM 不足？")
        lines.append("2. **異常波峰生理歸因**：今日出現微幅波動或緊繃的時段，從心率與 SDNN 變化推測比較偏向認知壓力、咖啡因／飲食波動，還是環境溫度／姿勢影響？")
        lines.append("3. **自律神經負荷與活動恢復觀察**：活動過濾前後的靜止心率回落速度與壓力表現如何？目前是否累積了過多高負荷時數？")
        lines.append("4. **今晚具體調整建議**：根據今日狀態與基準線差距，今晚就寢時間、睡前放鬆或明日作息應如何具體微調？")
        lines.append("")
        lines.append("> 我今天想額外補充的體感或事件：")

        return lines.joined(separator: "\n")
    }

    // MARK: - 輔助格式化與彙整

    private func buildSleepStageSummaryLine(night: NightlyVitalsSample) -> String {
        let segs = night.sleepStageSegments.filter {
            $0.stage == .awake || $0.stage == .rem || $0.stage == .core || $0.stage == .deep
        }
        let awakeH = night.awakeDurationHours ?? (StressEngine.mergedDurationSeconds(for: segs.filter { $0.stage == .awake }.map { ($0.startDate, $0.endDate) }) / 3600.0)
        let remH = night.remDurationHours ?? (StressEngine.mergedDurationSeconds(for: segs.filter { $0.stage == .rem }.map { ($0.startDate, $0.endDate) }) / 3600.0)
        let coreH = night.coreDurationHours ?? (StressEngine.mergedDurationSeconds(for: segs.filter { $0.stage == .core }.map { ($0.startDate, $0.endDate) }) / 3600.0)
        let deepH = night.deepDurationHours ?? (StressEngine.mergedDurationSeconds(for: segs.filter { $0.stage == .deep }.map { ($0.startDate, $0.endDate) }) / 3600.0)

        let total = awakeH + remH + coreH + deepH
        guard total > 0.01 else { return "暫無細分睡眠階段" }

        func fmt(_ label: String, _ hrs: Double) -> String {
            let pct = Int(((hrs / total) * 100.0).rounded())
            return "\(label) \(formatHoursMinutes(hrs)) (\(pct)%)"
        }
        return [
            fmt("清醒", awakeH),
            fmt("快速動眼", remH),
            fmt("核心", coreH),
            fmt("深層", deepH)
        ].joined(separator: "｜")
    }

    private func mergeAdjacentSleepStages(_ segments: [SleepStageInterval]) -> [SleepStageInterval] {
        let filtered = segments
            .filter { $0.stage == .awake || $0.stage == .rem || $0.stage == .core || $0.stage == .deep }
            .sorted { $0.startDate < $1.startDate }
        guard !filtered.isEmpty else { return [] }

        var merged: [SleepStageInterval] = [filtered[0]]
        for seg in filtered.dropFirst() {
            let last = merged[merged.count - 1]
            if last.stage == seg.stage && seg.startDate.timeIntervalSince(last.endDate) <= 60.0 {
                merged[merged.count - 1] = SleepStageInterval(
                    startDate: last.startDate,
                    endDate: max(last.endDate, seg.endDate),
                    stage: last.stage
                )
            } else {
                merged.append(seg)
            }
        }
        return merged
    }

    private func computeDistribution(from sorted: [TimelinePoint]) -> (calm: Int, elevated: Int, strained: Int, filtered: Int) {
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

    private func extractElevatedAndStrainedRuns(from sorted: [TimelinePoint]) -> [[TimelinePoint]] {
        var runs: [[TimelinePoint]] = []
        var current: [TimelinePoint] = []
        for pt in sorted {
            if pt.state == .elevated || pt.state == .strained {
                current.append(pt)
            } else if !current.isEmpty {
                runs.append(current)
                current = []
            }
        }
        if !current.isEmpty {
            runs.append(current)
        }
        return runs
    }

    private func sampleCompactTimeline(_ sorted: [TimelinePoint]) -> [TimelinePoint] {
        guard sorted.count > 2 else { return sorted }
        let restingPeakTimestamp = sorted
            .filter { $0.state != .activeFiltered }
            .max(by: { $0.stressScore < $1.stressScore })?.timestamp

        var result: [TimelinePoint] = []
        var lastKeptTime: Date?
        for idx in sorted.indices {
            let pt = sorted[idx]
            let isEdge = (idx == 0 || idx == sorted.count - 1)
            let isTransition = (idx > 0 && sorted[idx - 1].state != pt.state)
            let isPeak = (pt.timestamp == restingPeakTimestamp)
            let is30MinBucket = lastKeptTime.map { pt.timestamp.timeIntervalSince($0) >= 1800.0 } ?? true

            if isEdge || isTransition || isPeak || is30MinBucket {
                result.append(pt)
                lastKeptTime = pt.timestamp
            }
        }
        return result
    }

    private func readinessLevelTitle(_ level: ReadinessLevel) -> String {
        switch level {
        case .optimal: "良好"
        case .moderate: "一般"
        case .compromised: "偏低"
        case .critical: "極低"
        }
    }

    private func stateTitle(_ state: StressState) -> String {
        switch state {
        case .calm: "平穩"
        case .elevated: "微幅波動"
        case .strained: "緊繃"
        case .activeFiltered: "活動過濾"
        }
    }

    private func formatHoursMinutes(_ hours: Double) -> String {
        let totalMinutes = max(0, Int((hours * 60.0).rounded()))
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        if h > 0 {
            return "\(h) 小時 \(m) 分"
        }
        return "\(m) 分"
    }

    private func formatDate(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d/%02d/%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    private func formatTime(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }
}
