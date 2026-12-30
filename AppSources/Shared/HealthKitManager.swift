import Foundation
import HealthKit
import StressCore

/// 封裝 HealthKit 授權、非同步查詢與 iPhone 端背景監聽（Watch 端零背景常駐，僅按需讀取）。
public final class HealthKitManager: @unchecked Sendable {
    public static let shared = HealthKitManager()

    private let store = HKHealthStore()
    private var activeObserverQueries: [HKObserverQuery] = []
    private let observerLock = NSLock()
    private var isBackgroundDeliveryEnabled = false

    public init() {}

    public var isHealthDataAvailable: Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    // MARK: - 授權

    public func requestAuthorization() async throws {
        guard isHealthDataAvailable else { return }

        var readTypes = Set<HKObjectType>([
            HKQuantityType(.heartRateVariabilitySDNN),
            HKQuantityType(.heartRate),
            HKQuantityType(.restingHeartRate),
            HKQuantityType(.stepCount),
            HKQuantityType(.appleSleepingWristTemperature),
            HKQuantityType(.respiratoryRate),
            HKQuantityType(.oxygenSaturation),
            HKCategoryType(.sleepAnalysis),
        ])
        #if os(iOS)
        readTypes.insert(HKCharacteristicType(.dateOfBirth))
        readTypes.insert(HKCharacteristicType(.biologicalSex))
        readTypes.insert(HKQuantityType(.height))
        readTypes.insert(HKQuantityType(.bodyMass))
        #endif

        #if os(watchOS)
        let shareTypes: Set<HKSampleType> = [HKObjectType.workoutType()]
        #else
        let shareTypes: Set<HKSampleType> = []
        #endif

        try await store.requestAuthorization(toShare: shareTypes, read: readTypes)
    }

    // MARK: - 日間生理數據抓取

    /// 讀取指定日期（00:00 至當下或隔日 00:00）的日間心率、SDNN、步數與日間午睡區間，轉譯為 `DaytimePhysiologyInput`。
    public func fetchDaytimeInput(for date: Date = Date()) async throws -> DaytimePhysiologyInput {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = min(Date(), calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? date)
        let sleepQueryStart = startOfDay.addingTimeInterval(-4.0 * 3600.0)

        async let heartRatesTask = fetchHeartRates(from: startOfDay, to: endOfDay)
        async let sdnnTask = fetchSDNN(from: startOfDay, to: endOfDay)
        async let stepsTask = fetchSteps(from: startOfDay, to: endOfDay)
        async let sleepsTask = fetchSleepCategories(from: sleepQueryStart, to: endOfDay)

        let (heartRates, sdnnSamples, stepSamples, sleepSamples) = try await (
            heartRatesTask, sdnnTask, stepsTask, sleepsTask
        )
        let napIntervals = extractNapIntervals(
            from: sleepSamples,
            startOfDay: startOfDay,
            endOfDay: endOfDay
        )

        return DaytimePhysiologyInput(
            heartRates: heartRates,
            sdnnSamples: sdnnSamples,
            stepSamples: stepSamples,
            napIntervals: napIntervals
        )
    }

    /// Watch 端背景輕量抓取：僅撈取最近 `hrMinutes` 分鐘心率／步數與最近 `sdnnHours` 小時 SDNN，降低背景耗電。
    public func fetchRecentDaytimeInput(
        now: Date = Date(),
        hrMinutes: Double = 60.0,
        sdnnHours: Double = 4.0
    ) async throws -> DaytimePhysiologyInput {
        let hrStart = now.addingTimeInterval(-hrMinutes * 60.0)
        let sdnnStart = now.addingTimeInterval(-sdnnHours * 3600.0)

        async let heartRatesTask = fetchHeartRates(from: hrStart, to: now)
        async let sdnnTask = fetchSDNN(from: sdnnStart, to: now)
        async let stepsTask = fetchSteps(from: hrStart, to: now)

        let (heartRates, sdnnSamples, stepSamples) = try await (
            heartRatesTask, sdnnTask, stepsTask
        )
        return DaytimePhysiologyInput(
            heartRates: heartRates,
            sdnnSamples: sdnnSamples,
            stepSamples: stepSamples,
            napIntervals: []
        )
    }

    public func fetchHistoricalSDNN(days: Int = 14, endingAt endDate: Date = Date()) async throws -> [SDNNSample] {
        let startDate = endDate.addingTimeInterval(-Double(days) * 86_400.0)
        return try await fetchSDNN(from: startDate, to: endDate)
    }

    public func fetchHistoricalSteps(days: Int = 14, endingAt endDate: Date = Date()) async throws -> [StepCountSample] {
        let startDate = endDate.addingTimeInterval(-Double(days) * 86_400.0)
        return try await fetchSteps(from: startDate, to: endDate)
    }

    public func fetchLatestHeartRate(withinMinutes: Double = 15.0) async throws -> HeartRateSample? {
        let now = Date()
        let start = now.addingTimeInterval(-withinMinutes * 60.0)
        let samples = try await fetchHeartRates(from: start, to: now)
        return samples.last
    }

    // MARK: - 夜間生命徵象抓取（過去 N 天）

    public func fetchNightlyVitals(
        days: Int = 14,
        endingAt endDate: Date = Date(),
        includeNightmareAnalysis: Bool = true
    ) async throws -> [NightlyVitalsSample] {
        let calendar = Calendar.current
        let startDate = calendar.startOfDay(for: endDate.addingTimeInterval(-Double(days) * 86_400.0))

        async let sleepSamples = fetchSleepCategories(from: startDate, to: endDate)
        async let rhrSamples = fetchQuantitySamples(
            identifier: .restingHeartRate,
            unit: HKUnit.count().unitDivided(by: .minute()),
            from: startDate,
            to: endDate
        )
        async let wristTempSamples = fetchQuantitySamples(
            identifier: .appleSleepingWristTemperature,
            unit: .degreeCelsius(),
            from: startDate,
            to: endDate
        )
        async let respSamples = fetchQuantitySamples(
            identifier: .respiratoryRate,
            unit: HKUnit.count().unitDivided(by: .minute()),
            from: startDate,
            to: endDate
        )
        async let spo2Samples = fetchQuantitySamples(
            identifier: .oxygenSaturation,
            unit: .percent(),
            from: startDate,
            to: endDate
        )
        async let allSDNN = fetchSDNN(from: startDate, to: endDate)
        // 睡眠心率中位數參與晨間恢復度評分，無論是否執行惡夢偵測皆須抓取夜間心率
        async let allHeartRates: [HeartRateSample] = fetchHeartRates(from: startDate, to: endDate)
        async let allSteps: [StepCountSample] = includeNightmareAnalysis ? fetchSteps(from: startDate, to: endDate) : []

        let (sleeps, rhrs, temps, resps, spo2s, sdnnList, heartRateList, stepList) = try await (
            sleepSamples, rhrSamples, wristTempSamples, respSamples, spo2Samples, allSDNN, allHeartRates, allSteps
        )

        let nightmareDetector = includeNightmareAnalysis
            ? NightmareDetector(config: AppGroupStore.shared.loadConfig())
            : nil

        // 依「起床日期」分組統整每晚生命徵象
        var results: [NightlyVitalsSample] = []
        for offset in 0..<days {
            guard let targetDay = calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: endDate)) else {
                continue
            }
            let nightWindowStart = targetDay.addingTimeInterval(-4.0 * 3600.0) // 前晚 20:00
            let nightWindowEnd = targetDay.addingTimeInterval(14.0 * 3600.0)  // 當日 14:00（避免晚起截斷）

            let daySleeps = sleeps.filter { $0.endDate >= nightWindowStart && $0.endDate <= nightWindowEnd }
            let asleepSamples = daySleeps.filter { isAsleepValue($0.value) }
            let asleepSegments = asleepSamples.map {
                SleepSegment(
                    startDate: $0.startDate,
                    endDate: $0.endDate,
                    isDeepOrREM: isDeepOrREMValue($0.value)
                )
            }
            let primaryEpisode = StressEngine.selectPrimarySleepEpisode(
                asleepSegments: asleepSegments,
                gapThresholdHours: 2.0
            )

            let asleepSeconds = primaryEpisode?.totalAsleepSeconds ?? 0
            let deepRemSeconds = primaryEpisode?.deepAndREMSeconds ?? 0
            let sleepStartDate = primaryEpisode?.primaryStart
            let wakeDate = primaryEpisode?.primaryEnd

            let awakeSeconds: TimeInterval
            let inBedSeconds: TimeInterval
            var stageSegments: [SleepStageInterval] = []
            var remHours: Double?
            var coreHours: Double?
            var deepHours: Double?

            if let primaryEpisode {
                let overlapStart = primaryEpisode.primaryStart.addingTimeInterval(-30.0 * 60.0)
                let overlapEnd = primaryEpisode.primaryEnd.addingTimeInterval(30.0 * 60.0)
                let primaryAwakeSamples = daySleeps.filter {
                    $0.value == HKCategoryValueSleepAnalysis.awake.rawValue &&
                    $0.endDate >= overlapStart && $0.startDate <= overlapEnd
                }
                let primaryInBedSamples = daySleeps.filter {
                    $0.value == HKCategoryValueSleepAnalysis.inBed.rawValue &&
                    $0.endDate >= overlapStart && $0.startDate <= overlapEnd
                }
                awakeSeconds = StressEngine.mergedDurationSeconds(for: primaryAwakeSamples.map { ($0.startDate, $0.endDate) })
                inBedSeconds = StressEngine.mergedDurationSeconds(for: primaryInBedSamples.map { ($0.startDate, $0.endDate) })

                // 擷取主睡眠起訖區間內的細分睡眠階段供甘特圖繪製
                let pStart = primaryEpisode.primaryStart
                let pEnd = primaryEpisode.primaryEnd
                let rawStageIntervals: [SleepStageInterval] = daySleeps.compactMap { sample in
                    guard let stageKind = mapSleepStageKind(sample.value) else { return nil }
                    let s = max(pStart, sample.startDate)
                    let e = min(pEnd, sample.endDate)
                    guard e > s else { return nil }
                    return SleepStageInterval(startDate: s, endDate: e, stage: stageKind)
                }

                let detailedStages = rawStageIntervals.filter {
                    $0.stage == .rem || $0.stage == .core || $0.stage == .deep
                }
                let hasDetailedStages = !detailedStages.isEmpty
                stageSegments = rawStageIntervals
                    .filter { segment in
                        if segment.stage == .asleepUnspecified && hasDetailedStages {
                            return !detailedStages.contains { d in
                                d.startDate < segment.endDate && d.endDate > segment.startDate
                            }
                        }
                        return true
                    }
                    .sorted { lhs, rhs in
                        if lhs.startDate != rhs.startDate {
                            return lhs.startDate < rhs.startDate
                        }
                        return lhs.stage.sortOrder < rhs.stage.sortOrder
                    }

                let remSec = StressEngine.mergedDurationSeconds(for: stageSegments.filter { $0.stage == .rem }.map { ($0.startDate, $0.endDate) })
                let coreSec = StressEngine.mergedDurationSeconds(for: stageSegments.filter { $0.stage == .core }.map { ($0.startDate, $0.endDate) })
                let deepSec = StressEngine.mergedDurationSeconds(for: stageSegments.filter { $0.stage == .deep }.map { ($0.startDate, $0.endDate) })

                remHours = remSec > 0 ? remSec / 3600.0 : nil
                coreHours = coreSec > 0 ? coreSec / 3600.0 : nil
                deepHours = deepSec > 0 ? deepSec / 3600.0 : nil
            } else {
                awakeSeconds = 0
                inBedSeconds = 0
            }

            let nightSDNNs: [SDNNSample] = {
                if let primaryEpisode {
                    let primarySDNNs = sdnnList.filter {
                        $0.timestamp >= primaryEpisode.primaryStart && $0.timestamp <= primaryEpisode.primaryEnd
                    }
                    if !primarySDNNs.isEmpty {
                        return primarySDNNs
                    }
                }
                return sdnnList.filter { $0.timestamp >= nightWindowStart && $0.timestamp <= nightWindowEnd }
            }()
            let avgNightSDNN = nightSDNNs.isEmpty
                ? nil
                : nightSDNNs.map(\.sdnnMs).reduce(0.0, +) / Double(nightSDNNs.count)

            // RHR 涵蓋該日完整 00:00～24:00，避免漏抓下午才更新的當日靜息心率
            let rhrDayStart = targetDay
            let rhrDayEnd = targetDay.addingTimeInterval(24.0 * 3600.0)
            let dayRHR = averageValue(in: rhrs, start: rhrDayStart, end: rhrDayEnd)
            let dayTemp = averageValue(in: temps, start: nightWindowStart, end: nightWindowEnd)
            let dayResp = averageValue(in: resps, start: nightWindowStart, end: nightWindowEnd)
            let daySpo2 = averageValue(in: spo2s, start: nightWindowStart, end: nightWindowEnd)

            // 至少要有睡眠或任何夜間指標才納入該日紀錄；有主睡眠時統一以起床日 startOfDay 為歸屬鍵
            let resolvedDate = wakeDate.map { calendar.startOfDay(for: $0) } ?? targetDay
            if asleepSeconds > 0 || dayRHR != nil || avgNightSDNN != nil {
                var suspectedNightmares: [SuspectedNightmareEvent] = []
                if let nightmareDetector,
                   let primaryEpisode,
                   !stageSegments.isEmpty {
                    let pStart = primaryEpisode.primaryStart
                    let pEnd = primaryEpisode.primaryEnd
                    let nightHRs = heartRateList.filter { $0.timestamp >= pStart && $0.timestamp <= pEnd }
                    let nightSteps = stepList.filter { $0.endDate >= pStart && $0.startDate <= pEnd }
                    suspectedNightmares = nightmareDetector.detectSuspectedNightmares(
                        sleepStageSegments: stageSegments,
                        heartRates: nightHRs,
                        stepSamples: nightSteps,
                        primaryStart: pStart,
                        primaryEnd: pEnd
                    )
                }

                let nightHRValues: [Double] = {
                    guard let s = sleepStartDate, let e = wakeDate, e > s else { return [] }
                    return heartRateList
                        .filter { $0.timestamp >= s && $0.timestamp <= e }
                        .map(\.bpm)
                        .sorted()
                }()
                let sleepingHRMedian: Double? = nightHRValues.isEmpty
                    ? nil
                    : (nightHRValues.count % 2 == 1
                        ? nightHRValues[nightHRValues.count / 2]
                        : (nightHRValues[nightHRValues.count / 2 - 1] + nightHRValues[nightHRValues.count / 2]) / 2.0)

                let resolvedInBedSeconds = inBedSeconds > 0 ? inBedSeconds : (asleepSeconds + awakeSeconds)

                results.append(NightlyVitalsSample(
                    date: resolvedDate,
                    sleepDurationHours: asleepSeconds / 3600.0,
                    deepAndREMHours: deepRemSeconds > 0 ? deepRemSeconds / 3600.0 : nil,
                    nightSDNNMs: avgNightSDNN,
                    restingHeartRateBPM: dayRHR,
                    wristTemperatureCelsius: dayTemp,
                    respiratoryRateBrPM: dayResp,
                    oxygenSaturation: daySpo2,
                    sleepStartDate: sleepStartDate,
                    wakeDate: wakeDate,
                    awakeDurationHours: awakeSeconds > 0 ? awakeSeconds / 3600.0 : nil,
                    inBedDurationHours: resolvedInBedSeconds > 0 ? resolvedInBedSeconds / 3600.0 : nil,
                    sleepStageSegments: stageSegments,
                    remDurationHours: remHours,
                    coreDurationHours: coreHours,
                    deepDurationHours: deepHours,
                    sleepingHeartRateMedian: sleepingHRMedian,
                    suspectedNightmares: suspectedNightmares
                ))
            }
        }

        return results.sorted { $0.date < $1.date }
    }

    // MARK: - 身體檔案讀取（僅 iOS 呼叫，失敗或鎖機時保留既有快取）

    public func fetchUserBiometrics(merging existing: UserBiometrics, now: Date = Date()) async -> UserBiometrics {
        guard isHealthDataAvailable else { return existing }

        var rawAge: Int?
        do {
            let dob = try store.dateOfBirthComponents()
            if let birthDate = Calendar.current.date(from: dob) {
                rawAge = Calendar.current.dateComponents([.year], from: birthDate, to: now).year
            }
        } catch {
            // 讀取失敗或未授權時由 existing.merging 保留原值
        }

        var rawSex: BiologicalSex = .notSet
        do {
            let sexObject = try store.biologicalSex()
            switch sexObject.biologicalSex {
            case .female: rawSex = .female
            case .male: rawSex = .male
            case .other: rawSex = .other
            case .notSet: rawSex = .notSet
            @unknown default: rawSex = .notSet
            }
        } catch {
            // 讀取失敗或未授權時由 existing.merging 保留原值
        }

        let rawHeight = try? await fetchLatestQuantitySample(identifier: .height, unit: .meterUnit(with: .centi))
        let rawWeight = try? await fetchLatestQuantitySample(identifier: .bodyMass, unit: .gramUnit(with: .kilo))

        return existing.merging(
            ageYears: rawAge,
            biologicalSex: rawSex,
            heightCm: rawHeight,
            weightKg: rawWeight,
            now: now
        )
    }

    private func fetchLatestQuantitySample(identifier: HKQuantityTypeIdentifier, unit: HKUnit) async throws -> Double? {
        let type = HKQuantityType(identifier)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: nil, limit: 1, sortDescriptors: [sort]) { _, results, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let value = (results?.first as? HKQuantitySample)?.quantity.doubleValue(for: unit)
                continuation.resume(returning: value)
            }
            store.execute(query)
        }
    }

    // MARK: - 背景監聽（iPhone / Watch 共用）

    /// 啟用 `HKObserverQuery` 背景送達（含防重複註冊保護）；於 `await onNewData()` 完成後才呼叫 `completionHandler()`。
    public func enableBackgroundDelivery(onNewData: @escaping @Sendable () async -> Void) {
        guard isHealthDataAvailable else { return }

        let shouldRegister: Bool = observerLock.withLock {
            if isBackgroundDeliveryEnabled { return false }
            isBackgroundDeliveryEnabled = true
            return true
        }
        guard shouldRegister else { return }

        let monitoredConfigs: [(type: HKSampleType, frequency: HKUpdateFrequency)] = [
            (HKQuantityType(.heartRateVariabilitySDNN), .immediate),
            (HKQuantityType(.heartRate), .immediate),
            (HKCategoryType(.sleepAnalysis), .immediate),
        ]

        for config in monitoredConfigs {
            let query = HKObserverQuery(sampleType: config.type, predicate: nil) { _, completionHandler, error in
                if error != nil {
                    completionHandler()
                    return
                }
                Task {
                    await onNewData()
                    completionHandler()
                }
            }
            observerLock.withLock {
                activeObserverQueries.append(query)
            }
            store.execute(query)
            store.enableBackgroundDelivery(for: config.type, frequency: config.frequency) { _, _ in }
        }
    }

    // MARK: - 私有 HealthKit 查詢輔助函式

    private func fetchHeartRates(from start: Date, to end: Date) async throws -> [HeartRateSample] {
        let unit = HKUnit.count().unitDivided(by: .minute())
        let samples = try await fetchQuantitySamples(identifier: .heartRate, unit: unit, from: start, to: end)
        return samples.map { HeartRateSample(timestamp: $0.date, bpm: $0.value) }
    }

    private func fetchSDNN(from start: Date, to end: Date) async throws -> [SDNNSample] {
        let samples = try await fetchQuantitySamples(
            identifier: .heartRateVariabilitySDNN,
            unit: .secondUnit(with: .milli),
            from: start,
            to: end
        )
        return samples.map { SDNNSample(timestamp: $0.date, sdnnMs: $0.value) }
    }

    /// 使用 `HKStatisticsCollectionQuery`（5 分鐘 interval + `.cumulativeSum`）自動去重 iPhone 與 Watch 雙來源步數。
    private func fetchSteps(from start: Date, to end: Date) async throws -> [StepCountSample] {
        let type = HKQuantityType(.stepCount)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let interval = DateComponents(minute: 5)

        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsCollectionQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum,
                anchorDate: start,
                intervalComponents: interval
            )
            query.initialResultsHandler = { [weak self] query, collection, error in
                defer { self?.store.stop(query) }
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                var mapped: [StepCountSample] = []
                collection?.enumerateStatistics(from: start, to: end) { stats, _ in
                    let count = Int((stats.sumQuantity()?.doubleValue(for: .count()) ?? 0).rounded())
                    if count > 0 {
                        mapped.append(StepCountSample(
                            startDate: stats.startDate,
                            endDate: stats.endDate,
                            steps: count
                        ))
                    }
                }
                continuation.resume(returning: mapped)
            }
            store.execute(query)
        }
    }

    private func fetchQuantitySamples(
        identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        from start: Date,
        to end: Date
    ) async throws -> [(date: Date, value: Double)] {
        let type = HKQuantityType(identifier)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)

        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: [sort]) { _, results, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let mapped = (results as? [HKQuantitySample] ?? []).map { sample in
                    (date: sample.endDate, value: sample.quantity.doubleValue(for: unit))
                }
                continuation.resume(returning: mapped)
            }
            store.execute(query)
        }
    }

    private func fetchSleepCategories(from start: Date, to end: Date) async throws -> [HKCategorySample] {
        let type = HKCategoryType(.sleepAnalysis)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)

        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: [sort]) { _, results, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: results as? [HKCategorySample] ?? [])
            }
            store.execute(query)
        }
    }

    private func extractNapIntervals(
        from sleepSamples: [HKCategorySample],
        startOfDay: Date,
        endOfDay: Date
    ) -> [NapInterval] {
        let asleepSamples = sleepSamples.filter { isAsleepValue($0.value) }
        guard !asleepSamples.isEmpty else { return [] }

        let asleepSegments = asleepSamples.map {
            SleepSegment(
                startDate: $0.startDate,
                endDate: $0.endDate,
                isDeepOrREM: isDeepOrREMValue($0.value)
            )
        }
        let primaryEpisode = StressEngine.selectPrimarySleepEpisode(
            asleepSegments: asleepSegments,
            gapThresholdHours: 2.0
        )

        let napEarliestStart: Date
        let napLatestEnd: Date
        if let primary = primaryEpisode {
            napEarliestStart = max(startOfDay, primary.primaryEnd.addingTimeInterval(30.0 * 60.0))
            napLatestEnd = endOfDay
        } else {
            napEarliestStart = startOfDay.addingTimeInterval(10.0 * 3600.0)
            napLatestEnd = min(endOfDay, startOfDay.addingTimeInterval(21.0 * 3600.0))
        }

        let candidateSegments = asleepSegments
            .filter { seg in
                if let primary = primaryEpisode {
                    let overlapsPrimary = seg.endDate > primary.primaryStart && seg.startDate < primary.primaryEnd
                    if overlapsPrimary { return false }
                }
                return seg.startDate >= napEarliestStart && seg.endDate <= napLatestEnd && seg.endDate > seg.startDate
            }
            .sorted { $0.startDate < $1.startDate }

        guard let first = candidateSegments.first else { return [] }

        var groups: [[SleepSegment]] = []
        var currentGroup: [SleepSegment] = [first]
        var currentMaxEnd = first.endDate

        for seg in candidateSegments.dropFirst() {
            if seg.startDate.timeIntervalSince(currentMaxEnd) <= 15.0 * 60.0 {
                currentGroup.append(seg)
                currentMaxEnd = max(currentMaxEnd, seg.endDate)
            } else {
                groups.append(currentGroup)
                currentGroup = [seg]
                currentMaxEnd = seg.endDate
            }
        }
        groups.append(currentGroup)

        return groups.compactMap { group in
            let mergedSec = StressEngine.mergedDurationSeconds(for: group.map { ($0.startDate, $0.endDate) })
            let durationMinutes = Int((mergedSec / 60.0).rounded())
            guard durationMinutes >= 15,
                  let start = group.map(\.startDate).min(),
                  let end = group.map(\.endDate).max() else {
                return nil
            }
            return NapInterval(startDate: start, endDate: end, durationMinutes: durationMinutes)
        }
    }

    private func averageValue(in samples: [(date: Date, value: Double)], start: Date, end: Date) -> Double? {
        let filtered = samples.filter { $0.date >= start && $0.date <= end }
        guard !filtered.isEmpty else { return nil }
        return filtered.map(\.value).reduce(0.0, +) / Double(filtered.count)
    }

    private func isAsleepValue(_ rawValue: Int) -> Bool {
        rawValue == HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue
            || rawValue == HKCategoryValueSleepAnalysis.asleepCore.rawValue
            || rawValue == HKCategoryValueSleepAnalysis.asleepDeep.rawValue
            || rawValue == HKCategoryValueSleepAnalysis.asleepREM.rawValue
    }

    private func isDeepOrREMValue(_ rawValue: Int) -> Bool {
        rawValue == HKCategoryValueSleepAnalysis.asleepDeep.rawValue
            || rawValue == HKCategoryValueSleepAnalysis.asleepREM.rawValue
    }

    private func mapSleepStageKind(_ rawValue: Int) -> SleepStageKind? {
        switch rawValue {
        case HKCategoryValueSleepAnalysis.awake.rawValue:
            return .awake
        case HKCategoryValueSleepAnalysis.asleepREM.rawValue:
            return .rem
        case HKCategoryValueSleepAnalysis.asleepCore.rawValue:
            return .core
        case HKCategoryValueSleepAnalysis.asleepDeep.rawValue:
            return .deep
        case HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue:
            return .asleepUnspecified
        default:
            return nil
        }
    }
}
