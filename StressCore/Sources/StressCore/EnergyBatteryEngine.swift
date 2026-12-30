import Foundation

/// 能量血量（Energy HP）純 Swift 演算引擎：依晨間恢復度決定起床初始電量，並隨日間壓力、活動與午睡動態積分。
public struct EnergyBatteryEngine: Sendable {
    public let config: AlgorithmConfig

    public init(config: AlgorithmConfig = .default) {
        self.config = config
    }

    public func evaluateDailyEnergy(
        timeline: [TimelinePoint],
        readiness: MorningReadiness?,
        baseline: PersonalBaseline?,
        napIntervals: [NapInterval] = [],
        previousDayEndingHP: Double? = nil,
        overnightWearGapHours: Double? = nil,
        activityMultiplier: Double = 1.0,
        unwornFallbackHP: Double = 82.0
    ) -> EnergySummary {
        let wakeStartHP: Double
        let usedDefaultStartHP: Bool
        let isOvernightCarryOver: Bool
        let isUnwornSleepFallback: Bool

        let isPending = (readiness == nil || readiness?.isPendingSleep == true)
        if !isPending, let readiness {
            wakeStartHP = max(35.0, min(100.0, 40.0 + readiness.score * 0.60))
            usedDefaultStartHP = false
            isOvernightCarryOver = false
            isUnwornSleepFallback = false
        } else if let prevHP = previousDayEndingHP, (overnightWearGapHours ?? 0.0) < 4.0 {
            wakeStartHP = max(0.0, min(100.0, prevHP))
            usedDefaultStartHP = false
            isOvernightCarryOver = true
            isUnwornSleepFallback = false
        } else {
            wakeStartHP = unwornFallbackHP
            usedDefaultStartHP = true
            isOvernightCarryOver = false
            isUnwornSleepFallback = true
        }

        let sortedTimeline = timeline.sorted { $0.timestamp < $1.timestamp }
        let startCutoff: Date?
        let filteredTimeline: [TimelinePoint]
        if !isPending, let wakeDate = readiness?.wakeDate {
            startCutoff = wakeDate
            filteredTimeline = sortedTimeline.filter { $0.timestamp >= wakeDate }
        } else if isOvernightCarryOver, let first = sortedTimeline.first {
            startCutoff = Calendar.current.startOfDay(for: first.timestamp)
            filteredTimeline = sortedTimeline
        } else {
            startCutoff = sortedTimeline.first?.timestamp
            filteredTimeline = sortedTimeline
        }

        guard let originDate = startCutoff else {
            return EnergySummary(
                wakeStartHP: wakeStartHP,
                currentHP: wakeStartHP,
                minHP: wakeStartHP,
                peakHP: wakeStartHP,
                totalStressDrain: 0,
                totalActivityDrain: 0,
                totalBasalDrain: 0,
                totalRecoveryGain: 0,
                napIntervals: [],
                usedDefaultStartHP: usedDefaultStartHP,
                isOvernightCarryOver: isOvernightCarryOver,
                isUnwornSleepFallback: isUnwornSleepFallback,
                statusGrade: Self.statusGrade(for: wakeStartHP),
                points: []
            )
        }

        let validNaps = napIntervals
            .filter { $0.durationMinutes >= 15 && $0.endDate > $0.startDate && $0.endDate > originDate }
            .sorted { $0.startDate < $1.startDate }

        let baselineRHR = baseline?.restingHeartRateRange.median ?? 60.0

        var hp = wakeStartHP
        var minHP = wakeStartHP
        var peakHP = wakeStartHP
        var totalStressDrain = 0.0
        var totalActivityDrain = 0.0
        var totalBasalDrain = 0.0
        var totalRecoveryGain = 0.0

        var points: [EnergyPoint] = [
            EnergyPoint(timestamp: originDate, hp: wakeStartHP, ratePerHour: 0.0, phase: .wakeStart)
        ]

        // 追蹤每個有效午睡已回血量，確保不超過單次午睡回血上限
        var napRecoveredByID: [String: Double] = [:]
        var activeNapIndex = 0
        var cursorDate = originDate

        func applyNapSegment(from segStart: Date, to segEnd: Date, nap: NapInterval) {
            guard segEnd > segStart else { return }
            let hours = segEnd.timeIntervalSince(segStart) / 3600.0
            let alreadyGained = napRecoveredByID[nap.id] ?? 0.0
            let remainingCap = max(0.0, config.energySingleNapMaxRecovery - alreadyGained)
            let rawGain = min(remainingCap, config.energyNapRecoveryPerHour * hours)
            let prevHP = hp
            hp = min(100.0, hp + rawGain)
            let actualGain = max(0.0, hp - prevHP)
            napRecoveredByID[nap.id] = alreadyGained + actualGain
            totalRecoveryGain += actualGain
            minHP = min(minHP, hp)
            peakHP = max(peakHP, hp)
        }

        func applyRateSegment(rate: Double, phase: EnergyPhase, hours: Double) {
            var delta = rate * hours
            // 低血量節能代償抗性：hp < 20% 時負向扣血打 55 折，避免輕鬆歸零
            if delta < 0 && hp < 20.0 {
                delta *= 0.55
            }
            let prevHP = hp
            hp = max(0.0, min(100.0, hp + delta))
            let actualDelta = hp - prevHP

            switch phase {
            case .deepRestRecovery, .napRecovery:
                totalRecoveryGain += max(0.0, actualDelta)
            case .calmDrain:
                totalBasalDrain += max(0.0, -actualDelta)
            case .elevatedDrain, .strainedDrain:
                totalStressDrain += max(0.0, -actualDelta)
            case .activityDrain:
                totalActivityDrain += max(0.0, -actualDelta)
            case .wakeStart:
                break
            }

            minHP = min(minHP, hp)
            peakHP = max(peakHP, hp)
        }

        func applyNonNapPoint(_ pt: TimelinePoint, from segStart: Date, to segEnd: Date) {
            let rawSeconds = segEnd.timeIntervalSince(segStart)
            guard rawSeconds > 0 else { return }
            let clampedSeconds = min(900.0, max(60.0, rawSeconds))
            let hours = clampedSeconds / 3600.0

            let (rate, phase) = evaluateRateAndPhase(for: pt, baselineRHR: baselineRHR, activityMultiplier: activityMultiplier)
            applyRateSegment(rate: rate, phase: phase, hours: hours)
            points.append(EnergyPoint(timestamp: pt.timestamp, hp: hp, ratePerHour: rate, phase: phase))
        }

        // 將時間軸節點與午睡起訖切分整合
        for pt in filteredTimeline {
            let tEnd = pt.timestamp
            if tEnd <= cursorDate {
                // 與 originDate 完全重合時略過重複首點
                continue
            }

            // 處理所有在 [cursorDate, tEnd] 之間開始或重疊的午睡
            while activeNapIndex < validNaps.count {
                guard cursorDate < tEnd else { break }
                let nap = validNaps[activeNapIndex]
                let napStart = max(originDate, nap.startDate)
                let napEnd = nap.endDate

                if napEnd <= cursorDate {
                    activeNapIndex += 1
                    continue
                }
                if napStart >= tEnd {
                    break
                }

                // 若午睡前有一段清醒期
                if napStart > cursorDate {
                    let preSeconds = min(900.0, max(60.0, napStart.timeIntervalSince(cursorDate)))
                    let (rate, phase) = evaluateRateAndPhase(for: pt, baselineRHR: baselineRHR, activityMultiplier: activityMultiplier)
                    applyRateSegment(rate: rate, phase: phase, hours: preSeconds / 3600.0)
                    cursorDate = napStart
                }

                // 寫入午睡起點節點（若尚未寫入）
                if points.last?.timestamp != napStart || points.last?.phase != .napRecovery {
                    points.append(EnergyPoint(
                        timestamp: napStart,
                        hp: hp,
                        ratePerHour: config.energyNapRecoveryPerHour,
                        phase: .napRecovery
                    ))
                }

                let overlapEnd = min(tEnd, napEnd)
                applyNapSegment(from: cursorDate, to: overlapEnd, nap: nap)
                cursorDate = overlapEnd

                if cursorDate >= napEnd {
                    points.append(EnergyPoint(
                        timestamp: napEnd,
                        hp: hp,
                        ratePerHour: config.energyNapRecoveryPerHour,
                        phase: .napRecovery
                    ))
                    activeNapIndex += 1
                } else {
                    // 目前時間點 tEnd 落在午睡區間內部，已處理至 tEnd，必須跳出等待下一個時間點
                    break
                }
            }

            // 午睡結束後剩餘的非午睡區段
            if cursorDate < tEnd {
                applyNonNapPoint(pt, from: cursorDate, to: tEnd)
                cursorDate = tEnd
            }
        }

        // 若最後一筆時間點之後還有當日午睡，仍補齊午睡回血段
        while activeNapIndex < validNaps.count {
            let nap = validNaps[activeNapIndex]
            let napStart = max(originDate, nap.startDate)
            let napEnd = nap.endDate
            if napEnd > cursorDate {
                let effectiveStart = max(cursorDate, napStart)
                if points.last?.timestamp != effectiveStart || points.last?.phase != .napRecovery {
                    points.append(EnergyPoint(
                        timestamp: effectiveStart,
                        hp: hp,
                        ratePerHour: config.energyNapRecoveryPerHour,
                        phase: .napRecovery
                    ))
                }
                applyNapSegment(from: effectiveStart, to: napEnd, nap: nap)
                points.append(EnergyPoint(
                    timestamp: napEnd,
                    hp: hp,
                    ratePerHour: config.energyNapRecoveryPerHour,
                    phase: .napRecovery
                ))
                cursorDate = napEnd
            }
            activeNapIndex += 1
        }

        let currentHP = points.last?.hp ?? wakeStartHP
        return EnergySummary(
            wakeStartHP: wakeStartHP,
            currentHP: currentHP,
            minHP: minHP,
            peakHP: peakHP,
            totalStressDrain: totalStressDrain,
            totalActivityDrain: totalActivityDrain,
            totalBasalDrain: totalBasalDrain,
            totalRecoveryGain: totalRecoveryGain,
            napIntervals: validNaps,
            usedDefaultStartHP: usedDefaultStartHP,
            isOvernightCarryOver: isOvernightCarryOver,
            isUnwornSleepFallback: isUnwornSleepFallback,
            statusGrade: Self.statusGrade(for: currentHP),
            points: points
        )
    }

    public static func statusGrade(for hp: Double) -> String {
        switch hp {
        case 80.0...: return "充沛"
        case 40.0..<80.0: return "適中"
        case 20.0..<40.0: return "偏低"
        default: return "見底"
        }
    }

    private func evaluateRateAndPhase(
        for pt: TimelinePoint,
        baselineRHR: Double,
        activityMultiplier: Double = 1.0
    ) -> (Double, EnergyPhase) {
        switch pt.state {
        case .calm:
            if pt.stressScore < 0.18,
               pt.audit.heartRateBPM.map({ $0 <= baselineRHR + 6.0 }) ?? true {
                return (1.2, .deepRestRecovery)
            }
            if pt.stressScore < 0.28 {
                return (0.0, .calmDrain)
            }
            return (-config.energyCalmDrainPerHour, .calmDrain)

        case .elevated:
            let ratio = min(1.0, max(0.0, (pt.stressScore - 0.45) / 0.25))
            let rate = -(config.energyElevatedDrainPerHour * (0.82 + 0.45 * ratio))
            return (rate, .elevatedDrain)

        case .strained:
            let ratio = min(1.0, max(0.0, (pt.stressScore - 0.70) / 0.30))
            let rate = -(config.energyStrainedDrainPerHour * (0.85 + 0.35 * ratio))
            return (rate, .strainedDrain)

        case .activeFiltered:
            let stepsPerMin = Double(pt.audit.stepsInWindow) / Double(max(1, config.motionGateWindowMinutes))
            let offset = max(0.0, (pt.audit.heartRateBPM ?? (baselineRHR + 20.0)) - baselineRHR)
            if stepsPerMin <= 65.0 && offset < 35.0 {
                return (-2.5 * activityMultiplier, .activityDrain)
            }
            let rate = -min(11.0, 4.0 + offset * 0.13) * activityMultiplier
            return (rate, .activityDrain)
        }
    }
}
