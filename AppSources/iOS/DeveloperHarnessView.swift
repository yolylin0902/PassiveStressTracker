import SwiftUI
import StressCore

/// 施工鷹架隱藏工程面板（於 IOSDashboardView 標題連點三下開啟）。
public struct DeveloperHarnessView: View {
    public let todayInput: DaytimePhysiologyInput?
    public let baseline: PersonalBaseline?
    public let readiness: MorningReadiness?
    public let onAppliedConfig: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draftConfig: AlgorithmConfig
    @State private var selectedTab = 0
    @State private var auditFilter: AuditFilter = .all
    @State private var historyDate = Date()
    @State private var statusBanner: String?

    private let store = AppGroupStore.shared

    private enum AuditFilter: String, CaseIterable {
        case all = "全部"
        case strainedOnly = "僅看緊繃"
        case filteredOnly = "僅看活動過濾"
    }

    public init(
        todayInput: DaytimePhysiologyInput?,
        baseline: PersonalBaseline?,
        readiness: MorningReadiness?,
        onAppliedConfig: @escaping () -> Void
    ) {
        self.todayInput = todayInput
        self.baseline = baseline
        self.readiness = readiness
        self.onAppliedConfig = onAppliedConfig
        self._draftConfig = State(initialValue: AppGroupStore.shared.loadConfig())
    }

    public var body: some View {
        NavigationStack {
            TabView(selection: $selectedTab) {
                tuningTab
                    .tabItem { Label("熱重載調參", systemImage: "slider.horizontal.3") }
                    .tag(0)

                auditBlackBoxTab
                    .tabItem { Label("決策黑盒子", systemImage: "doc.text.magnifyingglass") }
                    .tag(1)

                sandboxNotificationTab
                    .tabItem { Label("通知與沙盒", systemImage: "bell.badge") }
                    .tag(2)
            }
            .navigationTitle("工程調參面板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("關閉") { dismiss() }
                }
            }
        }
    }

    // MARK: - 分頁 1：熱重載調參

    private var tuningTab: some View {
        Form {
            Section("演算法閾值設定") {
                sliderRow(
                    title: "SDNN 偏高 IQR 倍數",
                    value: $draftConfig.sdnnElevatedIQRDeviation,
                    range: 0.3...1.5,
                    step: 0.05,
                    format: "%.2f"
                )
                sliderRow(
                    title: "SDNN 緊繃 IQR 倍數",
                    value: $draftConfig.sdnnStrainedIQRDeviation,
                    range: 0.8...2.5,
                    step: 0.05,
                    format: "%.2f"
                )
                sliderRow(
                    title: "心率偏高偏移 (BPM)",
                    value: $draftConfig.rhrElevatedOffsetBPM,
                    range: 8...28,
                    step: 1,
                    format: "%.0f"
                )
                sliderRow(
                    title: "心率緊繃偏移 (BPM)",
                    value: $draftConfig.rhrStrainedOffsetBPM,
                    range: 18...45,
                    step: 1,
                    format: "%.0f"
                )
                sliderRow(
                    title: "夜間靜臥心率偏高偏移 (BPM)",
                    value: $draftConfig.nocturnalRestHRElevatedOffsetBPM,
                    range: 6...24,
                    step: 1,
                    format: "%.0f"
                )
                sliderRow(
                    title: "夜間靜臥心率緊繃偏移 (BPM)",
                    value: $draftConfig.nocturnalRestHRStrainedOffsetBPM,
                    range: 12...36,
                    step: 1,
                    format: "%.0f"
                )

                Stepper(
                    "活動後心率冷卻：\(draftConfig.postMotionCooldownMinutes) 分鐘",
                    value: $draftConfig.postMotionCooldownMinutes,
                    in: 0...30,
                    step: 1
                )

                sliderRow(
                    title: "活動後心率折扣 (BPM)",
                    value: $draftConfig.postMotionHROffsetDiscountBPM,
                    range: 0...25,
                    step: 1,
                    format: "%.0f"
                )

                Stepper(
                    "Motion Gate 時間窗：\(draftConfig.motionGateWindowMinutes) 分鐘",
                    value: $draftConfig.motionGateWindowMinutes,
                    in: 5...20,
                    step: 1
                )

                Stepper(
                    "Motion Gate 步數上限：\(draftConfig.motionGateMaxSteps) 步",
                    value: $draftConfig.motionGateMaxSteps,
                    in: 30...300,
                    step: 10
                )

                Stepper(
                    "日間通知冷卻：\(draftConfig.daytimeAlertCooldownMinutes) 分鐘",
                    value: $draftConfig.daytimeAlertCooldownMinutes,
                    in: 30...360,
                    step: 15
                )
            }

            Section("晨間恢復與作息閾值") {
                Stepper(
                    "理想最晚入睡：\(String(format: "%02d:%02d", draftConfig.idealBedtimeLatestHour, draftConfig.idealBedtimeLatestMinute))",
                    value: $draftConfig.idealBedtimeLatestHour,
                    in: 0...3,
                    step: 1
                )
                sliderRow(
                    title: "入睡過晚每小時扣分",
                    value: $draftConfig.lateBedtimePenaltyPerHour,
                    range: 2...15,
                    step: 1,
                    format: "%.0f"
                )
                Stepper(
                    "理想最晚起床：\(String(format: "%02d:%02d", draftConfig.idealWakeLatestHour, draftConfig.idealWakeLatestMinute))",
                    value: $draftConfig.idealWakeLatestHour,
                    in: 6...12,
                    step: 1
                )
                sliderRow(
                    title: "起床過晚每小時扣分",
                    value: $draftConfig.lateWakePenaltyPerHour,
                    range: 2...15,
                    step: 1,
                    format: "%.0f"
                )
                sliderRow(
                    title: "最低睡眠效率門檻",
                    value: $draftConfig.minSleepEfficiencyThreshold,
                    range: 0.70...0.95,
                    step: 0.02,
                    format: "%.2f"
                )
                sliderRow(
                    title: "清醒／賴床容忍上限 (分)",
                    value: $draftConfig.maxAwakeInBedMinutesThreshold,
                    range: 15...90,
                    step: 5,
                    format: "%.0f"
                )
                sliderRow(
                    title: "深睡＋REM 最低比例",
                    value: $draftConfig.minDeepREMShareThreshold,
                    range: 0.20...0.50,
                    step: 0.05,
                    format: "%.2f"
                )
                sliderRow(
                    title: "夜間 RHR 偏高門檻 (BPM)",
                    value: $draftConfig.nightRHRElevatedOffsetBPM,
                    range: 1...8,
                    step: 0.5,
                    format: "%.1f"
                )
            }

            Section("能量血量消耗參數") {
                sliderRow(
                    title: "微幅波動耗血 (%/時)",
                    value: $draftConfig.energyElevatedDrainPerHour,
                    range: 1.0...8.0,
                    step: 0.5,
                    format: "%.1f"
                )
                sliderRow(
                    title: "靜止緊繃耗血 (%/時)",
                    value: $draftConfig.energyStrainedDrainPerHour,
                    range: 3.0...15.0,
                    step: 0.5,
                    format: "%.1f"
                )
                sliderRow(
                    title: "午睡回血速度 (%/時)",
                    value: $draftConfig.energyNapRecoveryPerHour,
                    range: 6.0...24.0,
                    step: 1.0,
                    format: "%.0f"
                )
            }

            Section("即時重算狀態分布預覽") {
                let previewCounts = previewDistribution()
                HStack {
                    statBadge("平穩", count: previewCounts.calm, color: .teal)
                    statBadge("偏高", count: previewCounts.elevated, color: .orange)
                    statBadge("緊繃", count: previewCounts.strained, color: .red)
                    statBadge("過濾", count: previewCounts.filtered, color: .gray)
                }
            }

            Section {
                Button("儲存並套用") {
                    store.saveConfig(draftConfig)
                    WatchConfigSync.shared.pushConfigToWatch(draftConfig)
                    onAppliedConfig()
                    statusBanner = "已儲存新參數、推送至手錶並觸發重算。"
                }
                .buttonStyle(.borderedProminent)

                Button("恢復預設值", role: .destructive) {
                    draftConfig = .default
                    store.saveConfig(.default)
                    WatchConfigSync.shared.pushConfigToWatch(.default)
                    onAppliedConfig()
                    statusBanner = "已恢復預設 AlgorithmConfig 並同步至手錶。"
                }
            }

            if let statusBanner {
                Section {
                    Text(statusBanner)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 分頁 2：決策黑盒子

    private var auditBlackBoxTab: some View {
        VStack(spacing: 0) {
            Picker("篩選", selection: $auditFilter) {
                ForEach(AuditFilter.allCases, id: \.self) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .padding()

            let entries = filteredAuditEntries()
            List(entries.reversed(), id: \.timestamp) { entry in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(entry.timestamp.formatted(date: .omitted, time: .shortened))
                            .font(.system(.caption, design: .monospaced).bold())
                        Spacer()
                        Text(entry.state.rawValue)
                            .font(.caption2.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                    }

                    HStack(spacing: 12) {
                        Text("HR: \(entry.heartRateBPM.map { "\(Int($0.rounded()))" } ?? "--")")
                        Text("SDNN: \(entry.sdnnMs.map { "\(Int($0.rounded()))ms" } ?? "--")")
                        Text("步數: \(entry.stepsInWindow)")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                    Text(entry.reason)
                        .font(.caption)
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - 分頁 3：通知與沙盒測試

    private var sandboxNotificationTab: some View {
        Form {
            Section("通知推播測試") {
                Button("立即模擬日間緊繃通知（3 秒後觸發）") {
                    Task {
                        _ = try? await NotificationManager.shared.requestAuthorization()
                        await NotificationManager.shared.scheduleSimulatedDaytimeAlert(inSeconds: 3)
                        statusBanner = "已排程日間模擬通知（請於 3 秒內鎖屏或退至背景）。"
                    }
                }

                Button("立即模擬晨間恢復通知（3 秒後觸發）") {
                    Task {
                        _ = try? await NotificationManager.shared.requestAuthorization()
                        await NotificationManager.shared.scheduleSimulatedMorningReadinessAlert(
                            inSeconds: 3,
                            readiness: readiness
                        )
                        statusBanner = "已排程晨間恢復模擬通知（請於 3 秒內鎖屏或退至背景）。"
                    }
                }

                Button("立即預覽今晚睡前整理通知（3 秒後觸發）") {
                    Task {
                        _ = try? await NotificationManager.shared.requestAuthorization()
                        await NotificationManager.shared.scheduleSimulatedBedtimeWrapUp(
                            inSeconds: 3,
                            summary: store.loadBedtimeSummary()
                        )
                        statusBanner = "已排程睡前整理通知，收到後可長按展開曲線預覽。"
                    }
                }
            }

            Section("歷史資料重算") {
                DatePicker("選擇日期", selection: $historyDate, displayedComponents: .date)
                Button("重算指定歷史日期") {
                    Task {
                        await recalculateHistory(for: historyDate)
                    }
                }
            }

            Section("背景喚醒診斷（近 20 筆）") {
                let diagLog = store.loadBackgroundSyncDiagLog()
                if diagLog.isEmpty {
                    Text("尚無背景喚醒或警報觸發紀錄")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button("一鍵複製診斷紀錄（\(diagLog.count) 筆）") {
                        let text = diagLog.reversed().map { entry in
                            let ts = entry.timestamp.formatted(date: .numeric, time: .shortened)
                            return "[\(ts)] \(entry.source) -> \(entry.outcome) | \(entry.detail)"
                        }.joined(separator: "\n")
                        UIPasteboard.general.string = text
                        statusBanner = "已複製 \(diagLog.count) 筆背景喚醒診斷紀錄。"
                    }
                    ForEach(Array(diagLog.reversed().enumerated()), id: \.offset) { _, entry in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(entry.timestamp.formatted(date: .omitted, time: .shortened))
                                    .font(.system(.caption2, design: .monospaced).bold())
                                Text(entry.source)
                                    .font(.caption2.bold())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(entry.outcome)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(entry.outcome.contains("alert_sent") ? .green : (entry.outcome == "error" ? .red : .orange))
                            }
                            Text(entry.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if let statusBanner {
                Section("執行狀態") {
                    Text(statusBanner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 輔助邏輯

    private func sliderRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        format: String
    ) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: value, in: range, step: step)
        }
    }

    private func statBadge(_ title: String, count: Int, color: Color) -> some View {
        VStack {
            Text("\(count)")
                .font(.system(.headline, design: .rounded).bold())
                .foregroundStyle(color)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func previewDistribution() -> (calm: Int, elevated: Int, strained: Int, filtered: Int) {
        guard let todayInput, let baseline else { return (0, 0, 0, 0) }
        let engine = StressEngine(config: draftConfig)
        let points = engine.evaluateTimeline(input: todayInput, baseline: baseline, readiness: readiness).points
        return (
            points.filter { $0.state == .calm }.count,
            points.filter { $0.state == .elevated }.count,
            points.filter { $0.state == .strained }.count,
            points.filter { $0.state == .activeFiltered }.count
        )
    }

    private func filteredAuditEntries() -> [DecisionAuditEntry] {
        let all = store.loadAuditEntries()
        switch auditFilter {
        case .all:
            return all
        case .strainedOnly:
            return all.filter { $0.state == .strained }
        case .filteredOnly:
            return all.filter { $0.state == .activeFiltered }
        }
    }

    @MainActor
    private func recalculateHistory(for date: Date) async {
        guard let baseline else {
            statusBanner = "尚未建立個人基準線，無法重算。"
            return
        }
        do {
            let input = try await HealthKitManager.shared.fetchDaytimeInput(for: date)
            let engine = StressEngine(config: draftConfig)
            let result = engine.evaluateTimeline(input: input, baseline: baseline, readiness: nil)
            store.saveAuditEntries(result.auditLog)
            statusBanner = "重算完成：共產生 \(result.points.count) 筆曲線點，已寫入黑盒子日誌。"
        } catch {
            statusBanner = "重算失敗：\(error.localizedDescription)"
        }
    }
}
