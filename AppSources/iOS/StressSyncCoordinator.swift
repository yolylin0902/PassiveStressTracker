import Foundation
import UIKit
import BackgroundTasks
import StressCore

/// iPhone 端背景與前台資料同步中樞：串接 HealthKit、StressEngine、AppGroupStore 與 NotificationManager。
@MainActor
public final class StressSyncCoordinator {
    public static let shared = StressSyncCoordinator()
    public static let appRefreshTaskIdentifier = "com.yourname.passivestress.refresh"

    public struct SyncSnapshot: Sendable {
        public let baseline: PersonalBaseline
        public let readiness: MorningReadiness?
        public let latestNight: NightlyVitalsSample?
        public let todayInput: DaytimePhysiologyInput
        public let timelinePoints: [TimelinePoint]
        public let bedtimeSummary: BedtimeSummary
    }

    private let healthKit: HealthKitManager
    private let store: AppGroupStore
    private let notifications: NotificationManager
    private let wrapUpGenerator = WrapUpGenerator()

    private var isSyncing = false
    private var syncStartedAt: Date?
    private var inFlightTask: Task<SyncSnapshot?, Never>?
    private var inFlightTaskID: UUID?
    private var hasStartedMonitoring = false
    private static let pendingProtectedSyncKey = "stress.sync.hasPendingProtectedSync"
    private var hasPendingProtectedSync: Bool {
        get { UserDefaults.standard.bool(forKey: Self.pendingProtectedSyncKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.pendingProtectedSyncKey) }
    }
    private var protectedDataObserver: NSObjectProtocol?
    private let backgroundThrottleSeconds: TimeInterval = 15.0 * 60.0
    private static let calibrationVersionKey = "stress.algorithm.calibration.version"
    private static let currentCalibrationVersion = "v5.0-b6"

    public init(
        healthKit: HealthKitManager = .shared,
        store: AppGroupStore = .shared,
        notifications: NotificationManager = .shared
    ) {
        self.healthKit = healthKit
        self.store = store
        self.notifications = notifications
    }

    /// 啟動 HealthKit 背景送達監聽與鎖機解密自動補同步（應於 AppDelegate 冷啟動同步呼叫）。
    public func startBackgroundMonitoring() {
        guard !hasStartedMonitoring else { return }
        hasStartedMonitoring = true

        protectedDataObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.hasPendingProtectedSync else { return }
                let isBackground = UIApplication.shared.applicationState != .active
                let snapshot = await self.syncNow(isBackground: isBackground, bypassThrottle: true, source: "protectedUnlock")
                if snapshot != nil {
                    self.hasPendingProtectedSync = false
                }
            }
        }

        healthKit.enableBackgroundDelivery { [weak self] in
            await self?.syncNow(isBackground: true, source: "hkObserver")
        }
    }

    /// 排程 20 分鐘後的 BGAppRefreshTask 作為背景保底喚醒。
    public func scheduleAppRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Self.appRefreshTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 20.0 * 60.0)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// 處理系統喚醒的 BGAppRefreshTask，結束前重新排程下一次保底喚醒。
    public func handleAppRefresh(_ task: BGAppRefreshTask) {
        scheduleAppRefresh()

        let workTask = Task { @MainActor in
            let snapshot = await syncNow(isBackground: true, source: "bgRefresh")
            task.setTaskCompleted(success: snapshot != nil)
        }

        task.expirationHandler = {
            workTask.cancel()
            task.setTaskCompleted(success: false)
        }
    }

    /// 執行一次完整同步與運算閉環。
    /// - Parameters:
    ///   - isBackground: 若為 `true` 且距離上次成功同步未滿 15 分鐘，將自動節流略過以節省電量。
    ///   - forceBaselineRecalc: 是否強制重建 14 天基準線（例如工程面板修改參數後）。
    ///   - bypassThrottle: 是否強制略過 15 分鐘背景節流（例如解鎖後補同步）。
    ///   - force: 是否強制同步（例如下拉重整），會繞過節流並在舊任務卡住超過 15 秒時取消重置。
    @discardableResult
    public func syncNow(
        isBackground: Bool,
        forceBaselineRecalc: Bool = false,
        bypassThrottle: Bool = false,
        force: Bool = false,
        source: String = "manual"
    ) async -> SyncSnapshot? {
        if !UIApplication.shared.isProtectedDataAvailable {
            hasPendingProtectedSync = true
            if isBackground {
                store.appendBackgroundSyncDiag(BackgroundSyncDiagEntry(
                    source: source,
                    outcome: "skipped_locked",
                    detail: "鎖屏保護資料未解鎖"
                ))
            }
            return nil
        }

        let cachedReadinessForThrottle = store.loadReadiness()
        let hasTodaySleepCached = cachedReadinessForThrottle.map {
            Calendar.current.isDateInToday($0.date) && ($0.sleepDurationHours ?? 0) > 0
        } ?? false
        let hasSentMorningAlertToday = store.loadLastMorningReadinessAlertDate().map { savedDate in
            Calendar.current.isDateInToday(savedDate) && Date() >= savedDate
        } ?? false

        // 若今日尚未取得有效睡眠或尚未送出晨間恢復通知，允許略過 15 分鐘背景節流閥
        if isBackground,
           !force,
           !bypassThrottle,
           hasTodaySleepCached,
           hasSentMorningAlertToday,
           let lastSync = store.loadLastSuccessfulSyncDate(),
           Date().timeIntervalSince(lastSync) < backgroundThrottleSeconds {
            return nil
        }

        if isSyncing {
            let elapsed = syncStartedAt.map { Date().timeIntervalSince($0) } ?? .infinity
            if elapsed > 15.0 {
                inFlightTask?.cancel()
                inFlightTask = nil
                isSyncing = false
                syncStartedAt = nil
            } else {
                return await inFlightTask?.value
            }
        }

        isSyncing = true
        syncStartedAt = Date()
        let taskID = UUID()
        inFlightTaskID = taskID
        let task = Task<SyncSnapshot?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            return await self.performSync(
                isBackground: isBackground,
                forceBaselineRecalc: forceBaselineRecalc,
                forceRecalcReadiness: false,
                source: source
            )
        }
        inFlightTask = task
        let snapshot = await task.value
        if inFlightTaskID == taskID {
            inFlightTask = nil
            inFlightTaskID = nil
            isSyncing = false
            syncStartedAt = nil
        }
        return snapshot
    }

    private func performSync(
        isBackground: Bool,
        forceBaselineRecalc: Bool,
        forceRecalcReadiness: Bool = false,
        source: String = "manual"
    ) async -> SyncSnapshot? {
        defer {
            isSyncing = false
            syncStartedAt = nil
        }
        if Task.isCancelled { return nil }

        do {
            if !isBackground {
                try await healthKit.requestAuthorization()
            }

            let config = store.loadConfig()
            let engine = StressEngine(config: config)
            let existingBiometrics = store.loadUserBiometrics()
            let preferences = store.loadUserPreferences()
            let biometrics: UserBiometrics
            var biometricsChanged = false
            if !isBackground, UIApplication.shared.isProtectedDataAvailable {
                let fetched = await healthKit.fetchUserBiometrics(merging: existingBiometrics)
                if !fetched.hasSameMeasurements(as: existingBiometrics) {
                    store.saveUserBiometrics(fetched)
                    WatchConfigSync.shared.pushSettingsToWatch(biometrics: fetched, preferences: preferences)
                    DailyHistoryCache.shared.invalidateAll()
                    biometricsChanged = true
                }
                biometrics = fetched
            } else {
                biometrics = existingBiometrics
            }
            let targetSleepHours = preferences.targetSleepHoursOverride
                ?? ScheduleLearner.defaultTargetSleepHours(for: biometrics)

            // 1. 每日基準線快取：若今日已算過且已捕捉今日睡眠恢復度（或尚未逾 60 分鐘），沿用快取；否則重建
            let baseline: PersonalBaseline
            let readiness: MorningReadiness?
            let latestNight: NightlyVitalsSample?
            let learnedSchedule: LearnedSchedule
            let didRebuildToday: Bool

            let cachedBaseline = store.loadBaseline()
            let cachedReadiness = store.loadReadiness()
            let hasTodaySleep = cachedReadiness.map {
                Calendar.current.isDateInToday($0.date) && !$0.isPendingSleep && ($0.sleepDurationHours ?? 0) > 0
            } ?? false
            let isLegacyReadinessWithoutWakeDate = (cachedReadiness?.sleepDurationHours ?? 0) > 0 && cachedReadiness?.wakeDate == nil

            let isCalibrationOutdated = UserDefaults.standard.string(forKey: Self.calibrationVersionKey) != Self.currentCalibrationVersion
            let shouldBypassReadinessCache = forceBaselineRecalc || forceRecalcReadiness || isCalibrationOutdated || biometricsChanged

            if !shouldBypassReadinessCache,
               !isLegacyReadinessWithoutWakeDate,
               let cachedBaseline,
               Calendar.current.isDateInToday(cachedBaseline.computedAt),
               hasTodaySleep,
               let cachedSchedule = store.loadLearnedSchedule() {
                baseline = cachedBaseline
                readiness = cachedReadiness
                latestNight = store.loadLatestNight()
                learnedSchedule = cachedSchedule
                didRebuildToday = false
            } else {
                didRebuildToday = true
                async let histSDNN = healthKit.fetchHistoricalSDNN(days: config.baselineWindowDays)
                async let histSteps = healthKit.fetchHistoricalSteps(days: config.baselineWindowDays)
                async let nights = healthKit.fetchNightlyVitals(days: config.baselineWindowDays)

                let (sdnnSamples, stepSamples, nightlyVitals) = try await (histSDNN, histSteps, nights)
                learnedSchedule = ScheduleLearner.learnSchedule(
                    nights: nightlyVitals,
                    preferences: preferences,
                    biometrics: biometrics
                )
                store.saveLearnedSchedule(learnedSchedule)

                baseline = engine.calculateBaseline(
                    daytimeSDNN: sdnnSamples,
                    daytimeSteps: stepSamples,
                    nightlyVitals: nightlyVitals,
                    biometrics: biometrics
                )
                latestNight = nightlyVitals.last.flatMap { Calendar.current.isDateInToday($0.date) ? $0 : nil }
                readiness = engine.evaluateMorningReadiness(
                    latestNight: latestNight,
                    baseline: baseline,
                    schedule: learnedSchedule,
                    targetSleepHours: targetSleepHours
                )

                store.saveBaseline(baseline)
                if let readiness {
                    store.saveReadiness(readiness)
                }
                if let latestNight {
                    store.saveLatestNight(latestNight)
                }
                UserDefaults.standard.set(Self.currentCalibrationVersion, forKey: Self.calibrationVersionKey)
            }

            if let readiness,
               !readiness.isPendingSleep,
               (readiness.sleepDurationHours ?? 0) >= 1.0,
               Calendar.current.isDateInToday(readiness.date) {
                let todayKey = WatchDailySnapshot.dateKey(for: readiness.date)
                let frozenRecord = DailyFrozenSnapshotRecord(
                    dateKey: todayKey,
                    baseline: baseline,
                    readiness: readiness
                )
                store.saveDailyFrozenSnapshot(frozenRecord, overwrite: didRebuildToday)
            }

            // 2. 抓取今日日間樣本並演算連續曲線與黑盒子日誌
            let todayInput = try await healthKit.fetchDaytimeInput(for: Date())
            let evalResult = engine.evaluateTimeline(
                input: todayInput,
                baseline: baseline,
                readiness: readiness,
                schedule: learnedSchedule
            )

            store.saveTodayTimeline(evalResult.points)
            store.saveAuditEntries(evalResult.auditLog)

            // 3. 檢查晨間恢復通知與日間高壓提醒（若已委派手錶獨立即時提醒則略過 iOS 重複推播）
            if !preferences.watchHandlesRealtimeAlerts {
                await notifications.scheduleMorningReadinessAlertIfNeeded(
                    readiness: readiness,
                    daytimeSteps: todayInput.stepSamples,
                    isBackground: isBackground,
                    store: store
                )
            }

            let alertDecision = engine.shouldTriggerDaytimeAlert(
                points: evalResult.points,
                lastAlertDate: store.loadLastDaytimeAlertDate(),
                now: Date()
            )
            if !preferences.watchHandlesRealtimeAlerts {
                await notifications.scheduleDaytimeAlertIfNeeded(
                    decision: alertDecision,
                    isBackground: isBackground,
                    store: store
                )
            }

            if isBackground || alertDecision.shouldTrigger {
                let latestValidTime = evalResult.points.last(where: { $0.state != .activeFiltered })?.timestamp
                    .formatted(date: .omitted, time: .shortened) ?? "--"
                let outcome: String
                if alertDecision.shouldTrigger {
                    if preferences.watchHandlesRealtimeAlerts {
                        outcome = "synced_alert_watch_handled"
                    } else {
                        let isFg = !isBackground || UIApplication.shared.applicationState == .active
                        outcome = isFg ? "synced_alert_fg_skip" : "synced_alert_sent"
                    }
                } else {
                    outcome = "synced_no_alert"
                }
                store.appendBackgroundSyncDiag(BackgroundSyncDiagEntry(
                    source: source,
                    outcome: outcome,
                    detail: "點數 \(evalResult.points.count) · 最新靜止 \(latestValidTime) · \(alertDecision.reason)"
                ))
            }

            // 4. 動態刷新今晚睡前整理摘要與通知排程（單一口徑對齊 LearnedSchedule）
            let settleHour = learnedSchedule.effectiveSettleMinutes / 60
            let settleMinute = learnedSchedule.effectiveSettleMinutes % 60
            let scheduledBedtimeDate = Calendar.current.date(
                bySettingHour: settleHour,
                minute: settleMinute,
                second: 0,
                of: Date()
            ) ?? Date()

            let bedtimeSummary = wrapUpGenerator.generateBedtimeSummary(
                points: evalResult.points,
                bedtimeDate: scheduledBedtimeDate,
                readiness: readiness
            )
            store.saveBedtimeSummary(bedtimeSummary)

            // 中性待發門檻前保持中性待發文案；達門檻且數據滿 1 小時才寫入摘要
            let summaryForNotification = NotificationManager.resolvedWrapUpSummary(bedtimeSummary, schedule: learnedSchedule)
            if !store.isEarlySettledToday() {
                await notifications.scheduleDailyBedtimeWrapUp(
                    hour: settleHour,
                    minute: settleMinute,
                    summary: summaryForNotification,
                    enabled: preferences.wrapUpNotificationEnabled
                )
            }

            store.saveLastSuccessfulSyncDate(Date())
            hasPendingProtectedSync = false

            DailyHistoryCache.shared.seedToday(
                daytimeInput: todayInput,
                timelinePoints: evalResult.points,
                latestNight: latestNight,
                readiness: readiness
            )

            if let energySummary = DailyHistoryCache.shared.snapshot(for: 0)?.energySummary {
                let now = Date()
                let latestValid = evalResult.points.last(where: { $0.state != .activeFiltered })
                let isPendingSleep = readiness?.isPendingSleep ?? true
                let isUnresolvedFallback80 = isPendingSleep && energySummary.isUnwornSleepFallback && !energySummary.isOvernightCarryOver
                if !isUnresolvedFallback80 {
                    let watchSnapshot = WatchDailySnapshot(
                        dateKey: WatchDailySnapshot.dateKey(for: now),
                        syncedAt: now,
                        currentHP: energySummary.currentHP,
                        startingHP: energySummary.wakeStartHP,
                        statusGrade: energySummary.statusGrade,
                        pressureDrain: energySummary.totalStressDrain,
                        activityDrain: energySummary.totalActivityDrain,
                        recoveryGain: energySummary.totalRecoveryGain,
                        isUnwornSleepFallback: energySummary.isUnwornSleepFallback,
                        isOvernightCarryOver: energySummary.isOvernightCarryOver,
                        stressScore: latestValid?.stressScore,
                        stressState: latestValid?.state ?? .calm,
                        morningReadinessScore: isPendingSleep ? nil : readiness?.score,
                        readinessLevel: isPendingSleep ? nil : readiness?.level,
                        isPendingSleep: isPendingSleep,
                        stressCurve: WatchDailySnapshot.downsampleCurve(
                            evalResult.points.filter { $0.state != .activeFiltered }.map { ($0.timestamp, $0.stressScore) },
                            maxPoints: 24
                        ),
                        energyCurve: WatchDailySnapshot.downsampleCurve(
                            energySummary.points.map { ($0.timestamp, $0.hp) },
                            maxPoints: 24
                        ),
                        baseline: baseline
                    )
                    store.saveWatchDailySnapshot(watchSnapshot)
                    WatchConfigSync.shared.pushSnapshotToWatch(watchSnapshot, now: now)
                }
            }

            return SyncSnapshot(
                baseline: baseline,
                readiness: readiness,
                latestNight: latestNight,
                todayInput: todayInput,
                timelinePoints: evalResult.points,
                bedtimeSummary: bedtimeSummary
            )
        } catch {
            let msg = error.localizedDescription
            if isBackground || !UIApplication.shared.isProtectedDataAvailable || msg.contains("Protected health data is inaccessible") {
                hasPendingProtectedSync = true
            }
            store.appendBackgroundSyncDiag(BackgroundSyncDiagEntry(
                source: source,
                outcome: "error",
                detail: msg
            ))
            return nil
        }
    }
}
