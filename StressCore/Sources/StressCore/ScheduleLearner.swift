import Foundation

/// 純 Swift 生理先驗、7 天平滑收斂與跨午夜安全作息學習引擎。
public enum ScheduleLearner {
    /// 7 天線性收斂：`w = clamp(validDays / fullDays, 0, 1)`。
    public static func blend(
        prior: Double,
        observed: Double,
        validDays: Int,
        fullDays: Int = 7
    ) -> Double {
        let denom = Double(max(1, fullDays))
        let w = min(1.0, max(0.0, Double(validDays) / denom))
        return prior * (1.0 - w) + observed * w
    }

    // MARK: - 冷啟動生理 Prior

    public static func priorRHR(for biometrics: UserBiometrics) -> Double {
        switch biometrics.biologicalSex {
        case .female: 64.0
        case .male: 61.0
        case .other, .notSet: 62.0
        }
    }

    public static func priorSDNN(for biometrics: UserBiometrics) -> Double {
        guard let age = biometrics.ageYears else {
            return 46.0
        }
        let anchors: [(age: Double, sdnn: Double)] = [
            (20, 58), (30, 50), (40, 42), (50, 35), (60, 30), (70, 26)
        ]
        let a = Double(age)
        let raw: Double
        if a <= anchors.first!.age {
            raw = anchors.first!.sdnn
        } else if a >= anchors.last!.age {
            raw = anchors.last!.sdnn
        } else {
            var interpolated = 46.0
            for i in 0..<(anchors.count - 1) {
                let p0 = anchors[i]
                let p1 = anchors[i + 1]
                if a >= p0.age && a <= p1.age {
                    let ratio = (a - p0.age) / (p1.age - p0.age)
                    interpolated = p0.sdnn + (p1.sdnn - p0.sdnn) * ratio
                    break
                }
            }
            raw = interpolated
        }
        return min(68.0, max(22.0, raw))
    }

    public static func defaultTargetSleepHours(
        for biometrics: UserBiometrics,
        zeroPenaltyAnchor: Double = 8.0
    ) -> Double {
        let base: Double
        if let age = biometrics.ageYears {
            if age < 18 {
                base = 8.5
            } else if age >= 65 {
                base = 7.5
            } else {
                base = 8.0
            }
        } else {
            base = 8.0
        }
        return base + (zeroPenaltyAnchor - 8.0)
    }

    public static func activityMassFactor(for biometrics: UserBiometrics) -> Double {
        guard let kg = biometrics.weightKg, kg > 0 else { return 1.0 }
        let raw = pow(kg / 65.0, 0.35)
        return min(1.12, max(0.90, raw))
    }

    public static func combinedActivityMultiplier(
        biometrics: UserBiometrics,
        sensitivity: ActivityDrainSensitivity
    ) -> Double {
        let raw = activityMassFactor(for: biometrics) * sensitivity.multiplier
        return min(1.28, max(0.78, raw))
    }

    // MARK: - 跨午夜安全作息學習

    /// 以 `18:00`（1080 分）為原點之偏移分鐘（`0...1439`）。
    public static func shiftedFrom1800(hour: Int, minute: Int) -> Int {
        ((hour * 60 + minute - 1080) % 1440 + 1440) % 1440
    }

    public static func clockMinutes(fromShifted1800 shifted: Int) -> Int {
        ((1080 + shifted) % 1440 + 1440) % 1440
    }

    public static func learnSchedule(
        nights: [NightlyVitalsSample],
        preferences: UserPreferences = .default,
        biometrics: UserBiometrics = .empty,
        zeroPenaltyAnchor: Double = 8.0,
        referenceDate: Date = Date()
    ) -> LearnedSchedule {
        let calendar = Calendar.current
        let windowStart = referenceDate.addingTimeInterval(-14.0 * 86_400.0)
        let recentValidNights = nights.filter {
            $0.date >= windowStart &&
            $0.date <= referenceDate &&
            $0.sleepDurationHours >= 1.0
        }

        var bedShiftedValues: [Double] = []
        var wakeMinutesValues: [Double] = []

        for night in recentValidNights {
            if let sleepStart = night.sleepStartDate {
                let h = calendar.component(.hour, from: sleepStart)
                let m = calendar.component(.minute, from: sleepStart)
                let shifted = shiftedFrom1800(hour: h, minute: m)
                if (0...900).contains(shifted) {
                    bedShiftedValues.append(Double(shifted))
                }
            }
            if let wake = night.wakeDate {
                let h = calendar.component(.hour, from: wake)
                let m = calendar.component(.minute, from: wake)
                let wakeMin = h * 60 + m
                if (0...960).contains(wakeMin) {
                    wakeMinutesValues.append(Double(wakeMin))
                }
            }
        }

        let validCount = min(bedShiftedValues.count, wakeMinutesValues.count)
        let priorBedShifted = 330.0 // 23:30
        let priorWakeMin = 450.0    // 07:30

        let rawBedMedian = median(of: bedShiftedValues)
        let rawWakeMedian = median(of: wakeMinutesValues)

        let blendedBedShifted = Int(
            blend(
                prior: priorBedShifted,
                observed: rawBedMedian ?? priorBedShifted,
                validDays: bedShiftedValues.count
            ).rounded()
        )
        let blendedWakeMin = Int(
            blend(
                prior: priorWakeMin,
                observed: rawWakeMedian ?? priorWakeMin,
                validDays: wakeMinutesValues.count
            ).rounded()
        )

        return resolveEffectiveTimes(
            validNightCount: validCount,
            rawMedianBedtimeMinutes: rawBedMedian.map { clockMinutes(fromShifted1800: Int($0.rounded())) },
            blendedBedShifted: blendedBedShifted,
            rawMedianWakeMinutes: rawWakeMedian.map { Int($0.rounded()) },
            blendedWakeMin: blendedWakeMin,
            preferences: preferences,
            biometrics: biometrics,
            zeroPenaltyAnchor: zeroPenaltyAnchor
        )
    }

    public static func resolveSchedule(
        existing: LearnedSchedule?,
        preferences: UserPreferences,
        biometrics: UserBiometrics = .empty,
        zeroPenaltyAnchor: Double = 8.0
    ) -> LearnedSchedule {
        if let existing {
            let bedHour = existing.blendedBedtimeMinutes / 60
            let bedMin = existing.blendedBedtimeMinutes % 60
            return resolveEffectiveTimes(
                validNightCount: existing.validNightCount,
                rawMedianBedtimeMinutes: existing.rawMedianBedtimeMinutes,
                blendedBedShifted: shiftedFrom1800(hour: bedHour, minute: bedMin),
                rawMedianWakeMinutes: existing.rawMedianWakeMinutes,
                blendedWakeMin: existing.blendedWakeMinutes,
                preferences: preferences,
                biometrics: biometrics,
                zeroPenaltyAnchor: zeroPenaltyAnchor
            )
        }
        return resolveEffectiveTimes(
            validNightCount: 0,
            rawMedianBedtimeMinutes: nil,
            blendedBedShifted: 330,
            rawMedianWakeMinutes: nil,
            blendedWakeMin: 450,
            preferences: preferences,
            biometrics: biometrics,
            zeroPenaltyAnchor: zeroPenaltyAnchor
        )
    }

    private static func resolveEffectiveTimes(
        validNightCount: Int,
        rawMedianBedtimeMinutes: Int?,
        blendedBedShifted: Int,
        rawMedianWakeMinutes: Int?,
        blendedWakeMin: Int,
        preferences: UserPreferences,
        biometrics: UserBiometrics,
        zeroPenaltyAnchor: Double
    ) -> LearnedSchedule {
        let targetSleep = preferences.targetSleepHoursOverride
            ?? defaultTargetSleepHours(for: biometrics, zeroPenaltyAnchor: zeroPenaltyAnchor)

        let effectiveLateBedShifted: Int
        let effectiveLateWakeMin: Int
        switch preferences.bedtimeMode {
        case .autoLearned:
            effectiveLateBedShifted = min(450, max(180, blendedBedShifted + 30)) // 21:00–01:30
            effectiveLateWakeMin = min(630, max(360, blendedWakeMin + 45))      // 06:00–10:30
        case let .fixedTarget(hour, minute):
            let targetBedShifted = shiftedFrom1800(hour: hour, minute: minute)
            effectiveLateBedShifted = min(510, max(120, targetBedShifted + 30)) // 20:00–02:30
            let derived = targetBedShifted + Int((targetSleep * 60.0).rounded()) + 60 - 360
            effectiveLateWakeMin = min(690, max(360, derived))                  // 06:00–11:30
        }

        let effectiveSettleMinutes: Int
        switch preferences.wrapUpMode {
        case let .autoBeforeBedtime(minutesBefore):
            let settleShifted = min(345, max(120, blendedBedShifted - minutesBefore)) // 20:00–23:45
            effectiveSettleMinutes = 1080 + settleShifted // 1200...1425
        case let .fixedTime(hour, minute):
            effectiveSettleMinutes = min(1425, max(1200, hour * 60 + minute))
        }

        let neutralWrapUpStartMinutes = max(1080, effectiveSettleMinutes - 90) // 不早於 18:00

        return LearnedSchedule(
            validNightCount: validNightCount,
            rawMedianBedtimeMinutes: rawMedianBedtimeMinutes,
            blendedBedtimeMinutes: clockMinutes(fromShifted1800: blendedBedShifted),
            rawMedianWakeMinutes: rawMedianWakeMinutes,
            blendedWakeMinutes: blendedWakeMin,
            effectiveLateBedtimeMinutes: clockMinutes(fromShifted1800: effectiveLateBedShifted),
            effectiveLateWakeMinutes: effectiveLateWakeMin,
            effectiveSettleMinutes: effectiveSettleMinutes,
            neutralWrapUpStartMinutes: neutralWrapUpStartMinutes
        )
    }

    // MARK: - 未戴錶隔夜空窗補值

    public static func unwornFallbackWakeHP(
        recentDays: [(wakeStartHP: Double, isUnwornSleepFallback: Bool, isPendingSleep: Bool)]
    ) -> Double {
        let valid = recentDays.filter { !$0.isUnwornSleepFallback && !$0.isPendingSleep }
        guard valid.count >= 3 else { return 80.0 }
        let avg = valid.map(\.wakeStartHP).reduce(0.0, +) / Double(valid.count)
        return min(95.0, max(55.0, avg))
    }

    private static func median(of values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) / 2.0
    }
}
