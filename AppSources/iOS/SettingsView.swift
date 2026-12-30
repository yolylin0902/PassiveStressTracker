import SwiftUI
import StressCore

/// 原生極簡設定頁：健康檔案唯讀檢視、作息與結算時間設定、以及活動消耗校準。
public struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var biometrics: UserBiometrics
    @State private var preferences: UserPreferences
    @State private var learnedSchedule: LearnedSchedule?
    @State private var isSyncingHealth = false

    // UI 綁定暫存狀態
    @State private var useFixedBedtime: Bool
    @State private var fixedBedtimeDate: Date
    @State private var useFixedWrapUp: Bool
    @State private var fixedWrapUpDate: Date
    @State private var useCustomTargetSleep: Bool
    @State private var customTargetSleepHours: Double
    @State private var debounceFlushTask: Task<Void, Never>?
    @State private var hasUnflushedChanges = false

    public let onSettingsChanged: () -> Void

    private let store = AppGroupStore.shared
    private let healthKit = HealthKitManager.shared

    public init(onSettingsChanged: @escaping () -> Void) {
        self.onSettingsChanged = onSettingsChanged
        let bio = AppGroupStore.shared.loadUserBiometrics()
        let prefs = AppGroupStore.shared.loadUserPreferences()
        let schedule = AppGroupStore.shared.loadLearnedSchedule()

        _biometrics = State(initialValue: bio)
        _preferences = State(initialValue: prefs)
        _learnedSchedule = State(initialValue: schedule)

        switch prefs.bedtimeMode {
        case .autoLearned:
            _useFixedBedtime = State(initialValue: false)
            let bedMin = schedule?.blendedBedtimeMinutes ?? (23 * 60 + 30)
            _fixedBedtimeDate = State(initialValue: Self.dateFrom(hour: bedMin / 60, minute: bedMin % 60))
        case let .fixedTarget(hour, minute):
            _useFixedBedtime = State(initialValue: true)
            _fixedBedtimeDate = State(initialValue: Self.dateFrom(hour: hour, minute: minute))
        }

        switch prefs.wrapUpMode {
        case .autoBeforeBedtime:
            _useFixedWrapUp = State(initialValue: false)
            let settleMin = schedule?.effectiveSettleMinutes ?? (22 * 60 + 45)
            _fixedWrapUpDate = State(initialValue: Self.dateFrom(hour: settleMin / 60, minute: settleMin % 60))
        case let .fixedTime(hour, minute):
            _useFixedWrapUp = State(initialValue: true)
            _fixedWrapUpDate = State(initialValue: Self.clampedWrapUpDate(Self.dateFrom(hour: hour, minute: minute)))
        }

        let ageDefault = ScheduleLearner.defaultTargetSleepHours(for: bio)
        if let overrideHours = prefs.targetSleepHoursOverride {
            _useCustomTargetSleep = State(initialValue: true)
            _customTargetSleepHours = State(initialValue: overrideHours)
        } else {
            _useCustomTargetSleep = State(initialValue: false)
            _customTargetSleepHours = State(initialValue: ageDefault)
        }
    }

    public var body: some View {
        NavigationStack {
            Form {
                healthProfileSection
                scheduleAndSettleSection
                activitySensitivitySection
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.canvasBlack)
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                    .foregroundStyle(AppTheme.mindTeal)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onDisappear {
            if hasUnflushedChanges {
                debounceFlushTask?.cancel()
                debounceFlushTask = nil
                flushPendingChanges()
            }
        }
    }

    // MARK: - 1. 健康檔案（唯讀）

    private var healthProfileSection: some View {
        Section {
            biometricRow(
                title: "年齡",
                value: biometrics.ageYears.map { "\($0) 歲" } ?? "未取得（使用預設基準）"
            )
            biometricRow(
                title: "生理性別",
                value: sexDisplayText(biometrics.biologicalSex)
            )
            biometricRow(
                title: "身高",
                value: biometrics.heightCm.map { "\(Int($0.rounded())) cm" } ?? "未取得（使用預設基準）"
            )
            biometricRow(
                title: "體重",
                value: biometrics.weightKg.map { String(format: "%.1f kg", $0) } ?? "未取得（使用預設基準）"
            )

            Button {
                Task { await resyncHealthProfile() }
            } label: {
                HStack {
                    Text("重新同步健康資料")
                    Spacer()
                    if isSyncingHealth {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                }
                .foregroundStyle(AppTheme.vitalsBlue)
            }
            .disabled(isSyncingHealth)
        } header: {
            Text("健康檔案（唯讀）")
        } footer: {
            Text("此處僅讀取個人基本生理參數做為冷啟動基準參考，可至 Apple「健康」App 填寫或更新個人資料。")
                .foregroundStyle(AppTheme.secondaryLabel)
        }
        .listRowBackground(AppTheme.cardSurface)
    }

    // MARK: - 2. 作息與結算時間

    private var scheduleAndSettleSection: some View {
        Section {
            Toggle("固定理想就寢時間", isOn: $useFixedBedtime)
                .tint(AppTheme.mindTeal)
                .onChange(of: useFixedBedtime) { _, isFixed in
                    if isFixed {
                        let c = Calendar.current.dateComponents([.hour, .minute], from: fixedBedtimeDate)
                        preferences.bedtimeMode = .fixedTarget(hour: c.hour ?? 23, minute: c.minute ?? 30)
                    } else {
                        preferences.bedtimeMode = .autoLearned
                    }
                    applyPreferencesChange()
                }

            if useFixedBedtime {
                DatePicker(
                    "理想就寢時間",
                    selection: $fixedBedtimeDate,
                    displayedComponents: .hourAndMinute
                )
                .onChange(of: fixedBedtimeDate) { _, newDate in
                    let c = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                    preferences.bedtimeMode = .fixedTarget(hour: c.hour ?? 23, minute: c.minute ?? 30)
                    applyPreferencesChange()
                }
            }

            Toggle("手錶獨立發送高壓與早安提醒（鎖屏也能收到）", isOn: $preferences.watchHandlesRealtimeAlerts)
                .tint(AppTheme.mindTeal)
                .onChange(of: preferences.watchHandlesRealtimeAlerts) { _, _ in
                    applyPreferencesChange()
                }

            Toggle("晚間總結推播通知", isOn: $preferences.wrapUpNotificationEnabled)
                .tint(AppTheme.mindTeal)
                .onChange(of: preferences.wrapUpNotificationEnabled) { _, _ in
                    applyPreferencesChange()
                }

            Toggle("固定晚間結算與推播時間", isOn: $useFixedWrapUp)
                .tint(AppTheme.mindTeal)
                .onChange(of: useFixedWrapUp) { _, isFixed in
                    if isFixed {
                        let clamped = Self.clampedWrapUpDate(fixedWrapUpDate)
                        fixedWrapUpDate = clamped
                        let c = Calendar.current.dateComponents([.hour, .minute], from: clamped)
                        preferences.wrapUpMode = .fixedTime(hour: c.hour ?? 22, minute: c.minute ?? 45)
                    } else {
                        preferences.wrapUpMode = .autoBeforeBedtime(minutesBefore: 45)
                    }
                    applyPreferencesChange()
                }

            if useFixedWrapUp {
                DatePicker(
                    "結算時間（20:00–23:45）",
                    selection: $fixedWrapUpDate,
                    in: Self.dateFrom(hour: 20, minute: 0)...Self.dateFrom(hour: 23, minute: 45),
                    displayedComponents: .hourAndMinute
                )
                .onChange(of: fixedWrapUpDate) { _, newDate in
                    let clamped = Self.clampedWrapUpDate(newDate)
                    if clamped != newDate {
                        fixedWrapUpDate = clamped
                    }
                    let c = Calendar.current.dateComponents([.hour, .minute], from: clamped)
                    preferences.wrapUpMode = .fixedTime(hour: c.hour ?? 22, minute: c.minute ?? 45)
                    applyPreferencesChange()
                }
            }

            Toggle("手動指定目標睡眠時長", isOn: $useCustomTargetSleep)
                .tint(AppTheme.mindTeal)
                .onChange(of: useCustomTargetSleep) { _, isCustom in
                    preferences.targetSleepHoursOverride = isCustom ? customTargetSleepHours : nil
                    applyPreferencesChange()
                }

            if useCustomTargetSleep {
                Stepper(
                    value: $customTargetSleepHours,
                    in: 6.0...9.5,
                    step: 0.5
                ) {
                    Text("目標睡眠：\(String(format: "%.1f", customTargetSleepHours)) 小時")
                }
                .onChange(of: customTargetSleepHours) { _, newVal in
                    preferences.targetSleepHoursOverride = newVal
                    applyPreferencesChange()
                }
            } else {
                let defaultHours = ScheduleLearner.defaultTargetSleepHours(for: biometrics)
                HStack {
                    Text("目標睡眠時長")
                    Spacer()
                    Text("依年齡預設（\(String(format: "%.1f", defaultHours)) 小時）")
                        .foregroundStyle(AppTheme.secondaryLabel)
                }
            }
        } header: {
            Text("作息與結算時間")
        } footer: {
            let typicalBed = learnedSchedule?.blendedBedtimeFormatted ?? "23:30"
            let settleStr = learnedSchedule?.effectiveSettleFormatted ?? "22:45"
            let bedNote = useFixedBedtime
                ? "超過設定時間 30 分鐘起算晚睡。"
                : "自動學習（推薦）：近 14 天典型入睡 \(typicalBed)，超過 30 分鐘起算晚睡；不足 7 天平滑過渡。"
            let wrapNote = useFixedWrapUp
                ? "固定於每日 \(settleStr) 結算當日節律評分。"
                : "自動（入睡前 45 分鐘，目前 \(settleStr)）結算當日節律評分。"
            Text("\(bedNote)\n\(wrapNote)")
                .foregroundStyle(AppTheme.secondaryLabel)
        }
        .listRowBackground(AppTheme.cardSurface)
    }

    // MARK: - 3. 活動消耗校準

    private var activitySensitivitySection: some View {
        Section {
            Picker("活動消耗靈敏度", selection: $preferences.activityDrainSensitivity) {
                ForEach(ActivityDrainSensitivity.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: preferences.activityDrainSensitivity) { _, _ in
                applyPreferencesChange()
            }
        } header: {
            Text("活動消耗校準")
        } footer: {
            Text("僅微調步數與活動扣血斜率，不影響精神壓力偵測。")
                .foregroundStyle(AppTheme.secondaryLabel)
        }
        .listRowBackground(AppTheme.cardSurface)
    }

    // MARK: - Helpers & Actions

    private func biometricRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(AppTheme.secondaryLabel)
        }
    }

    private func sexDisplayText(_ sex: BiologicalSex) -> String {
        switch sex {
        case .female: "女性"
        case .male: "男性"
        case .other: "其他"
        case .notSet: "未取得（使用預設基準）"
        }
    }

    private func applyPreferencesChange() {
        guard preferences != store.loadUserPreferences() else { return }
        store.saveUserPreferences(preferences)
        let resolved = ScheduleLearner.resolveSchedule(
            existing: store.loadLearnedSchedule(),
            preferences: preferences,
            biometrics: biometrics
        )
        store.saveLearnedSchedule(resolved)
        learnedSchedule = resolved

        hasUnflushedChanges = true
        debounceFlushTask?.cancel()
        debounceFlushTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            flushPendingChanges()
        }
    }

    private func flushPendingChanges() {
        guard hasUnflushedChanges else { return }
        hasUnflushedChanges = false

        let resolved = ScheduleLearner.resolveSchedule(
            existing: store.loadLearnedSchedule(),
            preferences: preferences,
            biometrics: biometrics
        )
        learnedSchedule = resolved
        WatchConfigSync.shared.pushSettingsToWatch(biometrics: biometrics, preferences: preferences)
        DailyHistoryCache.shared.invalidateAll()
        let summaryForNotification = NotificationManager.resolvedWrapUpSummary(
            store.loadBedtimeSummary(),
            schedule: resolved
        )
        Task {
            await NotificationManager.shared.scheduleDailyBedtimeWrapUp(
                hour: resolved.effectiveSettleMinutes / 60,
                minute: resolved.effectiveSettleMinutes % 60,
                summary: summaryForNotification,
                enabled: preferences.wrapUpNotificationEnabled
            )
        }
        onSettingsChanged()
    }

    private func resyncHealthProfile() async {
        isSyncingHealth = true
        defer { isSyncingHealth = false }
        try? await healthKit.requestAuthorization()
        let updated = await healthKit.fetchUserBiometrics(merging: biometrics)
        if !updated.hasSameMeasurements(as: biometrics) {
            biometrics = updated
            store.saveUserBiometrics(updated)
            let resolved = ScheduleLearner.resolveSchedule(
                existing: store.loadLearnedSchedule(),
                preferences: preferences,
                biometrics: updated
            )
            store.saveLearnedSchedule(resolved)
            learnedSchedule = resolved
            WatchConfigSync.shared.pushSettingsToWatch(biometrics: updated, preferences: preferences)
            DailyHistoryCache.shared.invalidateAll()
            onSettingsChanged()
        }
    }

    private static func dateFrom(hour: Int, minute: Int) -> Date {
        Calendar.current.date(
            bySettingHour: hour,
            minute: minute,
            second: 0,
            of: Date()
        ) ?? Date()
    }

    private static func clampedWrapUpDate(_ date: Date) -> Date {
        let minDate = dateFrom(hour: 20, minute: 0)
        let maxDate = dateFrom(hour: 23, minute: 45)
        if date < minDate { return minDate }
        if date > maxDate { return maxDate }
        return date
    }
}
