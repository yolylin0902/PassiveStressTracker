import Foundation

/// 可熱重載的演算法參數設定，供本機運算與工程調參面板共用。
public struct AlgorithmConfig: Codable, Sendable, Equatable {
    // MARK: - 1. 個人基準線視窗
    /// 計算個人典型區間帶（Median + IQR）的回溯天數，預設 14 天。
    public var baselineWindowDays: Int
    /// 計算基準線時，判定為「非活動靜止時段」的步數上限。
    public var baselineMaxStepsInWindow: Int

    // MARK: - 2. SDNN 偏離閾值（相對於個人中位數之 IQR 倍數）
    /// SDNN 低於個人中位數多少個 IQR 尺度時開始進入「偏高」區間。
    public var sdnnElevatedIQRDeviation: Double
    /// SDNN 低於個人中位數多少個 IQR 尺度時進入「緊繃」區間。
    public var sdnnStrainedIQRDeviation: Double
    /// 計算 IQR 尺度時的最小保護值（ms），避免個人數據過於集中導致除以零。
    public var minimumSDNNScaleMs: Double

    // MARK: - 3. 靜止心率偏移閾值（BPM）
    /// 靜止心率高於個人 RHR 基準多少 BPM 時視為顯著偏高。
    public var rhrElevatedOffsetBPM: Double
    /// 靜止心率高於個人 RHR 基準多少 BPM 時視為緊繃高負荷。
    public var rhrStrainedOffsetBPM: Double
    /// 活動過濾（`.activeFiltered`）結束後的生理降溫緩衝時間窗（分鐘）。
    public var postMotionCooldownMinutes: Int
    /// 活動後降溫緩衝期內，心率偏移扣除的折扣量（BPM）。
    public var postMotionHROffsetDiscountBPM: Double
    /// 夜間靜臥窗口（23:00–06:00）靜止心率偏高偏移門檻（BPM），預設 12.0。
    public var nocturnalRestHRElevatedOffsetBPM: Double
    /// 夜間靜臥窗口（23:00–06:00）靜止心率緊繃偏移門檻（BPM），預設 22.0。
    public var nocturnalRestHRStrainedOffsetBPM: Double
    /// 判定為夜間靜臥的 15 分鐘步數上限，預設 20 步。
    public var nocturnalRestMaxSteps: Int

    // MARK: - 4. 動作過濾（Motion Gate）
    /// 評估身體活動的時間窗長度（分鐘），預設 10 分鐘。
    public var motionGateWindowMinutes: Int
    /// 時間窗內步數超過此上限即視為走路／運動偽影並過濾。
    public var motionGateMaxSteps: Int

    // MARK: - 5. 稀疏 SDNN 錨點與心率平滑過渡
    /// SDNN 採樣在多少分鐘內視為「新鮮錨點」（維持最高權重），預設 30 分鐘。
    public var sdnnFreshWindowMinutes: Double
    /// SDNN 錨點最長有效時間窗（分鐘），預設 240 分鐘（4 小時），超過後完全由心率主導。
    public var sdnnMaxAnchorWindowMinutes: Double
    /// 新鮮 SDNN 錨點時的權重（0...1），其餘權重分配給靜止心率偏移。
    public var sdnnBaseWeightWhenFresh: Double
    /// 連續時間軸分數的指數移動平滑係數（0...1，越大越即時、越小越平滑）。
    public var timelineSmoothingAlpha: Double

    // MARK: - 6. 晨間恢復度與夜間生命徵象靈敏度加權
    /// 理想目標睡眠時數（小時）。
    public var targetSleepHours: Double
    /// 睡眠不足對日間靈敏度的最大加權幅度。
    public var sleepDeficitSensitivityWeight: Double
    /// 夜間手腕溫度偏離個人基準的閾值（°C）。
    public var wristTempDeviationThresholdC: Double
    /// 手腕溫度偏離對日間靈敏度的加權幅度。
    public var wristTempSensitivityWeight: Double
    /// 夜間呼吸速率偏高於個人基準的閾值（次/分）。
    public var respiratoryRateDeviationThreshold: Double
    /// 呼吸速率偏高對日間靈敏度的加權幅度。
    public var respiratoryRateSensitivityWeight: Double
    /// 夜間 SDNN 低於個人典型下界對日間靈敏度的加權幅度。
    public var nightSDNNDropSensitivityWeight: Double
    /// 夜間血氧飽和度偏低閾值（0...1，例如 0.95 代表 95%）。
    public var oxygenSaturationLowThreshold: Double
    /// 血氧偏低對日間靈敏度的加權幅度。
    public var oxygenSaturationSensitivityWeight: Double
    /// 靈敏度修正係數上限，避免過度放大雜訊。
    public var maxSensitivityMultiplier: Double

    // MARK: - 6.5 作息規律、賴床與睡眠結構閾值
    /// 理想最晚入睡時間（小時，0 代表凌晨 00:xx）。
    public var idealBedtimeLatestHour: Int
    /// 理想最晚入睡時間（分鐘，預設 00:30）。
    public var idealBedtimeLatestMinute: Int
    /// 入睡過晚每小時扣分。
    public var lateBedtimePenaltyPerHour: Double
    /// 入睡過晚扣分上限。
    public var lateBedtimeMaxPenalty: Double
    /// 理想最晚起床時間（小時，預設 09:xx）。
    public var idealWakeLatestHour: Int
    /// 理想最晚起床時間（分鐘，預設 09:30）。
    public var idealWakeLatestMinute: Int
    /// 起床過晚每小時扣分。
    public var lateWakePenaltyPerHour: Double
    /// 起床過晚扣分上限。
    public var lateWakeMaxPenalty: Double
    /// 最低睡眠效率門檻（asleep / span），預設 0.88。
    public var minSleepEfficiencyThreshold: Double
    /// 清醒／賴床累積容忍上限（分鐘），預設 45 分鐘。
    public var maxAwakeInBedMinutesThreshold: Double
    /// 賴床與睡眠效率扣分上限，預設 14 分。
    public var sleepEfficiencyMaxPenalty: Double
    /// 深睡＋REM 佔總睡眠最低比例門檻，預設 0.35。
    public var minDeepREMShareThreshold: Double
    /// 深睡＋REM 比例過低扣分上限，預設 10 分。
    public var deepREMMaxPenalty: Double
    /// 單晚中途清醒次數（睡眠碎片化）容忍上限，超過才扣分，預設 2 次。
    public var maxAwakeningCountWithoutPenalty: Int
    /// 超過容忍次數後，每次中途清醒扣分，預設 2.0 分。
    public var awakeningPenaltyPerExtraCount: Double
    /// 中途清醒次數單晚扣分上限，預設 8.0 分。
    public var awakeningCountMaxPenalty: Double
    /// 理想 REM 最低絕對時長（分鐘），低於此值輕度線性扣分，預設 60 分鐘。
    public var minREMAbsoluteMinutes: Double
    /// REM 絕對時長不足扣分上限，預設 4.0 分。
    public var remAbsoluteMaxPenalty: Double
    /// 理想深睡最低絕對時長（分鐘），低於此值輕度線性扣分，預設 45 分鐘。
    public var minDeepAbsoluteMinutes: Double
    /// 深睡絕對時長不足扣分上限，預設 4.0 分。
    public var deepAbsoluteMaxPenalty: Double
    /// 昨晚靜息心率高於個人基準中位數的偏高門檻（BPM），預設 +3.0。
    public var nightRHRElevatedOffsetBPM: Double
    /// 昨晚靜息心率偏高扣分上限，預設 12 分。
    public var nightRHRMaxPenalty: Double
    /// 作息過晚／賴床對日間靈敏度的輕微加成上限，預設 0.08。
    public var scheduleSensitivityMaxBonus: Double

    // MARK: - 7. 狀態判定與日間通知冷卻
    /// 綜合壓力分數達到此值判定為 `elevated`。
    public var elevatedScoreThreshold: Double
    /// 綜合壓力分數達到此值判定為 `strained`。
    public var strainedScoreThreshold: Double
    /// 觸發日間高壓提醒所需的持續緊繃視窗（分鐘）。
    public var sustainedStrainWindowMinutes: Int
    /// 視窗內至少需包含幾筆緊繃樣本才觸發提醒。
    public var sustainedStrainMinPoints: Int
    /// 日間通知冷卻時間（分鐘），預設 180 分鐘（3 小時）。
    public var daytimeAlertCooldownMinutes: Int

    // MARK: - 8. 能量血量（Energy HP）與疑似惡夢／REM 驚醒參數
    /// 清醒平穩基礎耗損速率（%/時），預設 0.8。
    public var energyCalmDrainPerHour: Double
    /// 微幅波動壓力耗損基準速率（%/時），預設 3.0。
    public var energyElevatedDrainPerHour: Double
    /// 緊繃高負荷壓力耗損基準速率（%/時），預設 6.5。
    public var energyStrainedDrainPerHour: Double
    /// 午睡／小睡回血速率（%/時），預設 14.0。
    public var energyNapRecoveryPerHour: Double
    /// 單次午睡總回血上限（%），預設 20.0。
    public var energySingleNapMaxRecovery: Double
    /// 疑似惡夢高信度門檻：高於當晚睡眠中位數心率（BPM），預設 12.0。
    public var nightmareHRSpikeFromMedianBPM: Double
    /// 疑似惡夢高信度門檻：高於前 25 分鐘局部心率中位數（BPM），預設 10.0。
    public var nightmareLocalHRSpikeBPM: Double
    /// 疑似惡夢中信度門檻：高於當晚睡眠中位數心率（BPM），預設 16.0。
    public var nightmareModerateHRSpikeFromMedianBPM: Double
    /// 疑似惡夢中信度門檻：高於前 25 分鐘局部心率中位數（BPM），預設 13.0。
    public var nightmareModerateLocalHRSpikeBPM: Double
    /// 疑似惡夢如廁／起身步數過濾上限（10 分鐘窗口步數），預設 15。
    public var nightmareMaxStepsInWindow: Int

    public init(
        baselineWindowDays: Int = 14,
        baselineMaxStepsInWindow: Int = 60,
        sdnnElevatedIQRDeviation: Double = 0.75,
        sdnnStrainedIQRDeviation: Double = 1.50,
        minimumSDNNScaleMs: Double = 6.0,
        rhrElevatedOffsetBPM: Double = 22.0,
        rhrStrainedOffsetBPM: Double = 35.0,
        postMotionCooldownMinutes: Int = 6,
        postMotionHROffsetDiscountBPM: Double = 10.0,
        nocturnalRestHRElevatedOffsetBPM: Double = 12.0,
        nocturnalRestHRStrainedOffsetBPM: Double = 22.0,
        nocturnalRestMaxSteps: Int = 20,
        motionGateWindowMinutes: Int = 10,
        motionGateMaxSteps: Int = 90,
        sdnnFreshWindowMinutes: Double = 30.0,
        sdnnMaxAnchorWindowMinutes: Double = 240.0,
        sdnnBaseWeightWhenFresh: Double = 0.70,
        timelineSmoothingAlpha: Double = 0.70,
        targetSleepHours: Double = 7.0,
        sleepDeficitSensitivityWeight: Double = 0.25,
        wristTempDeviationThresholdC: Double = 0.4,
        wristTempSensitivityWeight: Double = 0.15,
        respiratoryRateDeviationThreshold: Double = 1.5,
        respiratoryRateSensitivityWeight: Double = 0.12,
        nightSDNNDropSensitivityWeight: Double = 0.12,
        oxygenSaturationLowThreshold: Double = 0.95,
        oxygenSaturationSensitivityWeight: Double = 0.10,
        maxSensitivityMultiplier: Double = 1.50,
        idealBedtimeLatestHour: Int = 0,
        idealBedtimeLatestMinute: Int = 30,
        lateBedtimePenaltyPerHour: Double = 8.0,
        lateBedtimeMaxPenalty: Double = 24.0,
        idealWakeLatestHour: Int = 9,
        idealWakeLatestMinute: Int = 30,
        lateWakePenaltyPerHour: Double = 7.0,
        lateWakeMaxPenalty: Double = 16.0,
        minSleepEfficiencyThreshold: Double = 0.88,
        maxAwakeInBedMinutesThreshold: Double = 45.0,
        sleepEfficiencyMaxPenalty: Double = 14.0,
        minDeepREMShareThreshold: Double = 0.35,
        deepREMMaxPenalty: Double = 10.0,
        maxAwakeningCountWithoutPenalty: Int = 2,
        awakeningPenaltyPerExtraCount: Double = 2.0,
        awakeningCountMaxPenalty: Double = 8.0,
        minREMAbsoluteMinutes: Double = 60.0,
        remAbsoluteMaxPenalty: Double = 4.0,
        minDeepAbsoluteMinutes: Double = 45.0,
        deepAbsoluteMaxPenalty: Double = 4.0,
        nightRHRElevatedOffsetBPM: Double = 3.0,
        nightRHRMaxPenalty: Double = 12.0,
        scheduleSensitivityMaxBonus: Double = 0.08,
        elevatedScoreThreshold: Double = 0.45,
        strainedScoreThreshold: Double = 0.70,
        sustainedStrainWindowMinutes: Int = 30,
        sustainedStrainMinPoints: Int = 3,
        daytimeAlertCooldownMinutes: Int = 180,
        energyCalmDrainPerHour: Double = 0.8,
        energyElevatedDrainPerHour: Double = 3.0,
        energyStrainedDrainPerHour: Double = 6.5,
        energyNapRecoveryPerHour: Double = 14.0,
        energySingleNapMaxRecovery: Double = 20.0,
        nightmareHRSpikeFromMedianBPM: Double = 12.0,
        nightmareLocalHRSpikeBPM: Double = 10.0,
        nightmareModerateHRSpikeFromMedianBPM: Double = 16.0,
        nightmareModerateLocalHRSpikeBPM: Double = 13.0,
        nightmareMaxStepsInWindow: Int = 15
    ) {
        self.baselineWindowDays = baselineWindowDays
        self.baselineMaxStepsInWindow = baselineMaxStepsInWindow
        self.sdnnElevatedIQRDeviation = sdnnElevatedIQRDeviation
        self.sdnnStrainedIQRDeviation = sdnnStrainedIQRDeviation
        self.minimumSDNNScaleMs = minimumSDNNScaleMs
        self.rhrElevatedOffsetBPM = rhrElevatedOffsetBPM
        self.rhrStrainedOffsetBPM = rhrStrainedOffsetBPM
        self.postMotionCooldownMinutes = postMotionCooldownMinutes
        self.postMotionHROffsetDiscountBPM = postMotionHROffsetDiscountBPM
        self.nocturnalRestHRElevatedOffsetBPM = nocturnalRestHRElevatedOffsetBPM
        self.nocturnalRestHRStrainedOffsetBPM = nocturnalRestHRStrainedOffsetBPM
        self.nocturnalRestMaxSteps = nocturnalRestMaxSteps
        self.motionGateWindowMinutes = motionGateWindowMinutes
        self.motionGateMaxSteps = motionGateMaxSteps
        self.sdnnFreshWindowMinutes = sdnnFreshWindowMinutes
        self.sdnnMaxAnchorWindowMinutes = sdnnMaxAnchorWindowMinutes
        self.sdnnBaseWeightWhenFresh = sdnnBaseWeightWhenFresh
        self.timelineSmoothingAlpha = timelineSmoothingAlpha
        self.targetSleepHours = targetSleepHours
        self.sleepDeficitSensitivityWeight = sleepDeficitSensitivityWeight
        self.wristTempDeviationThresholdC = wristTempDeviationThresholdC
        self.wristTempSensitivityWeight = wristTempSensitivityWeight
        self.respiratoryRateDeviationThreshold = respiratoryRateDeviationThreshold
        self.respiratoryRateSensitivityWeight = respiratoryRateSensitivityWeight
        self.nightSDNNDropSensitivityWeight = nightSDNNDropSensitivityWeight
        self.oxygenSaturationLowThreshold = oxygenSaturationLowThreshold
        self.oxygenSaturationSensitivityWeight = oxygenSaturationSensitivityWeight
        self.maxSensitivityMultiplier = maxSensitivityMultiplier
        self.idealBedtimeLatestHour = idealBedtimeLatestHour
        self.idealBedtimeLatestMinute = idealBedtimeLatestMinute
        self.lateBedtimePenaltyPerHour = lateBedtimePenaltyPerHour
        self.lateBedtimeMaxPenalty = lateBedtimeMaxPenalty
        self.idealWakeLatestHour = idealWakeLatestHour
        self.idealWakeLatestMinute = idealWakeLatestMinute
        self.lateWakePenaltyPerHour = lateWakePenaltyPerHour
        self.lateWakeMaxPenalty = lateWakeMaxPenalty
        self.minSleepEfficiencyThreshold = minSleepEfficiencyThreshold
        self.maxAwakeInBedMinutesThreshold = maxAwakeInBedMinutesThreshold
        self.sleepEfficiencyMaxPenalty = sleepEfficiencyMaxPenalty
        self.minDeepREMShareThreshold = minDeepREMShareThreshold
        self.deepREMMaxPenalty = deepREMMaxPenalty
        self.maxAwakeningCountWithoutPenalty = maxAwakeningCountWithoutPenalty
        self.awakeningPenaltyPerExtraCount = awakeningPenaltyPerExtraCount
        self.awakeningCountMaxPenalty = awakeningCountMaxPenalty
        self.minREMAbsoluteMinutes = minREMAbsoluteMinutes
        self.remAbsoluteMaxPenalty = remAbsoluteMaxPenalty
        self.minDeepAbsoluteMinutes = minDeepAbsoluteMinutes
        self.deepAbsoluteMaxPenalty = deepAbsoluteMaxPenalty
        self.nightRHRElevatedOffsetBPM = nightRHRElevatedOffsetBPM
        self.nightRHRMaxPenalty = nightRHRMaxPenalty
        self.scheduleSensitivityMaxBonus = scheduleSensitivityMaxBonus
        self.elevatedScoreThreshold = elevatedScoreThreshold
        self.strainedScoreThreshold = strainedScoreThreshold
        self.sustainedStrainWindowMinutes = sustainedStrainWindowMinutes
        self.sustainedStrainMinPoints = sustainedStrainMinPoints
        self.daytimeAlertCooldownMinutes = daytimeAlertCooldownMinutes
        self.energyCalmDrainPerHour = energyCalmDrainPerHour
        self.energyElevatedDrainPerHour = energyElevatedDrainPerHour
        self.energyStrainedDrainPerHour = energyStrainedDrainPerHour
        self.energyNapRecoveryPerHour = energyNapRecoveryPerHour
        self.energySingleNapMaxRecovery = energySingleNapMaxRecovery
        self.nightmareHRSpikeFromMedianBPM = nightmareHRSpikeFromMedianBPM
        self.nightmareLocalHRSpikeBPM = nightmareLocalHRSpikeBPM
        self.nightmareModerateHRSpikeFromMedianBPM = nightmareModerateHRSpikeFromMedianBPM
        self.nightmareModerateLocalHRSpikeBPM = nightmareModerateLocalHRSpikeBPM
        self.nightmareMaxStepsInWindow = nightmareMaxStepsInWindow
    }

    public static let `default` = AlgorithmConfig()

    // MARK: - 向後相容 Codable 解碼（舊存檔缺少新欄位時自動補預設值）

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AlgorithmConfig.default
        self.baselineWindowDays = try c.decodeIfPresent(Int.self, forKey: .baselineWindowDays) ?? d.baselineWindowDays
        self.baselineMaxStepsInWindow = try c.decodeIfPresent(Int.self, forKey: .baselineMaxStepsInWindow) ?? d.baselineMaxStepsInWindow
        self.sdnnElevatedIQRDeviation = try c.decodeIfPresent(Double.self, forKey: .sdnnElevatedIQRDeviation) ?? d.sdnnElevatedIQRDeviation
        self.sdnnStrainedIQRDeviation = try c.decodeIfPresent(Double.self, forKey: .sdnnStrainedIQRDeviation) ?? d.sdnnStrainedIQRDeviation
        self.minimumSDNNScaleMs = try c.decodeIfPresent(Double.self, forKey: .minimumSDNNScaleMs) ?? d.minimumSDNNScaleMs
        self.rhrElevatedOffsetBPM = try c.decodeIfPresent(Double.self, forKey: .rhrElevatedOffsetBPM) ?? d.rhrElevatedOffsetBPM
        self.rhrStrainedOffsetBPM = try c.decodeIfPresent(Double.self, forKey: .rhrStrainedOffsetBPM) ?? d.rhrStrainedOffsetBPM
        self.postMotionCooldownMinutes = try c.decodeIfPresent(Int.self, forKey: .postMotionCooldownMinutes) ?? d.postMotionCooldownMinutes
        self.postMotionHROffsetDiscountBPM = try c.decodeIfPresent(Double.self, forKey: .postMotionHROffsetDiscountBPM) ?? d.postMotionHROffsetDiscountBPM
        self.nocturnalRestHRElevatedOffsetBPM = try c.decodeIfPresent(Double.self, forKey: .nocturnalRestHRElevatedOffsetBPM) ?? d.nocturnalRestHRElevatedOffsetBPM
        self.nocturnalRestHRStrainedOffsetBPM = try c.decodeIfPresent(Double.self, forKey: .nocturnalRestHRStrainedOffsetBPM) ?? d.nocturnalRestHRStrainedOffsetBPM
        self.nocturnalRestMaxSteps = try c.decodeIfPresent(Int.self, forKey: .nocturnalRestMaxSteps) ?? d.nocturnalRestMaxSteps
        self.motionGateWindowMinutes = try c.decodeIfPresent(Int.self, forKey: .motionGateWindowMinutes) ?? d.motionGateWindowMinutes
        self.motionGateMaxSteps = try c.decodeIfPresent(Int.self, forKey: .motionGateMaxSteps) ?? d.motionGateMaxSteps
        self.sdnnFreshWindowMinutes = try c.decodeIfPresent(Double.self, forKey: .sdnnFreshWindowMinutes) ?? d.sdnnFreshWindowMinutes
        self.sdnnMaxAnchorWindowMinutes = try c.decodeIfPresent(Double.self, forKey: .sdnnMaxAnchorWindowMinutes) ?? d.sdnnMaxAnchorWindowMinutes
        self.sdnnBaseWeightWhenFresh = try c.decodeIfPresent(Double.self, forKey: .sdnnBaseWeightWhenFresh) ?? d.sdnnBaseWeightWhenFresh
        self.timelineSmoothingAlpha = try c.decodeIfPresent(Double.self, forKey: .timelineSmoothingAlpha) ?? d.timelineSmoothingAlpha
        self.targetSleepHours = try c.decodeIfPresent(Double.self, forKey: .targetSleepHours) ?? d.targetSleepHours
        self.sleepDeficitSensitivityWeight = try c.decodeIfPresent(Double.self, forKey: .sleepDeficitSensitivityWeight) ?? d.sleepDeficitSensitivityWeight
        self.wristTempDeviationThresholdC = try c.decodeIfPresent(Double.self, forKey: .wristTempDeviationThresholdC) ?? d.wristTempDeviationThresholdC
        self.wristTempSensitivityWeight = try c.decodeIfPresent(Double.self, forKey: .wristTempSensitivityWeight) ?? d.wristTempSensitivityWeight
        self.respiratoryRateDeviationThreshold = try c.decodeIfPresent(Double.self, forKey: .respiratoryRateDeviationThreshold) ?? d.respiratoryRateDeviationThreshold
        self.respiratoryRateSensitivityWeight = try c.decodeIfPresent(Double.self, forKey: .respiratoryRateSensitivityWeight) ?? d.respiratoryRateSensitivityWeight
        self.nightSDNNDropSensitivityWeight = try c.decodeIfPresent(Double.self, forKey: .nightSDNNDropSensitivityWeight) ?? d.nightSDNNDropSensitivityWeight
        self.oxygenSaturationLowThreshold = try c.decodeIfPresent(Double.self, forKey: .oxygenSaturationLowThreshold) ?? d.oxygenSaturationLowThreshold
        self.oxygenSaturationSensitivityWeight = try c.decodeIfPresent(Double.self, forKey: .oxygenSaturationSensitivityWeight) ?? d.oxygenSaturationSensitivityWeight
        self.maxSensitivityMultiplier = try c.decodeIfPresent(Double.self, forKey: .maxSensitivityMultiplier) ?? d.maxSensitivityMultiplier
        self.idealBedtimeLatestHour = try c.decodeIfPresent(Int.self, forKey: .idealBedtimeLatestHour) ?? d.idealBedtimeLatestHour
        self.idealBedtimeLatestMinute = try c.decodeIfPresent(Int.self, forKey: .idealBedtimeLatestMinute) ?? d.idealBedtimeLatestMinute
        self.lateBedtimePenaltyPerHour = try c.decodeIfPresent(Double.self, forKey: .lateBedtimePenaltyPerHour) ?? d.lateBedtimePenaltyPerHour
        self.lateBedtimeMaxPenalty = try c.decodeIfPresent(Double.self, forKey: .lateBedtimeMaxPenalty) ?? d.lateBedtimeMaxPenalty
        self.idealWakeLatestHour = try c.decodeIfPresent(Int.self, forKey: .idealWakeLatestHour) ?? d.idealWakeLatestHour
        self.idealWakeLatestMinute = try c.decodeIfPresent(Int.self, forKey: .idealWakeLatestMinute) ?? d.idealWakeLatestMinute
        self.lateWakePenaltyPerHour = try c.decodeIfPresent(Double.self, forKey: .lateWakePenaltyPerHour) ?? d.lateWakePenaltyPerHour
        self.lateWakeMaxPenalty = try c.decodeIfPresent(Double.self, forKey: .lateWakeMaxPenalty) ?? d.lateWakeMaxPenalty
        self.minSleepEfficiencyThreshold = try c.decodeIfPresent(Double.self, forKey: .minSleepEfficiencyThreshold) ?? d.minSleepEfficiencyThreshold
        self.maxAwakeInBedMinutesThreshold = try c.decodeIfPresent(Double.self, forKey: .maxAwakeInBedMinutesThreshold) ?? d.maxAwakeInBedMinutesThreshold
        self.sleepEfficiencyMaxPenalty = try c.decodeIfPresent(Double.self, forKey: .sleepEfficiencyMaxPenalty) ?? d.sleepEfficiencyMaxPenalty
        self.minDeepREMShareThreshold = try c.decodeIfPresent(Double.self, forKey: .minDeepREMShareThreshold) ?? d.minDeepREMShareThreshold
        self.deepREMMaxPenalty = try c.decodeIfPresent(Double.self, forKey: .deepREMMaxPenalty) ?? d.deepREMMaxPenalty
        self.maxAwakeningCountWithoutPenalty = try c.decodeIfPresent(Int.self, forKey: .maxAwakeningCountWithoutPenalty) ?? d.maxAwakeningCountWithoutPenalty
        self.awakeningPenaltyPerExtraCount = try c.decodeIfPresent(Double.self, forKey: .awakeningPenaltyPerExtraCount) ?? d.awakeningPenaltyPerExtraCount
        self.awakeningCountMaxPenalty = try c.decodeIfPresent(Double.self, forKey: .awakeningCountMaxPenalty) ?? d.awakeningCountMaxPenalty
        self.minREMAbsoluteMinutes = try c.decodeIfPresent(Double.self, forKey: .minREMAbsoluteMinutes) ?? d.minREMAbsoluteMinutes
        self.remAbsoluteMaxPenalty = try c.decodeIfPresent(Double.self, forKey: .remAbsoluteMaxPenalty) ?? d.remAbsoluteMaxPenalty
        self.minDeepAbsoluteMinutes = try c.decodeIfPresent(Double.self, forKey: .minDeepAbsoluteMinutes) ?? d.minDeepAbsoluteMinutes
        self.deepAbsoluteMaxPenalty = try c.decodeIfPresent(Double.self, forKey: .deepAbsoluteMaxPenalty) ?? d.deepAbsoluteMaxPenalty
        self.nightRHRElevatedOffsetBPM = try c.decodeIfPresent(Double.self, forKey: .nightRHRElevatedOffsetBPM) ?? d.nightRHRElevatedOffsetBPM
        self.nightRHRMaxPenalty = try c.decodeIfPresent(Double.self, forKey: .nightRHRMaxPenalty) ?? d.nightRHRMaxPenalty
        self.scheduleSensitivityMaxBonus = try c.decodeIfPresent(Double.self, forKey: .scheduleSensitivityMaxBonus) ?? d.scheduleSensitivityMaxBonus
        self.elevatedScoreThreshold = try c.decodeIfPresent(Double.self, forKey: .elevatedScoreThreshold) ?? d.elevatedScoreThreshold
        self.strainedScoreThreshold = try c.decodeIfPresent(Double.self, forKey: .strainedScoreThreshold) ?? d.strainedScoreThreshold
        self.sustainedStrainWindowMinutes = try c.decodeIfPresent(Int.self, forKey: .sustainedStrainWindowMinutes) ?? d.sustainedStrainWindowMinutes
        self.sustainedStrainMinPoints = try c.decodeIfPresent(Int.self, forKey: .sustainedStrainMinPoints) ?? d.sustainedStrainMinPoints
        self.daytimeAlertCooldownMinutes = try c.decodeIfPresent(Int.self, forKey: .daytimeAlertCooldownMinutes) ?? d.daytimeAlertCooldownMinutes
        self.energyCalmDrainPerHour = try c.decodeIfPresent(Double.self, forKey: .energyCalmDrainPerHour) ?? d.energyCalmDrainPerHour
        self.energyElevatedDrainPerHour = try c.decodeIfPresent(Double.self, forKey: .energyElevatedDrainPerHour) ?? d.energyElevatedDrainPerHour
        self.energyStrainedDrainPerHour = try c.decodeIfPresent(Double.self, forKey: .energyStrainedDrainPerHour) ?? d.energyStrainedDrainPerHour
        self.energyNapRecoveryPerHour = try c.decodeIfPresent(Double.self, forKey: .energyNapRecoveryPerHour) ?? d.energyNapRecoveryPerHour
        self.energySingleNapMaxRecovery = try c.decodeIfPresent(Double.self, forKey: .energySingleNapMaxRecovery) ?? d.energySingleNapMaxRecovery
        self.nightmareHRSpikeFromMedianBPM = try c.decodeIfPresent(Double.self, forKey: .nightmareHRSpikeFromMedianBPM) ?? d.nightmareHRSpikeFromMedianBPM
        self.nightmareLocalHRSpikeBPM = try c.decodeIfPresent(Double.self, forKey: .nightmareLocalHRSpikeBPM) ?? d.nightmareLocalHRSpikeBPM
        self.nightmareModerateHRSpikeFromMedianBPM = try c.decodeIfPresent(Double.self, forKey: .nightmareModerateHRSpikeFromMedianBPM) ?? d.nightmareModerateHRSpikeFromMedianBPM
        self.nightmareModerateLocalHRSpikeBPM = try c.decodeIfPresent(Double.self, forKey: .nightmareModerateLocalHRSpikeBPM) ?? d.nightmareModerateLocalHRSpikeBPM
        self.nightmareMaxStepsInWindow = try c.decodeIfPresent(Int.self, forKey: .nightmareMaxStepsInWindow) ?? d.nightmareMaxStepsInWindow
    }
}
