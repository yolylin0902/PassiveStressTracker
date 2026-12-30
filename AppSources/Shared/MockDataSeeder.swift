#if DEBUG
import Foundation
import StressCore

/// 僅限 DEBUG 模式下於模擬器預覽 UI 用的擬真一日生理資料產生器（實機建置不會寫入任何假資料）。
public enum MockDataSeeder {
    public static func seedIfNeeded(into store: AppGroupStore = .shared) {
        #if targetEnvironment(simulator)
        let existingTimeline = store.loadTodayTimeline()
        let isTodaySeeded = existingTimeline.last.map { Calendar.current.isDateInToday($0.timestamp) } ?? false
        guard existingTimeline.isEmpty || !isTodaySeeded || store.loadBaseline() == nil else {
            return
        }

        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: Date())
        let engine = StressEngine(config: store.loadConfig())

        let baseline = PersonalBaseline(
            computedAt: Date(),
            windowDays: 14,
            sdnnRange: TypicalRange(median: 52.0, q25: 44.0, q75: 62.0, sampleCount: 42),
            restingHeartRateRange: TypicalRange(median: 60.0, q25: 57.0, q75: 63.0, sampleCount: 14),
            nightSDNNRange: TypicalRange(median: 58.0, q25: 50.0, q75: 66.0, sampleCount: 14),
            wristTemperatureRange: TypicalRange(median: 0.0, q25: -0.15, q75: 0.15, sampleCount: 14),
            respiratoryRateRange: TypicalRange(median: 14.2, q25: 13.5, q75: 15.0, sampleCount: 14),
            sleepDurationMedianHours: 7.4
        )

        let readiness = MorningReadiness(
            date: startOfDay,
            score: 82.0,
            level: .optimal,
            sensitivityMultiplier: 1.0,
            contributingFactors: [],
            sleepDurationHours: 7.3
        )

        let input = makeMockDaytimeInput(startOfDay: startOfDay)
        let evalResult = engine.evaluateTimeline(input: input, baseline: baseline, readiness: readiness)
        let summary = WrapUpGenerator().generateBedtimeSummary(
            points: evalResult.points,
            bedtimeDate: startOfDay.addingTimeInterval(23.5 * 3600.0)
        )

        store.saveBaseline(baseline)
        store.saveReadiness(readiness)
        store.saveTodayTimeline(evalResult.points)
        store.saveAuditEntries(evalResult.auditLog)
        store.saveBedtimeSummary(summary)
        #endif
    }

    public static func makeMockDaytimeInput(startOfDay: Date = Calendar.current.startOfDay(for: Date())) -> DaytimePhysiologyInput {
        var heartRates: [HeartRateSample] = []
        var sdnnSamples: [SDNNSample] = []
        var stepSamples: [StepCountSample] = []

        // 08:00 ～ 12:00 平穩早盤
        for step in 0..<24 {
            let ts = startOfDay.addingTimeInterval((8.0 * 3600.0) + Double(step * 600))
            heartRates.append(HeartRateSample(timestamp: ts, bpm: 61.0 + Double(step % 4)))
            stepSamples.append(StepCountSample(startDate: ts.addingTimeInterval(-600), endDate: ts, steps: 14))
        }
        sdnnSamples.append(SDNNSample(timestamp: startOfDay.addingTimeInterval(9.0 * 3600.0), sdnnMs: 55.0))

        // 13:30 ～ 15:30 下午久坐高壓緊繃波峰（心率 +30 bpm 以上，對應校準後緊繃區間）
        for step in 0..<12 {
            let ts = startOfDay.addingTimeInterval((13.5 * 3600.0) + Double(step * 600))
            let peakBPM = 86.0 + Double(min(step, 6)) * 1.5
            heartRates.append(HeartRateSample(timestamp: ts, bpm: peakBPM))
            stepSamples.append(StepCountSample(startDate: ts.addingTimeInterval(-600), endDate: ts, steps: 8))
        }
        sdnnSamples.append(SDNNSample(timestamp: startOfDay.addingTimeInterval(14.0 * 3600.0), sdnnMs: 31.0))

        // 17:10 午後回穩 SDNN 採樣
        sdnnSamples.append(SDNNSample(timestamp: startOfDay.addingTimeInterval(17.15 * 3600.0), sdnnMs: 46.0))

        // 18:00 ～ 18:40 傍晚通勤走路偽影（應被 Motion Gate 標記 activeFiltered 墨綠活動段）
        for step in 0..<4 {
            let ts = startOfDay.addingTimeInterval((18.0 * 3600.0) + Double(step * 600))
            heartRates.append(HeartRateSample(timestamp: ts, bpm: 112.0 + Double(step * 2)))
            stepSamples.append(StepCountSample(startDate: ts.addingTimeInterval(-600), endDate: ts, steps: 520))
        }

        // 19:30 ～ 21:30 晚間逐步回穩
        for step in 0..<12 {
            let ts = startOfDay.addingTimeInterval((19.5 * 3600.0) + Double(step * 600))
            heartRates.append(HeartRateSample(timestamp: ts, bpm: 65.0 - Double(step / 4)))
            stepSamples.append(StepCountSample(startDate: ts.addingTimeInterval(-600), endDate: ts, steps: 12))
        }
        sdnnSamples.append(SDNNSample(timestamp: startOfDay.addingTimeInterval(20.0 * 3600.0), sdnnMs: 51.0))

        let nap = NapInterval(
            startDate: startOfDay.addingTimeInterval(12.0 * 3600.0 + 40.0 * 60.0),
            endDate: startOfDay.addingTimeInterval(13.0 * 3600.0 + 10.0 * 60.0),
            durationMinutes: 30
        )

        return DaytimePhysiologyInput(
            heartRates: heartRates,
            sdnnSamples: sdnnSamples,
            stepSamples: stepSamples,
            napIntervals: [nap]
        )
    }

    public static func makeMockLatestNight(referenceDate: Date = Date()) -> NightlyVitalsSample {
        let dayStart = Calendar.current.startOfDay(for: referenceDate)
        func t(_ hour: Double) -> Date {
            dayStart.addingTimeInterval(hour * 3600.0)
        }

        let segments: [SleepStageInterval] = [
            SleepStageInterval(startDate: t(0.25), endDate: t(0.85), stage: .core),
            SleepStageInterval(startDate: t(0.85), endDate: t(1.45), stage: .deep),
            SleepStageInterval(startDate: t(1.45), endDate: t(1.75), stage: .rem),
            SleepStageInterval(startDate: t(1.75), endDate: t(2.55), stage: .core),
            SleepStageInterval(startDate: t(2.55), endDate: t(3.05), stage: .deep),
            SleepStageInterval(startDate: t(3.05), endDate: t(3.18), stage: .awake),
            SleepStageInterval(startDate: t(3.18), endDate: t(3.60), stage: .rem),
            SleepStageInterval(startDate: t(3.60), endDate: t(4.85), stage: .core),
            SleepStageInterval(startDate: t(4.85), endDate: t(5.15), stage: .deep),
            SleepStageInterval(startDate: t(5.15), endDate: t(5.70), stage: .rem),
            SleepStageInterval(startDate: t(5.70), endDate: t(5.80), stage: .awake),
            SleepStageInterval(startDate: t(5.80), endDate: t(6.90), stage: .core),
            SleepStageInterval(startDate: t(6.90), endDate: t(7.45), stage: .rem),
            SleepStageInterval(startDate: t(7.45), endDate: t(7.55), stage: .core),
        ]

        let nightmare = SuspectedNightmareEvent(
            id: "mock-nightmare-\(Int(t(3.05).timeIntervalSince1970))",
            timestamp: t(3.05),
            peakHeartRateBPM: 82.0,
            baselineSleepHeartRateBPM: 60.0,
            deltaBPM: 22.0,
            localDeltaBPM: 18.0,
            precedingStage: .rem,
            followedByAwake: true,
            confidence: .high,
            reason: "快速動眼期心率突升至 82 bpm（較睡眠中位數 +22 bpm），隨後伴隨短暫驚醒且無起身走動。"
        )

        return NightlyVitalsSample(
            date: dayStart,
            sleepDurationHours: 7.07,
            deepAndREMHours: 3.12,
            nightSDNNMs: 59.0,
            restingHeartRateBPM: 60.0,
            wristTemperatureCelsius: 0.08,
            respiratoryRateBrPM: 14.3,
            oxygenSaturation: 0.98,
            sleepStartDate: t(0.25),
            wakeDate: t(7.55),
            awakeDurationHours: 0.23,
            inBedDurationHours: 7.30,
            sleepStageSegments: segments,
            remDurationHours: 1.72,
            coreDurationHours: 3.95,
            deepDurationHours: 1.40,
            suspectedNightmares: [nightmare]
        )
    }
}
#endif
