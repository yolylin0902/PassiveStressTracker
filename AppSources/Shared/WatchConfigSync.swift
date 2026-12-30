import Foundation
import StressCore
#if os(iOS)
import UIKit
#endif

#if canImport(WatchConnectivity)
import WatchConnectivity

/// 跨裝置演算法參數同步（iPhone ↔ Apple Watch）：
/// 僅在工程面板按下儲存／恢復預設時透過 `updateApplicationContext` 推送，平常零通訊、零額外耗電。
public final class WatchConfigSync: NSObject, WCSessionDelegate, @unchecked Sendable {
    public static let shared = WatchConfigSync()
    public static let didReceiveConfigNotification = Notification.Name("WatchConfigSync.didReceiveConfig")
    public static let didReceiveSnapshotNotification = Notification.Name("WatchConfigSync.didReceiveSnapshot")

    private enum PayloadKey {
        static let algorithmConfigJSON = "algorithmConfigJSON"
        static let userBiometricsJSON = "userBiometricsJSON"
        static let userPreferencesJSON = "userPreferencesJSON"
        static let learnedScheduleJSON = "learnedScheduleJSON"
        static let watchDailySnapshotJSON = "watchDailySnapshotJSON"
    }

    private let store: AppGroupStore
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let lock = NSLock()
    private var pendingConfig: AlgorithmConfig?
    private var pendingBiometrics: UserBiometrics?
    private var pendingPreferences: UserPreferences?
    private var pendingSnapshot: WatchDailySnapshot?
    private var lastPushedSnapshot: WatchDailySnapshot?
    private var lastPushedSnapshotAt: Date?
    private var _lastDebugTag: String = ""

    public var lastDebugTag: String {
        lock.withLock { _lastDebugTag }
    }

    private func setDebugTag(_ tag: String) {
        let changed: Bool = lock.withLock {
            guard _lastDebugTag != tag else { return false }
            _lastDebugTag = tag
            return true
        }
        if changed {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.didReceiveSnapshotNotification, object: nil)
            }
        }
    }

    public init(store: AppGroupStore = .shared) {
        self.store = store
        super.init()
    }

    /// 於 iOS App 與 Watch App 啟動時呼叫一次，掛載 `WCSession.default`。
    public func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if session.activationState != .activated {
            session.activate()
        }
    }

    /// iPhone 端專用：將新版 `AlgorithmConfig`（及可選之生理檔案／偏好設定）透過 Application Context 推送至 Watch，同時保留最新今日快照。
    public func pushConfigToWatch(
        _ config: AlgorithmConfig,
        biometrics: UserBiometrics? = nil,
        preferences: UserPreferences? = nil
    ) {
        let targetBiometrics = biometrics ?? store.loadUserBiometrics()
        let targetPreferences = preferences ?? store.loadUserPreferences()
        let targetSnapshot = store.loadWatchDailySnapshot()
        sendApplicationContext(
            config: config,
            biometrics: targetBiometrics,
            preferences: targetPreferences,
            snapshot: targetSnapshot
        )
    }

    public func pushSettingsToWatch(biometrics: UserBiometrics, preferences: UserPreferences) {
        pushConfigToWatch(store.loadConfig(), biometrics: biometrics, preferences: preferences)
    }

    /// iPhone 端專用：將今日輕量快照合併目前設定後推送至 Watch（含 60 秒等值節流，且 applicationContext 與前景 sendMessage 獨立嘗試）。
    public func pushSnapshotToWatch(_ snapshot: WatchDailySnapshot, now: Date = Date()) {
        let shouldThrottle: Bool = lock.withLock {
            guard let prev = lastPushedSnapshot,
                  let prevAt = lastPushedSnapshotAt,
                  now.timeIntervalSince(prevAt) < 60.0 else {
                return false
            }
            return isEquivalentForThrottle(prev, snapshot)
        }
        guard !shouldThrottle else { return }

        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.delegate == nil {
            session.delegate = self
        }
        let config = store.loadConfig()
        let biometrics = store.loadUserBiometrics()
        let preferences = store.loadUserPreferences()

        guard session.activationState == .activated else {
            lock.withLock {
                pendingConfig = config
                pendingBiometrics = biometrics
                pendingPreferences = preferences
                pendingSnapshot = snapshot
            }
            session.activate()
            return
        }

        let context = buildContext(
            config: config,
            biometrics: biometrics,
            preferences: preferences,
            snapshot: snapshot
        )
        guard !context.isEmpty else { return }

        var didSendAny = false
        do {
            try session.updateApplicationContext(context)
            didSendAny = true
        } catch {
            setDebugTag("AC\((error as NSError).code)")
        }

        if session.activationState == .activated && session.isReachable {
            session.sendMessage(context, replyHandler: nil, errorHandler: nil)
            didSendAny = true
        }

        if didSendAny {
            lock.withLock {
                lastPushedSnapshot = snapshot
                lastPushedSnapshotAt = now
            }
        }
    }

    /// watchOS 端專用：當連線可達時主動向 iPhone 拉取最新今日快照，並記錄失敗原因供微型診斷使用。
    public func requestLatestSnapshotFromPhone() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.delegate == nil {
            session.delegate = self
        }
        guard session.activationState == .activated else {
            setDebugTag("A\(session.activationState.rawValue)")
            return
        }
        guard session.isReachable else {
            setDebugTag("R0")
            return
        }
        session.sendMessage(["action": "requestSnapshot"], replyHandler: { [weak self] reply in
            guard let self else { return }
            guard !reply.isEmpty else {
                self.setDebugTag("NIL")
                return
            }
            if let debug = reply["debug"] as? String {
                self.setDebugTag(debug)
                return
            }
            self.handleIncomingPayload(reply)
        }, errorHandler: { [weak self] error in
            self?.setDebugTag("E\((error as NSError).code)")
        })
    }

    private func buildContext(
        config: AlgorithmConfig,
        biometrics: UserBiometrics,
        preferences: UserPreferences,
        snapshot: WatchDailySnapshot?
    ) -> [String: Any] {
        var context: [String: Any] = [:]
        if let data = try? encoder.encode(config) {
            context[PayloadKey.algorithmConfigJSON] = data
        }
        if let bioData = try? encoder.encode(biometrics) {
            context[PayloadKey.userBiometricsJSON] = bioData
        }
        if let prefData = try? encoder.encode(preferences) {
            context[PayloadKey.userPreferencesJSON] = prefData
        }
        if let schedule = store.loadLearnedSchedule(),
           let scheduleData = try? encoder.encode(schedule) {
            context[PayloadKey.learnedScheduleJSON] = scheduleData
        }
        if let snapshot, let snapData = try? encoder.encode(snapshot) {
            context[PayloadKey.watchDailySnapshotJSON] = snapData
        }
        return context
    }

    @discardableResult
    private func sendApplicationContext(
        config: AlgorithmConfig,
        biometrics: UserBiometrics,
        preferences: UserPreferences,
        snapshot: WatchDailySnapshot?
    ) -> [String: Any]? {
        guard WCSession.isSupported() else { return nil }
        let session = WCSession.default
        if session.delegate == nil {
            session.delegate = self
        }
        guard session.activationState == .activated else {
            lock.withLock {
                pendingConfig = config
                pendingBiometrics = biometrics
                pendingPreferences = preferences
                pendingSnapshot = snapshot
            }
            session.activate()
            return nil
        }
        let context = buildContext(
            config: config,
            biometrics: biometrics,
            preferences: preferences,
            snapshot: snapshot
        )
        guard !context.isEmpty else { return nil }
        do {
            try session.updateApplicationContext(context)
            return context
        } catch {
            setDebugTag("AC\((error as NSError).code)")
            return nil
        }
    }

    private func isEquivalentForThrottle(_ lhs: WatchDailySnapshot, _ rhs: WatchDailySnapshot) -> Bool {
        let sameScore: (Double?, Double?) -> Bool = { a, b in
            switch (a, b) {
            case (nil, nil): return true
            case let (x?, y?): return Int(x.rounded()) == Int(y.rounded())
            default: return false
            }
        }
        return lhs.dateKey == rhs.dateKey &&
            Int(lhs.currentHP.rounded()) == Int(rhs.currentHP.rounded()) &&
            Int(lhs.startingHP.rounded()) == Int(rhs.startingHP.rounded()) &&
            lhs.statusGrade == rhs.statusGrade &&
            Int(lhs.pressureDrain.rounded()) == Int(rhs.pressureDrain.rounded()) &&
            Int(lhs.activityDrain.rounded()) == Int(rhs.activityDrain.rounded()) &&
            Int(lhs.recoveryGain.rounded()) == Int(rhs.recoveryGain.rounded()) &&
            lhs.isUnwornSleepFallback == rhs.isUnwornSleepFallback &&
            lhs.isOvernightCarryOver == rhs.isOvernightCarryOver &&
            sameScore(lhs.stressScore, rhs.stressScore) &&
            lhs.stressState == rhs.stressState &&
            sameScore(lhs.morningReadinessScore, rhs.morningReadinessScore) &&
            lhs.readinessLevel == rhs.readinessLevel &&
            lhs.isPendingSleep == rhs.isPendingSleep &&
            lhs.stressCurve.count == rhs.stressCurve.count &&
            lhs.stressCurve.last == rhs.stressCurve.last &&
            lhs.energyCurve.count == rhs.energyCurve.count &&
            lhs.energyCurve.last == rhs.energyCurve.last
    }

    private func needsSnapshotRefresh(now: Date = Date()) -> Bool {
        guard let snap = store.loadWatchDailySnapshot(), snap.isValidForDisplay(now: now) else {
            return true
        }
        return now.timeIntervalSince(snap.syncedAt) > 5.0 * 60.0
    }

    // MARK: - WCSessionDelegate

    public func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        guard activationState == .activated, error == nil else { return }
        if !session.receivedApplicationContext.isEmpty {
            handleIncomingPayload(session.receivedApplicationContext)
        }
        #if os(watchOS)
        if session.isReachable && needsSnapshotRefresh() {
            requestLatestSnapshotFromPhone()
        }
        #endif
        let (configToSend, bioToSend, prefToSend, snapToSend): (AlgorithmConfig?, UserBiometrics?, UserPreferences?, WatchDailySnapshot?) = lock.withLock {
            let cfg = pendingConfig
            let bio = pendingBiometrics
            let pref = pendingPreferences
            let snap = pendingSnapshot
            pendingConfig = nil
            pendingBiometrics = nil
            pendingPreferences = nil
            pendingSnapshot = nil
            return (cfg, bio, pref, snap)
        }
        if let configToSend {
            let sentContext = sendApplicationContext(
                config: configToSend,
                biometrics: bioToSend ?? store.loadUserBiometrics(),
                preferences: prefToSend ?? store.loadUserPreferences(),
                snapshot: snapToSend ?? store.loadWatchDailySnapshot()
            )
            if sentContext != nil, let snapToSend {
                lock.withLock {
                    lastPushedSnapshot = snapToSend
                    lastPushedSnapshotAt = Date()
                }
            }
        }
    }

    public func sessionReachabilityDidChange(_ session: WCSession) {
        #if os(watchOS)
        if session.isReachable && needsSnapshotRefresh() {
            requestLatestSnapshotFromPhone()
        }
        #endif
    }

    public func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        handleIncomingPayload(applicationContext)
    }

    public func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any]
    ) {
        handleIncomingPayload(message)
    }

    private func handleIncomingPayload(_ payload: [String: Any]) {
        var didUpdateConfig = false
        var decodedConfig: AlgorithmConfig?
        if let data = payload[PayloadKey.algorithmConfigJSON] as? Data,
           let config = try? decoder.decode(AlgorithmConfig.self, from: data),
           config != store.loadConfig() {
            store.saveConfig(config)
            decodedConfig = config
            didUpdateConfig = true
        }
        if let bioData = payload[PayloadKey.userBiometricsJSON] as? Data,
           let bio = try? decoder.decode(UserBiometrics.self, from: bioData),
           bio != store.loadUserBiometrics() {
            store.saveUserBiometrics(bio)
            didUpdateConfig = true
        }
        if let prefData = payload[PayloadKey.userPreferencesJSON] as? Data,
           let pref = try? decoder.decode(UserPreferences.self, from: prefData),
           pref != store.loadUserPreferences() {
            store.saveUserPreferences(pref)
            didUpdateConfig = true
        }
        if let scheduleData = payload[PayloadKey.learnedScheduleJSON] as? Data,
           let schedule = try? decoder.decode(LearnedSchedule.self, from: scheduleData),
           schedule != store.loadLearnedSchedule() {
            store.saveLearnedSchedule(schedule)
            didUpdateConfig = true
        }
        if didUpdateConfig {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.didReceiveConfigNotification, object: decodedConfig)
            }
        }

        guard let snapData = payload[PayloadKey.watchDailySnapshotJSON] as? Data else {
            if let debug = payload["debug"] as? String {
                setDebugTag(debug)
            } else {
                setDebugTag("NOKEY")
            }
            return
        }
        let snapshot: WatchDailySnapshot
        do {
            snapshot = try decoder.decode(WatchDailySnapshot.self, from: snapData)
        } catch {
            setDebugTag("DEC")
            return
        }
        let now = Date()
        guard snapshot.isValidForDisplay(now: now) else {
            let expectedKey = WatchDailySnapshot.dateKey(for: now)
            let ageSec = Int(now.timeIntervalSince(snapshot.syncedAt).rounded())
            let detail = snapshot.dateKey == expectedKey ? "age=\(ageSec)s" : "day!=\(expectedKey)"
            setDebugTag("INV(\(detail))")
            return
        }
        setDebugTag("")
        #if os(watchOS)
        if let syncedBaseline = snapshot.baseline {
            store.saveCachedPersonalBaseline(syncedBaseline)
        }
        #endif
        if snapshot != store.loadWatchDailySnapshot() {
            store.saveWatchDailySnapshot(snapshot)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.didReceiveSnapshotNotification, object: snapshot)
            }
        }
    }

    #if os(iOS)
    public func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        if (message["action"] as? String) == "requestSnapshot" {
            let cachedSnapshot = store.loadWatchDailySnapshot()
            let needsRefresh = cachedSnapshot.map { Date().timeIntervalSince($0.syncedAt) > 5.0 * 60.0 } ?? true
            if let cachedSnapshot {
                let context = buildContext(
                    config: store.loadConfig(),
                    biometrics: store.loadUserBiometrics(),
                    preferences: store.loadUserPreferences(),
                    snapshot: cachedSnapshot
                )
                replyHandler(context)
            } else {
                replyHandler(["debug": "IOS_NIL"])
            }
            if needsRefresh {
                Task { @MainActor in
                    guard UIApplication.shared.isProtectedDataAvailable else { return }
                    await StressSyncCoordinator.shared.syncNow(
                        isBackground: true,
                        bypassThrottle: true,
                        source: "watchPull"
                    )
                }
            }
            return
        }
        handleIncomingPayload(message)
        replyHandler([:])
    }

    public func sessionDidBecomeInactive(_ session: WCSession) {}

    public func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
    #endif
}
#endif
