import SwiftUI
import Charts
import StressCore

/// 壓力細節頁之「近 7 日趨勢」區塊：包含長條圖、單日摘要對照與修復後的 7 日結算／睡眠期對照載入器。
struct SevenDayStressSection: View {
    let baseline: PersonalBaseline?
    let readiness: MorningReadiness?

    @State private var sevenDayItems: [DailyStressItem] = []
    @State private var selectedDayLabel: String?
    @State private var isLoadingSevenDay = false

    private struct DailyStressItem: Identifiable {
        let id = UUID()
        let date: Date
        let label: String
        let avgScore: Double
        let peakScore: Double
        let strainedMinutes: Int
        let readinessScore: Double?
    }

    var body: some View {
        VStack(spacing: 14) {
            sevenDayChartCard
            sevenDayDetailCard
        }
        .task {
            await loadSevenDayIfNeeded()
        }
    }

    private var sevenDayChartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("近 7 日壓力峰值與均值", systemImage: "calendar")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppTheme.vitalsBlue)
                Spacer()
                if isLoadingSevenDay {
                    ProgressView().scaleEffect(0.7)
                }
            }

            if sevenDayItems.isEmpty {
                Text("載入近 7 日資料中...")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .frame(height: 180)
            } else {
                Chart(sevenDayItems) { item in
                    BarMark(
                        x: .value("日期", item.label),
                        y: .value("峰值", item.peakScore * 100.0),
                        stacking: .unstacked
                    )
                    .foregroundStyle(item.peakScore >= 0.70 ? AppTheme.heartRed.opacity(0.45) : AppTheme.vitalsBlue.opacity(0.35))
                    .cornerRadius(6)

                    BarMark(
                        x: .value("日期", item.label),
                        y: .value("均值", item.avgScore * 100.0),
                        stacking: .unstacked
                    )
                    .foregroundStyle(item.avgScore >= 0.45 ? AppTheme.amberOrange : AppTheme.vitalsBlue)
                    .cornerRadius(6)
                }
                .chartYScale(domain: 0...100)
                .chartXSelection(value: $selectedDayLabel)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: [0, 45, 100]) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(Color.white.opacity(0.09))
                        AxisValueLabel()
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }
                }
                .frame(height: 210)

                Text("淺色長條為當日最高壓力峰值，實心長條為全天靜止平均")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
        }
        .healthCardStyle()
    }

    private var sevenDayDetailCard: some View {
        let selected = sevenDayItems.first(where: { $0.label == selectedDayLabel }) ?? sevenDayItems.last

        return VStack(alignment: .leading, spacing: 10) {
            Label("單日摘要與恢復對照", systemImage: "doc.text")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(AppTheme.mindTeal)

            if let selected {
                HStack {
                    Text(selected.date.formatted(.dateTime.month().day().weekday()))
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Spacer()
                    if let rScore = selected.readinessScore {
                        Text("晨間恢復 \(Int(rScore.rounded())) 分")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(AppTheme.mindTeal)
                    }
                }

                HStack(spacing: 16) {
                    Text("平均 \(Int((selected.avgScore * 100).rounded()))%")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(AppTheme.vitalsBlue)
                    Text("峰值 \(Int((selected.peakScore * 100).rounded()))%")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(AppTheme.heartRed)
                    Text("緊繃累積 \(selected.strainedMinutes) 分")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                }
            }
        }
        .healthCardStyle()
    }

    @MainActor
    private func loadSevenDayIfNeeded() async {
        guard sevenDayItems.isEmpty, !isLoadingSevenDay else { return }
        isLoadingSevenDay = true
        defer { isLoadingSevenDay = false }

        let calendar = Calendar.current
        #if DEBUG && targetEnvironment(simulator)
        var mock: [DailyStressItem] = []
        for offset in (0..<7).reversed() {
            let day = calendar.date(byAdding: .day, value: -offset, to: Date()) ?? Date()
            let avg = offset == 0 ? 0.34 : (0.24 + Double((7 - offset) % 4) * 0.06)
            let peak = offset == 0 ? 0.92 : (0.52 + Double((7 - offset) % 3) * 0.14)
            let mins = offset == 0 ? 70 : ((7 - offset) % 3) * 25
            let rScore = offset == 0 ? (readiness?.score ?? 82) : (72.0 + Double(offset * 3))
            mock.append(DailyStressItem(
                date: day,
                label: day.formatted(.dateTime.weekday(.narrow)),
                avgScore: avg,
                peakScore: peak,
                strainedMinutes: mins,
                readinessScore: rScore
            ))
        }
        self.sevenDayItems = mock
        return
        #endif

        guard let baseline else { return }
        let config = AppGroupStore.shared.loadConfig()
        let engine = StressEngine(config: config)
        let wrapUp = WrapUpGenerator()
        let biometrics = AppGroupStore.shared.loadUserBiometrics()
        let preferences = AppGroupStore.shared.loadUserPreferences()
        let targetSleepHours = preferences.targetSleepHoursOverride
            ?? ScheduleLearner.defaultTargetSleepHours(for: biometrics)
        let schedule = ScheduleLearner.resolveSchedule(
            existing: AppGroupStore.shared.loadLearnedSchedule(),
            preferences: preferences,
            biometrics: biometrics
        )

        let nights = (try? await HealthKitManager.shared.fetchNightlyVitals(days: 7)) ?? []
        let nightsByDay = Dictionary(
            nights.map { (calendar.startOfDay(for: $0.date), $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        var items: [DailyStressItem] = []
        for offset in (0..<7).reversed() {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: Date()),
                  let input = try? await HealthKitManager.shared.fetchDaytimeInput(for: day) else { continue }
            let dayStart = calendar.startOfDay(for: day)
            let bedtimeDate = calendar.date(
                bySettingHour: schedule.effectiveSettleMinutes / 60,
                minute: schedule.effectiveSettleMinutes % 60,
                second: 0,
                of: dayStart
            ) ?? dayStart.addingTimeInterval(23.5 * 3600.0)

            let dayReadiness: MorningReadiness?
            if let night = nightsByDay[dayStart] {
                dayReadiness = engine.evaluateMorningReadiness(
                    latestNight: night,
                    baseline: baseline,
                    schedule: schedule,
                    targetSleepHours: targetSleepHours
                )
            } else if offset == 0 {
                dayReadiness = readiness
            } else {
                dayReadiness = nil
            }

            let pts = engine.evaluateTimeline(
                input: input,
                baseline: baseline,
                readiness: dayReadiness,
                schedule: schedule
            ).points
            let valid = pts.filter { $0.state != .activeFiltered }
            let avg = valid.isEmpty ? 0.0 : valid.map(\.stressScore).reduce(0.0, +) / Double(valid.count)
            let peak = valid.map(\.stressScore).max() ?? 0.0
            let summary = wrapUp.generateBedtimeSummary(points: pts, bedtimeDate: bedtimeDate, readiness: dayReadiness)

            items.append(DailyStressItem(
                date: day,
                label: day.formatted(.dateTime.weekday(.narrow)),
                avgScore: avg,
                peakScore: peak,
                strainedMinutes: summary.totalStrainedMinutes,
                readinessScore: dayReadiness?.score
            ))
        }
        self.sevenDayItems = items
    }
}
