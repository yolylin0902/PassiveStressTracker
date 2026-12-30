import Foundation

/// 全被動式壓力與生理恢復核心演算引擎（純 Swift / Foundation 實作，零 UI 與 HealthKit 依賴）。
public struct StressEngine: Sendable {
    public let config: AlgorithmConfig

    public init(config: AlgorithmConfig = .default) {
        self.config = config
    }

    // MARK: - 1. 個人 14 天典型區間帶（Median + IQR）

    /// 計算過去 N 天非活動時段的個人典型區間帶與夜間生命徵象基準。
    public func calculateBaseline(
        daytimeSDNN: [SDNNSample],
        daytimeSteps: [StepCountSample],
        nightlyVitals: [NightlyVitalsSample],
        referenceDate: Date = Date(),
        biometrics: UserBiometrics = .empty
    ) -> PersonalBaseline {
        let calendar = Calendar.current
        let windowStart = referenceDate.addingTimeInterval(-Double(config.baselineWindowDays) * 86_400.0)

        let recentSDNN = daytimeSDNN.filter { $0.timestamp >= windowStart && $0.timestamp <= referenceDate }
        let restingSDNN = recentSDNN.filter { sample in
            let steps = stepsInWindow(
                endingAt: sample.timestamp,
                windowMinutes: config.motionGateWindowMinutes,
                stepSamples: daytimeSteps
            )
            return steps <= config.baselineMaxStepsInWindow
        }

        let recentNights = nightlyVitals.filter { $0.date >= windowStart && $0.date <= referenceDate }
        let sdnnDays = Set(recentSDNN.map { calendar.startOfDay(for: $0.timestamp) })
        let nightDays = Set(recentNights.map { calendar.startOfDay(for: $0.date) })
        let rhrDays = Set(recentNights.filter { $0.restingHeartRateBPM != nil }.map { calendar.startOfDay(for: $0.date) })
        let validDayCount = max(sdnnDays.count, nightDays.count)

        let priorSDNN = ScheduleLearner.priorSDNN(for: biometrics)
        let priorRHR = ScheduleLearner.priorRHR(for: biometrics)

        // 若過濾後靜止樣本過少，退回使用視窗內全部 SDNN；若仍為空則使用生理先驗預設值。
        let sdnnValues = (restingSDNN.count >= 3 ? restingSDNN : recentSDNN).map(\.sdnnMs)
        let rawSDNNRange = computeTypicalRange(values: sdnnValues, fallbackMedian: priorSDNN, fallbackSpread: 20.0)
        let blendedSDNNMedian = sdnnValues.isEmpty
            ? priorSDNN
            : ScheduleLearner.blend(prior: priorSDNN, observed: rawSDNNRange.median, validDays: sdnnDays.count)
        let sdnnShift = blendedSDNNMedian - rawSDNNRange.median
        let sdnnRange = TypicalRange(
            median: blendedSDNNMedian,
            q25: rawSDNNRange.q25 + sdnnShift,
            q75: rawSDNNRange.q75 + sdnnShift,
            sampleCount: rawSDNNRange.sampleCount
        )

        let rhrValues = recentNights.compactMap(\.restingHeartRateBPM)
        let rawRHRRange = computeTypicalRange(values: rhrValues, fallbackMedian: priorRHR, fallbackSpread: 8.0)
        let blendedRHRMedian = rhrValues.isEmpty
            ? priorRHR
            : ScheduleLearner.blend(prior: priorRHR, observed: rawRHRRange.median, validDays: rhrDays.count)
        let rhrShift = blendedRHRMedian - rawRHRRange.median
        let rhrRange = TypicalRange(
            median: blendedRHRMedian,
            q25: rawRHRRange.q25 + rhrShift,
            q75: rawRHRRange.q75 + rhrShift,
            sampleCount: rawRHRRange.sampleCount
        )

        let nightSDNNValues = recentNights.compactMap(\.nightSDNNMs)
        let nightSDNNRange = nightSDNNValues.isEmpty
            ? nil
            : computeTypicalRange(values: nightSDNNValues, fallbackMedian: sdnnRange.median, fallbackSpread: sdnnRange.iqr)

        let wristTempValues = recentNights.compactMap(\.wristTemperatureCelsius)
        let wristTempRange = wristTempValues.isEmpty
            ? nil
            : computeTypicalRange(values: wristTempValues, fallbackMedian: 0.0, fallbackSpread: 0.3)

        let respValues = recentNights.compactMap(\.respiratoryRateBrPM)
        let respRange = respValues.isEmpty
            ? nil
            : computeTypicalRange(values: respValues, fallbackMedian: 14.5, fallbackSpread: 2.0)

        let sleepValues = recentNights.map(\.sleepDurationHours)
        let sleepMedian = sleepValues.isEmpty
            ? nil
            : computeTypicalRange(values: sleepValues, fallbackMedian: config.targetSleepHours, fallbackSpread: 1.0).median

        let sleepingHRValues = recentNights.compactMap(\.sleepingHeartRateMedian)
        let sleepingHeartRateRange = sleepingHRValues.isEmpty
            ? nil
            : computeTypicalRange(values: sleepingHRValues, fallbackMedian: priorRHR, fallbackSpread: 6.0)

        return PersonalBaseline(
            computedAt: referenceDate,
            windowDays: config.baselineWindowDays,
            sdnnRange: sdnnRange,
            restingHeartRateRange: rhrRange,
            sleepingHeartRateRange: sleepingHeartRateRange,
            nightSDNNRange: nightSDNNRange,
            wristTemperatureRange: wristTempRange,
            respiratoryRateRange: respRange,
            sleepDurationMedianHours: sleepMedian,
            validDayCount: validDayCount
        )
    }

    // MARK: - 1.5 主睡眠分群（隔離午睡干擾）

    /// 將睡眠片段依時間間隔分群，選出合併睡眠總時長最長的主睡眠段（Primary Sleep Episode），隔離午睡干擾。
    public static func selectPrimarySleepEpisode(
        asleepSegments: [SleepSegment],
        gapThresholdHours: Double = 2.0
    ) -> PrimarySleepEpisode? {
        let sorted = asleepSegments
            .filter { $0.endDate > $0.startDate }
            .sorted { $0.startDate < $1.startDate }

        guard let first = sorted.first else { return nil }

        let gapSeconds = gapThresholdHours * 3600.0
        var groups: [[SleepSegment]] = []
        var currentGroup: [SleepSegment] = [first]
        var currentMaxEnd = first.endDate

        for seg in sorted.dropFirst() {
            if seg.startDate.timeIntervalSince(currentMaxEnd) > gapSeconds {
                groups.append(currentGroup)
                currentGroup = [seg]
                currentMaxEnd = seg.endDate
            } else {
                currentGroup.append(seg)
                currentMaxEnd = max(currentMaxEnd, seg.endDate)
            }
        }
        groups.append(currentGroup)

        var bestEpisode: PrimarySleepEpisode?
        for group in groups {
            let totalAsleep = mergedDurationSeconds(for: group.map { ($0.startDate, $0.endDate) })
            let deepRem = mergedDurationSeconds(for: group.filter(\.isDeepOrREM).map { ($0.startDate, $0.endDate) })
            guard let start = group.map(\.startDate).min(),
                  let end = group.map(\.endDate).max() else { continue }

            let candidate = PrimarySleepEpisode(
                primaryStart: start,
                primaryEnd: end,
                totalAsleepSeconds: totalAsleep,
                deepAndREMSeconds: deepRem,
                segments: group
            )

            if let existing = bestEpisode {
                if candidate.totalAsleepSeconds > existing.totalAsleepSeconds {
                    bestEpisode = candidate
                }
            } else {
                bestEpisode = candidate
            }
        }

        return bestEpisode
    }

    /// 合併重疊區間並計算總秒數，防止多來源或狀態重疊重複計算。
    public static func mergedDurationSeconds(for intervals: [(start: Date, end: Date)]) -> TimeInterval {
        let valid = intervals
            .filter { $0.end > $0.start }
            .sorted { $0.start < $1.start }

        guard var current = valid.first else { return 0 }
        var total: TimeInterval = 0

        for next in valid.dropFirst() {
            if next.start <= current.end {
                current.end = max(current.end, next.end)
            } else {
                total += current.end.timeIntervalSince(current.start)
                current = next
            }
        }
        total += current.end.timeIntervalSince(current.start)
        return total
    }

    // MARK: - 2. 晨間恢復度評估

    /// 綜合昨晚睡眠時長、作息規律、睡眠結構、夜間 HRV、RHR、手腕溫度、呼吸速率與血氧，產出今日恢復狀態與日間靈敏度修正係數。
    public func evaluateMorningReadiness(
        latestNight: NightlyVitalsSample?,
        baseline: PersonalBaseline,
        schedule: LearnedSchedule? = nil,
        targetSleepHours: Double? = nil
    ) -> MorningReadiness {
        guard let latestNight,
              latestNight.sleepDurationHours >= 1.0 else {
            return MorningReadiness(
                date: latestNight?.date ?? Date(),
                score: 0.0,
                level: .moderate,
                sensitivityMultiplier: 1.0,
                contributingFactors: ["尚未偵測到昨晚睡眠紀錄，待睡醒後自動結算"],
                sleepDurationHours: latestNight?.sleepDurationHours,
                sleepStartDate: latestNight?.sleepStartDate,
                wakeDate: latestNight?.wakeDate,
                isPendingSleep: true
            )
        }

        var score = 100.0
        var sensitivityBonus = 0.0
        var schedulePenaltyAccumulator = 0.0
        var factors: [String] = []
        let calendar = Calendar.current

        let sleepHours = latestNight.sleepDurationHours
        let effectiveAnchor = targetSleepHours ?? 8.0
        let effectiveDuration = sleepHours + (8.0 - effectiveAnchor)
        let effectiveShortThreshold = max(1.0, config.targetSleepHours - (8.0 - effectiveAnchor))
        if effectiveDuration < 8.0 {
            let mildDeficit = max(0.0, 8.0 - max(7.0, effectiveDuration))
            score -= mildDeficit * 12.5
        }
        if effectiveDuration < config.targetSleepHours {
            let moderateDeficit = max(0.0, config.targetSleepHours - max(6.0, effectiveDuration))
            let severeDeficit = max(0.0, 6.0 - effectiveDuration)
            score -= moderateDeficit * 8.0 + severeDeficit * 12.0

            let deficitHours = config.targetSleepHours - effectiveDuration
            let deficitRatio = min(1.0, deficitHours / 2.2)
            sensitivityBonus += config.sleepDeficitSensitivityWeight * deficitRatio
            factors.append(
                "睡眠時長偏短（\(String(format: "%.1f", sleepHours)) 小時，低於目標 \(String(format: "%.1f", effectiveShortThreshold)) 小時）"
            )
        }

        // 入睡過晚懲罰（熬夜）
        if let sleepStart = latestNight.sleepStartDate {
            let sleepHour = calendar.component(.hour, from: sleepStart)
            let sleepMinute = calendar.component(.minute, from: sleepStart)
            let sleepMinutesFromMidnight = (sleepHour >= 18 ? (sleepHour - 24) : sleepHour) * 60 + sleepMinute
            let idealBedClockMin = schedule?.effectiveLateBedtimeMinutes ?? (config.idealBedtimeLatestHour * 60 + config.idealBedtimeLatestMinute)
            let idealBedHour = idealBedClockMin / 60
            let idealBedMin = idealBedClockMin % 60
            let idealBedtimeMinutesFromMidnight = (idealBedHour >= 18 ? (idealBedHour - 24) : idealBedHour) * 60 + idealBedMin

            let lateMinutes = sleepMinutesFromMidnight - idealBedtimeMinutesFromMidnight
            if lateMinutes > 0 {
                let lateHours = Double(lateMinutes) / 60.0
                let penalty = min(config.lateBedtimeMaxPenalty, lateHours * config.lateBedtimePenaltyPerHour)
                score -= penalty
                schedulePenaltyAccumulator += penalty
                let timeStr = String(format: "%02d:%02d", sleepHour, sleepMinute)
                factors.append("入睡時間過晚（\(timeStr)），影響晝夜節律修復")
            }
        }

        // 起床過晚懲罰
        if let wakeDate = latestNight.wakeDate {
            let wakeHour = calendar.component(.hour, from: wakeDate)
            let wakeMinute = calendar.component(.minute, from: wakeDate)
            let wakeMinutesFromMidnight = wakeHour * 60 + wakeMinute
            let idealWakeMinutesFromMidnight = schedule?.effectiveLateWakeMinutes ?? (config.idealWakeLatestHour * 60 + config.idealWakeLatestMinute)

            let lateWakeMinutes = wakeMinutesFromMidnight - idealWakeMinutesFromMidnight
            if lateWakeMinutes > 0 {
                let lateWakeHours = Double(lateWakeMinutes) / 60.0
                let penalty = min(config.lateWakeMaxPenalty, lateWakeHours * config.lateWakePenaltyPerHour)
                score -= penalty
                schedulePenaltyAccumulator += penalty
                let timeStr = String(format: "%02d:%02d", wakeHour, wakeMinute)
                factors.append("起床時間過晚（\(timeStr)），作息節律延後")
            }
        }

        // 賴床與睡眠效率扣分
        let spanHours: Double = {
            var maxSpan = latestNight.inBedDurationHours ?? 0.0
            if let start = latestNight.sleepStartDate, let end = latestNight.wakeDate, end > start {
                maxSpan = max(maxSpan, end.timeIntervalSince(start) / 3600.0)
            }
            return maxSpan
        }()

        if spanHours > 0 || (latestNight.awakeDurationHours ?? 0.0) > 0 {
            let effectiveSpan = max(spanHours, latestNight.sleepDurationHours)
            let efficiency = effectiveSpan > 0 ? (latestNight.sleepDurationHours / effectiveSpan) : 1.0
            let inferredAwakeMinutes = max(0.0, (effectiveSpan - latestNight.sleepDurationHours) * 60.0)
            let awakeMinutes = max((latestNight.awakeDurationHours ?? 0.0) * 60.0, inferredAwakeMinutes)

            if efficiency < config.minSleepEfficiencyThreshold || awakeMinutes > config.maxAwakeInBedMinutesThreshold {
                let effDeficitRatio = max(0.0, (config.minSleepEfficiencyThreshold - efficiency) / 0.20)
                let awakeExcessRatio = max(0.0, (awakeMinutes - config.maxAwakeInBedMinutesThreshold) / 75.0)
                let penaltyRatio = min(1.0, max(effDeficitRatio, awakeExcessRatio))
                let penalty = config.sleepEfficiencyMaxPenalty * penaltyRatio
                if penalty > 0.5 {
                    score -= penalty
                    schedulePenaltyAccumulator += penalty
                    factors.append("醒後賴床或中途清醒較久，睡眠效率偏低")
                }
            }
        }

        // 中途清醒次數（睡眠碎片化）扣分
        let midSleepAwakeningCount = countMidSleepAwakenings(
            segments: latestNight.sleepStageSegments,
            wakeDate: latestNight.wakeDate
        )
        if midSleepAwakeningCount > config.maxAwakeningCountWithoutPenalty {
            let extraCount = midSleepAwakeningCount - config.maxAwakeningCountWithoutPenalty
            let penalty = min(config.awakeningCountMaxPenalty, Double(extraCount) * config.awakeningPenaltyPerExtraCount)
            score -= penalty
            schedulePenaltyAccumulator += penalty
            factors.append("中途清醒次數較多（\(midSleepAwakeningCount) 次），睡眠連續性偏低")
        }

        // 深睡＋REM 比例與絕對時長檢核
        if let deepRem = latestNight.deepAndREMHours, latestNight.sleepDurationHours > 0 {
            let share = deepRem / latestNight.sleepDurationHours
            if share < config.minDeepREMShareThreshold {
                let deficitRatio = min(1.0, (config.minDeepREMShareThreshold - share) / 0.20)
                let penalty = config.deepREMMaxPenalty * deficitRatio
                score -= penalty
                factors.append("深層與快速動眼期睡眠比例偏低（\(Int((share * 100).rounded()))%）")
            }
        }

        if let remHours = latestNight.remDurationHours {
            let remMinutes = remHours * 60.0
            if remMinutes < config.minREMAbsoluteMinutes {
                let deficitRatio = min(1.0, (config.minREMAbsoluteMinutes - remMinutes) / config.minREMAbsoluteMinutes)
                let penalty = config.remAbsoluteMaxPenalty * deficitRatio
                score -= penalty
                factors.append("快速動眼期（REM）時長偏短（\(Int(remMinutes.rounded())) 分鐘）")
            }
        }

        if let deepHours = latestNight.deepDurationHours {
            let deepMinutes = deepHours * 60.0
            if deepMinutes < config.minDeepAbsoluteMinutes {
                let deficitRatio = min(1.0, (config.minDeepAbsoluteMinutes - deepMinutes) / config.minDeepAbsoluteMinutes)
                let penalty = config.deepAbsoluteMaxPenalty * deficitRatio
                score -= penalty
                factors.append("深層睡眠時長偏短（\(Int(deepMinutes.rounded())) 分鐘）")
            }
        }

        // 夜間睡眠心率（優先）或 RHR 偏高扣分 / 優異微幅加分
        if let sleepHR = latestNight.sleepingHeartRateMedian,
           let sleepHRRange = baseline.sleepingHeartRateRange,
           sleepHRRange.sampleCount >= 3 {
            let hrDelta = sleepHR - sleepHRRange.median
            if hrDelta >= config.nightRHRElevatedOffsetBPM {
                let severity = min(1.0, hrDelta / max(1.0, config.nightRHRElevatedOffsetBPM * 3.0))
                score -= config.nightRHRMaxPenalty * severity
                sensitivityBonus += 0.10 * severity
                factors.append("睡眠心率偏高（\(Int(sleepHR.rounded())) bpm，較基準 \(String(format: "%+.0f", hrDelta)) bpm）")
            } else if hrDelta <= -2.0 {
                let bonusRatio = min(1.0, abs(hrDelta + 2.0) / 6.0)
                score += 2.5 * bonusRatio
            }
        } else if let rhr = latestNight.restingHeartRateBPM {
            let rhrDelta = rhr - baseline.restingHeartRateRange.median
            if rhrDelta >= config.nightRHRElevatedOffsetBPM {
                let severity = min(1.0, rhrDelta / max(1.0, config.nightRHRElevatedOffsetBPM * 3.0))
                score -= config.nightRHRMaxPenalty * severity
                sensitivityBonus += 0.10 * severity
                factors.append("夜間靜息心率偏高（\(Int(rhr.rounded())) bpm，較基準 \(String(format: "%+.0f", rhrDelta)) bpm）")
            } else if rhrDelta <= -2.0 {
                let bonusRatio = min(1.0, abs(rhrDelta + 2.0) / 6.0)
                score += 2.5 * bonusRatio
            }
        }

        if let nightSDNN = latestNight.nightSDNNMs {
            let refRange = baseline.nightSDNNRange ?? baseline.sdnnRange
            if nightSDNN < refRange.q25 {
                let scale = max(refRange.iqr, config.minimumSDNNScaleMs)
                let dropRatio = min(
                    1.0,
                    (refRange.median - nightSDNN) / (scale * config.sdnnStrainedIQRDeviation)
                )
                score -= 20.0 * dropRatio
                sensitivityBonus += config.nightSDNNDropSensitivityWeight * dropRatio
                factors.append(
                    "夜間 HRV 偏低（\(Int(nightSDNN.rounded())) ms，低於個人典型下界 \(Int(refRange.q25.rounded())) ms）"
                )
            } else if nightSDNN > refRange.q75 {
                let scale = max(refRange.iqr, config.minimumSDNNScaleMs)
                let boostRatio = min(1.0, (nightSDNN - refRange.q75) / scale)
                score += 3.5 * boostRatio
            }
        }

        if let wristTemp = latestNight.wristTemperatureCelsius,
           let baselineTemp = baseline.wristTemperatureRange?.median {
            let delta = wristTemp - baselineTemp
            if abs(delta) >= config.wristTempDeviationThresholdC {
                let severity = min(1.0, abs(delta) / (config.wristTempDeviationThresholdC * 2.0))
                score -= 18.0 * severity
                sensitivityBonus += config.wristTempSensitivityWeight * severity
                factors.append(
                    "夜間手腕溫度偏離基準（\(String(format: "%+.2f", delta)) °C）"
                )
            }
        }

        if let respRate = latestNight.respiratoryRateBrPM {
            let baselineResp = baseline.respiratoryRateRange?.median ?? respRate
            let delta = respRate - baselineResp
            if delta >= config.respiratoryRateDeviationThreshold {
                let severity = min(1.0, delta / (config.respiratoryRateDeviationThreshold * 2.0))
                score -= 15.0 * severity
                sensitivityBonus += config.respiratoryRateSensitivityWeight * severity
                factors.append(
                    "夜間呼吸速率偏高（\(String(format: "%.1f", respRate)) 次/分，基準 \(String(format: "%.1f", baselineResp)) 次/分）"
                )
            }
        }

        if let spo2 = latestNight.oxygenSaturation, spo2 < config.oxygenSaturationLowThreshold {
            let severity = min(1.0, (config.oxygenSaturationLowThreshold - spo2) / 0.05)
            score -= 12.0 * severity
            sensitivityBonus += config.oxygenSaturationSensitivityWeight * severity
            factors.append("夜間血氧飽和度偏低（\(Int((spo2 * 100).rounded()))%）")
        }

        // 作息過晚／賴床對日間靈敏度僅做輕微加成（上限 +scheduleSensitivityMaxBonus）
        let maxSchedulePenalty = max(1.0, config.lateBedtimeMaxPenalty + config.lateWakeMaxPenalty + config.sleepEfficiencyMaxPenalty)
        let scheduleRatio = min(1.0, schedulePenaltyAccumulator / (maxSchedulePenalty * 0.6))
        sensitivityBonus += config.scheduleSensitivityMaxBonus * scheduleRatio

        // 套用主睡眠總時長硬性天花板（Cap）
        let sleepMinutes = sleepHours * 60.0
        let durationCap: Double
        if sleepMinutes < 270.0 {
            durationCap = 48.0
        } else if sleepMinutes < 300.0 {
            durationCap = 58.0
        } else if sleepMinutes < 330.0 {
            durationCap = 68.0
        } else if sleepMinutes < 360.0 {
            durationCap = 74.0
        } else {
            durationCap = 100.0
        }

        let clampedScore = max(0.0, min(durationCap, score))
        let level: ReadinessLevel = if clampedScore >= 80.0 {
            .optimal
        } else if clampedScore >= 50.0 {
            .moderate
        } else if clampedScore >= 25.0 {
            .compromised
        } else {
            .critical
        }
        // 分數 >= 80（良好）時靈敏度維持 x1.00，避免與「睡不好時靈敏度自動提高」語意衝突
        let multiplier = level == .optimal ? 1.0 : min(config.maxSensitivityMultiplier, 1.0 + sensitivityBonus)

        return MorningReadiness(
            date: latestNight.date,
            score: clampedScore,
            level: level,
            sensitivityMultiplier: multiplier,
            contributingFactors: factors,
            sleepDurationHours: latestNight.sleepDurationHours,
            sleepStartDate: latestNight.sleepStartDate,
            wakeDate: latestNight.wakeDate
        )
    }

    /// 計算主睡眠期間的中途清醒段數（合併間隔 < 5 分鐘的相鄰 `.awake` 片段，並排除貼近起床時間 `wakeDate` ≤ 5 分鐘的末段清醒）。
    public func countMidSleepAwakenings(segments: [SleepStageInterval], wakeDate: Date?) -> Int {
        let awakeSegments = segments
            .filter { $0.stage == .awake }
            .sorted { $0.startDate < $1.startDate }
        guard !awakeSegments.isEmpty else { return 0 }

        var merged: [(start: Date, end: Date)] = []
        for seg in awakeSegments {
            if let last = merged.last, seg.startDate.timeIntervalSince(last.end) < 300.0 {
                merged[merged.count - 1] = (start: last.start, end: max(last.end, seg.endDate))
            } else {
                merged.append((start: seg.startDate, end: seg.endDate))
            }
        }

        let effectiveWakeDate = wakeDate ?? segments.map(\.endDate).max()
        let midSleepSegments = merged.filter { seg in
            guard let wake = effectiveWakeDate else { return true }
            if seg.start >= wake { return false }
            if wake.timeIntervalSince(seg.end) <= 300.0 { return false }
            return true
        }
        return midSleepSegments.count
    }

    // MARK: - 3. 日間連續時間軸推算（Motion Gate + 稀疏 SDNN 錨點 + 心率偏移補值）

    /// 結合動作過濾、2～4 小時稀疏 SDNN 錨點與高頻被動心率偏移，輸出連續平滑的今日壓力曲線與決策黑盒子日誌。
    public func evaluateTimeline(
        input: DaytimePhysiologyInput,
        baseline: PersonalBaseline,
        readiness: MorningReadiness? = nil,
        schedule: LearnedSchedule? = nil
    ) -> TimelineEvaluationResult {
        let sortedHR = input.heartRates.sorted { $0.timestamp < $1.timestamp }
        let sortedSDNN = input.sdnnSamples.sorted { $0.timestamp < $1.timestamp }
        let sdnnUpperOutlierCutoff: Double? = baseline.sdnnRange.sampleCount >= 10
            ? baseline.sdnnRange.q75 + 1.5 * max(baseline.sdnnRange.iqr, config.minimumSDNNScaleMs)
            : nil
        let restingSDNNSamples = sortedSDNN.filter { sample in
            if let cutoff = sdnnUpperOutlierCutoff, sample.sdnnMs > cutoff {
                return false
            }
            return stepsInWindow(
                endingAt: sample.timestamp,
                windowMinutes: config.motionGateWindowMinutes,
                stepSamples: input.stepSamples
            ) <= config.motionGateMaxSteps
        }
        let sensitivity = readiness?.sensitivityMultiplier ?? 1.0

        // 若缺乏心率樣本，退回以 SDNN 時間點評估
        let evaluationTargets: [(timestamp: Date, hr: Double?)] = if !sortedHR.isEmpty {
            sortedHR.map { ($0.timestamp, $0.bpm) }
        } else {
            sortedSDNN.map { ($0.timestamp, nil) }
        }

        var points: [TimelinePoint] = []
        var auditLog: [DecisionAuditEntry] = []
        var previousCalmScore: Double?
        var previousValidTimestamp: Date?
        var lastActiveFilteredTimestamp: Date?

        for target in evaluationTargets {
            let timestamp = target.timestamp
            let steps = stepsInWindow(
                endingAt: timestamp,
                windowMinutes: config.motionGateWindowMinutes,
                stepSamples: input.stepSamples
            )

            let wakeCutoff = readiness?.wakeDate
            let candidateSDNN = (wakeCutoff != nil && timestamp >= wakeCutoff!)
                ? restingSDNNSamples.filter { $0.timestamp >= wakeCutoff! }
                : restingSDNNSamples
            let anchor = latestValidSDNN(beforeOrAt: timestamp, from: candidateSDNN)
            let anchorAgeMinutes = anchor.map { timestamp.timeIntervalSince($0.timestamp) / 60.0 }

            // Motion Gate：高步數時直接過濾為活動偽影
            if steps > config.motionGateMaxSteps {
                lastActiveFilteredTimestamp = timestamp
                let reason = "近 \(config.motionGateWindowMinutes) 分鐘步數達 \(steps) 步（超過門檻 \(config.motionGateMaxSteps) 步），判定為走路或運動活動偽影，已過濾不計入壓力。"
                let audit = DecisionAuditEntry(
                    timestamp: timestamp,
                    heartRateBPM: target.hr,
                    sdnnMs: anchor?.sdnnMs,
                    sdnnAgeMinutes: anchorAgeMinutes,
                    stepsInWindow: steps,
                    sdnnWeight: 0.0,
                    hrWeight: 0.0,
                    rawStressScore: 0.0,
                    adjustedStressScore: 0.0,
                    state: .activeFiltered,
                    reason: reason
                )
                points.append(TimelinePoint(
                    timestamp: timestamp,
                    stressScore: 0.0,
                    state: .activeFiltered,
                    isInterpolatedFromHR: false,
                    audit: audit
                ))
                auditLog.append(audit)
                continue
            }

            // 計算 SDNN 權重與心率偏移權重（超過 30 分鐘平滑過渡至心率主導，超過 4 小時歸零）
            var (sdnnWeight, hrWeight) = computeSignalWeights(
                hasHR: target.hr != nil,
                anchorAgeMinutes: anchorAgeMinutes
            )

            // 活動後心率降溫緩衝：若距離最近一次活動過濾結束未滿 postMotionCooldownMinutes，線性遞減扣除心率偏移折扣
            let cooldownSeconds = Double(config.postMotionCooldownMinutes) * 60.0
            let hrDiscount: Double = {
                guard cooldownSeconds > 0, let lastActive = lastActiveFilteredTimestamp else { return 0.0 }
                let elapsed = timestamp.timeIntervalSince(lastActive)
                guard elapsed >= 0, elapsed < cooldownSeconds else { return 0.0 }
                let decayFactor = max(0.0, 1.0 - (elapsed / cooldownSeconds))
                return config.postMotionHROffsetDiscountBPM * decayFactor
            }()

            let cal = Calendar.current
            let hour = cal.component(.hour, from: timestamp)
            let minute = cal.component(.minute, from: timestamp)
            let currentMin = hour * 60 + minute
            let nocturnalStartMin: Int = {
                guard let blended = schedule?.blendedBedtimeMinutes, blended >= 18 * 60 else {
                    return 23 * 60
                }
                return min(23 * 60, max(20 * 60 + 30, blended))
            }()
            let isNocturnalRest = (currentMin >= nocturnalStartMin || hour < 6) && steps <= config.nocturnalRestMaxSteps

            let sdnnScore = anchor.map { scoreSDNN($0.sdnnMs, baseline: baseline) } ?? 0.0
            let hrScore = target.hr.map {
                scoreHeartRate($0, baseline: baseline, discountBPM: hrDiscount, isNocturnalRest: isNocturnalRest)
            } ?? 0.0

            var didDownweightContradictorySDNN = false
            if sdnnWeight > 0, anchor != nil, target.hr != nil, sdnnScore < 0.20, hrScore >= 0.48 {
                sdnnWeight *= 0.35
                hrWeight = 1.0 - sdnnWeight
                didDownweightContradictorySDNN = true
            }

            let rawScore = clamp01(sdnnWeight * sdnnScore + hrWeight * hrScore)
            let sensitivityAdjusted = clamp01(rawScore * sensitivity)

            // 若距離上一筆有效評估超過 45 分鐘（如拔錶充電或長時間運動後），重置平滑狀態
            if let prevTime = previousValidTimestamp,
               timestamp.timeIntervalSince(prevTime) > 45.0 * 60.0 {
                previousCalmScore = nil
            }

            let smoothedScore: Double
            if let prev = previousCalmScore {
                let alpha = clamp01(config.timelineSmoothingAlpha)
                smoothedScore = clamp01(alpha * sensitivityAdjusted + (1.0 - alpha) * prev)
            } else {
                smoothedScore = sensitivityAdjusted
            }
            previousCalmScore = smoothedScore
            previousValidTimestamp = timestamp

            let state = classifyState(score: smoothedScore)
            let isInterpolated = (anchorAgeMinutes == nil) || (hrWeight > sdnnWeight)
            let reason = buildAuditReason(
                state: state,
                hrBPM: target.hr,
                baselineRHR: baseline.restingHeartRateRange.median,
                sdnn: anchor?.sdnnMs,
                sdnnAgeMinutes: anchorAgeMinutes,
                sdnnWeight: sdnnWeight,
                hrWeight: hrWeight,
                steps: steps,
                sensitivity: sensitivity,
                postMotionDiscountBPM: hrDiscount,
                isNocturnalRest: isNocturnalRest,
                didDownweightContradictorySDNN: didDownweightContradictorySDNN
            )

            let audit = DecisionAuditEntry(
                timestamp: timestamp,
                heartRateBPM: target.hr,
                sdnnMs: anchor?.sdnnMs,
                sdnnAgeMinutes: anchorAgeMinutes,
                stepsInWindow: steps,
                sdnnWeight: sdnnWeight,
                hrWeight: hrWeight,
                rawStressScore: rawScore,
                adjustedStressScore: smoothedScore,
                state: state,
                reason: reason
            )

            points.append(TimelinePoint(
                timestamp: timestamp,
                stressScore: smoothedScore,
                state: state,
                isInterpolatedFromHR: isInterpolated,
                audit: audit
            ))
            auditLog.append(audit)
        }

        return TimelineEvaluationResult(points: points, auditLog: auditLog)
    }

    // MARK: - 4. 日間高壓提醒與冷卻時間檢查

    /// 判斷是否處於靜止持續緊繃狀態，並檢查通知冷卻時間（預設 180 分鐘）。
    public func shouldTriggerDaytimeAlert(
        points: [TimelinePoint],
        lastAlertDate: Date?,
        now: Date = Date()
    ) -> AlertDecision {
        if let lastAlert = lastAlertDate {
            let elapsedMinutes = now.timeIntervalSince(lastAlert) / 60.0
            if elapsedMinutes < Double(config.daytimeAlertCooldownMinutes) {
                let remaining = Int(ceil(Double(config.daytimeAlertCooldownMinutes) - elapsedMinutes))
                return AlertDecision(
                    shouldTrigger: false,
                    reason: "仍在通知冷卻期間內（距離上次提醒僅過 \(Int(elapsedMinutes)) 分鐘，尚餘約 \(remaining) 分鐘）。",
                    sustainedMinutes: 0,
                    triggerPoint: nil
                )
            }
        }

        let nonFilteredPoints = points
            .filter { $0.timestamp <= now && $0.state != .activeFiltered }
            .sorted { $0.timestamp < $1.timestamp }

        guard let newest = nonFilteredPoints.last else {
            return AlertDecision(
                shouldTrigger: false,
                reason: "近期靜止樣本數不足（僅 0 筆，需至少 \(config.sustainedStrainMinPoints) 筆）。",
                sustainedMinutes: 0,
                triggerPoint: nil
            )
        }

        let stalenessSeconds = now.timeIntervalSince(newest.timestamp)
        if stalenessSeconds > 60.0 * 60.0 {
            let staleMinutes = Int(round(stalenessSeconds / 60.0))
            return AlertDecision(
                shouldTrigger: false,
                reason: "最新靜止樣本資料已逾 60 分鐘（距今 \(staleMinutes) 分鐘），不觸發日間提醒。",
                sustainedMinutes: 0,
                triggerPoint: nil
            )
        }

        let windowMinutes = max(config.sustainedStrainWindowMinutes, 30)
        let windowStart = newest.timestamp.addingTimeInterval(-Double(windowMinutes) * 60.0)
        let recentActivePoints = nonFilteredPoints.filter {
            $0.timestamp >= windowStart && $0.timestamp <= newest.timestamp
        }

        guard recentActivePoints.count >= config.sustainedStrainMinPoints else {
            return AlertDecision(
                shouldTrigger: false,
                reason: "近期靜止樣本數不足（僅 \(recentActivePoints.count) 筆，需至少 \(config.sustainedStrainMinPoints) 筆）。",
                sustainedMinutes: 0,
                triggerPoint: nil
            )
        }

        guard newest.state == .strained || newest.stressScore >= 0.65 else {
            return AlertDecision(
                shouldTrigger: false,
                reason: "最新靜止樣本已回落（目前狀態 \(newest.state.rawValue)，分數 \(String(format: "%.2f", newest.stressScore))）。",
                sustainedMinutes: 0,
                triggerPoint: nil
            )
        }

        // 由最新點位往回累計：遇 .calm 中斷；容許中間穿插最多 1 筆 .elevated 短暫波動而不歸零
        var strainedPoints: [TimelinePoint] = []
        var elevatedCount = 0
        for point in recentActivePoints.reversed() {
            if point.state == .strained {
                strainedPoints.append(point)
            } else if point.state == .elevated && elevatedCount < 1 {
                elevatedCount += 1
            } else {
                break
            }
        }

        guard strainedPoints.count >= config.sustainedStrainMinPoints,
              let oldest = strainedPoints.last else {
            return AlertDecision(
                shouldTrigger: false,
                reason: "未達連續緊繃條件（近期僅累計 \(strainedPoints.count) 筆緊繃樣本）。",
                sustainedMinutes: 0,
                triggerPoint: nil
            )
        }

        let sustainedMinutes = max(1, Int(round(newest.timestamp.timeIntervalSince(oldest.timestamp) / 60.0)))
        return AlertDecision(
            shouldTrigger: true,
            reason: "靜止狀態下於 \(windowMinutes) 分鐘視窗內累計 \(strainedPoints.count) 筆緊繃樣本（約 \(sustainedMinutes) 分鐘），且已過冷卻時間。",
            sustainedMinutes: sustainedMinutes,
            triggerPoint: newest
        )
    }

    // MARK: - 私有統計與權重輔助函式

    private func computeTypicalRange(
        values: [Double],
        fallbackMedian: Double,
        fallbackSpread: Double
    ) -> TypicalRange {
        guard !values.isEmpty else {
            return TypicalRange(
                median: fallbackMedian,
                q25: fallbackMedian - fallbackSpread / 2.0,
                q75: fallbackMedian + fallbackSpread / 2.0,
                sampleCount: 0
            )
        }

        let sorted = values.sorted()
        let q25 = percentile(sorted, p: 0.25)
        let median = percentile(sorted, p: 0.50)
        let q75 = percentile(sorted, p: 0.75)

        return TypicalRange(
            median: median,
            q25: q25,
            q75: q75,
            sampleCount: sorted.count
        )
    }

    private func percentile(_ sortedValues: [Double], p: Double) -> Double {
        guard !sortedValues.isEmpty else { return 0.0 }
        if sortedValues.count == 1 { return sortedValues[0] }

        let index = p * Double(sortedValues.count - 1)
        let lower = Int(floor(index))
        let upper = Int(ceil(index))
        if lower == upper { return sortedValues[lower] }

        let fraction = index - Double(lower)
        return sortedValues[lower] + (sortedValues[upper] - sortedValues[lower]) * fraction
    }

    private func stepsInWindow(
        endingAt timestamp: Date,
        windowMinutes: Int,
        stepSamples: [StepCountSample]
    ) -> Int {
        let windowStart = timestamp.addingTimeInterval(-Double(windowMinutes) * 60.0)
        var totalSteps = 0.0

        for sample in stepSamples {
            guard sample.endDate >= windowStart && sample.startDate <= timestamp else { continue }
            let sampleDuration = sample.endDate.timeIntervalSince(sample.startDate)
            if sampleDuration <= 0 {
                totalSteps += Double(sample.steps)
                continue
            }
            let overlapStart = max(windowStart, sample.startDate)
            let overlapEnd = min(timestamp, sample.endDate)
            let overlap = max(0.0, overlapEnd.timeIntervalSince(overlapStart))
            totalSteps += Double(sample.steps) * (overlap / sampleDuration)
        }

        return Int(totalSteps.rounded())
    }

    private func latestValidSDNN(beforeOrAt timestamp: Date, from sortedSDNN: [SDNNSample]) -> SDNNSample? {
        let maxAgeSeconds = config.sdnnMaxAnchorWindowMinutes * 60.0
        for sample in sortedSDNN.reversed() {
            if sample.timestamp <= timestamp {
                let age = timestamp.timeIntervalSince(sample.timestamp)
                return age <= maxAgeSeconds ? sample : nil
            }
        }
        return nil
    }

    private func computeSignalWeights(hasHR: Bool, anchorAgeMinutes: Double?) -> (sdnn: Double, hr: Double) {
        guard let age = anchorAgeMinutes else {
            return hasHR ? (0.0, 1.0) : (0.0, 0.0)
        }
        if !hasHR {
            return (1.0, 0.0)
        }

        let sdnnWeight: Double
        if age <= config.sdnnFreshWindowMinutes {
            sdnnWeight = config.sdnnBaseWeightWhenFresh
        } else if age >= config.sdnnMaxAnchorWindowMinutes {
            sdnnWeight = 0.0
        } else {
            let span = max(1.0, config.sdnnMaxAnchorWindowMinutes - config.sdnnFreshWindowMinutes)
            let progress = (age - config.sdnnFreshWindowMinutes) / span
            sdnnWeight = config.sdnnBaseWeightWhenFresh * (1.0 - progress)
        }

        return (sdnnWeight, 1.0 - sdnnWeight)
    }

    private func scoreSDNN(_ sdnnMs: Double, baseline: PersonalBaseline) -> Double {
        let scale = max(baseline.sdnnRange.iqr, config.minimumSDNNScaleMs)
        let zDrop = (baseline.sdnnRange.median - sdnnMs) / scale

        if zDrop <= 0.0 {
            return max(0.0, 0.15 + zDrop * 0.05)
        } else if zDrop < config.sdnnElevatedIQRDeviation {
            let ratio = zDrop / max(0.01, config.sdnnElevatedIQRDeviation)
            return 0.15 + ratio * 0.30
        } else if zDrop < config.sdnnStrainedIQRDeviation {
            let span = max(0.01, config.sdnnStrainedIQRDeviation - config.sdnnElevatedIQRDeviation)
            let ratio = (zDrop - config.sdnnElevatedIQRDeviation) / span
            return 0.45 + ratio * 0.35
        } else {
            return min(1.0, 0.80 + (zDrop - config.sdnnStrainedIQRDeviation) * 0.20)
        }
    }

    private func scoreHeartRate(
        _ bpm: Double,
        baseline: PersonalBaseline,
        discountBPM: Double = 0.0,
        isNocturnalRest: Bool = false
    ) -> Double {
        let rawOffset = bpm - baseline.restingHeartRateRange.median
        let offset = max(0.0, rawOffset - discountBPM)
        let elevatedThreshold = isNocturnalRest ? config.nocturnalRestHRElevatedOffsetBPM : config.rhrElevatedOffsetBPM
        let strainedThreshold = isNocturnalRest ? config.nocturnalRestHRStrainedOffsetBPM : config.rhrStrainedOffsetBPM

        if offset <= 0.0 {
            return 0.10
        } else if offset < elevatedThreshold {
            let ratio = offset / max(1.0, elevatedThreshold)
            return 0.10 + ratio * 0.38
        } else if offset < strainedThreshold {
            let span = max(1.0, strainedThreshold - elevatedThreshold)
            let ratio = (offset - elevatedThreshold) / span
            return 0.48 + ratio * 0.34
        } else {
            return min(1.0, 0.82 + (offset - strainedThreshold) * 0.014)
        }
    }

    private func classifyState(score: Double) -> StressState {
        if score >= config.strainedScoreThreshold {
            return .strained
        } else if score >= config.elevatedScoreThreshold {
            return .elevated
        } else {
            return .calm
        }
    }

    private func buildAuditReason(
        state: StressState,
        hrBPM: Double?,
        baselineRHR: Double,
        sdnn: Double?,
        sdnnAgeMinutes: Double?,
        sdnnWeight: Double,
        hrWeight: Double,
        steps: Int,
        sensitivity: Double,
        postMotionDiscountBPM: Double,
        isNocturnalRest: Bool = false,
        didDownweightContradictorySDNN: Bool = false
    ) -> String {
        var parts: [String] = []
        parts.append("近 \(config.motionGateWindowMinutes) 分鐘步數 \(steps) 步（靜止狀態）")

        if isNocturnalRest {
            parts.append("套用夜間靜臥基準（+\(Int(config.nocturnalRestHRElevatedOffsetBPM.rounded()))/+\(Int(config.nocturnalRestHRStrainedOffsetBPM.rounded())) bpm）")
        }

        if let sdnn, let age = sdnnAgeMinutes {
            parts.append("採用 \(Int(age.rounded())) 分鐘前 SDNN \(Int(sdnn.rounded())) ms（權重 \(Int((sdnnWeight * 100).rounded()))%）")
        } else {
            parts.append("目前處於無有效 SDNN 錨點空窗期")
        }

        if let hrBPM {
            let offset = hrBPM - baselineRHR
            parts.append("靜止心率 \(Int(hrBPM.rounded())) bpm（較個人 RHR 基準 \(String(format: "%+.0f", offset)) bpm，權重 \(Int((hrWeight * 100).rounded()))%）")
        }

        if postMotionDiscountBPM >= 0.5 {
            parts.append("套用活動後心率恢復緩衝（-\(Int(postMotionDiscountBPM.rounded())) bpm 線性衰減折扣）")
        }

        if didDownweightContradictorySDNN {
            parts.append("靜止心率偏高，已調降偏平穩 SDNN 錨點權重")
        }

        if sensitivity > 1.01 {
            parts.append("套用晨間恢復靈敏度加成 ×\(String(format: "%.2f", sensitivity))")
        }

        let stateLabel: String = switch state {
        case .calm: "平穩"
        case .elevated: "偏高"
        case .strained: "緊繃"
        case .activeFiltered: "活動過濾"
        }

        return "\(parts.joined(separator: "；"))，綜合判定為「\(stateLabel)」。"
    }

    private func clamp01(_ value: Double) -> Double {
        max(0.0, min(1.0, value))
    }
}
