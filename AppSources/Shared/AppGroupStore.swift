import Foundation
import StressCore

public struct DailyEndingHPRecord: Codable, Equatable, Sendable {
    public let dateKey: String
    public let endingHP: Double
    public let lastSampleDate: Date?

    public init(dateKey: String, endingHP: Double, lastSampleDate: Date?) {
        self.dateKey = dateKey
        self.endingHP = endingHP
        self.lastSampleDate = lastSampleDate
    }
}

public struct DailyFrozenSnapshotRecord: Codable, Equatable, Sendable {
    public let dateKey: String
    public let baseline: PersonalBaseline
    public let readiness: MorningReadiness

    public init(dateKey: String, baseline: PersonalBaseline, readiness: MorningReadiness) {
        self.dateKey = dateKey
        self.baseline = baseline
        self.readiness = readiness
    }
}

public struct BackgroundSyncDiagEntry: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let source: String
    public let outcome: String
    public let detail: String

    public init(timestamp: Date = Date(), source: String, outcome: String, detail: String) {
        self.timestamp = timestamp
        self.source = source
        self.outcome = outcome
        self.detail = detail
    }
}

/// 同裝置內跨 Target（iPhone 主程式 ↔ Notification Content Extension）共用的 App Group 持久化儲存層。
/// 注意：App Group 僅在同一台實體裝置內共享；iPhone 與 Apple Watch 之間的跨裝置參數同步由 `WatchConfigSync` 透過 WatchConnectivity 負責。
public final class AppGroupStore: @unchecked Sendable {
    public static let defaultAppGroupID = "group.com.yourname.passivestress"
    public static let shared = AppGroupStore()
    public static let didUpdateEarlySettlementNotification = Notification.Name("AppGroupStore.didUpdateEarlySettlementNotification")

    private let defaults: UserDefaults
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var cachedConfig: AlgorithmConfig?
    private var cachedBiometrics: UserBiometrics?
    private var cachedPreferences: UserPreferences?
    private var cachedLearnedSchedule: LearnedSchedule?
    private var cachedWatchDailySnapshot: WatchDailySnapshot?
    private var cachedEarlySettledDateKey: String?
    private var cachedDailyEndingHPs: [String: DailyEndingHPRecord]?
    private var cachedDailyFrozenSnapshots: [String: DailyFrozenSnapshotRecord]?

    private enum Keys {
        static let algorithmConfig = "stress.algorithmConfig.v1"
        static let personalBaseline = "stress.personalBaseline.v1"
        static let morningReadiness = "stress.morningReadiness.v1"
        static let latestNight = "stress.latestNight.v1"
        static let auditEntries = "stress.auditEntries.v1"
        static let lastDaytimeAlertDate = "stress.lastDaytimeAlertDate.v1"
        static let lastMorningReadinessAlertDate = "stress.lastMorningReadinessAlertDate.v1"
        static let lastSuccessfulSyncDate = "stress.lastSuccessfulSyncDate.v1"
        static let todayTimeline = "stress.todayTimeline.v1"
        static let bedtimeSummary = "stress.bedtimeSummary.v1"
        static let bedtimeHour = "stress.bedtimeHour.v2"       // Legacy v2 migration key only
        static let bedtimeMinute = "stress.bedtimeMinute.v2"   // Legacy v2 migration key only
        static let userBiometrics = "stress.userBiometrics.v1"
        static let userPreferences = "stress.userPreferences.v1"
        static let learnedSchedule = "stress.learnedSchedule.v1"
        static let watchDailySnapshot = "stress.watchDailySnapshot.v1"
        static let earlySettledDateKey = "stress.earlySettledDateKey.v1"
        static let dailyEndingHPs = "stress.dailyEndingHPs.v1"
        static let dailyFrozenSnapshots = "stress.dailyFrozenSnapshots.v1"
        static let backgroundSyncDiagLog = "stress.bgSyncDiagLog.v1"
    }

    public init(appGroupID: String = AppGroupStore.defaultAppGroupID) {
        self.defaults = UserDefaults(suiteName: appGroupID) ?? .standard
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    // MARK: - AlgorithmConfig（工程面板熱重載）

    public func loadConfig() -> AlgorithmConfig {
        lock.withLock {
            if let cachedConfig {
                return cachedConfig
            }
            let loaded: AlgorithmConfig
            if let data = defaults.data(forKey: Keys.algorithmConfig),
               let decoded = try? decoder.decode(AlgorithmConfig.self, from: data) {
                loaded = decoded
            } else {
                loaded = .default
            }
            cachedConfig = loaded
            return loaded
        }
    }

    public func saveConfig(_ config: AlgorithmConfig) {
        lock.withLock {
            cachedConfig = config
            guard let data = try? encoder.encode(config) else { return }
            defaults.set(data, forKey: Keys.algorithmConfig)
        }
    }

    // MARK: - 基準線與晨間恢復度

    public func loadBaseline() -> PersonalBaseline? {
        loadCodable(PersonalBaseline.self, forKey: Keys.personalBaseline)
    }

    public func saveBaseline(_ baseline: PersonalBaseline) {
        saveCodable(baseline, forKey: Keys.personalBaseline)
    }

    public func loadCachedPersonalBaseline() -> PersonalBaseline? {
        loadBaseline()
    }

    public func saveCachedPersonalBaseline(_ baseline: PersonalBaseline) {
        saveBaseline(baseline)
    }

    public func loadReadiness() -> MorningReadiness? {
        loadCodable(MorningReadiness.self, forKey: Keys.morningReadiness)
    }

    public func saveReadiness(_ readiness: MorningReadiness) {
        saveCodable(readiness, forKey: Keys.morningReadiness)
    }

    public func loadLatestNight() -> NightlyVitalsSample? {
        loadCodable(NightlyVitalsSample.self, forKey: Keys.latestNight)
    }

    public func saveLatestNight(_ night: NightlyVitalsSample) {
        saveCodable(night, forKey: Keys.latestNight)
    }

    // MARK: - 決策黑盒子日誌（保留最近 50 筆）

    public func loadAuditEntries() -> [DecisionAuditEntry] {
        loadCodable([DecisionAuditEntry].self, forKey: Keys.auditEntries) ?? []
    }

    public func saveAuditEntries(_ entries: [DecisionAuditEntry]) {
        let trimmed = Array(entries.suffix(50))
        saveCodable(trimmed, forKey: Keys.auditEntries)
    }

    // MARK: - 日間提醒冷卻時間

    public func loadLastDaytimeAlertDate() -> Date? {
        lock.withLock {
            defaults.object(forKey: Keys.lastDaytimeAlertDate) as? Date
        }
    }

    public func saveLastDaytimeAlertDate(_ date: Date?) {
        lock.withLock {
            if let date {
                defaults.set(date, forKey: Keys.lastDaytimeAlertDate)
            } else {
                defaults.removeObject(forKey: Keys.lastDaytimeAlertDate)
            }
        }
    }

    // MARK: - 晨間恢復通知紀錄（每天限發一次）

    public func loadLastMorningReadinessAlertDate() -> Date? {
        lock.withLock {
            defaults.object(forKey: Keys.lastMorningReadinessAlertDate) as? Date
        }
    }

    public func saveLastMorningReadinessAlertDate(_ date: Date?) {
        lock.withLock {
            if let date {
                defaults.set(date, forKey: Keys.lastMorningReadinessAlertDate)
            } else {
                defaults.removeObject(forKey: Keys.lastMorningReadinessAlertDate)
            }
        }
    }

    // MARK: - 背景同步節流時間持久化

    public func loadLastSuccessfulSyncDate() -> Date? {
        lock.withLock {
            defaults.object(forKey: Keys.lastSuccessfulSyncDate) as? Date
        }
    }

    public func saveLastSuccessfulSyncDate(_ date: Date?) {
        lock.withLock {
            if let date {
                defaults.set(date, forKey: Keys.lastSuccessfulSyncDate)
            } else {
                defaults.removeObject(forKey: Keys.lastSuccessfulSyncDate)
            }
        }
    }

    // MARK: - 今日曲線快取與睡前摘要（供 Watch / NotificationExtension 讀取）

    public func loadTodayTimeline() -> [TimelinePoint] {
        loadCodable([TimelinePoint].self, forKey: Keys.todayTimeline) ?? []
    }

    public func saveTodayTimeline(_ points: [TimelinePoint]) {
        saveCodable(points, forKey: Keys.todayTimeline)
    }

    public func loadBedtimeSummary() -> BedtimeSummary? {
        loadCodable(BedtimeSummary.self, forKey: Keys.bedtimeSummary)
    }

    public func saveBedtimeSummary(_ summary: BedtimeSummary) {
        saveCodable(summary, forKey: Keys.bedtimeSummary)
    }

    // MARK: - 生理檔案、偏好設定與作息學習快取

    public func loadUserBiometrics() -> UserBiometrics {
        lock.withLock {
            if let cachedBiometrics { return cachedBiometrics }
            let resolved = readCodableUnlocked(UserBiometrics.self, forKey: Keys.userBiometrics) ?? .empty
            cachedBiometrics = resolved
            return resolved
        }
    }

    public func saveUserBiometrics(_ biometrics: UserBiometrics) {
        lock.withLock {
            cachedBiometrics = biometrics
            writeCodableUnlocked(biometrics, forKey: Keys.userBiometrics)
        }
    }

    public func loadUserPreferences() -> UserPreferences {
        lock.withLock {
            if let cachedPreferences { return cachedPreferences }
            if let decoded = readCodableUnlocked(UserPreferences.self, forKey: Keys.userPreferences) {
                cachedPreferences = decoded
                return decoded
            }
            // 單次遷移既有 bedtimeHour/Minute（僅於非預設 23:30 時轉為固定時間）
            var migrated = UserPreferences.default
            if defaults.object(forKey: Keys.bedtimeHour) != nil {
                let h = defaults.integer(forKey: Keys.bedtimeHour)
                let m = defaults.integer(forKey: Keys.bedtimeMinute)
                if !(h == 23 && m == 30) {
                    let clampedTotal = min(1425, max(1200, h * 60 + m))
                    migrated.wrapUpMode = .fixedTime(hour: clampedTotal / 60, minute: clampedTotal % 60)
                }
            }
            cachedPreferences = migrated
            writeCodableUnlocked(migrated, forKey: Keys.userPreferences)
            return migrated
        }
    }

    public func saveUserPreferences(_ preferences: UserPreferences) {
        lock.withLock {
            cachedPreferences = preferences
            writeCodableUnlocked(preferences, forKey: Keys.userPreferences)
        }
    }

    public func loadLearnedSchedule() -> LearnedSchedule? {
        lock.withLock {
            if let cachedLearnedSchedule { return cachedLearnedSchedule }
            guard let decoded = readCodableUnlocked(LearnedSchedule.self, forKey: Keys.learnedSchedule) else {
                return nil
            }
            cachedLearnedSchedule = decoded
            return decoded
        }
    }

    public func saveLearnedSchedule(_ schedule: LearnedSchedule) {
        lock.withLock {
            cachedLearnedSchedule = schedule
            writeCodableUnlocked(schedule, forKey: Keys.learnedSchedule)
        }
    }

    public func loadWatchDailySnapshot() -> WatchDailySnapshot? {
        lock.withLock {
            if let cachedWatchDailySnapshot { return cachedWatchDailySnapshot }
            guard let decoded = readCodableUnlocked(WatchDailySnapshot.self, forKey: Keys.watchDailySnapshot) else {
                return nil
            }
            cachedWatchDailySnapshot = decoded
            return decoded
        }
    }

    public func saveWatchDailySnapshot(_ snapshot: WatchDailySnapshot) {
        lock.withLock {
            cachedWatchDailySnapshot = snapshot
            writeCodableUnlocked(snapshot, forKey: Keys.watchDailySnapshot)
        }
    }

    // MARK: - 跨日收盤血量持久化（保留最近 14 天）

    public func loadDailyEndingHP(for dateKey: String) -> DailyEndingHPRecord? {
        lock.withLock {
            let map: [String: DailyEndingHPRecord]
            if let cachedDailyEndingHPs {
                map = cachedDailyEndingHPs
            } else {
                let decoded = readCodableUnlocked([String: DailyEndingHPRecord].self, forKey: Keys.dailyEndingHPs) ?? [:]
                cachedDailyEndingHPs = decoded
                map = decoded
            }
            return map[dateKey]
        }
    }

    public func saveDailyEndingHP(_ record: DailyEndingHPRecord) {
        lock.withLock {
            var map: [String: DailyEndingHPRecord]
            if let cachedDailyEndingHPs {
                map = cachedDailyEndingHPs
            } else {
                map = readCodableUnlocked([String: DailyEndingHPRecord].self, forKey: Keys.dailyEndingHPs) ?? [:]
            }
            if map[record.dateKey] == record {
                cachedDailyEndingHPs = map
                return
            }
            map[record.dateKey] = record
            if map.count > 14 {
                let keptKeys = map.keys.sorted(by: >).prefix(14)
                map = map.filter { keptKeys.contains($0.key) }
            }
            cachedDailyEndingHPs = map
            writeCodableUnlocked(map, forKey: Keys.dailyEndingHPs)
        }
    }

    // MARK: - 每日歷史定格快照（保留最近 14 天）

    public func loadDailyFrozenSnapshot(for dateKey: String) -> DailyFrozenSnapshotRecord? {
        lock.withLock {
            let map: [String: DailyFrozenSnapshotRecord]
            if let cachedDailyFrozenSnapshots {
                map = cachedDailyFrozenSnapshots
            } else {
                let decoded = readCodableUnlocked([String: DailyFrozenSnapshotRecord].self, forKey: Keys.dailyFrozenSnapshots) ?? [:]
                cachedDailyFrozenSnapshots = decoded
                map = decoded
            }
            return map[dateKey]
        }
    }

    public func saveDailyFrozenSnapshot(_ record: DailyFrozenSnapshotRecord, overwrite: Bool = false) {
        lock.withLock {
            var map: [String: DailyFrozenSnapshotRecord]
            if let cachedDailyFrozenSnapshots {
                map = cachedDailyFrozenSnapshots
            } else {
                map = readCodableUnlocked([String: DailyFrozenSnapshotRecord].self, forKey: Keys.dailyFrozenSnapshots) ?? [:]
            }
            if !overwrite, map[record.dateKey] != nil {
                cachedDailyFrozenSnapshots = map
                return
            }
            if map[record.dateKey] == record {
                cachedDailyFrozenSnapshots = map
                return
            }
            map[record.dateKey] = record
            if map.count > 14 {
                let keptKeys = map.keys.sorted(by: >).prefix(14)
                map = map.filter { keptKeys.contains($0.key) }
            }
            cachedDailyFrozenSnapshots = map
            writeCodableUnlocked(map, forKey: Keys.dailyFrozenSnapshots)
        }
    }

    // MARK: - 今日提早結算標記

    public func isEarlySettledToday(now: Date = Date()) -> Bool {
        let todayKey = WatchDailySnapshot.dateKey(for: now)
        return lock.withLock {
            let stored: String?
            if let cachedEarlySettledDateKey {
                stored = cachedEarlySettledDateKey
            } else {
                stored = defaults.string(forKey: Keys.earlySettledDateKey)
                cachedEarlySettledDateKey = stored
            }
            return stored == todayKey
        }
    }

    public func markTodayScoreSettledEarly(now: Date = Date()) {
        let todayKey = WatchDailySnapshot.dateKey(for: now)
        lock.withLock {
            cachedEarlySettledDateKey = todayKey
            defaults.set(todayKey, forKey: Keys.earlySettledDateKey)
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didUpdateEarlySettlementNotification, object: nil)
        }
    }

    public func clearEarlySettlement() {
        lock.withLock {
            cachedEarlySettledDateKey = nil
            defaults.removeObject(forKey: Keys.earlySettledDateKey)
        }
    }

    /// 判斷指定日期的「當日節律評分」是否已達結算時機（過去日期永遠已結算，今日依個人化作息 `effectiveSettleMinutes` 或提早結算標記結算）。
    public func isDailyScoreSettled(for date: Date, now: Date = Date()) -> Bool {
        let calendar = Calendar.current
        let targetStart = calendar.startOfDay(for: date)
        let todayStart = calendar.startOfDay(for: now)
        if targetStart < todayStart {
            return true
        }
        if targetStart > todayStart {
            return false
        }
        if isEarlySettledToday(now: now) {
            return true
        }
        let schedule = ScheduleLearner.resolveSchedule(
            existing: loadLearnedSchedule(),
            preferences: loadUserPreferences(),
            biometrics: loadUserBiometrics()
        )
        let nowMinutes = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        return nowMinutes >= schedule.effectiveSettleMinutes
    }

    // MARK: - 背景喚醒診斷紀錄（近 20 筆）

    public func loadBackgroundSyncDiagLog() -> [BackgroundSyncDiagEntry] {
        loadCodable([BackgroundSyncDiagEntry].self, forKey: Keys.backgroundSyncDiagLog) ?? []
    }

    public func appendBackgroundSyncDiag(_ entry: BackgroundSyncDiagEntry) {
        lock.withLock {
            var list = readCodableUnlocked([BackgroundSyncDiagEntry].self, forKey: Keys.backgroundSyncDiagLog) ?? []
            list.append(entry)
            if list.count > 60 {
                list = Array(list.suffix(60))
            }
            writeCodableUnlocked(list, forKey: Keys.backgroundSyncDiagLog)
        }
    }

    // MARK: - 私有 Codable 存取

    private func readCodableUnlocked<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }

    private func writeCodableUnlocked<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? encoder.encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private func loadCodable<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        lock.withLock {
            readCodableUnlocked(type, forKey: key)
        }
    }

    private func saveCodable<T: Encodable>(_ value: T, forKey key: String) {
        lock.withLock {
            writeCodableUnlocked(value, forKey: key)
        }
    }
}
