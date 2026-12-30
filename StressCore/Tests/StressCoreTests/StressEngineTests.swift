import Foundation
import Testing
@testable import StressCore

@Suite("StressEngine 核心演算法測試")
struct StressEngineTests {
    private let baseDate = Date(timeIntervalSince1970: 1_765_080_000) // 固定測試基準時間

    private func makeBaseline(engine: StressEngine) -> PersonalBaseline {
        var daytimeSDNN: [SDNNSample] = []
        var daytimeSteps: [StepCountSample] = []
        var nightlyVitals: [NightlyVitalsSample] = []

        for dayOffset in 1...14 {
            let day = baseDate.addingTimeInterval(-Double(dayOffset) * 86_400.0)
            // 每日 3 筆靜止 SDNN（約 45～55 ms）
            for hourOffset in [2.0, 6.0, 10.0] {
                let ts = day.addingTimeInterval(hourOffset * 3600.0)
                let val = 46.0 + Double((dayOffset + Int(hourOffset)) % 8)
                daytimeSDNN.append(SDNNSample(timestamp: ts, sdnnMs: val))
                daytimeSteps.append(StepCountSample(
                    startDate: ts.addingTimeInterval(-900),
                    endDate: ts,
                    steps: 15
                ))
            }

            // 每日 1 筆運動時極低 SDNN（應被 calculateBaseline 過濾）
            let activeTS = day.addingTimeInterval(14.0 * 3600.0)
            daytimeSDNN.append(SDNNSample(timestamp: activeTS, sdnnMs: 18.0))
            daytimeSteps.append(StepCountSample(
                startDate: activeTS.addingTimeInterval(-900),
                endDate: activeTS,
                steps: 650
            ))

            nightlyVitals.append(NightlyVitalsSample(
                date: day,
                sleepDurationHours: 7.5,
                deepAndREMHours: 3.1,
                nightSDNNMs: 56.0,
                restingHeartRateBPM: 60.0,
                wristTemperatureCelsius: 0.0,
                respiratoryRateBrPM: 14.0,
                oxygenSaturation: 0.98
            ))
        }

        return engine.calculateBaseline(
            daytimeSDNN: daytimeSDNN,
            daytimeSteps: daytimeSteps,
            nightlyVitals: nightlyVitals,
            referenceDate: baseDate
        )
    }

    @Test("情境 A：正常平穩日 — 曲線落在個人典型區間帶內且不觸發提醒")
    func scenarioA_calmDay() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)

        #expect(baseline.sdnnRange.median >= 45.0)
        #expect(baseline.restingHeartRateRange.median == 60.0)

        let sdnnSamples = [
            SDNNSample(timestamp: baseDate.addingTimeInterval(3600), sdnnMs: 52.0),
            SDNNSample(timestamp: baseDate.addingTimeInterval(4 * 3600), sdnnMs: 49.0),
        ]
        var heartRates: [HeartRateSample] = []
        var steps: [StepCountSample] = []

        for stepIndex in 0..<24 {
            let ts = baseDate.addingTimeInterval(Double(stepIndex) * 300.0 + 3600.0)
            heartRates.append(HeartRateSample(timestamp: ts, bpm: 62.0 + Double(stepIndex % 3)))
            steps.append(StepCountSample(startDate: ts.addingTimeInterval(-300), endDate: ts, steps: 8))
        }

        let result = engine.evaluateTimeline(
            input: DaytimePhysiologyInput(heartRates: heartRates, sdnnSamples: sdnnSamples, stepSamples: steps),
            baseline: baseline
        )

        #expect(!result.points.isEmpty)
        #expect(result.points.allSatisfy { $0.state == .calm })

        let now = heartRates.last!.timestamp
        let alert = engine.shouldTriggerDaytimeAlert(points: result.points, lastAlertDate: nil, now: now)
        #expect(alert.shouldTrigger == false)
    }

    @Test("情境 B：久坐高壓焦慮 — 2 小時 SDNN 空窗期靠靜止心率偏移與低步數偵測緊繃並觸發提醒")
    func scenarioB_sedentaryHighStressInSDNNGap() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)

        let sdnnSamples = [
            SDNNSample(timestamp: baseDate, sdnnMs: 48.0),
        ]

        var heartRates: [HeartRateSample] = []
        var steps: [StepCountSample] = []

        // 12:00～12:30（距離 SDNN 已超過 3 小時）久坐低步數，但靜止心率飆高至 96～98 bpm（+36～38 bpm，超過新版 +35 bpm 閾值）
        let gapStart = baseDate.addingTimeInterval(3.0 * 3600.0)
        for i in 0..<7 {
            let ts = gapStart.addingTimeInterval(Double(i) * 300.0)
            heartRates.append(HeartRateSample(timestamp: ts, bpm: 96.0 + Double(i % 3)))
            steps.append(StepCountSample(startDate: ts.addingTimeInterval(-300), endDate: ts, steps: 5))
        }

        let result = engine.evaluateTimeline(
            input: DaytimePhysiologyInput(heartRates: heartRates, sdnnSamples: sdnnSamples, stepSamples: steps),
            baseline: baseline
        )

        let lastPoints = result.points.suffix(4)
        #expect(lastPoints.allSatisfy { $0.state == .strained })
        #expect(lastPoints.allSatisfy { $0.isInterpolatedFromHR == true })
        #expect(lastPoints.last!.audit.hrWeight > lastPoints.last!.audit.sdnnWeight)

        let now = heartRates.last!.timestamp
        let alert = engine.shouldTriggerDaytimeAlert(points: result.points, lastAlertDate: nil, now: now)
        #expect(alert.shouldTrigger == true)
        #expect(alert.sustainedMinutes >= 10)
    }

    @Test("情境 C：走路／通勤運動偽影 — 高心率、低 SDNN 且高步數應標記 activeFiltered 並記錄原因")
    func scenarioC_motionArtifactFiltered() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)

        let t0 = baseDate.addingTimeInterval(3600)
        let sdnnSamples = [SDNNSample(timestamp: t0, sdnnMs: 20.0)]
        let heartRates = [
            HeartRateSample(timestamp: t0, bpm: 118.0),
            HeartRateSample(timestamp: t0.addingTimeInterval(300), bpm: 122.0),
        ]
        let steps = [
            StepCountSample(startDate: t0.addingTimeInterval(-600), endDate: t0.addingTimeInterval(300), steps: 450),
        ]

        let result = engine.evaluateTimeline(
            input: DaytimePhysiologyInput(heartRates: heartRates, sdnnSamples: sdnnSamples, stepSamples: steps),
            baseline: baseline
        )

        #expect(result.points.count == 2)
        #expect(result.points.allSatisfy { $0.state == .activeFiltered })
        #expect(result.auditLog.allSatisfy { $0.reason.contains("步數") && $0.reason.contains("過濾") })
    }

    @Test("情境 D：熬夜且夜間手腕溫度／呼吸速率偏高 — 晨間恢復度下降並提高日間靈敏度")
    func scenarioD_poorSleepAndElevatedNightVitals() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)

        let poorNight = NightlyVitalsSample(
            date: baseDate,
            sleepDurationHours: 4.5,
            nightSDNNMs: 36.0,
            restingHeartRateBPM: 67.0,
            wristTemperatureCelsius: 0.75,
            respiratoryRateBrPM: 17.5,
            oxygenSaturation: 0.97
        )

        let readiness = engine.evaluateMorningReadiness(latestNight: poorNight, baseline: baseline)
        #expect(readiness.score < 60.0)
        #expect(readiness.level != .optimal)
        #expect(readiness.sensitivityMultiplier > 1.15)
        #expect(readiness.contributingFactors.count >= 3)

        let t0 = baseDate.addingTimeInterval(5.0 * 3600.0)
        let input = DaytimePhysiologyInput(
            heartRates: [HeartRateSample(timestamp: t0, bpm: 80.0)],
            sdnnSamples: [],
            stepSamples: [StepCountSample(startDate: t0.addingTimeInterval(-300), endDate: t0, steps: 5)]
        )

        let normalResult = engine.evaluateTimeline(input: input, baseline: baseline, readiness: nil)
        let tiredResult = engine.evaluateTimeline(input: input, baseline: baseline, readiness: readiness)

        #expect(tiredResult.points[0].stressScore > normalResult.points[0].stressScore)
    }

    @Test("情境 E：通知冷卻時間驗證與睡前整理文案生成（平穩日 vs. 睡前仍亢奮日）")
    func scenarioE_cooldownAndBedtimeWrapUp() {
        let engine = StressEngine()
        let wrapUp = WrapUpGenerator()
        let baseline = makeBaseline(engine: engine)

        var strainedHR: [HeartRateSample] = []
        var lowSteps: [StepCountSample] = []
        for i in 0..<6 {
            let ts = baseDate.addingTimeInterval(Double(i) * 300.0)
            strainedHR.append(HeartRateSample(timestamp: ts, bpm: 93.0))
            lowSteps.append(StepCountSample(startDate: ts.addingTimeInterval(-300), endDate: ts, steps: 4))
        }
        let strainedResult = engine.evaluateTimeline(
            input: DaytimePhysiologyInput(heartRates: strainedHR, sdnnSamples: [], stepSamples: lowSteps),
            baseline: baseline
        )

        let now = strainedHR.last!.timestamp
        let recentAlert = now.addingTimeInterval(-60.0 * 60.0)
        let blocked = engine.shouldTriggerDaytimeAlert(points: strainedResult.points, lastAlertDate: recentAlert, now: now)
        #expect(blocked.shouldTrigger == false)
        #expect(blocked.reason.contains("冷卻"))

        let oldAlert = now.addingTimeInterval(-200.0 * 60.0)
        let allowed = engine.shouldTriggerDaytimeAlert(points: strainedResult.points, lastAlertDate: oldAlert, now: now)
        #expect(allowed.shouldTrigger == true)

        let alertCopy = wrapUp.generateDaytimeAlertCopy(
            triggerPoint: allowed.triggerPoint,
            sustainedMinutes: allowed.sustainedMinutes
        )
        #expect(!alertCopy.body.isEmpty)

        let bedtime = baseDate.addingTimeInterval(14.0 * 3600.0)
        let calmHR = (0..<12).map { i in
            HeartRateSample(timestamp: bedtime.addingTimeInterval(-Double(11 - i) * 600.0), bpm: 61.0)
        }
        let calmResult = engine.evaluateTimeline(
            input: DaytimePhysiologyInput(heartRates: calmHR, sdnnSamples: [], stepSamples: []),
            baseline: baseline
        )
        let calmSummary = wrapUp.generateBedtimeSummary(points: calmResult.points, bedtimeDate: bedtime)
        #expect(calmSummary.isPreBedtimeCalm == true)
        #expect(calmSummary.summaryText.contains("平穩"))
        #expect(calmSummary.summaryText.split(separator: "。").count <= 3)

        let excitedHR = (0..<12).map { i in
            HeartRateSample(timestamp: bedtime.addingTimeInterval(-Double(11 - i) * 600.0), bpm: 92.0)
        }
        let excitedResult = engine.evaluateTimeline(
            input: DaytimePhysiologyInput(heartRates: excitedHR, sdnnSamples: [], stepSamples: []),
            baseline: baseline
        )
        let excitedSummary = wrapUp.generateBedtimeSummary(points: excitedResult.points, bedtimeDate: bedtime)
        #expect(excitedSummary.isPreBedtimeCalm == false)
        #expect(excitedSummary.summaryText.contains("睡前兩小時"))
        #expect(excitedSummary.summaryText.split(separator: "。").count <= 3)
    }

    @Test("AlgorithmConfig 支援 Codable 序列化與反序列化")
    func configCodableRoundTrip() throws {
        var config = AlgorithmConfig.default
        config.daytimeAlertCooldownMinutes = 120
        config.motionGateMaxSteps = 150

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(AlgorithmConfig.self, from: data)
        #expect(decoded == config)
    }

    @Test("邊界條件 1：無歷史手腕溫度基準時，不應誤扣晨間恢復度")
    func edgeCase_wristTemperatureColdStart() {
        let engine = StressEngine()
        let coldBaseline = PersonalBaseline(
            computedAt: baseDate,
            windowDays: 14,
            sdnnRange: TypicalRange(median: 50, q25: 42, q75: 58, sampleCount: 14),
            restingHeartRateRange: TypicalRange(median: 60, q25: 57, q75: 63, sampleCount: 14),
            nightSDNNRange: TypicalRange(median: 55, q25: 48, q75: 62, sampleCount: 14),
            wristTemperatureRange: nil,
            respiratoryRateRange: TypicalRange(median: 14.0, q25: 13.0, q75: 15.0, sampleCount: 14),
            sleepDurationMedianHours: 7.5
        )

        let night = NightlyVitalsSample(
            date: baseDate,
            sleepDurationHours: 7.5,
            nightSDNNMs: 55.0,
            restingHeartRateBPM: 60.0,
            wristTemperatureCelsius: 36.4,
            respiratoryRateBrPM: 14.0,
            oxygenSaturation: 0.98
        )

        let readiness = engine.evaluateMorningReadiness(latestNight: night, baseline: coldBaseline)
        #expect(readiness.score >= 90.0)
        #expect(readiness.level == .optimal)
        #expect(readiness.contributingFactors.isEmpty)
    }

    @Test("邊界條件 2：時間軸斷層超過 45 分鐘應重置 EMA 平滑狀態")
    func edgeCase_timelineLongGapResetsSmoothing() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)

        let t0 = baseDate
        let tAfterGap = baseDate.addingTimeInterval(60.0 * 60.0)

        let input = DaytimePhysiologyInput(
            heartRates: [
                HeartRateSample(timestamp: t0, bpm: 58.0),
                HeartRateSample(timestamp: tAfterGap, bpm: 96.0),
            ],
            sdnnSamples: [],
            stepSamples: []
        )

        let result = engine.evaluateTimeline(input: input, baseline: baseline)
        #expect(result.points.count == 2)
        #expect(result.points[1].stressScore >= 0.82)
        #expect(result.points[1].state == .strained)
    }

    @Test("校準驗證 1：活動停止後線性衰減冷卻（2 分鐘保留折扣，7 分鐘歸零立即捕捉緊繃）")
    func calibration_postMotionHROffsetDiscount() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)

        let walkTime = baseDate
        // 活動結束 2 分鐘後：冷卻 6 分鐘內線性衰減（10 * (1 - 2/6) ≈ 6.7 bpm 折扣）
        let twoMinLater = baseDate.addingTimeInterval(2.0 * 60.0)
        // 活動結束 7 分鐘後：超過 6 分鐘冷卻窗，折扣歸零，站定高心率（+36 bpm）應立即捕捉為 .strained
        let sevenMinLater = baseDate.addingTimeInterval(7.0 * 60.0)

        let input = DaytimePhysiologyInput(
            heartRates: [
                HeartRateSample(timestamp: walkTime, bpm: 120.0),
                HeartRateSample(timestamp: twoMinLater, bpm: 84.0),   // +24 bpm，扣 ~6.7 bpm 後僅 +17.3 bpm
                HeartRateSample(timestamp: sevenMinLater, bpm: 96.0), // +36 bpm，無折扣
            ],
            sdnnSamples: [],
            stepSamples: [
                StepCountSample(startDate: walkTime.addingTimeInterval(-10.0 * 60.0), endDate: walkTime.addingTimeInterval(-8.0 * 60.0), steps: 180),
                StepCountSample(startDate: twoMinLater.addingTimeInterval(-60), endDate: twoMinLater, steps: 5),
                StepCountSample(startDate: sevenMinLater.addingTimeInterval(-60), endDate: sevenMinLater, steps: 5),
            ]
        )

        let result = engine.evaluateTimeline(input: input, baseline: baseline)
        #expect(result.points.count == 3)
        #expect(result.points[0].state == .activeFiltered)
        #expect(result.points[1].state == .calm)
        #expect(result.points[1].audit.reason.contains("線性衰減折扣"))
        #expect(result.points[2].state == .strained)
        #expect(!result.points[2].audit.reason.contains("線性衰減折扣"))
    }

    @Test("v4.0 校準驗證：10 分鐘 Motion Gate 步數超過 90 步即觸發過濾")
    func v40_motionGate10Min90Steps() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)
        let t = baseDate

        let input = DaytimePhysiologyInput(
            heartRates: [HeartRateSample(timestamp: t, bpm: 108.0)],
            sdnnSamples: [],
            stepSamples: [
                StepCountSample(startDate: t.addingTimeInterval(-9.0 * 60.0), endDate: t, steps: 95)
            ]
        )
        let result = engine.evaluateTimeline(input: input, baseline: baseline)
        #expect(result.points.count == 1)
        #expect(result.points[0].state == .activeFiltered)
    }

    @Test("校準驗證 2：AlgorithmConfig 舊版 JSON 缺新欄位時仍可向後相容解碼")
    func calibration_configBackwardCompatibleDecoding() throws {
        let legacyJSON = """
        {
          "baselineWindowDays": 14,
          "baselineMaxStepsInWindow": 60,
          "sdnnElevatedIQRDeviation": 0.75,
          "sdnnStrainedIQRDeviation": 1.5,
          "minimumSDNNScaleMs": 6.0,
          "rhrElevatedOffsetBPM": 18.0,
          "rhrStrainedOffsetBPM": 30.0,
          "motionGateWindowMinutes": 15,
          "motionGateMaxSteps": 120,
          "sdnnFreshWindowMinutes": 30.0,
          "sdnnMaxAnchorWindowMinutes": 240.0,
          "sdnnBaseWeightWhenFresh": 0.7,
          "timelineSmoothingAlpha": 0.7,
          "targetSleepHours": 7.0,
          "sleepDeficitSensitivityWeight": 0.15,
          "wristTempDeviationThresholdC": 0.4,
          "wristTempSensitivityWeight": 0.15,
          "respiratoryRateDeviationThreshold": 1.5,
          "respiratoryRateSensitivityWeight": 0.12,
          "nightSDNNDropSensitivityWeight": 0.12,
          "oxygenSaturationLowThreshold": 0.95,
          "oxygenSaturationSensitivityWeight": 0.1,
          "maxSensitivityMultiplier": 1.5,
          "elevatedScoreThreshold": 0.45,
          "strainedScoreThreshold": 0.7,
          "sustainedStrainWindowMinutes": 20,
          "sustainedStrainMinPoints": 3,
          "daytimeAlertCooldownMinutes": 180
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AlgorithmConfig.self, from: legacyJSON)
        #expect(decoded.postMotionCooldownMinutes == 6)
        #expect(decoded.postMotionHROffsetDiscountBPM == 10.0)
        #expect(decoded.rhrElevatedOffsetBPM == 18.0)
        #expect(decoded.rhrStrainedOffsetBPM == 30.0)
    }

    @Test("校準驗證 3：運動期間採樣到的低 SDNN 不會在停下後被當作靜止錨點")
    func calibration_motionSDNNNotUsedAsRestingAnchor() {
        let engine = StressEngine(config: .default)
        let baseline = makeBaseline(engine: engine)
        let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

        // 0 分鐘：走路運動，步數 180 步，採樣到極低 SDNN 8 ms
        // 16 分鐘：已停下休息（超過 15 分鐘冷卻窗），步數 0 步，心率 62 bpm（接近 RHR）
        let input = DaytimePhysiologyInput(
            heartRates: [
                HeartRateSample(timestamp: baseTime, bpm: 125.0),
                HeartRateSample(timestamp: baseTime.addingTimeInterval(16 * 60), bpm: 62.0)
            ],
            sdnnSamples: [
                SDNNSample(timestamp: baseTime, sdnnMs: 8.0)
            ],
            stepSamples: [
                StepCountSample(
                    startDate: baseTime.addingTimeInterval(-60),
                    endDate: baseTime,
                    steps: 180
                )
            ]
        )

        let result = engine.evaluateTimeline(input: input, baseline: baseline)
        #expect(result.points.count == 2)
        #expect(result.points[0].state == .activeFiltered)

        // 停下後不應繼承運動時的 8 ms SDNN 錨點，應維持心率偏移推算且為 .calm
        let restingPoint = result.points[1]
        #expect(restingPoint.state == .calm)
        #expect(restingPoint.audit.sdnnWeight == 0.0)
        #expect(restingPoint.audit.sdnnMs == nil)
    }

    @Test("v3 升級驗證 1：熬夜至 02:30 並賴床至 11:15（即使睡滿 7.5 小時且生命徵象正常）應扣分至 60～72 分（一般）")
    func v3_lateBedtimeAndOversleepPenalty() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: baseDate)

        let sleepStart = calendar.date(bySettingHour: 2, minute: 30, second: 0, of: today)!
        let wakeTime = calendar.date(bySettingHour: 11, minute: 15, second: 0, of: today)!

        let lateNight = NightlyVitalsSample(
            date: today,
            sleepDurationHours: 7.5,
            deepAndREMHours: 3.1,
            nightSDNNMs: 56.0,
            restingHeartRateBPM: 60.0,
            wristTemperatureCelsius: 0.0,
            respiratoryRateBrPM: 14.0,
            oxygenSaturation: 0.98,
            sleepStartDate: sleepStart,
            wakeDate: wakeTime,
            awakeDurationHours: 1.25,
            inBedDurationHours: 8.75
        )

        let readiness = engine.evaluateMorningReadiness(latestNight: lateNight, baseline: baseline)
        #expect(readiness.score >= 50.0 && readiness.score <= 72.0)
        #expect(readiness.level == .moderate)
        #expect(readiness.sensitivityMultiplier <= 1.081)
        #expect(readiness.contributingFactors.contains { $0.contains("02:30") })
        #expect(readiness.contributingFactors.contains { $0.contains("11:15") })
        #expect(readiness.contributingFactors.contains { $0.contains("賴床") || $0.contains("睡眠效率") })
    }

    @Test("v3 升級驗證 2：規律作息（23:45～07:15）＋正常生命徵象應維持 90+ 高分")
    func v3_regularScheduleHighScore() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: baseDate)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!

        let sleepStart = calendar.date(bySettingHour: 23, minute: 45, second: 0, of: yesterday)!
        let wakeTime = calendar.date(bySettingHour: 7, minute: 15, second: 0, of: today)!

        let healthyNight = NightlyVitalsSample(
            date: today,
            sleepDurationHours: 7.3,
            deepAndREMHours: 3.2,
            nightSDNNMs: 58.0,
            restingHeartRateBPM: 60.0,
            wristTemperatureCelsius: 0.0,
            respiratoryRateBrPM: 14.0,
            oxygenSaturation: 0.98,
            sleepStartDate: sleepStart,
            wakeDate: wakeTime,
            awakeDurationHours: 0.2,
            inBedDurationHours: 7.5
        )

        let readiness = engine.evaluateMorningReadiness(latestNight: healthyNight, baseline: baseline)
        #expect(readiness.score >= 90.0)
        #expect(readiness.level == .optimal)
        #expect(readiness.contributingFactors.isEmpty)
    }

    @Test("v3 升級驗證 3：全日壓力評分必須排除睡眠期（wakeDate 之前）與 .activeFiltered 偽影")
    func v3_dailyStressScoreExcludesSleepAndMotion() {
        let engine = StressEngine()
        let wrapUp = WrapUpGenerator()
        let baseline = makeBaseline(engine: engine)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: baseDate)

        let wakeTime = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: today)!
        let readiness = MorningReadiness(
            date: today,
            score: 88.0,
            level: .optimal,
            sensitivityMultiplier: 1.0,
            contributingFactors: [],
            sleepDurationHours: 7.5,
            sleepStartDate: calendar.date(bySettingHour: 0, minute: 15, second: 0, of: today),
            wakeDate: wakeTime
        )

        var heartRates: [HeartRateSample] = []
        var steps: [StepCountSample] = []

        // 06:00～07:15 睡眠期間假設出現高心率干擾（應因早於 wakeDate 而被排除）
        let sleepSampleStart = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: today)!
        for i in 0..<6 {
            let ts = sleepSampleStart.addingTimeInterval(Double(i) * 900.0)
            heartRates.append(HeartRateSample(timestamp: ts, bpm: 98.0))
            steps.append(StepCountSample(startDate: ts.addingTimeInterval(-300), endDate: ts, steps: 0))
        }

        // 09:00～10:15 運動偽影（高步數，應被過濾為 .activeFiltered）
        let motionSampleStart = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: today)!
        for i in 0..<6 {
            let ts = motionSampleStart.addingTimeInterval(Double(i) * 900.0)
            heartRates.append(HeartRateSample(timestamp: ts, bpm: 130.0))
            steps.append(StepCountSample(startDate: ts.addingTimeInterval(-300), endDate: ts, steps: 500))
        }

        // 13:00～21:00 清醒靜止平穩（心率 61 bpm）
        for i in 0..<16 {
            let ts = calendar.date(bySettingHour: 13, minute: 0, second: 0, of: today)!.addingTimeInterval(Double(i) * 1800.0)
            heartRates.append(HeartRateSample(timestamp: ts, bpm: 61.0))
            steps.append(StepCountSample(startDate: ts.addingTimeInterval(-300), endDate: ts, steps: 8))
        }

        let result = engine.evaluateTimeline(
            input: DaytimePhysiologyInput(heartRates: heartRates, sdnnSamples: [], stepSamples: steps),
            baseline: baseline,
            readiness: readiness
        )

        let bedtime = calendar.date(bySettingHour: 23, minute: 30, second: 0, of: today)!
        let summary = wrapUp.generateBedtimeSummary(points: result.points, bedtimeDate: bedtime, readiness: readiness)

        #expect(summary.dailyStressScore >= 75)
        #expect(summary.dailyStressGrade == "平穩")
        #expect(summary.totalStrainedMinutes == 0)
    }

    @Test("v3 升級驗證 4：晨間通知文案與 23:30 睡前總結文案生成")
    func v3_morningAndBedtimeCopyGeneration() {
        let engine = StressEngine()
        let wrapUp = WrapUpGenerator()
        let baseline = makeBaseline(engine: engine)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: baseDate)

        let readiness = MorningReadiness(
            date: today,
            score: 68.0,
            level: .moderate,
            sensitivityMultiplier: 1.05,
            contributingFactors: ["入睡時間過晚（02:30），影響晝夜節律修復"],
            sleepDurationHours: 7.5,
            sleepStartDate: calendar.date(bySettingHour: 2, minute: 30, second: 0, of: today),
            wakeDate: calendar.date(bySettingHour: 11, minute: 15, second: 0, of: today)
        )

        let morningCopy = wrapUp.generateMorningReadinessCopy(readiness: readiness)
        #expect(morningCopy.title == "晨間恢復度：68 分（一般）")
        #expect(morningCopy.body.contains("7.5 小時"))
        #expect(morningCopy.body.contains("02:30～11:15"))
        #expect(morningCopy.body.contains("入睡時間過晚"))
        #expect(morningCopy.body.split(separator: "。").count <= 2)

        // 23:30 睡前總結文案（含白天下半場高壓高峰 + 睡前回穩）
        var hrs: [HeartRateSample] = []
        let steps: [StepCountSample] = []
        for i in 0..<8 {
            let ts = calendar.date(bySettingHour: 14, minute: 0, second: 0, of: today)!.addingTimeInterval(Double(i) * 300.0)
            hrs.append(HeartRateSample(timestamp: ts, bpm: 96.0))
        }
        for i in 0..<6 {
            let ts = calendar.date(bySettingHour: 22, minute: 0, second: 0, of: today)!.addingTimeInterval(Double(i) * 600.0)
            hrs.append(HeartRateSample(timestamp: ts, bpm: 61.0))
        }
        let timeline = engine.evaluateTimeline(
            input: DaytimePhysiologyInput(heartRates: hrs, sdnnSamples: [], stepSamples: steps),
            baseline: baseline,
            readiness: readiness
        )
        let bedtime = calendar.date(bySettingHour: 23, minute: 30, second: 0, of: today)!
        let summary = wrapUp.generateBedtimeSummary(points: timeline.points, bedtimeDate: bedtime, readiness: readiness)

        #expect(summary.peakStressScore >= 70)
        #expect(summary.peakStressTime != nil)
        #expect(summary.isPreBedtimeCalm == true)
        #expect(summary.summaryText.contains("高峰"))
        #expect(summary.summaryText.split(separator: "。").count <= 3)
    }

    @Test("v3.1 午睡隔離測試：00:00～07:30 主睡眠 + 12:30～13:00 午睡，不誤扣晚起分且上午壓力樣本計入全日評分")
    func v31_napIsolationPreservesWakeDateAndMorningStress() {
        let engine = StressEngine()
        let wrapUp = WrapUpGenerator()
        let baseline = makeBaseline(engine: engine)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: baseDate)

        let mainStart = calendar.date(bySettingHour: 0, minute: 0, second: 0, of: today)!
        let mainEnd = calendar.date(bySettingHour: 7, minute: 30, second: 0, of: today)!
        let napStart = calendar.date(bySettingHour: 12, minute: 30, second: 0, of: today)!
        let napEnd = calendar.date(bySettingHour: 13, minute: 0, second: 0, of: today)!

        let segments = [
            SleepSegment(startDate: mainStart, endDate: mainEnd, isDeepOrREM: true),
            SleepSegment(startDate: napStart, endDate: napEnd, isDeepOrREM: false)
        ]

        let episode = StressEngine.selectPrimarySleepEpisode(asleepSegments: segments, gapThresholdHours: 2.0)
        #expect(episode != nil)
        #expect(episode?.primaryStart == mainStart)
        #expect(episode?.primaryEnd == mainEnd)
        #expect(episode?.segments.count == 1)

        let night = NightlyVitalsSample(
            date: today,
            sleepDurationHours: (episode?.totalAsleepSeconds ?? 0) / 3600.0,
            deepAndREMHours: 3.1,
            nightSDNNMs: 56.0,
            restingHeartRateBPM: 60.0,
            wristTemperatureCelsius: 0.0,
            respiratoryRateBrPM: 14.0,
            oxygenSaturation: 0.98,
            sleepStartDate: episode?.primaryStart,
            wakeDate: episode?.primaryEnd,
            awakeDurationHours: 0.0,
            inBedDurationHours: 7.5
        )

        let readiness = engine.evaluateMorningReadiness(latestNight: night, baseline: baseline)
        #expect(readiness.score >= 90.0)
        #expect(!readiness.contributingFactors.contains { $0.contains("起床時間過晚") })

        // 上午 08:00～12:00 出現高壓緊繃，不應被午睡拉後的 wakeDate 排除
        var hrs: [HeartRateSample] = []
        let morningStart = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: today)!
        for i in 0..<12 {
            hrs.append(HeartRateSample(timestamp: morningStart.addingTimeInterval(Double(i) * 1200.0), bpm: 96.0))
        }
        let timeline = engine.evaluateTimeline(
            input: DaytimePhysiologyInput(heartRates: hrs, sdnnSamples: [], stepSamples: []),
            baseline: baseline,
            readiness: readiness
        )
        let bedtime = calendar.date(bySettingHour: 23, minute: 30, second: 0, of: today)!
        let summary = wrapUp.generateBedtimeSummary(points: timeline.points, bedtimeDate: bedtime, readiness: readiness)

        #expect(summary.dailyStressScore < 40)
        #expect(summary.dailyStressGrade == "高壓負荷")
        #expect(summary.totalStrainedMinutes > 0)
    }

    @Test("v3.1 半夜短醒不拆段測試：01:00～04:00 與 04:30～08:30（間隔 30 分鐘）應合併於同一主睡眠段")
    func v31_briefAwakeDoesNotSplitPrimarySleep() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: baseDate)

        let seg1Start = calendar.date(bySettingHour: 1, minute: 0, second: 0, of: today)!
        let seg1End = calendar.date(bySettingHour: 4, minute: 0, second: 0, of: today)!
        let seg2Start = calendar.date(bySettingHour: 4, minute: 30, second: 0, of: today)!
        let seg2End = calendar.date(bySettingHour: 8, minute: 30, second: 0, of: today)!

        let episode = StressEngine.selectPrimarySleepEpisode(
            asleepSegments: [
                SleepSegment(startDate: seg1Start, endDate: seg1End, isDeepOrREM: true),
                SleepSegment(startDate: seg2Start, endDate: seg2End, isDeepOrREM: false)
            ],
            gapThresholdHours: 2.0
        )

        #expect(episode != nil)
        #expect(episode?.primaryStart == seg1Start)
        #expect(episode?.primaryEnd == seg2End)
        #expect(episode?.segments.count == 2)
        #expect(abs((episode?.totalAsleepSeconds ?? 0) - 7.0 * 3600.0) < 1.0)
        #expect(abs((episode?.deepAndREMSeconds ?? 0) - 3.0 * 3600.0) < 1.0)
    }

    @Test("v3.2 校準驗證：正常清醒靜坐日（曲線 0.25～0.38 偶有短暫偏高）得分應 >= 75（平穩）")
    func v32_normalSedentaryDayWith30PercentExemptionIsCalm() {
        let wrapUp = WrapUpGenerator()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: baseDate)
        let morningStart = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: today)!
        let bedtime = calendar.date(bySettingHour: 23, minute: 30, second: 0, of: today)!

        func makePoint(offsetMinutes: Int, score: Double, state: StressState) -> TimelinePoint {
            let ts = morningStart.addingTimeInterval(Double(offsetMinutes) * 60.0)
            let audit = DecisionAuditEntry(
                timestamp: ts,
                heartRateBPM: 72.0,
                sdnnMs: 48.0,
                sdnnAgeMinutes: 20.0,
                stepsInWindow: 15,
                sdnnWeight: 0.7,
                hrWeight: 0.3,
                rawStressScore: score,
                adjustedStressScore: score,
                state: state,
                reason: "校準測試點"
            )
            return TimelinePoint(
                timestamp: ts,
                stressScore: score,
                state: state,
                isInterpolatedFromHR: false,
                audit: audit
            )
        }

        var points: [TimelinePoint] = []
        // 模擬 12 小時清醒靜坐：多數落在 0.25～0.38（.calm），偶有 2 段短暫 0.48（.elevated）
        for i in 0..<48 {
            let score: Double
            let state: StressState
            if i == 14 || i == 15 || i == 30 {
                score = 0.48
                state = .elevated
            } else {
                score = 0.25 + Double(i % 4) * 0.04 // 0.25, 0.29, 0.33, 0.37
                state = .calm
            }
            points.append(makePoint(offsetMinutes: i * 15, score: score, state: state))
        }

        let summary = wrapUp.generateBedtimeSummary(points: points, bedtimeDate: bedtime)
        #expect(summary.dailyStressScore >= 75)
        #expect(summary.dailyStressGrade == "平穩")
        #expect(summary.hasSufficientDailyData == true)
    }

    @Test("v3.3 結算鎖定與最低時長防呆：23:30 後點位不影響評分，未滿 60 分鐘標記數據不足")
    func v33_bedtimeCutoffAndMinimumDurationGuard() {
        let wrapUp = WrapUpGenerator()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: baseDate)
        let morningStart = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: today)!
        let bedtime = calendar.date(bySettingHour: 23, minute: 30, second: 0, of: today)!

        func makePoint(at date: Date, score: Double, state: StressState) -> TimelinePoint {
            let audit = DecisionAuditEntry(
                timestamp: date,
                heartRateBPM: 65.0,
                sdnnMs: 50.0,
                sdnnAgeMinutes: 15.0,
                stepsInWindow: 10,
                sdnnWeight: 0.7,
                hrWeight: 0.3,
                rawStressScore: score,
                adjustedStressScore: score,
                state: state,
                reason: "結算測試點"
            )
            return TimelinePoint(
                timestamp: date,
                stressScore: score,
                state: state,
                isInterpolatedFromHR: false,
                audit: audit
            )
        }

        // 1. 僅 18 分鐘樣本（4 個點，間隔 5 分鐘：0, 5, 10, 15 分，最後一點 +5 分 = 20 分鐘 < 60 分鐘）
        let shortPoints = (0..<4).map { i in
            makePoint(at: morningStart.addingTimeInterval(Double(i) * 300.0), score: 0.20, state: .calm)
        }
        let shortSummary = wrapUp.generateBedtimeSummary(points: shortPoints, bedtimeDate: bedtime)
        #expect(shortSummary.hasSufficientDailyData == false)

        // 2. 白天滿 2 小時平穩（0.20），但 23:40 與 23:50（晚於 23:30）出現極端緊繃 0.95
        var fullPoints = (0..<12).map { i in
            makePoint(at: morningStart.addingTimeInterval(Double(i) * 600.0), score: 0.20, state: .calm)
        }
        let baselineSummary = wrapUp.generateBedtimeSummary(points: fullPoints, bedtimeDate: bedtime)
        #expect(baselineSummary.hasSufficientDailyData == true)
        #expect(baselineSummary.dailyStressScore == 100)

        let afterBed1 = calendar.date(bySettingHour: 23, minute: 40, second: 0, of: today)!
        let afterBed2 = calendar.date(bySettingHour: 23, minute: 50, second: 0, of: today)!
        fullPoints.append(makePoint(at: afterBed1, score: 0.95, state: .strained))
        fullPoints.append(makePoint(at: afterBed2, score: 0.95, state: .strained))

        let lockedSummary = wrapUp.generateBedtimeSummary(points: fullPoints, bedtimeDate: bedtime)
        #expect(lockedSummary.dailyStressScore == baselineSummary.dailyStressScore)
        #expect(lockedSummary.peakStressScore == baselineSummary.peakStressScore)
    }

    @Test("v3.1 夜間靜臥敏感度：02:00 步數 0 且 RHR +15 bpm 應判為 .elevated，白天 14:00 同條件維持 .calm")
    func v31_nocturnalRestSensitivityVsDaytime() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine) // RHR median == 60.0
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: baseDate)

        let nightTS = calendar.date(bySettingHour: 2, minute: 0, second: 0, of: today)!
        let dayTS = calendar.date(bySettingHour: 14, minute: 0, second: 0, of: today)!

        // 02:00 靜臥 RHR +15 bpm（75 bpm）
        let nightResult = engine.evaluateTimeline(
            input: DaytimePhysiologyInput(
                heartRates: [HeartRateSample(timestamp: nightTS, bpm: 75.0)],
                sdnnSamples: [],
                stepSamples: []
            ),
            baseline: baseline
        )
        #expect(nightResult.points.count == 1)
        #expect(nightResult.points[0].state == .elevated)
        #expect(nightResult.points[0].audit.reason.contains("夜間靜臥基準"))

        // 14:00 靜坐 RHR +15 bpm（75 bpm）
        let dayResult = engine.evaluateTimeline(
            input: DaytimePhysiologyInput(
                heartRates: [HeartRateSample(timestamp: dayTS, bpm: 75.0)],
                sdnnSamples: [],
                stepSamples: []
            ),
            baseline: baseline
        )
        #expect(dayResult.points.count == 1)
        #expect(dayResult.points[0].state == .calm)
    }

    @Test("v3.1 NightlyVitalsSample 舊版 JSON 缺睡眠分期欄位時可向後相容解碼")
    func v31_nightlyVitalsBackwardCompatibleDecoding() throws {
        let legacyJSON = """
        {
          "date": "2026-12-08T00:00:00Z",
          "sleepDurationHours": 7.2,
          "restingHeartRateBPM": 60.0
        }
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(NightlyVitalsSample.self, from: legacyJSON)
        #expect(decoded.sleepDurationHours == 7.2)
        #expect(decoded.sleepStageSegments.isEmpty)
        #expect(decoded.remDurationHours == nil)
        #expect(decoded.coreDurationHours == nil)
        #expect(decoded.deepDurationHours == nil)
    }

    private func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return Calendar.current.date(from: comps) ?? Date()
    }

    @Test("v3.4 DailyAnalysisPromptBuilder 完整資料匯出與無 Optional 字樣驗證")
    func v34_dailyAnalysisPromptFullData() {
        let baseDate = makeDate(year: 2026, month: 12, day: 9, hour: 15, minute: 0)
        let sleepStart = makeDate(year: 2026, month: 12, day: 9, hour: 0, minute: 15)
        let wake = makeDate(year: 2026, month: 12, day: 9, hour: 7, minute: 30)

        let baseline = PersonalBaseline(
            computedAt: baseDate,
            windowDays: 14,
            sdnnRange: TypicalRange(median: 52, q25: 44, q75: 62, sampleCount: 18),
            restingHeartRateRange: TypicalRange(median: 60, q25: 57, q75: 63, sampleCount: 14),
            nightSDNNRange: TypicalRange(median: 64, q25: 55, q75: 74, sampleCount: 14),
            wristTemperatureRange: TypicalRange(median: 36.4, q25: 36.2, q75: 36.6, sampleCount: 14),
            respiratoryRateRange: TypicalRange(median: 14.5, q25: 13.8, q75: 15.2, sampleCount: 14),
            sleepDurationMedianHours: 7.4
        )

        let night = NightlyVitalsSample(
            date: baseDate,
            sleepDurationHours: 7.25,
            deepAndREMHours: 3.0,
            nightSDNNMs: 68,
            restingHeartRateBPM: 59,
            wristTemperatureCelsius: 36.52,
            respiratoryRateBrPM: 14.6,
            oxygenSaturation: 0.98,
            sleepStartDate: sleepStart,
            wakeDate: wake,
            awakeDurationHours: 0.25,
            inBedDurationHours: 7.5,
            sleepStageSegments: [
                SleepStageInterval(startDate: sleepStart, endDate: makeDate(year: 2026, month: 12, day: 9, hour: 2, minute: 0), stage: .core),
                SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 9, hour: 2, minute: 0), endDate: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 30), stage: .deep),
                SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 30), endDate: makeDate(year: 2026, month: 12, day: 9, hour: 5, minute: 0), stage: .rem)
            ],
            remDurationHours: 1.5,
            coreDurationHours: 4.25,
            deepDurationHours: 1.5
        )

        let readiness = MorningReadiness(
            date: baseDate,
            score: 88,
            level: .optimal,
            sensitivityMultiplier: 1.0,
            contributingFactors: [],
            sleepDurationHours: 7.25,
            sleepStartDate: sleepStart,
            wakeDate: wake
        )

        let timeline = [
            TimelinePoint(
                timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 9, minute: 0),
                stressScore: 0.25,
                state: .calm,
                isInterpolatedFromHR: false,
                audit: DecisionAuditEntry(
                    timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 9, minute: 0),
                    heartRateBPM: 64,
                    sdnnMs: 54,
                    sdnnAgeMinutes: 10,
                    stepsInWindow: 5,
                    sdnnWeight: 0.7,
                    hrWeight: 0.3,
                    rawStressScore: 0.25,
                    adjustedStressScore: 0.25,
                    state: .calm,
                    reason: "平穩"
                )
            ),
            TimelinePoint(
                timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 12, minute: 30),
                stressScore: 0.82,
                state: .strained,
                isInterpolatedFromHR: true,
                audit: DecisionAuditEntry(
                    timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 12, minute: 30),
                    heartRateBPM: 96,
                    sdnnMs: nil,
                    sdnnAgeMinutes: nil,
                    stepsInWindow: 12,
                    sdnnWeight: 0.0,
                    hrWeight: 1.0,
                    rawStressScore: 0.82,
                    adjustedStressScore: 0.82,
                    state: .strained,
                    reason: "靜止心率偏高"
                )
            )
        ]

        let sdnnSamples = [
            SDNNSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 9, minute: 0), sdnnMs: 54)
        ]

        let summary = BedtimeSummary(
            totalStrainedMinutes: 30,
            totalElevatedMinutes: 15,
            activeFilteredMinutes: 20,
            isPreBedtimeCalm: true,
            summaryText: "今日整體穩定",
            dailyStressScore: 84,
            dailyStressGrade: "平穩",
            peakStressScore: 82,
            peakStressTime: makeDate(year: 2026, month: 12, day: 9, hour: 12, minute: 30),
            hasSufficientDailyData: true
        )

        let prompt = DailyAnalysisPromptBuilder.buildDailyPrompt(
            date: baseDate,
            baseline: baseline,
            latestNight: night,
            readiness: readiness,
            timeline: timeline,
            sdnnSamples: sdnnSamples,
            bedtimeSummary: summary,
            isDailyScoreSettled: true,
            bedtimeHour: 23,
            bedtimeMinute: 30
        )

        #expect(prompt.contains("14 天個人基準線"))
        #expect(prompt.contains("靜息心率（RHR）：中位數 60 bpm"))
        #expect(prompt.contains("快速動眼"))
        #expect(prompt.contains("深層"))
        #expect(prompt.contains("12:30–12:30｜最高 82%"))
        #expect(prompt.contains("09:00 (54 ms)"))
        #expect(prompt.contains("84 分（平穩）"))
        #expect(!prompt.contains("Optional("))
    }

    @Test("v3.4 DailyAnalysisPromptBuilder 空資料與未結算情境安全輸出")
    func v34_dailyAnalysisPromptEmptyAndUnsettled() {
        let baseDate = makeDate(year: 2026, month: 12, day: 9, hour: 14, minute: 0)
        let prompt = DailyAnalysisPromptBuilder.buildDailyPrompt(
            date: baseDate,
            baseline: nil,
            latestNight: nil,
            readiness: nil,
            timeline: [],
            sdnnSamples: [],
            bedtimeSummary: nil,
            isDailyScoreSettled: false,
            bedtimeHour: 23,
            bedtimeMinute: 30
        )

        #expect(prompt.contains("尚未結算（將於 23:30 統一結算）"))
        #expect(prompt.contains("暫無資料"))
        #expect(prompt.contains("> 我今天想額外補充的體感或事件："))
        #expect(!prompt.contains("Optional("))
    }

    // MARK: - v4.1 能量血量與疑似惡夢／REM 驚醒測試

    @Test("v4.1 能量血量：起床初始血量隨晨間恢復度等比例縮放")
    func energy_startingHPScalesWithReadiness() {
        let engine = EnergyBatteryEngine()
        let wake = makeDate(year: 2026, month: 12, day: 9, hour: 7, minute: 30)

        let goodReadiness = MorningReadiness(
            date: wake,
            score: 92,
            level: .optimal,
            sensitivityMultiplier: 1.0,
            contributingFactors: [],
            sleepDurationHours: 7.5,
            sleepStartDate: makeDate(year: 2026, month: 12, day: 9, hour: 0, minute: 0),
            wakeDate: wake
        )
        let poorReadiness = MorningReadiness(
            date: wake,
            score: 44,
            level: .compromised,
            sensitivityMultiplier: 1.3,
            contributingFactors: ["睡眠不足"],
            sleepDurationHours: 4.8,
            sleepStartDate: makeDate(year: 2026, month: 12, day: 9, hour: 2, minute: 40),
            wakeDate: wake
        )

        let goodSummary = engine.evaluateDailyEnergy(timeline: [], readiness: goodReadiness, baseline: nil)
        let poorSummary = engine.evaluateDailyEnergy(timeline: [], readiness: poorReadiness, baseline: nil)
        let defaultSummary = engine.evaluateDailyEnergy(timeline: [], readiness: nil, baseline: nil)

        #expect(goodSummary.usedDefaultStartHP == false)
        #expect(abs(goodSummary.wakeStartHP - 95.2) < 0.01)
        #expect(poorSummary.usedDefaultStartHP == false)
        #expect(abs(poorSummary.wakeStartHP - 66.4) < 0.01)
        #expect(goodSummary.wakeStartHP > poorSummary.wakeStartHP)
        #expect(defaultSummary.usedDefaultStartHP == true)
        #expect(defaultSummary.wakeStartHP == 82.0)
    }

    @Test("v4.1 能量血量：緊繃高速掉血、活動依心率掉血、30 分鐘午睡回血且不超過上限")
    func energy_drainAndNapRecovery() {
        let engine = EnergyBatteryEngine()
        let baseline = PersonalBaseline(
            computedAt: makeDate(year: 2026, month: 12, day: 9, hour: 7, minute: 0),
            windowDays: 14,
            sdnnRange: TypicalRange(median: 50, q25: 42, q75: 60, sampleCount: 20),
            restingHeartRateRange: TypicalRange(median: 60, q25: 57, q75: 63, sampleCount: 14)
        )
        let wake = makeDate(year: 2026, month: 12, day: 9, hour: 7, minute: 30)
        let readiness = MorningReadiness(
            date: wake,
            score: 80,
            level: .optimal,
            sensitivityMultiplier: 1.0,
            contributingFactors: [],
            sleepDurationHours: 7.5,
            sleepStartDate: makeDate(year: 2026, month: 12, day: 9, hour: 0, minute: 0),
            wakeDate: wake
        )

        func makePt(hour: Int, minute: Int, state: StressState, score: Double, hr: Double) -> TimelinePoint {
            let ts = makeDate(year: 2026, month: 12, day: 9, hour: hour, minute: minute)
            return TimelinePoint(
                timestamp: ts,
                stressScore: score,
                state: state,
                isInterpolatedFromHR: true,
                audit: DecisionAuditEntry(
                    timestamp: ts,
                    heartRateBPM: hr,
                    sdnnMs: nil,
                    sdnnAgeMinutes: nil,
                    stepsInWindow: state == .activeFiltered ? 200 : 10,
                    sdnnWeight: 0,
                    hrWeight: 1,
                    rawStressScore: score,
                    adjustedStressScore: score,
                    state: state,
                    reason: "測試"
                )
            )
        }

        // 08:00 ～ 09:00 緊繃掉血；09:15 ～ 10:00 運動掉血；12:30 ～ 13:00 午睡 30 分鐘回血
        let timeline = [
            makePt(hour: 8, minute: 0, state: .strained, score: 0.85, hr: 95),
            makePt(hour: 8, minute: 15, state: .strained, score: 0.85, hr: 95),
            makePt(hour: 8, minute: 30, state: .strained, score: 0.85, hr: 95),
            makePt(hour: 8, minute: 45, state: .strained, score: 0.85, hr: 95),
            makePt(hour: 9, minute: 0, state: .strained, score: 0.85, hr: 95),
            makePt(hour: 9, minute: 15, state: .activeFiltered, score: 0.20, hr: 130),
            makePt(hour: 9, minute: 30, state: .activeFiltered, score: 0.20, hr: 130),
            makePt(hour: 9, minute: 45, state: .activeFiltered, score: 0.20, hr: 130),
            makePt(hour: 10, minute: 0, state: .activeFiltered, score: 0.20, hr: 130),
            makePt(hour: 13, minute: 30, state: .calm, score: 0.25, hr: 66)
        ]

        let nap = NapInterval(
            startDate: makeDate(year: 2026, month: 12, day: 9, hour: 12, minute: 30),
            endDate: makeDate(year: 2026, month: 12, day: 9, hour: 13, minute: 0),
            durationMinutes: 30
        )

        let summary = engine.evaluateDailyEnergy(
            timeline: timeline,
            readiness: readiness,
            baseline: baseline,
            napIntervals: [nap]
        )

        #expect(summary.totalStressDrain > 5.0)
        #expect(summary.totalActivityDrain > 5.0)
        #expect(summary.totalRecoveryGain >= 6.9 && summary.totalRecoveryGain <= 20.0)
        #expect(summary.points.contains { $0.phase == .napRecovery })
        #expect(summary.points.contains { $0.phase == .strainedDrain })
        #expect(summary.points.contains { $0.phase == .activityDrain })
    }

    @Test("v4.2 能量血量校準：輕鬆日常免扣、一般走路低耗損與全天典型作息傍晚維持 40%–70%")
    func energy_v42_lightDayNoDrainAndFullDayEndurance() {
        let engine = EnergyBatteryEngine()
        let baseline = PersonalBaseline(
            computedAt: makeDate(year: 2026, month: 12, day: 9, hour: 7, minute: 0),
            windowDays: 14,
            sdnnRange: TypicalRange(median: 50, q25: 42, q75: 60, sampleCount: 20),
            restingHeartRateRange: TypicalRange(median: 60, q25: 57, q75: 63, sampleCount: 14)
        )
        let wake = makeDate(year: 2026, month: 12, day: 9, hour: 7, minute: 30)
        let readiness = MorningReadiness(
            date: wake,
            score: 82,
            level: .optimal,
            sensitivityMultiplier: 1.0,
            contributingFactors: [],
            sleepDurationHours: 7.5,
            sleepStartDate: makeDate(year: 2026, month: 12, day: 9, hour: 0, minute: 0),
            wakeDate: wake
        )

        func makePt(at ts: Date, state: StressState, score: Double, hr: Double, steps: Int = 10) -> TimelinePoint {
            TimelinePoint(
                timestamp: ts,
                stressScore: score,
                state: state,
                isInterpolatedFromHR: true,
                audit: DecisionAuditEntry(
                    timestamp: ts,
                    heartRateBPM: hr,
                    sdnnMs: nil,
                    sdnnAgeMinutes: nil,
                    stepsInWindow: steps,
                    sdnnWeight: 0,
                    hrWeight: 1,
                    rawStressScore: score,
                    adjustedStressScore: score,
                    state: state,
                    reason: "v4.2 測試"
                )
            )
        }

        // 1. 驗證輕鬆日常 (stressScore = 0.22) 完全不扣血
        let lightPoints = (0..<8).map { i in
            makePt(at: wake.addingTimeInterval(Double(i + 1) * 900.0), state: .calm, score: 0.22, hr: 68)
        }
        let lightSummary = engine.evaluateDailyEnergy(timeline: lightPoints, readiness: readiness, baseline: baseline)
        #expect(lightSummary.totalBasalDrain == 0.0)
        #expect(abs(lightSummary.currentHP - lightSummary.wakeStartHP) < 0.01)

        // 2. 驗證一般走路 (stepsInWindow = 400 -> 40 步/分 <= 65，hr = 85 -> offset 25 < 35) 每小時僅扣 -2.5%
        let walkPoints = (0..<4).map { i in
            makePt(at: wake.addingTimeInterval(Double(i + 1) * 900.0), state: .activeFiltered, score: 0.20, hr: 85, steps: 400)
        }
        let walkSummary = engine.evaluateDailyEnergy(timeline: walkPoints, readiness: readiness, baseline: baseline)
        #expect(abs(walkSummary.totalActivityDrain - 2.5) < 0.05)

        // 3. 驗證全天典型作息（08:00–19:00：含輕鬆坐姿、1.5 小時微幅波動、2 小時緊繃、1 小時一般走路，無午睡）傍晚仍保有 40%–70%
        var fullDay: [TimelinePoint] = []
        var cursor = makeDate(year: 2026, month: 12, day: 9, hour: 8, minute: 0)
        for i in 0..<44 { // 11 小時，每 15 分鐘一點
            let ts = cursor.addingTimeInterval(Double(i) * 900.0)
            if i < 12 {
                fullDay.append(makePt(at: ts, state: .calm, score: 0.22, hr: 68))
            } else if i < 18 {
                fullDay.append(makePt(at: ts, state: .elevated, score: 0.55, hr: 82))
            } else if i < 26 {
                fullDay.append(makePt(at: ts, state: .strained, score: 0.85, hr: 95))
            } else if i < 30 {
                fullDay.append(makePt(at: ts, state: .activeFiltered, score: 0.20, hr: 86, steps: 420))
            } else {
                fullDay.append(makePt(at: ts, state: .calm, score: 0.34, hr: 72))
            }
        }
        let fullSummary = engine.evaluateDailyEnergy(timeline: fullDay, readiness: readiness, baseline: baseline)
        #expect(fullSummary.currentHP >= 40.0 && fullSummary.currentHP <= 70.0)
    }

    @Test("v4.2.1 午睡內部含多筆心率節點時不應進入無窮迴圈，且正確套用回血不超過上限")
    func energy_napWithInteriorHeartRatePointsDoesNotHang() {
        let engine = EnergyBatteryEngine()
        let wake = makeDate(year: 2026, month: 12, day: 9, hour: 7, minute: 30)
        let readiness = MorningReadiness(
            date: wake,
            score: 60,
            level: .moderate,
            sensitivityMultiplier: 1.0,
            contributingFactors: [],
            sleepDurationHours: 6.5,
            sleepStartDate: makeDate(year: 2026, month: 12, day: 9, hour: 1, minute: 0),
            wakeDate: wake
        )

        func makePt(hour: Int, minute: Int, state: StressState = .calm, score: Double = 0.25, hr: Double = 64) -> TimelinePoint {
            let ts = makeDate(year: 2026, month: 12, day: 9, hour: hour, minute: minute)
            return TimelinePoint(
                timestamp: ts,
                stressScore: score,
                state: state,
                isInterpolatedFromHR: true,
                audit: DecisionAuditEntry(
                    timestamp: ts,
                    heartRateBPM: hr,
                    sdnnMs: nil,
                    sdnnAgeMinutes: nil,
                    stepsInWindow: 0,
                    sdnnWeight: 0,
                    hrWeight: 1,
                    rawStressScore: score,
                    adjustedStressScore: score,
                    state: state,
                    reason: "午睡內部心率點測試"
                )
            )
        }

        // 40 分鐘午睡（13:00–13:40），內部塞入 13:10、13:20、13:30 多筆心率時間點
        let timeline = [
            makePt(hour: 12, minute: 30),
            makePt(hour: 13, minute: 10),
            makePt(hour: 13, minute: 20),
            makePt(hour: 13, minute: 30),
            makePt(hour: 14, minute: 0)
        ]
        let nap = NapInterval(
            startDate: makeDate(year: 2026, month: 12, day: 9, hour: 13, minute: 0),
            endDate: makeDate(year: 2026, month: 12, day: 9, hour: 13, minute: 40),
            durationMinutes: 40
        )

        let summary = engine.evaluateDailyEnergy(
            timeline: timeline,
            readiness: readiness,
            baseline: nil,
            napIntervals: [nap]
        )

        // 40 分鐘 * 14%/hr ≈ 9.33% 回血，且不超過單次上限 20%
        #expect(summary.totalRecoveryGain > 9.0 && summary.totalRecoveryGain <= 20.0)
        #expect(summary.currentHP > summary.wakeStartHP)
        #expect(summary.points.contains { $0.phase == .napRecovery })
    }

    @Test("v4.2.2 待睡眠結算：無主睡眠時 evaluateMorningReadiness 回傳 isPendingSleep == true")
    func readiness_pendingSleepWhenNoPrimaryEpisode() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)

        let pendingNil = engine.evaluateMorningReadiness(latestNight: nil, baseline: baseline)
        #expect(pendingNil.isPendingSleep == true)
        #expect(pendingNil.sensitivityMultiplier == 1.0)

        let shortNight = NightlyVitalsSample(
            date: baseDate,
            sleepDurationHours: 0.5,
            sleepStartDate: baseDate,
            wakeDate: nil
        )
        let pendingShort = engine.evaluateMorningReadiness(latestNight: shortNight, baseline: baseline)
        #expect(pendingShort.isPendingSleep == true)
    }

    @Test("v4.2.2 跨夜未睡延續：昨日收盤 28% 且配戴空窗 0.2h，凌晨 01:00 應從 28% 繼續往下扣")
    func energy_overnightCarryOverWhenAwakePastMidnight() {
        let engine = EnergyBatteryEngine()
        let stressEngine = StressEngine()
        let baseline = makeBaseline(engine: stressEngine)
        let pendingReadiness = stressEngine.evaluateMorningReadiness(latestNight: nil, baseline: baseline)
        #expect(pendingReadiness.isPendingSleep == true)

        let midnight = makeDate(year: 2026, month: 12, day: 10, hour: 0, minute: 0)
        let points = (0..<4).map { i in
            let ts = midnight.addingTimeInterval(Double(i + 1) * 900.0)
            return TimelinePoint(
                timestamp: ts,
                stressScore: 0.55,
                state: .elevated,
                isInterpolatedFromHR: true,
                audit: DecisionAuditEntry(
                    timestamp: ts,
                    heartRateBPM: 80,
                    sdnnMs: nil,
                    sdnnAgeMinutes: nil,
                    stepsInWindow: 5,
                    sdnnWeight: 0,
                    hrWeight: 1,
                    rawStressScore: 0.55,
                    adjustedStressScore: 0.55,
                    state: .elevated,
                    reason: "跨夜未睡測試"
                )
            )
        }

        let summary = engine.evaluateDailyEnergy(
            timeline: points,
            readiness: pendingReadiness,
            baseline: baseline,
            previousDayEndingHP: 28.0,
            overnightWearGapHours: 0.2
        )

        #expect(summary.isOvernightCarryOver == true)
        #expect(summary.isUnwornSleepFallback == false)
        #expect(abs(summary.wakeStartHP - 28.0) < 0.01)
        #expect(summary.currentHP < 28.0)
    }

    @Test("v4.2.2 隔夜未戴錶空窗 6.0h 時退回預設推估且 isUnwornSleepFallback == true")
    func energy_unwornSleepFallbackWhenGapExceedsFourHours() {
        let engine = EnergyBatteryEngine()
        let stressEngine = StressEngine()
        let baseline = makeBaseline(engine: stressEngine)
        let pendingReadiness = stressEngine.evaluateMorningReadiness(latestNight: nil, baseline: baseline)

        let morning = makeDate(year: 2026, month: 12, day: 10, hour: 8, minute: 0)
        let pt = TimelinePoint(
            timestamp: morning,
            stressScore: 0.22,
            state: .calm,
            isInterpolatedFromHR: true,
            audit: DecisionAuditEntry(
                timestamp: morning,
                heartRateBPM: 66,
                sdnnMs: nil,
                sdnnAgeMinutes: nil,
                stepsInWindow: 5,
                sdnnWeight: 0,
                hrWeight: 1,
                rawStressScore: 0.22,
                adjustedStressScore: 0.22,
                state: .calm,
                reason: "未戴錶空窗測試"
            )
        )

        let summary = engine.evaluateDailyEnergy(
            timeline: [pt],
            readiness: pendingReadiness,
            baseline: baseline,
            previousDayEndingHP: 28.0,
            overnightWearGapHours: 6.0
        )

        #expect(summary.isOvernightCarryOver == false)
        #expect(summary.isUnwornSleepFallback == true)
        #expect(summary.wakeStartHP == 82.0)
    }

    @Test("v4.2.2 凌晨 02:00 入睡至 08:20 起床應歸屬當日主睡眠且血量從 wakeDate 依恢復度起算")
    func energy_lateBedtimePastMidnightSettlesReadinessAndResetsFromWakeDate() {
        let stressEngine = StressEngine()
        let energyEngine = EnergyBatteryEngine()
        let baseline = makeBaseline(engine: stressEngine)

        let sleepStart = makeDate(year: 2026, month: 12, day: 10, hour: 2, minute: 0)
        let wakeDate = makeDate(year: 2026, month: 12, day: 10, hour: 8, minute: 20)
        let night = NightlyVitalsSample(
            date: Calendar.current.startOfDay(for: wakeDate),
            sleepDurationHours: 6.33,
            restingHeartRateBPM: 60,
            sleepStartDate: sleepStart,
            wakeDate: wakeDate
        )

        let readiness = stressEngine.evaluateMorningReadiness(latestNight: night, baseline: baseline)
        #expect(readiness.isPendingSleep == false)
        #expect(readiness.wakeDate == wakeDate)

        let postWake = makeDate(year: 2026, month: 12, day: 10, hour: 9, minute: 0)
        let pt = TimelinePoint(
            timestamp: postWake,
            stressScore: 0.25,
            state: .calm,
            isInterpolatedFromHR: true,
            audit: DecisionAuditEntry(
                timestamp: postWake,
                heartRateBPM: 66,
                sdnnMs: nil,
                sdnnAgeMinutes: nil,
                stepsInWindow: 5,
                sdnnWeight: 0,
                hrWeight: 1,
                rawStressScore: 0.25,
                adjustedStressScore: 0.25,
                state: .calm,
                reason: "起床後測試"
            )
        )

        let summary = energyEngine.evaluateDailyEnergy(
            timeline: [pt],
            readiness: readiness,
            baseline: baseline,
            previousDayEndingHP: 22.0,
            overnightWearGapHours: 0.2
        )

        let expectedStart = max(35.0, min(100.0, 40.0 + readiness.score * 0.60))
        #expect(summary.isOvernightCarryOver == false)
        #expect(summary.isUnwornSleepFallback == false)
        #expect(abs(summary.wakeStartHP - expectedStart) < 0.01)
        #expect(summary.points.first?.timestamp == wakeDate)
    }

    @Test("v4.1 惡夢偵測：REM 期心率突升 +16 bpm 伴隨驚醒且步數 <= 15 步應命中 .high")
    func nightmare_detectsREMHeartRateSpikeWithAwake() {
        let detector = NightmareDetector()
        let sleepStart = makeDate(year: 2026, month: 12, day: 9, hour: 0, minute: 0)
        let sleepEnd = makeDate(year: 2026, month: 12, day: 9, hour: 7, minute: 30)

        let stages = [
            SleepStageInterval(startDate: sleepStart, endDate: makeDate(year: 2026, month: 12, day: 9, hour: 2, minute: 30), stage: .core),
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 9, hour: 2, minute: 30), endDate: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 10), stage: .rem),
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 10), endDate: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 18), stage: .awake),
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 18), endDate: sleepEnd, stage: .core)
        ]

        let hrs = [
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 1, minute: 0), bpm: 58),
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 2, minute: 0), bpm: 60),
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 2, minute: 45), bpm: 60),
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 2, minute: 55), bpm: 61),
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 9), bpm: 76),
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 4, minute: 30), bpm: 59)
        ]

        let steps = [
            StepCountSample(
                startDate: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 5),
                endDate: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 15),
                steps: 6
            )
        ]

        let events = detector.detectSuspectedNightmares(
            sleepStageSegments: stages,
            heartRates: hrs,
            stepSamples: steps,
            primaryStart: sleepStart,
            primaryEnd: sleepEnd
        )

        #expect(events.count == 1)
        #expect(events[0].confidence == .high)
        #expect(events[0].followedByAwake == true)
        #expect(events[0].deltaBPM >= 15.0)
    }

    @Test("v4.1 惡夢偵測：半夜起身如廁步數 35 步應被正確過濾")
    func nightmare_ignoresBathroomTripWithSteps() {
        let detector = NightmareDetector()
        let sleepStart = makeDate(year: 2026, month: 12, day: 9, hour: 0, minute: 0)
        let sleepEnd = makeDate(year: 2026, month: 12, day: 9, hour: 7, minute: 30)

        let stages = [
            SleepStageInterval(startDate: sleepStart, endDate: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 10), stage: .rem),
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 10), endDate: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 18), stage: .awake),
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 18), endDate: sleepEnd, stage: .core)
        ]

        let hrs = [
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 1, minute: 0), bpm: 58),
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 2, minute: 0), bpm: 60),
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 2, minute: 50), bpm: 60),
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 9), bpm: 84),
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 4, minute: 30), bpm: 59)
        ]

        let steps = [
            StepCountSample(
                startDate: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 6),
                endDate: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 12),
                steps: 35
            )
        ]

        let events = detector.detectSuspectedNightmares(
            sleepStageSegments: stages,
            heartRates: hrs,
            stepSamples: steps,
            primaryStart: sleepStart,
            primaryEnd: sleepEnd
        )

        #expect(events.isEmpty)
    }

    @Test("v4.1 惡夢偵測：起床前 3 分鐘鬧鐘驚醒心率飆升不應誤判")
    func nightmare_ignoresMorningAlarmSpikeNearWakeEnd() {
        let detector = NightmareDetector()
        let sleepStart = makeDate(year: 2026, month: 12, day: 9, hour: 0, minute: 0)
        let sleepEnd = makeDate(year: 2026, month: 12, day: 9, hour: 7, minute: 30)

        let stages = [
            SleepStageInterval(startDate: sleepStart, endDate: makeDate(year: 2026, month: 12, day: 9, hour: 6, minute: 30), stage: .core),
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 9, hour: 6, minute: 30), endDate: makeDate(year: 2026, month: 12, day: 9, hour: 7, minute: 28), stage: .rem),
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 9, hour: 7, minute: 28), endDate: sleepEnd, stage: .awake)
        ]

        let hrs = [
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 1, minute: 0), bpm: 58),
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 3, minute: 0), bpm: 60),
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 5, minute: 0), bpm: 59),
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 7, minute: 10), bpm: 61),
            HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 9, hour: 7, minute: 27), bpm: 88)
        ]

        let events = detector.detectSuspectedNightmares(
            sleepStageSegments: stages,
            heartRates: hrs,
            stepSamples: [],
            primaryStart: sleepStart,
            primaryEnd: sleepEnd
        )

        #expect(events.isEmpty)
    }

    @Test("v4.3 恢復度校準錨點 1：7h04m、00:15 入睡、1 次中途清醒應落於 82–88 分（良好且維持 x1.00）")
    func v43_readinessAnchor_sevenHoursGood() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)
        let sleepStart = makeDate(year: 2026, month: 12, day: 10, hour: 0, minute: 15)
        let wakeDate = makeDate(year: 2026, month: 12, day: 10, hour: 7, minute: 33) // 7h04m sleep + 14m awake

        let stages = [
            SleepStageInterval(startDate: sleepStart, endDate: makeDate(year: 2026, month: 12, day: 10, hour: 3, minute: 0), stage: .core),
            // 1 次中途清醒 (11m)
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 10, hour: 3, minute: 0), endDate: makeDate(year: 2026, month: 12, day: 10, hour: 3, minute: 11), stage: .awake),
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 10, hour: 3, minute: 11), endDate: makeDate(year: 2026, month: 12, day: 10, hour: 7, minute: 30), stage: .deep),
            // 貼近起床的 3 分鐘清醒應被排除，不計入中途清醒
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 10, hour: 7, minute: 30), endDate: wakeDate, stage: .awake)
        ]

        let night = NightlyVitalsSample(
            date: wakeDate,
            sleepDurationHours: 7.0 + 4.0 / 60.0,
            deepAndREMHours: (103.0 + 84.0) / 60.0,
            nightSDNNMs: 56.0,
            restingHeartRateBPM: 60.0,
            wristTemperatureCelsius: 0.0,
            respiratoryRateBrPM: 14.0,
            oxygenSaturation: 0.98,
            sleepStartDate: sleepStart,
            wakeDate: wakeDate,
            awakeDurationHours: 14.0 / 60.0,
            inBedDurationHours: 7.0 + 18.0 / 60.0,
            sleepStageSegments: stages,
            remDurationHours: 103.0 / 60.0,
            deepDurationHours: 84.0 / 60.0
        )

        let readiness = engine.evaluateMorningReadiness(latestNight: night, baseline: baseline)
        #expect(readiness.score >= 82.0 && readiness.score <= 89.0)
        #expect(readiness.level == .optimal)
        #expect(readiness.sensitivityMultiplier == 1.0)
    }

    @Test("v4.3 恢復度校準錨點 2：5h09m、01:05 入睡、4 次中途清醒、REM 51m 應落於 60–66 分且靈敏度 x1.20–1.25")
    func v43_readinessAnchor_shortFragmentedSleep() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)
        let sleepStart = makeDate(year: 2026, month: 12, day: 10, hour: 1, minute: 5)
        let wakeDate = makeDate(year: 2026, month: 12, day: 10, hour: 6, minute: 34) // 5h09m sleep + 20m awake

        // 設計 5 段 awake，其中第 1、2 段間隔 3 分鐘（< 5m）應合併為 1 次，共計 4 次中途清醒
        let stages = [
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 10, hour: 2, minute: 0), endDate: makeDate(year: 2026, month: 12, day: 10, hour: 2, minute: 3), stage: .awake),
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 10, hour: 2, minute: 6), endDate: makeDate(year: 2026, month: 12, day: 10, hour: 2, minute: 10), stage: .awake),
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 10, hour: 3, minute: 30), endDate: makeDate(year: 2026, month: 12, day: 10, hour: 3, minute: 35), stage: .awake),
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 10, hour: 4, minute: 45), endDate: makeDate(year: 2026, month: 12, day: 10, hour: 4, minute: 50), stage: .awake),
            SleepStageInterval(startDate: makeDate(year: 2026, month: 12, day: 10, hour: 5, minute: 40), endDate: makeDate(year: 2026, month: 12, day: 10, hour: 5, minute: 43), stage: .awake)
        ]

        #expect(engine.countMidSleepAwakenings(segments: stages, wakeDate: wakeDate) == 4)

        let night = NightlyVitalsSample(
            date: wakeDate,
            sleepDurationHours: 5.0 + 9.0 / 60.0,
            deepAndREMHours: (51.0 + 58.0) / 60.0,
            nightSDNNMs: 56.0,
            restingHeartRateBPM: 60.0,
            wristTemperatureCelsius: 0.0,
            respiratoryRateBrPM: 14.0,
            oxygenSaturation: 0.98,
            sleepStartDate: sleepStart,
            wakeDate: wakeDate,
            awakeDurationHours: 20.0 / 60.0,
            inBedDurationHours: 5.0 + 29.0 / 60.0,
            sleepStageSegments: stages,
            remDurationHours: 51.0 / 60.0,
            deepDurationHours: 58.0 / 60.0
        )

        let readiness = engine.evaluateMorningReadiness(latestNight: night, baseline: baseline)
        #expect(readiness.score >= 60.0 && readiness.score <= 66.0)
        #expect(readiness.level == .moderate)
        #expect(readiness.sensitivityMultiplier >= 1.20 && readiness.sensitivityMultiplier <= 1.25)
        #expect(readiness.contributingFactors.contains { $0.contains("中途清醒次數較多（4 次）") })
    }

    @Test("v4.3 恢復度校準錨點 3：5h09m 即使搭配極佳 HRV 與低 RHR 加成仍嚴格受限於 68 分天花板")
    func v43_readinessAnchor_shortSleepHardCapWithGreatVitals() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)
        let sleepStart = makeDate(year: 2026, month: 12, day: 10, hour: 0, minute: 15)
        let wakeDate = makeDate(year: 2026, month: 12, day: 10, hour: 5, minute: 24)

        let night = NightlyVitalsSample(
            date: wakeDate,
            sleepDurationHours: 5.0 + 9.0 / 60.0,
            deepAndREMHours: (70.0 + 70.0) / 60.0,
            nightSDNNMs: 85.0,
            restingHeartRateBPM: 48.0,
            wristTemperatureCelsius: 0.0,
            respiratoryRateBrPM: 14.0,
            oxygenSaturation: 0.99,
            sleepStartDate: sleepStart,
            wakeDate: wakeDate,
            awakeDurationHours: 0.0,
            inBedDurationHours: 5.0 + 9.0 / 60.0,
            remDurationHours: 70.0 / 60.0,
            deepDurationHours: 70.0 / 60.0
        )

        let readiness = engine.evaluateMorningReadiness(latestNight: night, baseline: baseline)
        #expect(readiness.score <= 68.0)
        #expect(readiness.level == .moderate)
    }

    @Test("v4.4 數據口徑 1：無 inBed 樣本時應降級以 asleep/(asleep+awake) 算出睡眠效率")
    func v44_promptBuilder_sleepEfficiencyFallbackWithoutInBed() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)
        let sleepStart = makeDate(year: 2026, month: 12, day: 11, hour: 1, minute: 5)
        let wakeDate = makeDate(year: 2026, month: 12, day: 11, hour: 6, minute: 34)

        let night = NightlyVitalsSample(
            date: wakeDate,
            sleepDurationHours: 309.0 / 60.0,
            deepAndREMHours: 109.0 / 60.0,
            nightSDNNMs: 56.0,
            restingHeartRateBPM: nil,
            sleepStartDate: sleepStart,
            wakeDate: wakeDate,
            awakeDurationHours: 20.0 / 60.0,
            inBedDurationHours: nil,
            sleepingHeartRateMedian: 62.0
        )

        let readiness = engine.evaluateMorningReadiness(latestNight: night, baseline: baseline)
        let md = DailyAnalysisPromptBuilder().buildDailyPrompt(
            date: wakeDate,
            baseline: baseline,
            latestNight: night,
            readiness: readiness,
            timeline: [],
            sdnnSamples: [],
            bedtimeSummary: nil,
            isDailyScoreSettled: false,
            bedtimeHour: 23,
            bedtimeMinute: 30
        )

        #expect(md.contains("睡眠效率：93.9%"))
        #expect(md.contains("睡眠心率 62 bpm"))
        #expect(md.contains("當日 RHR 待系統結算"))
    }

    @Test("v4.4 數據口徑 2：wakeDate 之後的壓力點不會沿用 wakeDate 之前的睡眠期 SDNN 錨點")
    func v44_evaluateTimeline_doesNotCarrySleepSDNNAcrossWakeDate() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)
        let sleepStart = makeDate(year: 2026, month: 12, day: 11, hour: 0, minute: 0)
        let wakeDate = makeDate(year: 2026, month: 12, day: 11, hour: 7, minute: 0)
        let readiness = MorningReadiness(
            date: wakeDate,
            score: 84.0,
            level: .optimal,
            sensitivityMultiplier: 1.0,
            contributingFactors: [],
            sleepDurationHours: 7.0,
            sleepStartDate: sleepStart,
            wakeDate: wakeDate
        )

        let sleepSDNN = SDNNSample(timestamp: makeDate(year: 2026, month: 12, day: 11, hour: 4, minute: 46), sdnnMs: 92.0)
        let awakeHR = HeartRateSample(timestamp: makeDate(year: 2026, month: 12, day: 11, hour: 7, minute: 15), bpm: 78.0)

        let result = engine.evaluateTimeline(
            input: DaytimePhysiologyInput(heartRates: [awakeHR], sdnnSamples: [sleepSDNN], stepSamples: []),
            baseline: baseline,
            readiness: readiness
        )

        #expect(result.points.count == 1)
        #expect(result.points[0].audit.sdnnMs == nil)
        #expect(result.points[0].audit.sdnnWeight == 0.0)
    }

    @Test("v4.4 數據口徑 3：清醒四狀態時間分佈不計入主睡眠區間，時序摘要主睡眠點位顯示睡眠中")
    func v44_promptBuilder_excludesSleepFromStateDistribution() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)
        let sleepStart = makeDate(year: 2026, month: 12, day: 11, hour: 1, minute: 0)
        let wakeDate = makeDate(year: 2026, month: 12, day: 11, hour: 6, minute: 0)
        let readiness = MorningReadiness(
            date: wakeDate,
            score: 82.0,
            level: .optimal,
            sensitivityMultiplier: 1.0,
            contributingFactors: [],
            sleepDurationHours: 5.0,
            sleepStartDate: sleepStart,
            wakeDate: wakeDate
        )

        let sleepPt = TimelinePoint(
            timestamp: makeDate(year: 2026, month: 12, day: 11, hour: 3, minute: 0),
            stressScore: 0.15,
            state: .calm,
            isInterpolatedFromHR: true,
            audit: DecisionAuditEntry(
                timestamp: makeDate(year: 2026, month: 12, day: 11, hour: 3, minute: 0),
                heartRateBPM: 58.0,
                sdnnMs: nil,
                sdnnAgeMinutes: nil,
                stepsInWindow: 0,
                sdnnWeight: 0,
                hrWeight: 1,
                rawStressScore: 0.15,
                adjustedStressScore: 0.15,
                state: .calm,
                reason: "睡眠中"
            )
        )
        let awakePt = TimelinePoint(
            timestamp: makeDate(year: 2026, month: 12, day: 11, hour: 8, minute: 0),
            stressScore: 0.78,
            state: .strained,
            isInterpolatedFromHR: true,
            audit: DecisionAuditEntry(
                timestamp: makeDate(year: 2026, month: 12, day: 11, hour: 8, minute: 0),
                heartRateBPM: 92.0,
                sdnnMs: nil,
                sdnnAgeMinutes: nil,
                stepsInWindow: 5,
                sdnnWeight: 0,
                hrWeight: 1,
                rawStressScore: 0.78,
                adjustedStressScore: 0.78,
                state: .strained,
                reason: "高負荷"
            )
        )

        let md = DailyAnalysisPromptBuilder().buildDailyPrompt(
            date: wakeDate,
            baseline: baseline,
            latestNight: nil,
            readiness: readiness,
            timeline: [sleepPt, awakePt],
            sdnnSamples: [],
            bedtimeSummary: nil,
            isDailyScoreSettled: false,
            bedtimeHour: 23,
            bedtimeMinute: 30
        )

        #expect(md.contains("四狀態時間分佈：平穩 0分(0%)｜微幅波動 0分(0%)｜緊繃 5分(100%)"))
        #expect(md.contains("｜睡眠中｜睡眠中"))
    }

    @Test("v4.5 恢復度顯示分級邊界：24 分為 .critical（極低），25 分為 .compromised（偏低）")
    func v45_readinessLevel_criticalBoundary() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)
        let sleepStart = makeDate(year: 2026, month: 12, day: 11, hour: 3, minute: 30)
        let wakeDate = makeDate(year: 2026, month: 12, day: 11, hour: 6, minute: 30)

        // 睡眠 3.0 小時且晚睡＋高 RHR／低 HRV，確保總分 < 25
        let criticalNight = NightlyVitalsSample(
            date: wakeDate,
            sleepDurationHours: 3.0,
            deepAndREMHours: 0.5,
            nightSDNNMs: 25.0,
            restingHeartRateBPM: 75.0,
            sleepStartDate: sleepStart,
            wakeDate: wakeDate
        )
        let criticalReadiness = engine.evaluateMorningReadiness(latestNight: criticalNight, baseline: baseline)
        #expect(!criticalReadiness.isPendingSleep)
        #expect(criticalReadiness.score < 25.0)
        #expect(criticalReadiness.level == .critical)

        // 睡眠 3.5 小時且僅受時長與輕度晚睡扣分，落於 25–49 區間
        let compromisedNight = NightlyVitalsSample(
            date: wakeDate,
            sleepDurationHours: 3.5,
            deepAndREMHours: 1.4,
            nightSDNNMs: 56.0,
            restingHeartRateBPM: 60.0,
            sleepStartDate: makeDate(year: 2026, month: 12, day: 11, hour: 2, minute: 0),
            wakeDate: wakeDate
        )
        let compromisedReadiness = engine.evaluateMorningReadiness(latestNight: compromisedNight, baseline: baseline)
        #expect(!compromisedReadiness.isPendingSleep)
        #expect(compromisedReadiness.score >= 25.0 && compromisedReadiness.score < 50.0)
        #expect(compromisedReadiness.level == .compromised)
    }

    @Test("v5.0-b1 跨午夜入睡中位數與日間異常睡眠過濾")
    func v50_scheduleLearner_midnightSafeMedianAndDaytimeFilter() {
        let ref = makeDate(year: 2026, month: 12, day: 11, hour: 12, minute: 0)
        let bedtimes: [(Int, Int)] = [(23, 30), (23, 45), (0, 15), (0, 30)]
        var nights: [NightlyVitalsSample] = bedtimes.enumerated().map { idx, hm in
            let dayOffset = idx + 1
            let wakeDate = makeDate(year: 2026, month: 12, day: 11 - dayOffset, hour: 7, minute: 30)
            let sleepStart = hm.0 >= 18
                ? makeDate(year: 2026, month: 12, day: 10 - dayOffset, hour: hm.0, minute: hm.1)
                : makeDate(year: 2026, month: 12, day: 11 - dayOffset, hour: hm.0, minute: hm.1)
            return NightlyVitalsSample(
                date: wakeDate,
                sleepDurationHours: 7.5,
                sleepStartDate: sleepStart,
                wakeDate: wakeDate
            )
        }
        // 加入一筆日間異常睡眠（14:00 入睡，應被過濾）
        nights.append(NightlyVitalsSample(
            date: makeDate(year: 2026, month: 12, day: 6, hour: 16, minute: 0),
            sleepDurationHours: 2.0,
            sleepStartDate: makeDate(year: 2026, month: 12, day: 6, hour: 14, minute: 0),
            wakeDate: makeDate(year: 2026, month: 12, day: 6, hour: 16, minute: 0)
        ))

        let learned = ScheduleLearner.learnSchedule(nights: nights, referenceDate: ref)
        #expect(learned.validNightCount == 4)
        #expect(learned.rawMedianBedtimeMinutes == 0) // 00:00
    }

    @Test("v5.0-b1 7 天線性收斂與防漂移護欄（晚睡 02:30 vs 早睡 22:30）")
    func v50_scheduleLearner_linearBlendAndDriftGuards() {
        #expect(abs(ScheduleLearner.blend(prior: 60.0, observed: 74.0, validDays: 0) - 60.0) < 0.001)
        #expect(abs(ScheduleLearner.blend(prior: 60.0, observed: 74.0, validDays: 3) - 66.0) < 0.001)
        #expect(abs(ScheduleLearner.blend(prior: 60.0, observed: 74.0, validDays: 7) - 74.0) < 0.001)
        #expect(abs(ScheduleLearner.blend(prior: 60.0, observed: 74.0, validDays: 14) - 74.0) < 0.001)

        let ref = makeDate(year: 2026, month: 12, day: 11, hour: 12, minute: 0)
        // 平均 02:30 睡（8 天確保權重為 1.0）
        let lateNights = (1...8).map { d in
            let wake = makeDate(year: 2026, month: 12, day: 11 - d, hour: 9, minute: 30)
            let start = makeDate(year: 2026, month: 12, day: 11 - d, hour: 2, minute: 30)
            return NightlyVitalsSample(date: wake, sleepDurationHours: 7.0, sleepStartDate: start, wakeDate: wake)
        }
        let lateLearned = ScheduleLearner.learnSchedule(nights: lateNights, referenceDate: ref)
        #expect(lateLearned.effectiveLateBedtimeMinutes == 90)    // 01:30 上限
        #expect(lateLearned.effectiveSettleMinutes == 1425)     // 23:45 上限

        // 平均 22:30 睡
        let earlyNights = (1...8).map { d in
            let wake = makeDate(year: 2026, month: 12, day: 11 - d, hour: 6, minute: 30)
            let start = makeDate(year: 2026, month: 12, day: 10 - d, hour: 22, minute: 30)
            return NightlyVitalsSample(date: wake, sleepDurationHours: 8.0, sleepStartDate: start, wakeDate: wake)
        }
        let earlyLearned = ScheduleLearner.learnSchedule(nights: earlyNights, referenceDate: ref)
        #expect(earlyLearned.effectiveSettleMinutes == 21 * 60 + 45)      // 21:45
        #expect(earlyLearned.neutralWrapUpStartMinutes == 20 * 60 + 15)   // 20:15
    }

    @Test("v5.0-b1 睡眠目標平移對齊零扣分錨點與短睡 < 4.5h 天花板")
    func v50_targetSleepShiftAndShortCap() {
        let engine = StressEngine()
        let baseline = makeBaseline(engine: engine)
        let wake = makeDate(year: 2026, month: 12, day: 11, hour: 7, minute: 0)

        // 目標 7.5 小時時，實睡 7.5 小時應平移對齊零扣分
        let night75 = NightlyVitalsSample(
            date: wake,
            sleepDurationHours: 7.5,
            deepAndREMHours: 3.1,
            nightSDNNMs: 56.0,
            restingHeartRateBPM: 60.0,
            sleepStartDate: makeDate(year: 2026, month: 12, day: 10, hour: 23, minute: 30),
            wakeDate: wake
        )
        let r75 = engine.evaluateMorningReadiness(latestNight: night75, baseline: baseline, targetSleepHours: 7.5)
        #expect(r75.score >= 99.0)

        // 短睡 < 4.5h 即使目標設為 6.0h 仍受 48 分天花板限制
        let night42 = NightlyVitalsSample(
            date: wake,
            sleepDurationHours: 4.2,
            deepAndREMHours: 2.0,
            nightSDNNMs: 80.0,
            restingHeartRateBPM: 50.0,
            sleepStartDate: makeDate(year: 2026, month: 12, day: 11, hour: 2, minute: 48),
            wakeDate: wake
        )
        let r42 = engine.evaluateMorningReadiness(latestNight: night42, baseline: baseline, targetSleepHours: 6.0)
        #expect(r42.score <= 48.0)
    }

    @Test("v5.0-b1 體重係數複合夾限、未戴錶 7 天補值與生理 Prior 合併")
    func v50_biometricsMultiplierAndUnwornFallback() {
        let heavyBio = UserBiometrics(ageYears: 30, biologicalSex: .male, heightCm: 180, weightKg: 130)
        #expect(abs(ScheduleLearner.activityMassFactor(for: heavyBio) - 1.12) < 0.001)
        let maxed = ScheduleLearner.combinedActivityMultiplier(biometrics: heavyBio, sensitivity: .high)
        #expect(abs(maxed - 1.28) < 0.001)

        // 確認精神壓力扣血不受 activityMultiplier 影響
        let engine = EnergyBatteryEngine()
        let t0 = makeDate(year: 2026, month: 12, day: 11, hour: 9, minute: 0)
        let t1 = makeDate(year: 2026, month: 12, day: 11, hour: 10, minute: 0)
        let strainedPts = [
            TimelinePoint(
                timestamp: t0,
                stressScore: 0.85,
                state: .strained,
                isInterpolatedFromHR: true,
                audit: DecisionAuditEntry(timestamp: t0, heartRateBPM: 95, sdnnMs: nil, sdnnAgeMinutes: nil, stepsInWindow: 0, sdnnWeight: 0, hrWeight: 1, rawStressScore: 0.85, adjustedStressScore: 0.85, state: .strained, reason: "")
            ),
            TimelinePoint(
                timestamp: t1,
                stressScore: 0.85,
                state: .strained,
                isInterpolatedFromHR: true,
                audit: DecisionAuditEntry(timestamp: t1, heartRateBPM: 95, sdnnMs: nil, sdnnAgeMinutes: nil, stepsInWindow: 0, sdnnWeight: 0, hrWeight: 1, rawStressScore: 0.85, adjustedStressScore: 0.85, state: .strained, reason: "")
            )
        ]
        let s1 = engine.evaluateDailyEnergy(timeline: strainedPts, readiness: nil, baseline: nil, activityMultiplier: 1.0)
        let s2 = engine.evaluateDailyEnergy(timeline: strainedPts, readiness: nil, baseline: nil, activityMultiplier: 1.28)
        #expect(abs(s1.currentHP - s2.currentHP) < 0.001)

        // 未戴錶 7 天補值：有效日 < 3 回退 80.0；排除 fallback 與 pending 後取平均
        let fallbackOnly = [
            (wakeStartHP: 90.0, isUnwornSleepFallback: true, isPendingSleep: false),
            (wakeStartHP: 88.0, isUnwornSleepFallback: false, isPendingSleep: true),
            (wakeStartHP: 70.0, isUnwornSleepFallback: false, isPendingSleep: false),
            (wakeStartHP: 74.0, isUnwornSleepFallback: false, isPendingSleep: false),
        ]
        #expect(ScheduleLearner.unwornFallbackWakeHP(recentDays: fallbackOnly) == 80.0)

        let valid3 = fallbackOnly + [(wakeStartHP: 72.0, isUnwornSleepFallback: false, isPendingSleep: false)]
        #expect(abs(ScheduleLearner.unwornFallbackWakeHP(recentDays: valid3) - 72.0) < 0.001)
    }

    @Test("v5.0-b2 UserBiometrics.merging 鎖機 nil 與超界值保留舊值、無變動維持 updatedAt")
    func v50b2_biometricsMergingAndComparison() {
        let t0 = makeDate(year: 2026, month: 12, day: 10, hour: 8, minute: 0)
        let t1 = makeDate(year: 2026, month: 12, day: 11, hour: 9, minute: 0)
        let initial = UserBiometrics(
            ageYears: 32,
            biologicalSex: .male,
            heightCm: 175.0,
            weightKg: 70.0,
            updatedAt: t0
        )

        // 1. 鎖機 nil 與超界值均應保留舊值，且 updatedAt 維持 t0
        let lockedOrOutOfBounds = initial.merging(
            ageYears: 5,
            biologicalSex: .notSet,
            heightCm: 300.0,
            weightKg: nil,
            now: t1
        )
        #expect(lockedOrOutOfBounds.hasSameMeasurements(as: initial))
        #expect(lockedOrOutOfBounds.updatedAt == t0)

        // 2. 相同數值再合併，hasSameMeasurements 為 true 且 updatedAt 維持 t0
        let sameValues = initial.merging(
            ageYears: 32,
            biologicalSex: .male,
            heightCm: 175.0,
            weightKg: 70.0,
            now: t1
        )
        #expect(sameValues.hasSameMeasurements(as: initial))
        #expect(sameValues.updatedAt == t0)

        // 3. 任一有效欄位變動，更新數值並寫入新 updatedAt
        let updated = initial.merging(
            ageYears: 32,
            biologicalSex: .male,
            heightCm: 175.0,
            weightKg: 71.5,
            now: t1
        )
        #expect(!updated.hasSameMeasurements(as: initial))
        #expect(updated.weightKg == 71.5)
        #expect(updated.updatedAt == t1)
    }

    @Test("v5.0-b2 ScheduleLearner.resolveSchedule 沿用既有學習與 nil 冷啟動回退")
    func v50b2_resolveSchedulePreservesLearnedAndFallbacks() {
        let existing = LearnedSchedule(
            validNightCount: 5,
            rawMedianBedtimeMinutes: 23 * 60 + 10,
            blendedBedtimeMinutes: 23 * 60 + 15,
            rawMedianWakeMinutes: 7 * 60 + 10,
            blendedWakeMinutes: 7 * 60 + 15,
            effectiveLateBedtimeMinutes: 23 * 60 + 45,
            effectiveLateWakeMinutes: 8 * 60,
            effectiveSettleMinutes: 22 * 60 + 30,
            neutralWrapUpStartMinutes: 21 * 60
        )

        let customPrefs = UserPreferences(
            bedtimeMode: .fixedTarget(hour: 22, minute: 30),
            wrapUpMode: .fixedTime(hour: 22, minute: 0),
            targetSleepHoursOverride: 7.5
        )
        let resolved = ScheduleLearner.resolveSchedule(existing: existing, preferences: customPrefs)
        #expect(resolved.validNightCount == 5)
        #expect(resolved.blendedBedtimeMinutes == 23 * 60 + 15)
        #expect(resolved.blendedWakeMinutes == 7 * 60 + 15)
        #expect(resolved.effectiveLateBedtimeMinutes == 23 * 60)
        #expect(resolved.effectiveLateWakeMinutes == 7 * 60) // 22:30 + 7.5h + 1h - 6h = 07:00
        #expect(resolved.effectiveSettleMinutes == 22 * 60)
        #expect(resolved.neutralWrapUpStartMinutes == 20 * 60 + 30)

        // existing == nil 回退空歷史 prior（23:30 / 07:30）
        let coldResolved = ScheduleLearner.resolveSchedule(existing: nil, preferences: .default)
        #expect(coldResolved.validNightCount == 0)
        #expect(coldResolved.blendedBedtimeMinutes == 23 * 60 + 30)
        #expect(coldResolved.blendedWakeMinutes == 7 * 60 + 30)
        #expect(coldResolved.effectiveSettleMinutes == 22 * 60 + 45)
    }

    @Test("v5.0-b2 calculateBaseline 單側缺資料時 SDNN 與 RHR 獨立天數收斂")
    func v50b2_baselineIndependentConvergence() {
        let engine = StressEngine()
        let ref = makeDate(year: 2026, month: 12, day: 11, hour: 12, minute: 0)
        let bio = UserBiometrics(ageYears: 30, biologicalSex: .male)
        // priorSDNN(30) = 50.0, priorRHR(.male) = 61.0

        // 僅有 1 天日間 SDNN (80ms)，但有 7 天完整夜間 RHR (54bpm)
        let sdnn = [
            SDNNSample(timestamp: makeDate(year: 2026, month: 12, day: 11, hour: 10, minute: 0), sdnnMs: 80.0),
            SDNNSample(timestamp: makeDate(year: 2026, month: 12, day: 11, hour: 10, minute: 15), sdnnMs: 80.0),
            SDNNSample(timestamp: makeDate(year: 2026, month: 12, day: 11, hour: 10, minute: 30), sdnnMs: 80.0),
        ]
        let nights: [NightlyVitalsSample] = (5...11).map { day in
            NightlyVitalsSample(
                date: makeDate(year: 2026, month: 12, day: day, hour: 7, minute: 0),
                sleepDurationHours: 7.5,
                restingHeartRateBPM: 54.0
            )
        }
        let baseline = engine.calculateBaseline(
            daytimeSDNN: sdnn,
            daytimeSteps: [],
            nightlyVitals: nights,
            referenceDate: ref,
            biometrics: bio
        )
        // SDNN 應以 1/7 權重收斂：50 * 6/7 + 80 * 1/7 ≈ 54.286
        let expectedSDNN = ScheduleLearner.blend(prior: 50.0, observed: 80.0, validDays: 1)
        #expect(abs(baseline.sdnnRange.median - expectedSDNN) < 0.01)
        // RHR 應以 7/7 權重完全收斂至 54.0
        #expect(abs(baseline.restingHeartRateRange.median - 54.0) < 0.01)
        #expect(baseline.validDayCount == 7)
    }

    @Test("v5.0-b3 WatchDailySnapshot.isValidForDisplay 同日 45 分鐘有效、超時／跨日／未來時間失效")
    func v50b3_watchDailySnapshotValidity() {
        let calendar = Calendar.current
        let syncedAt = makeDate(year: 2026, month: 12, day: 12, hour: 14, minute: 0)
        let snapshot = WatchDailySnapshot(
            dateKey: WatchDailySnapshot.dateKey(for: syncedAt, calendar: calendar),
            syncedAt: syncedAt,
            currentHP: 76.0,
            startingHP: 88.0,
            statusGrade: "適中",
            pressureDrain: 4.5,
            activityDrain: 7.5,
            recoveryGain: 0.0,
            isUnwornSleepFallback: false,
            isOvernightCarryOver: false,
            stressScore: 0.28,
            stressState: .calm,
            morningReadinessScore: 84.0,
            readinessLevel: .optimal,
            isPendingSleep: false
        )

        // 1. 同日 10 分鐘內有效
        let within10m = syncedAt.addingTimeInterval(10 * 60)
        #expect(snapshot.isValidForDisplay(now: within10m, calendar: calendar))

        // 2. 超過 45 分鐘失效
        let after46m = syncedAt.addingTimeInterval(46 * 60)
        #expect(!snapshot.isValidForDisplay(now: after46m, calendar: calendar))

        // 3. 跨午夜 dateKey 不符失效（即使在 45 分鐘內）
        let lateSyncedAt = makeDate(year: 2026, month: 12, day: 12, hour: 23, minute: 50)
        let lateSnapshot = WatchDailySnapshot(
            dateKey: WatchDailySnapshot.dateKey(for: lateSyncedAt, calendar: calendar),
            syncedAt: lateSyncedAt,
            currentHP: 52.0,
            startingHP: 88.0,
            statusGrade: "適中",
            pressureDrain: 12.0,
            activityDrain: 24.0,
            recoveryGain: 0.0,
            isUnwornSleepFallback: false,
            stressScore: 0.35,
            stressState: .calm,
            morningReadinessScore: 84.0,
            readinessLevel: .optimal,
            isPendingSleep: false
        )
        let afterMidnight = makeDate(year: 2026, month: 12, day: 13, hour: 0, minute: 5)
        #expect(!lateSnapshot.isValidForDisplay(now: afterMidnight, calendar: calendar))

        // 4. 時鐘誤差 60 秒內仍有效，超過 2 分鐘未來時間失效
        let withinClockSkew = syncedAt.addingTimeInterval(-60)
        #expect(snapshot.isValidForDisplay(now: withinClockSkew, calendar: calendar))
        let beyondClockSkew = syncedAt.addingTimeInterval(-180)
        #expect(!snapshot.isValidForDisplay(now: beyondClockSkew, calendar: calendar))
    }

    @Test("v5.0-b6 睡眠心率基準優先採用與 < 3 筆時回退 RHR")
    func v50b6_sleepingHeartRatePriorityAndFallback() {
        let engine = StressEngine()
        let ref = makeDate(year: 2026, month: 12, day: 14, hour: 12, minute: 0)

        // 1. 累積 >= 3 晚睡眠心率中位數（56 bpm），當晚睡眠心率 66 bpm（+10 bpm）應優先以睡眠心率扣分
        let nights5 = (9...13).map { day in
            NightlyVitalsSample(
                date: makeDate(year: 2026, month: 12, day: day, hour: 7, minute: 0),
                sleepDurationHours: 8.0,
                restingHeartRateBPM: 60.0,
                sleepingHeartRateMedian: 56.0
            )
        }
        let baselineWithSleepHR = engine.calculateBaseline(
            daytimeSDNN: [],
            daytimeSteps: [],
            nightlyVitals: nights5,
            referenceDate: ref
        )
        #expect(baselineWithSleepHR.sleepingHeartRateRange?.sampleCount == 5)
        let wake = makeDate(year: 2026, month: 12, day: 14, hour: 7, minute: 30)
        let testNight = NightlyVitalsSample(
            date: wake,
            sleepDurationHours: 8.0,
            deepAndREMHours: 3.2,
            restingHeartRateBPM: 60.0,
            sleepStartDate: makeDate(year: 2026, month: 12, day: 13, hour: 23, minute: 30),
            wakeDate: wake,
            sleepingHeartRateMedian: 66.0
        )
        let rSleepHR = engine.evaluateMorningReadiness(latestNight: testNight, baseline: baselineWithSleepHR)
        #expect(rSleepHR.contributingFactors.contains { $0.contains("睡眠心率偏高") })

        // 2. 僅有 2 晚睡眠心率中位數（< 3 筆），應回退使用當日 RHR（70 bpm vs 基準 ~60 bpm）
        let nights2 = (12...13).map { day in
            NightlyVitalsSample(
                date: makeDate(year: 2026, month: 12, day: day, hour: 7, minute: 0),
                sleepDurationHours: 8.0,
                restingHeartRateBPM: 60.0,
                sleepingHeartRateMedian: 56.0
            )
        }
        let baseline2 = engine.calculateBaseline(
            daytimeSDNN: [],
            daytimeSteps: [],
            nightlyVitals: nights2,
            referenceDate: ref
        )
        #expect(baseline2.sleepingHeartRateRange?.sampleCount == 2)
        let fallbackNight = NightlyVitalsSample(
            date: wake,
            sleepDurationHours: 8.0,
            deepAndREMHours: 3.2,
            restingHeartRateBPM: 72.0,
            sleepStartDate: makeDate(year: 2026, month: 12, day: 13, hour: 23, minute: 30),
            wakeDate: wake,
            sleepingHeartRateMedian: 56.0
        )
        let rFallback = engine.evaluateMorningReadiness(latestNight: fallbackNight, baseline: baseline2)
        #expect(rFallback.contributingFactors.contains { $0.contains("夜間靜息心率偏高") })
    }

    @Test("v5.0-b6 極端高 SDNN 單點過濾與 HR–SDNN 矛盾降權")
    func v50b6_extremeSDNNOutlierAndContradictionDownweight() {
        let engine = StressEngine()
        let baseDate = makeDate(year: 2026, month: 12, day: 14, hour: 10, minute: 0)
        // sampleCount == 12 >= 10，q75 = 56, iqr = 10 -> cutoff = 56 + 1.5 * 10 = 71 ms
        let baseline = PersonalBaseline(
            computedAt: baseDate,
            windowDays: 14,
            sdnnRange: TypicalRange(median: 50.0, q25: 46.0, q75: 56.0, sampleCount: 12),
            restingHeartRateRange: TypicalRange(median: 60.0, q25: 57.0, q75: 63.0, sampleCount: 12)
        )

        // 1. 10:00 有極端高 SDNN = 140 ms（> 71 ms 應被過濾），10:05 正常 SDNN = 52 ms，10:10 心率 88 bpm（+28 bpm -> hrScore >= 0.48）
        // 若極端點未被過濾，會採用 140 ms；過濾後錨點應為 52 ms，且因 sdnnScore < 0.20 與 hrScore >= 0.48 觸發矛盾降權
        let input = DaytimePhysiologyInput(
            heartRates: [
                HeartRateSample(timestamp: baseDate.addingTimeInterval(10 * 60), bpm: 88.0)
            ],
            sdnnSamples: [
                SDNNSample(timestamp: baseDate, sdnnMs: 52.0),
                SDNNSample(timestamp: baseDate.addingTimeInterval(5 * 60), sdnnMs: 140.0)
            ],
            stepSamples: []
        )
        let result = engine.evaluateTimeline(input: input, baseline: baseline)
        let point = try! #require(result.points.first)
        #expect(point.audit.sdnnMs == 52.0)
        #expect(point.audit.sdnnWeight < 0.25) // 原本 ~0.65 * 0.35 ≈ 0.2275
        #expect(point.audit.reason.contains("靜止心率偏高，已調降偏平穩 SDNN 錨點權重"))
    }

    @Test("v5.0-b7 超過 4 小時過期 SDNN 錨點不觸發矛盾降權文案")
    func v50b7_staleSDNNDoesNotTriggerContradictionReason() {
        let engine = StressEngine()
        let baseDate = makeDate(year: 2026, month: 12, day: 15, hour: 8, minute: 0)
        let baseline = PersonalBaseline(
            computedAt: baseDate,
            windowDays: 14,
            sdnnRange: TypicalRange(median: 50.0, q25: 46.0, q75: 56.0, sampleCount: 12),
            restingHeartRateRange: TypicalRange(median: 60.0, q25: 57.0, q75: 63.0, sampleCount: 12)
        )
        // SDNN 距離 HR 達 4.5 小時（> 4h，sdnnWeight == 0），不應觸發矛盾降權文案
        let input = DaytimePhysiologyInput(
            heartRates: [HeartRateSample(timestamp: baseDate.addingTimeInterval(4.5 * 3600), bpm: 88.0)],
            sdnnSamples: [SDNNSample(timestamp: baseDate, sdnnMs: 52.0)],
            stepSamples: []
        )
        let result = engine.evaluateTimeline(input: input, baseline: baseline)
        let point = try! #require(result.points.first)
        #expect(point.audit.sdnnWeight == 0.0)
        #expect(!point.audit.reason.contains("已調降偏平穩 SDNN 錨點權重"))
    }

    @Test("v5.0-b7 sleepingHeartRateRange sampleCount < 3 時 Prompt 不印睡眠心率偏差")
    func v50b7_promptSkipsSleepHRDeltaWhenUnder3Samples() {
        let now = makeDate(year: 2026, month: 12, day: 15, hour: 10, minute: 0)
        let baseline = PersonalBaseline(
            computedAt: now,
            windowDays: 14,
            sdnnRange: TypicalRange(median: 50.0, q25: 45.0, q75: 55.0, sampleCount: 10),
            restingHeartRateRange: TypicalRange(median: 60.0, q25: 57.0, q75: 63.0, sampleCount: 10),
            sleepingHeartRateRange: TypicalRange(median: 55.0, q25: 53.0, q75: 57.0, sampleCount: 2)
        )
        let night = NightlyVitalsSample(
            date: now,
            sleepDurationHours: 7.5,
            restingHeartRateBPM: 61.0,
            sleepingHeartRateMedian: 62.0
        )
        let prompt = DailyAnalysisPromptBuilder.buildDailyPrompt(
            date: now,
            baseline: baseline,
            latestNight: night,
            readiness: nil,
            timeline: [],
            sdnnSamples: [],
            bedtimeSummary: nil,
            isDailyScoreSettled: false,
            bedtimeHour: 22,
            bedtimeMinute: 45
        )
        #expect(prompt.contains("睡眠心率 62 bpm"))
        #expect(!prompt.contains("睡眠心率 62 bpm（較基準"))
    }

    private func makeTestPoint(timestamp: Date, state: StressState, score: Double) -> TimelinePoint {
        TimelinePoint(
            timestamp: timestamp,
            stressScore: score,
            state: state,
            isInterpolatedFromHR: false,
            audit: DecisionAuditEntry(
                timestamp: timestamp,
                heartRateBPM: 85.0,
                sdnnMs: 30.0,
                sdnnAgeMinutes: 5.0,
                stepsInWindow: 5,
                sdnnWeight: 0.6,
                hrWeight: 0.4,
                rawStressScore: score,
                adjustedStressScore: score,
                state: state,
                reason: "test"
            )
        )
    }

    @Test("v5.0-b8 30 分鐘內 3 筆 strained 中間穿插 1 筆 elevated 仍可觸發日間提醒")
    func v50b8_daytimeAlertAllowsSingleElevatedWithin30MinWindow() {
        let engine = StressEngine()
        let now = makeDate(year: 2026, month: 12, day: 15, hour: 15, minute: 0)
        let points = [
            makeTestPoint(timestamp: now.addingTimeInterval(-25 * 60), state: .strained, score: 0.78),
            makeTestPoint(timestamp: now.addingTimeInterval(-15 * 60), state: .elevated, score: 0.55),
            makeTestPoint(timestamp: now.addingTimeInterval(-8 * 60), state: .strained, score: 0.74),
            makeTestPoint(timestamp: now, state: .strained, score: 0.80)
        ]

        let decision = engine.shouldTriggerDaytimeAlert(points: points, lastAlertDate: nil, now: now)
        #expect(decision.shouldTrigger == true)
        #expect(decision.sustainedMinutes == 25)
    }

    @Test("v5.0-b8 中間穿插 calm 或最新點位已回落時不觸發日間提醒")
    func v50b8_daytimeAlertBlocksOnCalmInterruptionOrRecoveredLatestPoint() {
        let engine = StressEngine()
        let now = makeDate(year: 2026, month: 12, day: 15, hour: 15, minute: 0)

        let interruptedByCalm = [
            makeTestPoint(timestamp: now.addingTimeInterval(-25 * 60), state: .strained, score: 0.78),
            makeTestPoint(timestamp: now.addingTimeInterval(-18 * 60), state: .calm, score: 0.25),
            makeTestPoint(timestamp: now.addingTimeInterval(-10 * 60), state: .strained, score: 0.74),
            makeTestPoint(timestamp: now, state: .strained, score: 0.80)
        ]
        let calmDecision = engine.shouldTriggerDaytimeAlert(points: interruptedByCalm, lastAlertDate: nil, now: now)
        #expect(calmDecision.shouldTrigger == false)

        let recoveredLatest = [
            makeTestPoint(timestamp: now.addingTimeInterval(-22 * 60), state: .strained, score: 0.78),
            makeTestPoint(timestamp: now.addingTimeInterval(-15 * 60), state: .strained, score: 0.75),
            makeTestPoint(timestamp: now.addingTimeInterval(-8 * 60), state: .strained, score: 0.74),
            makeTestPoint(timestamp: now, state: .elevated, score: 0.52)
        ]
        let recoveredDecision = engine.shouldTriggerDaytimeAlert(points: recoveredLatest, lastAlertDate: nil, now: now)
        #expect(recoveredDecision.shouldTrigger == false)
    }

    @Test("v5.0-b9 watchOS 延遲 25 分鐘批次（now-50m/40m/25m）仍可觸發日間提醒")
    func v50b9_daytimeAlertTriggersWith25MinWatchOSWriteDelay() {
        let engine = StressEngine()
        let now = makeDate(year: 2026, month: 12, day: 16, hour: 15, minute: 0)
        let points = [
            makeTestPoint(timestamp: now.addingTimeInterval(-50 * 60), state: .strained, score: 0.78),
            makeTestPoint(timestamp: now.addingTimeInterval(-40 * 60), state: .strained, score: 0.75),
            makeTestPoint(timestamp: now.addingTimeInterval(-25 * 60), state: .strained, score: 0.80)
        ]

        let decision = engine.shouldTriggerDaytimeAlert(points: points, lastAlertDate: nil, now: now)
        #expect(decision.shouldTrigger == true)
        #expect(decision.sustainedMinutes == 25)
    }

    @Test("v5.0-b9 最新靜止點位逾 60 分鐘（now-85m/75m/65m）應因過期不觸發日間提醒")
    func v50b9_daytimeAlertBlocksWhenLatestPointStaleOver60Min() {
        let engine = StressEngine()
        let now = makeDate(year: 2026, month: 12, day: 16, hour: 15, minute: 0)
        let points = [
            makeTestPoint(timestamp: now.addingTimeInterval(-85 * 60), state: .strained, score: 0.78),
            makeTestPoint(timestamp: now.addingTimeInterval(-75 * 60), state: .strained, score: 0.75),
            makeTestPoint(timestamp: now.addingTimeInterval(-65 * 60), state: .strained, score: 0.80)
        ]

        let decision = engine.shouldTriggerDaytimeAlert(points: points, lastAlertDate: nil, now: now)
        #expect(decision.shouldTrigger == false)
        #expect(decision.reason.contains("60 分鐘"))
    }

    @Test("v5.0-b10 WatchDailySnapshot.downsampleCurve 100 點壓縮至 <= 24 點且保留首尾點")
    func v50b10_downsampleCurvePreservesEndpointsAndCapsAt24() {
        let start = makeDate(year: 2026, month: 12, day: 16, hour: 8, minute: 0)
        let raw: [(Date, Double)] = (0..<100).map { i in
            (start.addingTimeInterval(Double(i) * 300.0), Double(i) / 100.0)
        }
        let sampled = WatchDailySnapshot.downsampleCurve(raw, maxPoints: 24)
        #expect(sampled.count <= 24)
        #expect(sampled.count == 24)
        #expect(sampled.first?.timestamp == raw.first?.0)
        #expect(sampled.first?.value == raw.first?.1)
        #expect(sampled.last?.timestamp == raw.last?.0)
        #expect(sampled.last?.value == raw.last?.1)
    }

    @Test("v5.0-b10 WatchDailySnapshot 舊版無曲線欄位 JSON 可向後相容解碼為空陣列")
    func v50b10_watchSnapshotDecodesLegacyJSONWithoutCurves() throws {
        let json = """
        {
          "dateKey": "2026-12-16",
          "syncedAt": "2026-12-16T08:00:00Z",
          "currentHP": 82.0,
          "startingHP": 90.0,
          "statusGrade": "充沛",
          "pressureDrain": 3.0,
          "activityDrain": 5.0,
          "recoveryGain": 0.0,
          "isUnwornSleepFallback": false,
          "isOvernightCarryOver": false,
          "stressScore": 0.35,
          "stressState": "calm",
          "morningReadinessScore": 84.0,
          "readinessLevel": "optimal",
          "isPendingSleep": false
        }
        """.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WatchDailySnapshot.self, from: json)
        #expect(decoded.stressCurve.isEmpty)
        #expect(decoded.energyCurve.isEmpty)
        #expect(decoded.currentHP == 82.0)
    }

    @Test("v5.0-b11 舊版 WatchDailySnapshot(無 baseline) 與 UserPreferences(無 watchHandlesRealtimeAlerts) 向後相容解碼")
    func v50b11_legacySnapshotAndPreferencesDecodeWithDefaults() throws {
        let snapJSON = """
        {
          "dateKey": "2026-12-17",
          "syncedAt": "2026-12-17T08:00:00Z",
          "currentHP": 85.0,
          "startingHP": 88.0,
          "statusGrade": "充沛",
          "pressureDrain": 2.0,
          "activityDrain": 1.0,
          "recoveryGain": 0.0,
          "isUnwornSleepFallback": false,
          "stressState": "calm",
          "isPendingSleep": false
        }
        """.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedSnap = try decoder.decode(WatchDailySnapshot.self, from: snapJSON)
        #expect(decodedSnap.baseline == nil)

        let prefJSON = """
        {
          "bedtimeMode": { "autoLearned": {} },
          "wrapUpMode": { "autoBeforeBedtime": { "minutesBefore": 45 } },
          "wrapUpNotificationEnabled": true,
          "activityDrainSensitivity": "standard"
        }
        """.data(using: .utf8)!
        let decodedPref = try decoder.decode(UserPreferences.self, from: prefJSON)
        #expect(decodedPref.watchHandlesRealtimeAlerts == true)
    }
}
