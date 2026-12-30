import Foundation

// MARK: - 原始生理輸入樣本

/// 被動心率樣本（約每 3～7 分鐘一筆）。
public struct HeartRateSample: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let bpm: Double

    public init(timestamp: Date, bpm: Double) {
        self.timestamp = timestamp
        self.bpm = bpm
    }
}

/// 被動 HRV（SDNN）樣本（未開 AFib History 時約每 2～4 小時一筆）。
public struct SDNNSample: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let sdnnMs: Double

    public init(timestamp: Date, sdnnMs: Double) {
        self.timestamp = timestamp
        self.sdnnMs = sdnnMs
    }
}

/// 步數區間樣本，用於 Motion Gate 動作過濾。
public struct StepCountSample: Codable, Sendable, Equatable {
    public let startDate: Date
    public let endDate: Date
    public let steps: Int

    public init(startDate: Date, endDate: Date, steps: Int) {
        self.startDate = startDate
        self.endDate = endDate
        self.steps = steps
    }
}

/// 日間連續評估所需的生理輸入集合。
public struct DaytimePhysiologyInput: Codable, Sendable, Equatable {
    public let heartRates: [HeartRateSample]
    public let sdnnSamples: [SDNNSample]
    public let stepSamples: [StepCountSample]
    public let napIntervals: [NapInterval]

    public init(
        heartRates: [HeartRateSample],
        sdnnSamples: [SDNNSample],
        stepSamples: [StepCountSample],
        napIntervals: [NapInterval] = []
    ) {
        self.heartRates = heartRates
        self.sdnnSamples = sdnnSamples
        self.stepSamples = stepSamples
        self.napIntervals = napIntervals
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.heartRates = try c.decode([HeartRateSample].self, forKey: .heartRates)
        self.sdnnSamples = try c.decode([SDNNSample].self, forKey: .sdnnSamples)
        self.stepSamples = try c.decode([StepCountSample].self, forKey: .stepSamples)
        self.napIntervals = try c.decodeIfPresent([NapInterval].self, forKey: .napIntervals) ?? []
    }
}

/// 睡眠階段類型，對齊 Apple Health / Vitals 原廠四軌分類。
public enum SleepStageKind: String, Codable, Sendable, CaseIterable {
    case awake
    case rem
    case core
    case deep
    case asleepUnspecified

    /// 對應繁體中文軌道標籤。
    public var displayTitle: String {
        switch self {
        case .awake: "清醒"
        case .rem: "快速動眼"
        case .core: "核心"
        case .deep: "深層"
        case .asleepUnspecified: "睡眠"
        }
    }

    /// 由上至下的軌道排序權重（清醒 → 快速動眼 → 核心 → 深層）。
    public var sortOrder: Int {
        switch self {
        case .awake: 0
        case .rem: 1
        case .core: 2
        case .deep: 3
        case .asleepUnspecified: 4
        }
    }
}

/// 單一睡眠階段區間（用於繪製四軌睡眠階段甘特圖）。
public struct SleepStageInterval: Codable, Sendable, Equatable, Identifiable {
    public let startDate: Date
    public let endDate: Date
    public let stage: SleepStageKind

    public var id: String {
        "\(stage.rawValue)-\(Int(startDate.timeIntervalSince1970))-\(Int(endDate.timeIntervalSince1970))"
    }

    public init(startDate: Date, endDate: Date, stage: SleepStageKind) {
        self.startDate = startDate
        self.endDate = endDate
        self.stage = stage
    }
}

/// 單一睡眠片段區間，用於主睡眠分群與午睡隔離。
public struct SleepSegment: Codable, Sendable, Equatable {
    public let startDate: Date
    public let endDate: Date
    public let isDeepOrREM: Bool

    public init(startDate: Date, endDate: Date, isDeepOrREM: Bool = false) {
        self.startDate = startDate
        self.endDate = endDate
        self.isDeepOrREM = isDeepOrREM
    }
}

/// 分群後的主睡眠事件摘要。
public struct PrimarySleepEpisode: Sendable, Equatable {
    public let primaryStart: Date
    public let primaryEnd: Date
    public let totalAsleepSeconds: TimeInterval
    public let deepAndREMSeconds: TimeInterval
    public let segments: [SleepSegment]

    public init(
        primaryStart: Date,
        primaryEnd: Date,
        totalAsleepSeconds: TimeInterval,
        deepAndREMSeconds: TimeInterval,
        segments: [SleepSegment]
    ) {
        self.primaryStart = primaryStart
        self.primaryEnd = primaryEnd
        self.totalAsleepSeconds = totalAsleepSeconds
        self.deepAndREMSeconds = deepAndREMSeconds
        self.segments = segments
    }
}

/// 夜間「生命徵象」與睡眠摘要樣本。
public struct NightlyVitalsSample: Codable, Sendable, Equatable {
    public let date: Date
    public let sleepDurationHours: Double
    public let deepAndREMHours: Double?
    public let nightSDNNMs: Double?
    public let restingHeartRateBPM: Double?
    public let wristTemperatureCelsius: Double?
    public let respiratoryRateBrPM: Double?
    public let oxygenSaturation: Double?
    public let sleepStartDate: Date?
    public let wakeDate: Date?
    public let awakeDurationHours: Double?
    public let inBedDurationHours: Double?
    public let sleepStageSegments: [SleepStageInterval]
    public let remDurationHours: Double?
    public let coreDurationHours: Double?
    public let deepDurationHours: Double?
    public let sleepingHeartRateMedian: Double?
    public let suspectedNightmares: [SuspectedNightmareEvent]

    public init(
        date: Date,
        sleepDurationHours: Double,
        deepAndREMHours: Double? = nil,
        nightSDNNMs: Double? = nil,
        restingHeartRateBPM: Double? = nil,
        wristTemperatureCelsius: Double? = nil,
        respiratoryRateBrPM: Double? = nil,
        oxygenSaturation: Double? = nil,
        sleepStartDate: Date? = nil,
        wakeDate: Date? = nil,
        awakeDurationHours: Double? = nil,
        inBedDurationHours: Double? = nil,
        sleepStageSegments: [SleepStageInterval] = [],
        remDurationHours: Double? = nil,
        coreDurationHours: Double? = nil,
        deepDurationHours: Double? = nil,
        sleepingHeartRateMedian: Double? = nil,
        suspectedNightmares: [SuspectedNightmareEvent] = []
    ) {
        self.date = date
        self.sleepDurationHours = sleepDurationHours
        self.deepAndREMHours = deepAndREMHours
        self.nightSDNNMs = nightSDNNMs
        self.restingHeartRateBPM = restingHeartRateBPM
        self.wristTemperatureCelsius = wristTemperatureCelsius
        self.respiratoryRateBrPM = respiratoryRateBrPM
        self.oxygenSaturation = oxygenSaturation
        self.sleepStartDate = sleepStartDate
        self.wakeDate = wakeDate
        self.awakeDurationHours = awakeDurationHours
        self.inBedDurationHours = inBedDurationHours
        self.sleepStageSegments = sleepStageSegments
        self.remDurationHours = remDurationHours
        self.coreDurationHours = coreDurationHours
        self.deepDurationHours = deepDurationHours
        self.sleepingHeartRateMedian = sleepingHeartRateMedian
        self.suspectedNightmares = suspectedNightmares
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.date = try c.decode(Date.self, forKey: .date)
        self.sleepDurationHours = try c.decode(Double.self, forKey: .sleepDurationHours)
        self.deepAndREMHours = try c.decodeIfPresent(Double.self, forKey: .deepAndREMHours)
        self.nightSDNNMs = try c.decodeIfPresent(Double.self, forKey: .nightSDNNMs)
        self.restingHeartRateBPM = try c.decodeIfPresent(Double.self, forKey: .restingHeartRateBPM)
        self.wristTemperatureCelsius = try c.decodeIfPresent(Double.self, forKey: .wristTemperatureCelsius)
        self.respiratoryRateBrPM = try c.decodeIfPresent(Double.self, forKey: .respiratoryRateBrPM)
        self.oxygenSaturation = try c.decodeIfPresent(Double.self, forKey: .oxygenSaturation)
        self.sleepStartDate = try c.decodeIfPresent(Date.self, forKey: .sleepStartDate)
        self.wakeDate = try c.decodeIfPresent(Date.self, forKey: .wakeDate)
        self.awakeDurationHours = try c.decodeIfPresent(Double.self, forKey: .awakeDurationHours)
        self.inBedDurationHours = try c.decodeIfPresent(Double.self, forKey: .inBedDurationHours)
        self.sleepStageSegments = try c.decodeIfPresent([SleepStageInterval].self, forKey: .sleepStageSegments) ?? []
        self.remDurationHours = try c.decodeIfPresent(Double.self, forKey: .remDurationHours)
        self.coreDurationHours = try c.decodeIfPresent(Double.self, forKey: .coreDurationHours)
        self.deepDurationHours = try c.decodeIfPresent(Double.self, forKey: .deepDurationHours)
        self.sleepingHeartRateMedian = try c.decodeIfPresent(Double.self, forKey: .sleepingHeartRateMedian)
        self.suspectedNightmares = try c.decodeIfPresent([SuspectedNightmareEvent].self, forKey: .suspectedNightmares) ?? []
    }
}

// MARK: - 個人典型區間帶與基準線

/// 單一生理指標的個人典型區間帶（中位數 + 四分位距）。
public struct TypicalRange: Codable, Sendable, Equatable {
    public let median: Double
    public let q25: Double
    public let q75: Double
    public let sampleCount: Int

    public var iqr: Double { max(0.0, q75 - q25) }

    public init(median: Double, q25: Double, q75: Double, sampleCount: Int) {
        self.median = median
        self.q25 = q25
        self.q75 = q75
        self.sampleCount = sampleCount
    }
}

/// 過去 14 天動態建立的個人生理基準線。
public struct PersonalBaseline: Codable, Sendable, Equatable {
    public let computedAt: Date
    public let windowDays: Int
    public let sdnnRange: TypicalRange
    public let restingHeartRateRange: TypicalRange
    public let sleepingHeartRateRange: TypicalRange?
    public let nightSDNNRange: TypicalRange?
    public let wristTemperatureRange: TypicalRange?
    public let respiratoryRateRange: TypicalRange?
    public let sleepDurationMedianHours: Double?
    public let validDayCount: Int

    public init(
        computedAt: Date,
        windowDays: Int,
        sdnnRange: TypicalRange,
        restingHeartRateRange: TypicalRange,
        sleepingHeartRateRange: TypicalRange? = nil,
        nightSDNNRange: TypicalRange? = nil,
        wristTemperatureRange: TypicalRange? = nil,
        respiratoryRateRange: TypicalRange? = nil,
        sleepDurationMedianHours: Double? = nil,
        validDayCount: Int = 7
    ) {
        self.computedAt = computedAt
        self.windowDays = windowDays
        self.sdnnRange = sdnnRange
        self.restingHeartRateRange = restingHeartRateRange
        self.sleepingHeartRateRange = sleepingHeartRateRange
        self.nightSDNNRange = nightSDNNRange
        self.wristTemperatureRange = wristTemperatureRange
        self.respiratoryRateRange = respiratoryRateRange
        self.sleepDurationMedianHours = sleepDurationMedianHours
        self.validDayCount = validDayCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.computedAt = try c.decode(Date.self, forKey: .computedAt)
        self.windowDays = try c.decode(Int.self, forKey: .windowDays)
        self.sdnnRange = try c.decode(TypicalRange.self, forKey: .sdnnRange)
        self.restingHeartRateRange = try c.decode(TypicalRange.self, forKey: .restingHeartRateRange)
        self.sleepingHeartRateRange = try c.decodeIfPresent(TypicalRange.self, forKey: .sleepingHeartRateRange)
        self.nightSDNNRange = try c.decodeIfPresent(TypicalRange.self, forKey: .nightSDNNRange)
        self.wristTemperatureRange = try c.decodeIfPresent(TypicalRange.self, forKey: .wristTemperatureRange)
        self.respiratoryRateRange = try c.decodeIfPresent(TypicalRange.self, forKey: .respiratoryRateRange)
        self.sleepDurationMedianHours = try c.decodeIfPresent(Double.self, forKey: .sleepDurationMedianHours)
        self.validDayCount = try c.decodeIfPresent(Int.self, forKey: .validDayCount) ?? 7
    }
}

// MARK: - Phase B1：去個人化生理檔案、偏好設定與作息學習模型

public enum BiologicalSex: String, Codable, Sendable, Equatable, CaseIterable {
    case female
    case male
    case other
    case notSet
}

public struct UserBiometrics: Codable, Sendable, Equatable {
    public let ageYears: Int?
    public let biologicalSex: BiologicalSex
    public let heightCm: Double?
    public let weightKg: Double?
    public let updatedAt: Date?

    public static let empty = UserBiometrics(
        ageYears: nil,
        biologicalSex: .notSet,
        heightCm: nil,
        weightKg: nil,
        updatedAt: nil
    )

    public init(
        ageYears: Int? = nil,
        biologicalSex: BiologicalSex = .notSet,
        heightCm: Double? = nil,
        weightKg: Double? = nil,
        updatedAt: Date? = nil
    ) {
        self.ageYears = ageYears
        self.biologicalSex = biologicalSex
        self.heightCm = heightCm
        self.weightKg = weightKg
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ageYears = try c.decodeIfPresent(Int.self, forKey: .ageYears)
        self.biologicalSex = try c.decodeIfPresent(BiologicalSex.self, forKey: .biologicalSex) ?? .notSet
        self.heightCm = try c.decodeIfPresent(Double.self, forKey: .heightCm)
        self.weightKg = try c.decodeIfPresent(Double.self, forKey: .weightKg)
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }

    public func hasSameMeasurements(as other: UserBiometrics) -> Bool {
        ageYears == other.ageYears &&
        biologicalSex == other.biologicalSex &&
        heightCm == other.heightCm &&
        weightKg == other.weightKg
    }

    public func merging(
        ageYears: Int?,
        biologicalSex: BiologicalSex,
        heightCm: Double?,
        weightKg: Double?,
        now: Date = Date()
    ) -> UserBiometrics {
        let validAge = ageYears.flatMap { (10...110).contains($0) ? $0 : nil } ?? self.ageYears
        let validSex = biologicalSex == .notSet ? self.biologicalSex : biologicalSex
        let validHeight = heightCm.flatMap { (100.0...230.0).contains($0) ? $0 : nil } ?? self.heightCm
        let validWeight = weightKg.flatMap { (25.0...250.0).contains($0) ? $0 : nil } ?? self.weightKg

        let candidate = UserBiometrics(
            ageYears: validAge,
            biologicalSex: validSex,
            heightCm: validHeight,
            weightKg: validWeight,
            updatedAt: now
        )
        return candidate.hasSameMeasurements(as: self) ? self : candidate
    }
}

public enum BedtimeMode: Codable, Sendable, Equatable {
    case autoLearned
    case fixedTarget(hour: Int, minute: Int)
}

public enum WrapUpMode: Codable, Sendable, Equatable {
    case autoBeforeBedtime(minutesBefore: Int)
    case fixedTime(hour: Int, minute: Int)
}

public enum ActivityDrainSensitivity: String, Codable, Sendable, Equatable, CaseIterable {
    case low
    case standard
    case high

    public var multiplier: Double {
        switch self {
        case .low: 0.85
        case .standard: 1.00
        case .high: 1.15
        }
    }

    public var title: String {
        switch self {
        case .low: "偏低"
        case .standard: "標準"
        case .high: "偏高"
        }
    }
}

public struct UserPreferences: Codable, Sendable, Equatable {
    public var bedtimeMode: BedtimeMode
    public var wrapUpMode: WrapUpMode
    public var wrapUpNotificationEnabled: Bool
    public var targetSleepHoursOverride: Double?
    public var activityDrainSensitivity: ActivityDrainSensitivity
    public var watchHandlesRealtimeAlerts: Bool

    public static let `default` = UserPreferences(
        bedtimeMode: .autoLearned,
        wrapUpMode: .autoBeforeBedtime(minutesBefore: 45),
        wrapUpNotificationEnabled: true,
        targetSleepHoursOverride: nil,
        activityDrainSensitivity: .standard,
        watchHandlesRealtimeAlerts: true
    )

    public init(
        bedtimeMode: BedtimeMode = .autoLearned,
        wrapUpMode: WrapUpMode = .autoBeforeBedtime(minutesBefore: 45),
        wrapUpNotificationEnabled: Bool = true,
        targetSleepHoursOverride: Double? = nil,
        activityDrainSensitivity: ActivityDrainSensitivity = .standard,
        watchHandlesRealtimeAlerts: Bool = true
    ) {
        self.bedtimeMode = bedtimeMode
        self.wrapUpMode = wrapUpMode
        self.wrapUpNotificationEnabled = wrapUpNotificationEnabled
        self.targetSleepHoursOverride = targetSleepHoursOverride
        self.activityDrainSensitivity = activityDrainSensitivity
        self.watchHandlesRealtimeAlerts = watchHandlesRealtimeAlerts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = UserPreferences.default
        self.bedtimeMode = try c.decodeIfPresent(BedtimeMode.self, forKey: .bedtimeMode) ?? d.bedtimeMode
        self.wrapUpMode = try c.decodeIfPresent(WrapUpMode.self, forKey: .wrapUpMode) ?? d.wrapUpMode
        self.wrapUpNotificationEnabled = try c.decodeIfPresent(Bool.self, forKey: .wrapUpNotificationEnabled) ?? d.wrapUpNotificationEnabled
        self.targetSleepHoursOverride = try c.decodeIfPresent(Double.self, forKey: .targetSleepHoursOverride)
        self.activityDrainSensitivity = try c.decodeIfPresent(ActivityDrainSensitivity.self, forKey: .activityDrainSensitivity) ?? d.activityDrainSensitivity
        self.watchHandlesRealtimeAlerts = try c.decodeIfPresent(Bool.self, forKey: .watchHandlesRealtimeAlerts) ?? d.watchHandlesRealtimeAlerts
    }
}

public struct LearnedSchedule: Codable, Sendable, Equatable {
    public let validNightCount: Int
    public let rawMedianBedtimeMinutes: Int?
    public let blendedBedtimeMinutes: Int
    public let rawMedianWakeMinutes: Int?
    public let blendedWakeMinutes: Int
    public let effectiveLateBedtimeMinutes: Int
    public let effectiveLateWakeMinutes: Int
    public let effectiveSettleMinutes: Int
    public let neutralWrapUpStartMinutes: Int

    public init(
        validNightCount: Int,
        rawMedianBedtimeMinutes: Int?,
        blendedBedtimeMinutes: Int,
        rawMedianWakeMinutes: Int?,
        blendedWakeMinutes: Int,
        effectiveLateBedtimeMinutes: Int,
        effectiveLateWakeMinutes: Int,
        effectiveSettleMinutes: Int,
        neutralWrapUpStartMinutes: Int
    ) {
        self.validNightCount = validNightCount
        self.rawMedianBedtimeMinutes = rawMedianBedtimeMinutes
        self.blendedBedtimeMinutes = blendedBedtimeMinutes
        self.rawMedianWakeMinutes = rawMedianWakeMinutes
        self.blendedWakeMinutes = blendedWakeMinutes
        self.effectiveLateBedtimeMinutes = effectiveLateBedtimeMinutes
        self.effectiveLateWakeMinutes = effectiveLateWakeMinutes
        self.effectiveSettleMinutes = effectiveSettleMinutes
        self.neutralWrapUpStartMinutes = neutralWrapUpStartMinutes
    }

    public static func formatClockMinutes(_ minutes: Int) -> String {
        let m = ((minutes % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    public var blendedBedtimeFormatted: String { Self.formatClockMinutes(blendedBedtimeMinutes) }
    public var blendedWakeFormatted: String { Self.formatClockMinutes(blendedWakeMinutes) }
    public var effectiveLateBedtimeFormatted: String { Self.formatClockMinutes(effectiveLateBedtimeMinutes) }
    public var effectiveLateWakeFormatted: String { Self.formatClockMinutes(effectiveLateWakeMinutes) }
    public var effectiveSettleFormatted: String { Self.formatClockMinutes(effectiveSettleMinutes) }
    public var neutralWrapUpStartFormatted: String { Self.formatClockMinutes(neutralWrapUpStartMinutes) }
}

// MARK: - 壓力狀態、晨間恢復度與黑盒子日誌

/// 系統判定的即時生理壓力狀態。
public enum StressState: String, Codable, Sendable, Equatable {
    /// 平穩：生理指標落在個人典型區間帶內。
    case calm
    /// 偏高：出現輕度自主神經負荷或心率偏移。
    case elevated
    /// 緊繃：靜止狀態下顯著偏離個人基準。
    case strained
    /// 活動過濾：因步數超過門檻，判定為走路或運動偽影。
    case activeFiltered
}

/// 晨間恢復度等級。
public enum ReadinessLevel: String, Codable, Sendable, Equatable {
    case optimal
    case moderate
    case compromised
    case critical
}

/// 晨間恢復度評估結果，影響當日日間判定靈敏度。
public struct MorningReadiness: Codable, Sendable, Equatable {
    public let date: Date
    /// 恢復度分數（0～100）。
    public let score: Double
    public let level: ReadinessLevel
    /// 日間靈敏度修正係數（1.0 為標準，疲勞或異常時最高可放大至 `maxSensitivityMultiplier`）。
    public let sensitivityMultiplier: Double
    /// 白話說明造成恢復度下降的夜間因子。
    public let contributingFactors: [String]
    /// 昨晚實際抓取到的睡眠時數（小時），用於判斷午夜後是否已捕捉起床睡眠。
    public let sleepDurationHours: Double?
    public let sleepStartDate: Date?
    public let wakeDate: Date?
    public let isPendingSleep: Bool

    public init(
        date: Date,
        score: Double,
        level: ReadinessLevel,
        sensitivityMultiplier: Double,
        contributingFactors: [String],
        sleepDurationHours: Double? = nil,
        sleepStartDate: Date? = nil,
        wakeDate: Date? = nil,
        isPendingSleep: Bool = false
    ) {
        self.date = date
        self.score = score
        self.level = level
        self.sensitivityMultiplier = sensitivityMultiplier
        self.contributingFactors = contributingFactors
        self.sleepDurationHours = sleepDurationHours
        self.sleepStartDate = sleepStartDate
        self.wakeDate = wakeDate
        self.isPendingSleep = isPendingSleep
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.date = try c.decode(Date.self, forKey: .date)
        self.score = try c.decode(Double.self, forKey: .score)
        self.level = try c.decode(ReadinessLevel.self, forKey: .level)
        self.sensitivityMultiplier = try c.decode(Double.self, forKey: .sensitivityMultiplier)
        self.contributingFactors = try c.decode([String].self, forKey: .contributingFactors)
        self.sleepDurationHours = try c.decodeIfPresent(Double.self, forKey: .sleepDurationHours)
        self.sleepStartDate = try c.decodeIfPresent(Date.self, forKey: .sleepStartDate)
        self.wakeDate = try c.decodeIfPresent(Date.self, forKey: .wakeDate)
        self.isPendingSleep = try c.decodeIfPresent(Bool.self, forKey: .isPendingSleep) ?? false
    }
}

/// 決策黑盒子日誌：記錄每次判定與過濾的白話原因以便排查誤判。
public struct DecisionAuditEntry: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let heartRateBPM: Double?
    public let sdnnMs: Double?
    public let sdnnAgeMinutes: Double?
    public let stepsInWindow: Int
    public let sdnnWeight: Double
    public let hrWeight: Double
    public let rawStressScore: Double
    public let adjustedStressScore: Double
    public let state: StressState
    public let reason: String

    public init(
        timestamp: Date,
        heartRateBPM: Double?,
        sdnnMs: Double?,
        sdnnAgeMinutes: Double?,
        stepsInWindow: Int,
        sdnnWeight: Double,
        hrWeight: Double,
        rawStressScore: Double,
        adjustedStressScore: Double,
        state: StressState,
        reason: String
    ) {
        self.timestamp = timestamp
        self.heartRateBPM = heartRateBPM
        self.sdnnMs = sdnnMs
        self.sdnnAgeMinutes = sdnnAgeMinutes
        self.stepsInWindow = stepsInWindow
        self.sdnnWeight = sdnnWeight
        self.hrWeight = hrWeight
        self.rawStressScore = rawStressScore
        self.adjustedStressScore = adjustedStressScore
        self.state = state
        self.reason = reason
    }
}

/// 今日連續壓力曲線單一節點。
public struct TimelinePoint: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let stressScore: Double
    public let state: StressState
    public let isInterpolatedFromHR: Bool
    public let audit: DecisionAuditEntry

    public init(
        timestamp: Date,
        stressScore: Double,
        state: StressState,
        isInterpolatedFromHR: Bool,
        audit: DecisionAuditEntry
    ) {
        self.timestamp = timestamp
        self.stressScore = stressScore
        self.state = state
        self.isInterpolatedFromHR = isInterpolatedFromHR
        self.audit = audit
    }
}

/// 時間軸運算完整輸出。
public struct TimelineEvaluationResult: Codable, Sendable, Equatable {
    public let points: [TimelinePoint]
    public let auditLog: [DecisionAuditEntry]

    public init(points: [TimelinePoint], auditLog: [DecisionAuditEntry]) {
        self.points = points
        self.auditLog = auditLog
    }
}

/// 日間高壓提醒觸發評估結果。
public struct AlertDecision: Codable, Sendable, Equatable {
    public let shouldTrigger: Bool
    public let reason: String
    public let sustainedMinutes: Int
    public let triggerPoint: TimelinePoint?

    public init(
        shouldTrigger: Bool,
        reason: String,
        sustainedMinutes: Int,
        triggerPoint: TimelinePoint?
    ) {
        self.shouldTrigger = shouldTrigger
        self.reason = reason
        self.sustainedMinutes = sustainedMinutes
        self.triggerPoint = triggerPoint
    }
}

// MARK: - v4.1 能量血量（Energy HP）與疑似惡夢／REM 驚醒模型

/// 日間午睡／小睡區間（獨立於主睡眠）。
public struct NapInterval: Codable, Sendable, Equatable, Identifiable {
    public let startDate: Date
    public let endDate: Date
    public let durationMinutes: Int

    public var id: String {
        "\(Int(startDate.timeIntervalSince1970))-\(Int(endDate.timeIntervalSince1970))"
    }

    public init(startDate: Date, endDate: Date, durationMinutes: Int) {
        self.startDate = startDate
        self.endDate = endDate
        self.durationMinutes = durationMinutes
    }
}

/// 能量血量變化階段分類。
public enum EnergyPhase: String, Codable, Sendable, Equatable {
    case wakeStart
    case deepRestRecovery
    case calmDrain
    case elevatedDrain
    case strainedDrain
    case activityDrain
    case napRecovery
}

/// 能量血量時間軸單一節點。
public struct EnergyPoint: Codable, Sendable, Equatable, Identifiable {
    public let timestamp: Date
    public let hp: Double
    public let ratePerHour: Double
    public let phase: EnergyPhase

    public var id: Date { timestamp }

    public init(
        timestamp: Date,
        hp: Double,
        ratePerHour: Double,
        phase: EnergyPhase
    ) {
        self.timestamp = timestamp
        self.hp = hp
        self.ratePerHour = ratePerHour
        self.phase = phase
    }
}

/// 當日能量血量（Energy HP）完整評估摘要。
public struct EnergySummary: Codable, Sendable, Equatable {
    public let wakeStartHP: Double
    public let currentHP: Double
    public let minHP: Double
    public let peakHP: Double
    public let totalStressDrain: Double
    public let totalActivityDrain: Double
    public let totalBasalDrain: Double
    public let totalRecoveryGain: Double
    public let napIntervals: [NapInterval]
    public let usedDefaultStartHP: Bool
    public let isOvernightCarryOver: Bool
    public let isUnwornSleepFallback: Bool
    public let statusGrade: String
    public let points: [EnergyPoint]

    public init(
        wakeStartHP: Double,
        currentHP: Double,
        minHP: Double,
        peakHP: Double,
        totalStressDrain: Double,
        totalActivityDrain: Double,
        totalBasalDrain: Double,
        totalRecoveryGain: Double,
        napIntervals: [NapInterval],
        usedDefaultStartHP: Bool,
        isOvernightCarryOver: Bool = false,
        isUnwornSleepFallback: Bool = false,
        statusGrade: String,
        points: [EnergyPoint]
    ) {
        self.wakeStartHP = wakeStartHP
        self.currentHP = currentHP
        self.minHP = minHP
        self.peakHP = peakHP
        self.totalStressDrain = totalStressDrain
        self.totalActivityDrain = totalActivityDrain
        self.totalBasalDrain = totalBasalDrain
        self.totalRecoveryGain = totalRecoveryGain
        self.napIntervals = napIntervals
        self.usedDefaultStartHP = usedDefaultStartHP
        self.isOvernightCarryOver = isOvernightCarryOver
        self.isUnwornSleepFallback = isUnwornSleepFallback
        self.statusGrade = statusGrade
        self.points = points
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.wakeStartHP = try c.decode(Double.self, forKey: .wakeStartHP)
        self.currentHP = try c.decode(Double.self, forKey: .currentHP)
        self.minHP = try c.decode(Double.self, forKey: .minHP)
        self.peakHP = try c.decode(Double.self, forKey: .peakHP)
        self.totalStressDrain = try c.decode(Double.self, forKey: .totalStressDrain)
        self.totalActivityDrain = try c.decode(Double.self, forKey: .totalActivityDrain)
        self.totalBasalDrain = try c.decode(Double.self, forKey: .totalBasalDrain)
        self.totalRecoveryGain = try c.decode(Double.self, forKey: .totalRecoveryGain)
        self.napIntervals = try c.decodeIfPresent([NapInterval].self, forKey: .napIntervals) ?? []
        self.usedDefaultStartHP = try c.decode(Bool.self, forKey: .usedDefaultStartHP)
        self.isOvernightCarryOver = try c.decodeIfPresent(Bool.self, forKey: .isOvernightCarryOver) ?? false
        self.isUnwornSleepFallback = try c.decodeIfPresent(Bool.self, forKey: .isUnwornSleepFallback) ?? false
        self.statusGrade = try c.decode(String.self, forKey: .statusGrade)
        self.points = try c.decodeIfPresent([EnergyPoint].self, forKey: .points) ?? []
    }
}

/// 疑似惡夢／REM 驚醒信度分級。
public enum NightmareConfidence: String, Codable, Sendable, Equatable {
    case high
    case moderate
}

/// 疑似惡夢／REM 驚醒偵測事件。
public struct SuspectedNightmareEvent: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let timestamp: Date
    public let peakHeartRateBPM: Double
    public let baselineSleepHeartRateBPM: Double
    public let deltaBPM: Double
    public let localDeltaBPM: Double
    public let precedingStage: SleepStageKind
    public let followedByAwake: Bool
    public let confidence: NightmareConfidence
    public let reason: String

    public init(
        id: String,
        timestamp: Date,
        peakHeartRateBPM: Double,
        baselineSleepHeartRateBPM: Double,
        deltaBPM: Double,
        localDeltaBPM: Double,
        precedingStage: SleepStageKind,
        followedByAwake: Bool,
        confidence: NightmareConfidence,
        reason: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.peakHeartRateBPM = peakHeartRateBPM
        self.baselineSleepHeartRateBPM = baselineSleepHeartRateBPM
        self.deltaBPM = deltaBPM
        self.localDeltaBPM = localDeltaBPM
        self.precedingStage = precedingStage
        self.followedByAwake = followedByAwake
        self.confidence = confidence
        self.reason = reason
    }
}

/// Watch 輕量折線圖單點資料。
public struct WatchCurvePoint: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let value: Double

    public init(timestamp: Date, value: Double) {
        self.timestamp = timestamp
        self.value = value
    }
}

/// iPhone → Apple Watch 單向同步之輕量今日快照（不含時間軸陣列）。
public struct WatchDailySnapshot: Codable, Sendable, Equatable {
    public let dateKey: String
    public let syncedAt: Date
    public let currentHP: Double
    public let startingHP: Double
    public let statusGrade: String
    public let pressureDrain: Double
    public let activityDrain: Double
    public let recoveryGain: Double
    public let isUnwornSleepFallback: Bool
    public let isOvernightCarryOver: Bool
    public let stressScore: Double?
    public let stressState: StressState
    public let morningReadinessScore: Double?
    public let readinessLevel: ReadinessLevel?
    public let isPendingSleep: Bool
    public let stressCurve: [WatchCurvePoint]
    public let energyCurve: [WatchCurvePoint]
    public let baseline: PersonalBaseline?

    public init(
        dateKey: String,
        syncedAt: Date,
        currentHP: Double,
        startingHP: Double,
        statusGrade: String,
        pressureDrain: Double,
        activityDrain: Double,
        recoveryGain: Double,
        isUnwornSleepFallback: Bool,
        isOvernightCarryOver: Bool = false,
        stressScore: Double?,
        stressState: StressState,
        morningReadinessScore: Double?,
        readinessLevel: ReadinessLevel?,
        isPendingSleep: Bool,
        stressCurve: [WatchCurvePoint] = [],
        energyCurve: [WatchCurvePoint] = [],
        baseline: PersonalBaseline? = nil
    ) {
        self.dateKey = dateKey
        self.syncedAt = syncedAt
        self.currentHP = currentHP
        self.startingHP = startingHP
        self.statusGrade = statusGrade
        self.pressureDrain = pressureDrain
        self.activityDrain = activityDrain
        self.recoveryGain = recoveryGain
        self.isUnwornSleepFallback = isUnwornSleepFallback
        self.isOvernightCarryOver = isOvernightCarryOver
        self.stressScore = stressScore
        self.stressState = stressState
        self.morningReadinessScore = morningReadinessScore
        self.readinessLevel = readinessLevel
        self.isPendingSleep = isPendingSleep
        self.stressCurve = stressCurve
        self.energyCurve = energyCurve
        self.baseline = baseline
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.dateKey = try c.decodeIfPresent(String.self, forKey: .dateKey) ?? ""
        self.syncedAt = try c.decodeIfPresent(Date.self, forKey: .syncedAt) ?? .distantPast
        self.currentHP = try c.decodeIfPresent(Double.self, forKey: .currentHP) ?? 0.0
        self.startingHP = try c.decodeIfPresent(Double.self, forKey: .startingHP) ?? 0.0
        self.statusGrade = try c.decodeIfPresent(String.self, forKey: .statusGrade) ?? "適中"
        self.pressureDrain = try c.decodeIfPresent(Double.self, forKey: .pressureDrain) ?? 0.0
        self.activityDrain = try c.decodeIfPresent(Double.self, forKey: .activityDrain) ?? 0.0
        self.recoveryGain = try c.decodeIfPresent(Double.self, forKey: .recoveryGain) ?? 0.0
        self.isUnwornSleepFallback = try c.decodeIfPresent(Bool.self, forKey: .isUnwornSleepFallback) ?? false
        self.isOvernightCarryOver = try c.decodeIfPresent(Bool.self, forKey: .isOvernightCarryOver) ?? false
        self.stressScore = try c.decodeIfPresent(Double.self, forKey: .stressScore)
        self.stressState = try c.decodeIfPresent(StressState.self, forKey: .stressState) ?? .calm
        self.morningReadinessScore = try c.decodeIfPresent(Double.self, forKey: .morningReadinessScore)
        self.readinessLevel = try c.decodeIfPresent(ReadinessLevel.self, forKey: .readinessLevel)
        self.isPendingSleep = try c.decodeIfPresent(Bool.self, forKey: .isPendingSleep) ?? true
        self.stressCurve = try c.decodeIfPresent([WatchCurvePoint].self, forKey: .stressCurve) ?? []
        self.energyCurve = try c.decodeIfPresent([WatchCurvePoint].self, forKey: .energyCurve) ?? []
        self.baseline = try c.decodeIfPresent(PersonalBaseline.self, forKey: .baseline)
    }

    public static func downsampleCurve(_ raw: [(Date, Double)], maxPoints: Int = 24) -> [WatchCurvePoint] {
        guard !raw.isEmpty else { return [] }
        let sorted = raw.sorted { $0.0 < $1.0 }
        let limit = max(2, maxPoints)
        guard sorted.count > limit else {
            return sorted.map { WatchCurvePoint(timestamp: $0.0, value: $0.1) }
        }
        let step = Double(sorted.count - 1) / Double(limit - 1)
        var result: [WatchCurvePoint] = []
        result.reserveCapacity(limit)
        for i in 0..<limit {
            let idx = (i == limit - 1) ? (sorted.count - 1) : Int(round(Double(i) * step))
            let clampedIdx = min(max(0, idx), sorted.count - 1)
            let item = sorted[clampedIdx]
            result.append(WatchCurvePoint(timestamp: item.0, value: item.1))
        }
        return result
    }

    public static func dateKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    public func isValidForDisplay(
        now: Date = Date(),
        calendar: Calendar = .current,
        maxAge: TimeInterval = 45 * 60
    ) -> Bool {
        guard dateKey == Self.dateKey(for: now, calendar: calendar) else { return false }
        let age = now.timeIntervalSince(syncedAt)
        return age >= -120 && age <= maxAge
    }
}
