import SwiftUI
import WatchKit
import UserNotifications
import StressCore

@main
struct PassiveStressWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var appDelegate

    init() {
        #if DEBUG && targetEnvironment(simulator)
        MockDataSeeder.seedIfNeeded()
        #endif

        WatchConfigSync.shared.activate()
        WatchBackgroundCoordinator.shared.requestAuthorizationIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            WatchRootView()
        }
    }
}

final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        WatchBackgroundCoordinator.shared.startMonitoring()
    }
}

final class WatchBackgroundCoordinator: @unchecked Sendable {
    static let shared = WatchBackgroundCoordinator()

    private let healthKit = HealthKitManager.shared
    private let store = AppGroupStore.shared
    private let wrapUpGenerator = WrapUpGenerator()
    private let lock = NSLock()

    private var hasStarted = false
    private var lastDaytimeCheckAt: Date = .distantPast

    private enum DefaultsKey {
        static let lastWatchMorningAlertDateKey = "watch.bg.lastMorningAlertDateKey.v1"
        static let lastWatchDaytimeAlertDate = "watch.bg.lastDaytimeAlertDate.v1"
    }

    private init() {}

    func requestAuthorizationIfNeeded() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func startMonitoring() {
        let shouldStart: Bool = lock.withLock {
            if hasStarted { return false }
            hasStarted = true
            return true
        }
        guard shouldStart else { return }

        requestAuthorizationIfNeeded()
        healthKit.enableBackgroundDelivery { [weak self] in
            await self?.handleBackgroundDelivery()
        }
    }

    private func handleBackgroundDelivery() async {
        let prefs = store.loadUserPreferences()
        guard prefs.watchHandlesRealtimeAlerts else { return }
        guard let baseline = store.loadCachedPersonalBaseline() else { return }

        let now = Date()
        let config = store.loadConfig()
        let engine = StressEngine(config: config)
        let biometrics = store.loadUserBiometrics()
        let learnedSchedule = ScheduleLearner.resolveSchedule(
            existing: store.loadLearnedSchedule(),
            preferences: prefs,
            biometrics: biometrics
        )

        await evaluateMorningWakeUpIfNeeded(
            now: now,
            baseline: baseline,
            prefs: prefs,
            biometrics: biometrics,
            learnedSchedule: learnedSchedule,
            engine: engine
        )

        await evaluateDaytimeStrainIfNeeded(
            now: now,
            baseline: baseline,
            learnedSchedule: learnedSchedule,
            engine: engine
        )
    }

    private func evaluateMorningWakeUpIfNeeded(
        now: Date,
        baseline: PersonalBaseline,
        prefs: UserPreferences,
        biometrics: UserBiometrics,
        learnedSchedule: LearnedSchedule,
        engine: StressEngine
    ) async {
        let todayKey = WatchDailySnapshot.dateKey(for: now)
        let alreadySentToday = UserDefaults.standard.string(forKey: DefaultsKey.lastWatchMorningAlertDateKey) == todayKey
        guard !alreadySentToday else { return }

        guard let nights = try? await healthKit.fetchNightlyVitals(days: 1, includeNightmareAnalysis: false),
              let latestNight = nights.last,
              Calendar.current.isDateInToday(latestNight.date) else {
            return
        }

        let targetSleepHours = prefs.targetSleepHoursOverride
            ?? ScheduleLearner.defaultTargetSleepHours(for: biometrics)
        let readiness = engine.evaluateMorningReadiness(
            latestNight: latestNight,
            baseline: baseline,
            schedule: learnedSchedule,
            targetSleepHours: targetSleepHours
        )

        guard !readiness.isPendingSleep, (readiness.sleepDurationHours ?? 0) >= 1.0 else {
            return
        }

        // 起床後超過 4 小時（14,400 秒）不再遲發早安通知，靜默標記今日已處理
        let wakeTime = latestNight.wakeDate ?? latestNight.date
        if now.timeIntervalSince(wakeTime) > 4.0 * 3600.0 {
            UserDefaults.standard.set(todayKey, forKey: DefaultsKey.lastWatchMorningAlertDateKey)
            return
        }

        UserDefaults.standard.set(todayKey, forKey: DefaultsKey.lastWatchMorningAlertDateKey)
        store.saveReadiness(readiness)

        let copy = wrapUpGenerator.generateMorningReadinessCopy(readiness: readiness)
        let title: String
        if let validSnap = store.loadWatchDailySnapshot(),
           validSnap.dateKey == todayKey,
           validSnap.isValidForDisplay(now: now),
           let phoneScore = validSnap.morningReadinessScore {
            let phoneLevel = validSnap.readinessLevel ?? readiness.level
            let levelText = localizedReadinessLabel(for: phoneLevel)
            title = "晨間恢復度：\(Int(phoneScore.rounded())) 分（\(levelText)）"
        } else {
            title = copy.title
        }
        await deliverLocalNotification(
            identifier: "watch-morning-\(todayKey)",
            title: title,
            body: copy.body
        )
    }

    private func localizedReadinessLabel(for level: ReadinessLevel) -> String {
        switch level {
        case .optimal: return "良好"
        case .moderate: return "一般"
        case .compromised: return "偏低"
        case .critical: return "極低"
        }
    }

    private func evaluateDaytimeStrainIfNeeded(
        now: Date,
        baseline: PersonalBaseline,
        learnedSchedule: LearnedSchedule,
        engine: StressEngine
    ) async {
        let shouldRunDaytime: Bool = lock.withLock {
            guard now.timeIntervalSince(lastDaytimeCheckAt) >= 600.0 else { return false }
            lastDaytimeCheckAt = now
            return true
        }
        guard shouldRunDaytime else { return }

        guard let recentInput = try? await healthKit.fetchRecentDaytimeInput(
            now: now,
            hrMinutes: 60.0,
            sdnnHours: 4.0
        ), !recentInput.heartRates.isEmpty else {
            return
        }

        let cachedReadiness = store.loadReadiness()
        let todayReadiness: MorningReadiness? = {
            if let r = cachedReadiness, Calendar.current.isDateInToday(r.date), !r.isPendingSleep {
                return r
            }
            return nil
        }()

        let eval = engine.evaluateTimeline(
            input: recentInput,
            baseline: baseline,
            readiness: todayReadiness,
            schedule: learnedSchedule
        )
        let lastAlertDate = UserDefaults.standard.object(forKey: DefaultsKey.lastWatchDaytimeAlertDate) as? Date
        let decision = engine.shouldTriggerDaytimeAlert(
            points: eval.points,
            lastAlertDate: lastAlertDate,
            now: now
        )

        guard decision.shouldTrigger else { return }

        UserDefaults.standard.set(now, forKey: DefaultsKey.lastWatchDaytimeAlertDate)
        let copy = wrapUpGenerator.generateDaytimeAlertCopy(
            triggerPoint: decision.triggerPoint,
            sustainedMinutes: decision.sustainedMinutes
        )
        await deliverLocalNotification(
            identifier: "watch-strain-\(Int(now.timeIntervalSince1970))",
            title: "生理緊繃提醒",
            body: copy.body
        )
    }

    private func deliverLocalNotification(identifier: String, title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
