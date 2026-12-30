import Foundation
import UIKit
import UserNotifications
import StressCore

/// 管理 iPhone 端本地通知授權、日間高壓互動提醒與睡前整理排程。
public final class NotificationManager: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    public static let shared = NotificationManager()

    public enum Category {
        public static let daytimeStrainAlert = "DAYTIME_STRAIN_ALERT"
        public static let bedtimeWrapUp = "BEDTIME_WRAPUP"
        public static let morningReadiness = "MORNING_READINESS"
    }

    public enum Action {
        public static let startBreathing = "START_BREATHING_ACTION"
    }

    private let center = UNUserNotificationCenter.current()
    private let wrapUpGenerator = WrapUpGenerator()

    public override init() {
        super.init()
        center.delegate = self
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.identifier.hasPrefix("sim-") {
            completionHandler([.banner, .sound, .list])
        } else {
            completionHandler([])
        }
    }

    public func registerCategories() {
        let startBreathing = UNNotificationAction(
            identifier: Action.startBreathing,
            title: "開始 1 分鐘呼吸",
            options: [.foreground]
        )

        let daytimeCategory = UNNotificationCategory(
            identifier: Category.daytimeStrainAlert,
            actions: [startBreathing],
            intentIdentifiers: [],
            options: []
        )

        let bedtimeCategory = UNNotificationCategory(
            identifier: Category.bedtimeWrapUp,
            actions: [],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )

        let morningCategory = UNNotificationCategory(
            identifier: Category.morningReadiness,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        center.setNotificationCategories([daytimeCategory, bedtimeCategory, morningCategory])
    }

    @discardableResult
    public func requestAuthorization() async throws -> Bool {
        registerCategories()
        return try await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    // MARK: - 日間高壓提醒

    public func scheduleDaytimeAlertIfNeeded(
        decision: AlertDecision,
        isBackground: Bool = false,
        store: AppGroupStore = .shared
    ) async {
        guard decision.shouldTrigger else { return }
        guard isBackground else { return }

        let isForegroundActive = await MainActor.run {
            UIApplication.shared.applicationState == .active
        }
        guard !isForegroundActive else { return }

        let copy = wrapUpGenerator.generateDaytimeAlertCopy(
            triggerPoint: decision.triggerPoint,
            sustainedMinutes: decision.sustainedMinutes
        )

        let content = UNMutableNotificationContent()
        content.title = copy.title
        content.body = copy.body
        content.sound = .default
        content.categoryIdentifier = Category.daytimeStrainAlert

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let request = UNNotificationRequest(
            identifier: "daytime-strain-\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: trigger
        )

        do {
            try await center.add(request)
            store.saveLastDaytimeAlertDate(Date())
        } catch {
            // 排程失敗時不消耗冷卻時間
        }
    }

    // MARK: - 早上起床後晨間恢復通知（固定 ID 精準延遲排程，每天限發一次）

    private func morningReadinessIdentifier(for date: Date) -> String {
        let cal = Calendar.current
        let y = cal.component(.year, from: date)
        let m = cal.component(.month, from: date)
        let d = cal.component(.day, from: date)
        return String(format: "morning-readiness-%04d-%02d-%02d", y, m, d)
    }

    public func scheduleMorningReadinessAlertIfNeeded(
        readiness: MorningReadiness?,
        daytimeSteps: [StepCountSample],
        isBackground: Bool = true,
        store: AppGroupStore = .shared,
        now: Date = Date()
    ) async {
        let calendar = Calendar.current
        guard let readiness,
              !readiness.isPendingSleep,
              let wakeDate = readiness.wakeDate,
              calendar.isDateInToday(readiness.date),
              (readiness.sleepDurationHours ?? 0) >= 1.0 else {
            return
        }

        // 若今日已發送或已於前景檢視過，嚴格防止重複並確保清除殘留排程
        if let savedFireDate = store.loadLastMorningReadinessAlertDate(),
           calendar.isDateInToday(savedFireDate),
           now >= savedFireDate {
            center.removePendingNotificationRequests(withIdentifiers: [morningReadinessIdentifier(for: now)])
            return
        }

        let dailyID = morningReadinessIdentifier(for: now)
        if !isBackground {
            // 前景已載入今日已結算恢復度，移除尚未觸發的今日通知避免於通知中心無聲留存
            center.removePendingNotificationRequests(withIdentifiers: [dailyID])
            store.saveLastMorningReadinessAlertDate(now)
            return
        }
        let copy = wrapUpGenerator.generateMorningReadinessCopy(readiness: readiness)
        let content = UNMutableNotificationContent()
        content.title = copy.title
        content.body = copy.body
        content.sound = .default
        content.categoryIdentifier = Category.morningReadiness

        let targetFireDate = wakeDate.addingTimeInterval(15.0 * 60.0)
        if now < targetFireDate {
            let twoPM = calendar.date(bySettingHour: 14, minute: 0, second: 0, of: now) ?? now
            guard targetFireDate <= twoPM else { return }

            let delay = max(1.0, targetFireDate.timeIntervalSince(now))
            center.removePendingNotificationRequests(withIdentifiers: [dailyID])
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            let request = UNNotificationRequest(identifier: dailyID, content: content, trigger: trigger)
            try? await center.add(request)
            store.saveLastMorningReadinessAlertDate(targetFireDate)
        } else if now.timeIntervalSince(wakeDate) <= 4.0 * 3600.0 {
            // 喚醒延遲但仍在起床後 4 小時內：背景同步時於 5 秒後補發；若已在前景檢視則直接標記已讀不重複打擾
            if isBackground {
                center.removePendingNotificationRequests(withIdentifiers: [dailyID])
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5.0, repeats: false)
                let request = UNNotificationRequest(identifier: dailyID, content: content, trigger: trigger)
                try? await center.add(request)
                store.saveLastMorningReadinessAlertDate(now)
            } else {
                center.removePendingNotificationRequests(withIdentifiers: [dailyID])
                store.saveLastMorningReadinessAlertDate(now)
            }
        }
    }

    // MARK: - 睡前自動整理通知（支援長按展開 Notification Content Extension）

    public static func resolvedWrapUpSummary(
        _ summary: BedtimeSummary?,
        schedule: LearnedSchedule,
        now: Date = Date()
    ) -> BedtimeSummary? {
        guard let summary, summary.hasSufficientDailyData else { return nil }
        let cal = Calendar.current
        let currentMinutes = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        return currentMinutes >= schedule.neutralWrapUpStartMinutes ? summary : nil
    }

    public func scheduleDailyBedtimeWrapUp(
        hour: Int,
        minute: Int,
        summary: BedtimeSummary?,
        enabled: Bool = true,
        for targetDate: Date = Date(),
        asOf: Date = Date()
    ) async {
        let cal = Calendar.current
        let dateKey = WatchDailySnapshot.dateKey(for: targetDate, calendar: cal)
        let dailyID = "bedtime-wrapup-\(dateKey)"
        center.removePendingNotificationRequests(withIdentifiers: [
            "daily-bedtime-wrapup",
            dailyID
        ])
        guard enabled else { return }

        var comps = cal.dateComponents([.year, .month, .day], from: targetDate)
        comps.hour = hour
        comps.minute = minute
        comps.second = 0

        guard let fireDate = cal.date(from: comps), fireDate > asOf else {
            return
        }

        let content = UNMutableNotificationContent()
        if let summary {
            let asOfHHmm = String(
                format: "%02d:%02d",
                cal.component(.hour, from: asOf),
                cal.component(.minute, from: asOf)
            )
            content.title = "今日節律評分：\(summary.dailyStressScore) 分（\(summary.dailyStressGrade)）"
            content.body = "\(summary.summaryText)（截至 \(asOfHHmm) 暫估，點開看最終結算）"
        } else {
            content.title = "今日節律已結算"
            content.body = "點開查看今日壓力評分與全天節律曲線"
        }
        content.sound = .default
        content.categoryIdentifier = Category.bedtimeWrapUp

        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let request = UNNotificationRequest(identifier: dailyID, content: content, trigger: trigger)
        try? await center.add(request)
    }

    public func cancelBedtimeWrapUp(for date: Date = Date()) {
        let dateKey = WatchDailySnapshot.dateKey(for: date)
        center.removePendingNotificationRequests(withIdentifiers: [
            "daily-bedtime-wrapup",
            "bedtime-wrapup-\(dateKey)"
        ])
    }

    // MARK: - 工程面板沙盒模擬觸發

    public func scheduleSimulatedDaytimeAlert(inSeconds seconds: TimeInterval = 3) async {
        let copy = wrapUpGenerator.generateDaytimeAlertCopy(triggerPoint: nil, sustainedMinutes: 25)
        let content = UNMutableNotificationContent()
        content.title = "[沙盒測試] \(copy.title)"
        content.body = copy.body
        content.sound = .default
        content.categoryIdentifier = Category.daytimeStrainAlert

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, seconds), repeats: false)
        let request = UNNotificationRequest(
            identifier: "sim-daytime-\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )
        try? await center.add(request)
    }

    public func scheduleSimulatedBedtimeWrapUp(
        inSeconds seconds: TimeInterval = 3,
        summary: BedtimeSummary?
    ) async {
        let content = UNMutableNotificationContent()
        if let summary {
            content.title = "[沙盒測試] 今日節律評分：\(summary.dailyStressScore) 分（\(summary.dailyStressGrade)）"
        } else {
            content.title = "[沙盒測試] 今日節律評分"
        }
        content.body = summary?.summaryText ?? "長按展開可預覽今日 24 小時壓力曲線與睡眠恢復指標。"
        content.sound = .default
        content.categoryIdentifier = Category.bedtimeWrapUp

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, seconds), repeats: false)
        let request = UNNotificationRequest(
            identifier: "sim-bedtime-\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )
        try? await center.add(request)
    }

    public func scheduleSimulatedMorningReadinessAlert(
        inSeconds seconds: TimeInterval = 3,
        readiness: MorningReadiness?
    ) async {
        let targetReadiness = readiness ?? MorningReadiness(
            date: Date(),
            score: 84.0,
            level: .optimal,
            sensitivityMultiplier: 1.0,
            contributingFactors: [],
            sleepDurationHours: 7.4,
            sleepStartDate: Calendar.current.date(bySettingHour: 0, minute: 10, second: 0, of: Date()),
            wakeDate: Calendar.current.date(bySettingHour: 7, minute: 35, second: 0, of: Date())
        )
        let copy = wrapUpGenerator.generateMorningReadinessCopy(readiness: targetReadiness)
        let content = UNMutableNotificationContent()
        content.title = "[沙盒測試] \(copy.title)"
        content.body = copy.body
        content.sound = .default
        content.categoryIdentifier = Category.morningReadiness

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, seconds), repeats: false)
        let request = UNNotificationRequest(
            identifier: "sim-morning-\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )
        try? await center.add(request)
    }
}
