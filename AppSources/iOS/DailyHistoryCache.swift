import Foundation
import SwiftUI
import StressCore

/// 單日詳細檢視快照，供三個詳細分析子頁跨日切換時共用快取。
public struct DayDetailSnapshot {
    public let date: Date
    public let daytimeInput: DaytimePhysiologyInput?
    public let timelinePoints: [TimelinePoint]
    public let latestNight: NightlyVitalsSample?
    public let readiness: MorningReadiness?
    public let dailySummary: BedtimeSummary?
    public let energySummary: EnergySummary?
    public let baseline: PersonalBaseline?

    public init(
        date: Date,
        daytimeInput: DaytimePhysiologyInput?,
        timelinePoints: [TimelinePoint],
        latestNight: NightlyVitalsSample?,
        readiness: MorningReadiness?,
        dailySummary: BedtimeSummary? = nil,
        energySummary: EnergySummary? = nil,
        baseline: PersonalBaseline? = nil
    ) {
        self.date = date
        self.daytimeInput = daytimeInput
        self.timelinePoints = timelinePoints
        self.latestNight = latestNight
        self.readiness = readiness
        self.dailySummary = dailySummary
        self.energySummary = energySummary
        self.baseline = baseline
    }
}

/// 跨日（最多回溯 14 天，`dayOffset` 範圍 `-13...0`）快取管理器。
@MainActor
public final class DailyHistoryCache: ObservableObject {
    public static let shared = DailyHistoryCache()

    @Published public private(set) var snapshots: [Int: DayDetailSnapshot] = [:]
    @Published public private(set) var loadingOffsets: Set<Int> = []

    private var nightlyByStartOfDay: [Date: NightlyVitalsSample] = [:]
    private var hasPreloadedNightly = false
    private var nightlyPreloadTask: Task<Void, Never>?
    private var lastSeededDay: Date?
    private var lastConfig: AlgorithmConfig?
    private var isPreloadingYesterday = false

    public init() {}

    /// 清除所有已快取的每日快照，供設定變更後即時重算使用。
    public func invalidateAll() {
        snapshots.removeAll()
        nightlyByStartOfDay.removeAll()
        hasPreloadedNightly = false
        nightlyPreloadTask?.cancel()
        nightlyPreloadTask = nil
    }

    /// 注入主頁已載入的「今天」（offset == 0）資料，確保點進詳細頁零延遲渲染。
    public func seedToday(
        daytimeInput: DaytimePhysiologyInput?,
        timelinePoints: [TimelinePoint],
        latestNight: NightlyVitalsSample?,
        readiness: MorningReadiness?
    ) {
        let today = Calendar.current.startOfDay(for: Date())
        let currentConfig = AppGroupStore.shared.loadConfig()

        let crossedMidnight = lastSeededDay.map { !Calendar.current.isDate(today, inSameDayAs: $0) } ?? false
        let configChanged = lastConfig.map { $0 != currentConfig } ?? false
        let previousTodaySnap = snapshots[0]
        let previousDay = lastSeededDay
        if crossedMidnight || configChanged {
            snapshots.removeAll()
            if crossedMidnight {
                nightlyByStartOfDay.removeAll()
                hasPreloadedNightly = false
                nightlyPreloadTask?.cancel()
                nightlyPreloadTask = nil
                if !configChanged,
                   let previousTodaySnap,
                   let previousDay,
                   let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today),
                   Calendar.current.isDate(previousDay, inSameDayAs: yesterday) {
                    snapshots[-1] = previousTodaySnap
                }
            }
        }
        lastSeededDay = today
        lastConfig = currentConfig

        let summary = computeDailySummary(
            for: today,
            points: timelinePoints,
            readiness: readiness,
            nightly: latestNight
        )
        let effectiveReadiness = resolveEffectiveReadiness(readiness, nightly: latestNight)
        let baseline = AppGroupStore.shared.loadBaseline()
        let energySummary = buildEnergySummary(
            forOffset: 0,
            timeline: timelinePoints,
            readiness: effectiveReadiness,
            latestNight: latestNight,
            daytimeInput: daytimeInput,
            baseline: baseline,
            config: currentConfig
        )

        snapshots[0] = DayDetailSnapshot(
            date: today,
            daytimeInput: daytimeInput,
            timelinePoints: timelinePoints,
            latestNight: latestNight,
            readiness: readiness,
            dailySummary: summary,
            energySummary: energySummary,
            baseline: baseline
        )
        persistEndingHPIfValid(
            offset: 0,
            date: today,
            energySummary: energySummary,
            isPendingSleep: effectiveReadiness?.isPendingSleep ?? true,
            daytimeInput: daytimeInput
        )

        if effectiveReadiness?.isPendingSleep == true,
           snapshots[-1] == nil,
           !isPreloadingYesterday,
           !loadingOffsets.contains(-1) {
            isPreloadingYesterday = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.isPreloadingYesterday = false }
                await self.loadDay(offset: -1, baseline: baseline)
                guard self.snapshots[-1]?.energySummary != nil,
                      let currentToday = self.snapshots[0],
                      Calendar.current.isDateInToday(currentToday.date) else {
                    return
                }
                let refreshedEffectiveReadiness = self.resolveEffectiveReadiness(
                    currentToday.readiness,
                    nightly: currentToday.latestNight
                )
                let refreshedBaseline = currentToday.baseline ?? AppGroupStore.shared.loadBaseline()
                let refreshedEnergy = self.buildEnergySummary(
                    forOffset: 0,
                    timeline: currentToday.timelinePoints,
                    readiness: refreshedEffectiveReadiness,
                    latestNight: currentToday.latestNight,
                    daytimeInput: currentToday.daytimeInput,
                    baseline: refreshedBaseline,
                    config: currentConfig
                )
                self.snapshots[0] = DayDetailSnapshot(
                    date: currentToday.date,
                    daytimeInput: currentToday.daytimeInput,
                    timelinePoints: currentToday.timelinePoints,
                    latestNight: currentToday.latestNight,
                    readiness: currentToday.readiness,
                    dailySummary: currentToday.dailySummary,
                    energySummary: refreshedEnergy,
                    baseline: refreshedBaseline
                )
                self.persistEndingHPIfValid(
                    offset: 0,
                    date: currentToday.date,
                    energySummary: refreshedEnergy,
                    isPendingSleep: refreshedEffectiveReadiness?.isPendingSleep ?? true,
                    daytimeInput: currentToday.daytimeInput
                )
                if let refreshedEnergy {
                    let isPending = refreshedEffectiveReadiness?.isPendingSleep ?? true
                    let isUnresolvedFallback80 = isPending && refreshedEnergy.isUnwornSleepFallback && !refreshedEnergy.isOvernightCarryOver
                    if !isUnresolvedFallback80 {
                        let now = Date()
                        let latestValid = currentToday.timelinePoints.last(where: { $0.state != .activeFiltered })
                        let watchSnapshot = WatchDailySnapshot(
                            dateKey: WatchDailySnapshot.dateKey(for: now),
                            syncedAt: now,
                            currentHP: refreshedEnergy.currentHP,
                            startingHP: refreshedEnergy.wakeStartHP,
                            statusGrade: refreshedEnergy.statusGrade,
                            pressureDrain: refreshedEnergy.totalStressDrain,
                            activityDrain: refreshedEnergy.totalActivityDrain,
                            recoveryGain: refreshedEnergy.totalRecoveryGain,
                            isUnwornSleepFallback: refreshedEnergy.isUnwornSleepFallback,
                            isOvernightCarryOver: refreshedEnergy.isOvernightCarryOver,
                            stressScore: latestValid?.stressScore,
                            stressState: latestValid?.state ?? .calm,
                            morningReadinessScore: isPending ? nil : currentToday.readiness?.score,
                            readinessLevel: isPending ? nil : currentToday.readiness?.level,
                            isPendingSleep: isPending,
                            stressCurve: WatchDailySnapshot.downsampleCurve(
                                currentToday.timelinePoints.filter { $0.state != .activeFiltered }.map { ($0.timestamp, $0.stressScore) },
                                maxPoints: 24
                            ),
                            energyCurve: WatchDailySnapshot.downsampleCurve(
                                refreshedEnergy.points.map { ($0.timestamp, $0.hp) },
                                maxPoints: 24
                            ),
                            baseline: refreshedBaseline
                        )
                        AppGroupStore.shared.saveWatchDailySnapshot(watchSnapshot)
                        WatchConfigSync.shared.pushSnapshotToWatch(watchSnapshot, now: now)
                    }
                }
            }
        }
        if let latestNight {
            let key = Calendar.current.startOfDay(for: latestNight.wakeDate ?? latestNight.date)
            if let existing = nightlyByStartOfDay[key] {
                // 禁止較舊或空睡眠覆蓋已有的有效主睡眠
                if existing.sleepDurationHours < 1.0 || latestNight.sleepDurationHours >= 1.0 {
                    nightlyByStartOfDay[key] = latestNight
                }
            } else {
                nightlyByStartOfDay[key] = latestNight
            }
        }
    }

    public func snapshot(for offset: Int) -> DayDetailSnapshot? {
        snapshots[offset]
    }

    public func isLoading(offset: Int) -> Bool {
        loadingOffsets.contains(offset)
    }

    /// 依 `dayOffset`（`-13...0`）載入並快取單日夜間與日間生理資料。
    public func loadDay(offset: Int, baseline: PersonalBaseline?) async {
        let clamped = min(0, max(-13, offset))
        let existingSnapshot = snapshots[clamped]
        let isTodayPending = (clamped == 0 && (existingSnapshot?.readiness?.isPendingSleep ?? true))
        if existingSnapshot != nil && !isTodayPending {
            return
        }
        if loadingOffsets.contains(clamped) {
            return
        }

        loadingOffsets.insert(clamped)
        defer { loadingOffsets.remove(clamped) }

        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let targetDate = calendar.date(byAdding: .day, value: clamped, to: todayStart) ?? todayStart

        let config = AppGroupStore.shared.loadConfig()
        let engine = StressEngine(config: config)

        #if DEBUG && targetEnvironment(simulator)
        let night = MockDataSeeder.makeMockLatestNight(referenceDate: targetDate)
        let daytime = MockDataSeeder.makeMockDaytimeInput(startOfDay: targetDate)
        let readiness: MorningReadiness? = baseline.map {
            engine.evaluateMorningReadiness(latestNight: night, baseline: $0)
        }
        let timeline = baseline.map {
            engine.evaluateTimeline(input: daytime, baseline: $0, readiness: readiness).points
        } ?? []
        let summary = computeDailySummary(
            for: targetDate,
            points: timeline,
            readiness: readiness,
            nightly: night
        )
        let effectiveReadiness = resolveEffectiveReadiness(readiness, nightly: night)
        let energySummary = timeline.isEmpty ? nil : EnergyBatteryEngine(config: config).evaluateDailyEnergy(
            timeline: timeline,
            readiness: effectiveReadiness,
            baseline: baseline,
            napIntervals: daytime.napIntervals
        )
        snapshots[clamped] = DayDetailSnapshot(
            date: targetDate,
            daytimeInput: daytime,
            timelinePoints: timeline,
            latestNight: night,
            readiness: readiness,
            dailySummary: summary,
            energySummary: energySummary
        )
        return
        #else
        guard let baseline else {
            return
        }

        // 1. Single-Flight 預載 14 天夜間生命徵象並依 startOfDay 快取；若今日仍為待結算則強制重查今日睡眠
        await ensureNightlyPreloaded(forceRefreshToday: isTodayPending)

        let matchedNight = nightlyByStartOfDay[targetDate]
        let validNight: NightlyVitalsSample? = matchedNight.flatMap { n in
            (n.sleepDurationHours > 0 || n.restingHeartRateBPM != nil || n.nightSDNNMs != nil) ? n : nil
        }

        // 若原有快照已結算有效睡眠，禁止被空的 validNight 反向覆蓋
        if clamped == 0,
           let existing = existingSnapshot,
           existing.readiness?.isPendingSleep == false,
           (validNight == nil || (validNight?.sleepDurationHours ?? 0) < 1.0) {
            return
        }

        // 2. 抓取指定日期的日間生理資料並於背景執行緒計算 StressCore 模型
        let daytime = try? await HealthKitManager.shared.fetchDaytimeInput(for: targetDate)
        let targetDateKey = WatchDailySnapshot.dateKey(for: targetDate, calendar: calendar)
        let frozenRecord: DailyFrozenSnapshotRecord? = clamped < 0
            ? AppGroupStore.shared.loadDailyFrozenSnapshot(for: targetDateKey)
            : nil
        let activeFrozen: DailyFrozenSnapshotRecord? = (frozenRecord?.readiness.isPendingSleep == false) ? frozenRecord : nil
        let effectiveBaseline = activeFrozen?.baseline ?? baseline
        let biometrics = AppGroupStore.shared.loadUserBiometrics()
        let preferences = AppGroupStore.shared.loadUserPreferences()
        let targetSleepHours = preferences.targetSleepHoursOverride
            ?? ScheduleLearner.defaultTargetSleepHours(for: biometrics)
        let learnedSchedule = ScheduleLearner.resolveSchedule(
            existing: AppGroupStore.shared.loadLearnedSchedule(),
            preferences: preferences,
            biometrics: biometrics
        )

        let computed = await Task.detached(priority: .userInitiated) {
            let bgEngine = StressEngine(config: config)
            let readiness: MorningReadiness? = activeFrozen?.readiness ?? bgEngine.evaluateMorningReadiness(
                latestNight: validNight,
                baseline: effectiveBaseline,
                schedule: learnedSchedule,
                targetSleepHours: targetSleepHours
            )
            let timeline: [TimelinePoint]
            if let daytime {
                timeline = bgEngine.evaluateTimeline(
                    input: daytime,
                    baseline: effectiveBaseline,
                    readiness: readiness,
                    schedule: learnedSchedule
                ).points
            } else {
                timeline = []
            }

            let effectiveReadiness: MorningReadiness?
            if let readiness {
                if readiness.wakeDate == nil, let wake = validNight?.wakeDate {
                    effectiveReadiness = MorningReadiness(
                        date: readiness.date,
                        score: readiness.score,
                        level: readiness.level,
                        sensitivityMultiplier: readiness.sensitivityMultiplier,
                        contributingFactors: readiness.contributingFactors,
                        sleepDurationHours: readiness.sleepDurationHours,
                        sleepStartDate: readiness.sleepStartDate ?? validNight?.sleepStartDate,
                        wakeDate: wake,
                        isPendingSleep: readiness.isPendingSleep
                    )
                } else {
                    effectiveReadiness = readiness
                }
            } else {
                effectiveReadiness = nil
            }

            let summary: BedtimeSummary?
            if timeline.isEmpty {
                summary = nil
            } else {
                let bedtimeDate = Calendar.current.date(
                    bySettingHour: learnedSchedule.effectiveSettleMinutes / 60,
                    minute: learnedSchedule.effectiveSettleMinutes % 60,
                    second: 0,
                    of: targetDate
                ) ?? targetDate
                summary = WrapUpGenerator().generateBedtimeSummary(
                    points: timeline,
                    bedtimeDate: bedtimeDate,
                    readiness: effectiveReadiness
                )
            }

            return (readiness: readiness, timeline: timeline, summary: summary)
        }.value

        let energySummary = buildEnergySummary(
            forOffset: clamped,
            timeline: computed.timeline,
            readiness: computed.readiness,
            latestNight: validNight,
            daytimeInput: daytime,
            baseline: effectiveBaseline,
            config: config
        )

        snapshots[clamped] = DayDetailSnapshot(
            date: targetDate,
            daytimeInput: daytime,
            timelinePoints: computed.timeline,
            latestNight: validNight,
            readiness: computed.readiness,
            dailySummary: computed.summary,
            energySummary: energySummary,
            baseline: effectiveBaseline
        )
        persistEndingHPIfValid(
            offset: clamped,
            date: targetDate,
            energySummary: energySummary,
            isPendingSleep: computed.readiness?.isPendingSleep ?? true,
            daytimeInput: daytime
        )
        #endif
    }

    private func ensureNightlyPreloaded(forceRefreshToday: Bool = false) async {
        if hasPreloadedNightly && !forceRefreshToday { return }
        if let existingTask = nightlyPreloadTask {
            await existingTask.value
            return
        }
        let daysToFetch = hasPreloadedNightly ? 2 : 14
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            if let nights = try? await HealthKitManager.shared.fetchNightlyVitals(days: daysToFetch) {
                let calendar = Calendar.current
                for item in nights {
                    let key = calendar.startOfDay(for: item.wakeDate ?? item.date)
                    if let existing = self.nightlyByStartOfDay[key] {
                        if existing.sleepDurationHours < 1.0 || item.sleepDurationHours >= 1.0 {
                            self.nightlyByStartOfDay[key] = item
                        }
                    } else {
                        self.nightlyByStartOfDay[key] = item
                    }
                }
            }
            self.hasPreloadedNightly = true
            self.nightlyPreloadTask = nil
        }
        nightlyPreloadTask = task
        await task.value
    }

    /// 共用能量血量組裝器：僅從記憶體已快取的 `(offset - 7)...(offset - 1)` 推導未戴錶補值，嚴禁觸發連鎖抓取。
    public func buildEnergySummary(
        forOffset offset: Int,
        timeline: [TimelinePoint],
        readiness: MorningReadiness?,
        latestNight: NightlyVitalsSample?,
        daytimeInput: DaytimePhysiologyInput?,
        baseline: PersonalBaseline?,
        config: AlgorithmConfig? = nil
    ) -> EnergySummary? {
        guard !timeline.isEmpty else { return nil }
        let resolvedConfig = config ?? AppGroupStore.shared.loadConfig()
        let effectiveReadiness = resolveEffectiveReadiness(readiness, nightly: latestNight)
        let isPending = (effectiveReadiness == nil || effectiveReadiness?.isPendingSleep == true)

        var prevEndingHP: Double?
        var wearGapHours: Double?
        if isPending {
            if let prevSnap = snapshots[offset - 1], let prevEnergy = prevSnap.energySummary {
                prevEndingHP = prevEnergy.currentHP
                if let prevLastHR = prevSnap.daytimeInput?.heartRates.sorted(by: { $0.timestamp < $1.timestamp }).last?.timestamp {
                    let firstCurrHR = daytimeInput?.heartRates.sorted(by: { $0.timestamp < $1.timestamp }).first?.timestamp ?? Date()
                    wearGapHours = max(0.0, firstCurrHR.timeIntervalSince(prevLastHR) / 3600.0)
                }
            } else {
                let cal = Calendar.current
                let todayStart = cal.startOfDay(for: Date())
                if let prevDate = cal.date(byAdding: .day, value: offset - 1, to: todayStart) {
                    let prevKey = WatchDailySnapshot.dateKey(for: prevDate, calendar: cal)
                    if let record = AppGroupStore.shared.loadDailyEndingHP(for: prevKey) {
                        prevEndingHP = record.endingHP
                        if let prevLastHR = record.lastSampleDate {
                            let firstCurrHR = daytimeInput?.heartRates.sorted(by: { $0.timestamp < $1.timestamp }).first?.timestamp ?? Date()
                            wearGapHours = max(0.0, firstCurrHR.timeIntervalSince(prevLastHR) / 3600.0)
                        }
                    }
                }
            }
        }

        let biometrics = AppGroupStore.shared.loadUserBiometrics()
        let preferences = AppGroupStore.shared.loadUserPreferences()
        let activityMultiplier = ScheduleLearner.combinedActivityMultiplier(
            biometrics: biometrics,
            sensitivity: preferences.activityDrainSensitivity
        )
        let recentEnergyDays: [(wakeStartHP: Double, isUnwornSleepFallback: Bool, isPendingSleep: Bool)] = ((offset - 7)...(offset - 1)).compactMap { off in
            guard let snap = snapshots[off], let energy = snap.energySummary else { return nil }
            return (energy.wakeStartHP, energy.isUnwornSleepFallback, snap.readiness?.isPendingSleep ?? true)
        }
        let unwornFallbackHP = ScheduleLearner.unwornFallbackWakeHP(recentDays: recentEnergyDays)

        return EnergyBatteryEngine(config: resolvedConfig).evaluateDailyEnergy(
            timeline: timeline,
            readiness: effectiveReadiness,
            baseline: baseline,
            napIntervals: daytimeInput?.napIntervals ?? [],
            previousDayEndingHP: prevEndingHP,
            overnightWearGapHours: wearGapHours,
            activityMultiplier: activityMultiplier,
            unwornFallbackHP: unwornFallbackHP
        )
    }

    private func persistEndingHPIfValid(
        offset: Int,
        date: Date,
        energySummary: EnergySummary?,
        isPendingSleep: Bool,
        daytimeInput: DaytimePhysiologyInput?
    ) {
        guard let energySummary, !energySummary.points.isEmpty else { return }
        if offset == 0,
           isPendingSleep,
           energySummary.isUnwornSleepFallback,
           !energySummary.isOvernightCarryOver {
            return
        }
        let record = DailyEndingHPRecord(
            dateKey: WatchDailySnapshot.dateKey(for: date),
            endingHP: energySummary.currentHP,
            lastSampleDate: daytimeInput?.heartRates.map(\.timestamp).max()
        )
        AppGroupStore.shared.saveDailyEndingHP(record)
    }

    private func computeDailySummary(
        for targetDate: Date,
        points: [TimelinePoint],
        readiness: MorningReadiness?,
        nightly: NightlyVitalsSample?
    ) -> BedtimeSummary? {
        guard !points.isEmpty else { return nil }
        let schedule = ScheduleLearner.resolveSchedule(
            existing: AppGroupStore.shared.loadLearnedSchedule(),
            preferences: AppGroupStore.shared.loadUserPreferences(),
            biometrics: AppGroupStore.shared.loadUserBiometrics()
        )
        let bedtimeDate = Calendar.current.date(
            bySettingHour: schedule.effectiveSettleMinutes / 60,
            minute: schedule.effectiveSettleMinutes % 60,
            second: 0,
            of: targetDate
        ) ?? targetDate

        let effectiveReadiness = resolveEffectiveReadiness(readiness, nightly: nightly)

        return WrapUpGenerator().generateBedtimeSummary(
            points: points,
            bedtimeDate: bedtimeDate,
            readiness: effectiveReadiness
        )
    }

    private func resolveEffectiveReadiness(
        _ readiness: MorningReadiness?,
        nightly: NightlyVitalsSample?
    ) -> MorningReadiness? {
        guard let readiness else { return nil }
        if readiness.wakeDate == nil, let wake = nightly?.wakeDate {
            return MorningReadiness(
                date: readiness.date,
                score: readiness.score,
                level: readiness.level,
                sensitivityMultiplier: readiness.sensitivityMultiplier,
                contributingFactors: readiness.contributingFactors,
                sleepDurationHours: readiness.sleepDurationHours,
                sleepStartDate: readiness.sleepStartDate ?? nightly?.sleepStartDate,
                wakeDate: wake,
                isPendingSleep: readiness.isPendingSleep
            )
        }
        return readiness
    }
}
