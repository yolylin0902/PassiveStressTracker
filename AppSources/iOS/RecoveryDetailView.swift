import SwiftUI
import StressCore

/// 「晨間恢復度」詳細分析子頁：頂部恢復總覽、睡眠階段四軌甘特圖、14 天生命徵象對照與評估依據。
public struct RecoveryDetailView: View {
    public let readiness: MorningReadiness?
    public let baseline: PersonalBaseline?
    public let latestNight: NightlyVitalsSample?
    @ObservedObject public var historyCache: DailyHistoryCache

    @State private var dayOffset: Int = 0
    @State private var highlightedStage: SleepStageKind?
    @State private var inspectedDate: Date?
    @State private var inspectedSegment: SleepStageInterval?
    @State private var lastHapticSegmentID: String?

    public init(
        readiness: MorningReadiness?,
        baseline: PersonalBaseline?,
        latestNight: NightlyVitalsSample?,
        historyCache: DailyHistoryCache
    ) {
        self.readiness = readiness
        self.baseline = baseline
        self.latestNight = latestNight
        self.historyCache = historyCache
    }

    public var body: some View {
        VStack(spacing: 8) {
            DatePagerHeader(dayOffset: $dayOffset)
                .padding(.horizontal, 16)
                .padding(.top, 8)

            TabView(selection: $dayOffset) {
                ForEach(-13...0, id: \.self) { offset in
                    dayPageView(for: offset)
                        .tag(offset)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
        .background(AppTheme.canvasBlack.ignoresSafeArea())
        .navigationTitle("晨間恢復度")
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(.dark)
        .task(id: dayOffset) {
            await historyCache.loadDay(offset: dayOffset, baseline: baseline)
        }
        .onChange(of: dayOffset) { _, _ in
            inspectedDate = nil
            inspectedSegment = nil
            lastHapticSegmentID = nil
        }
    }

    @ViewBuilder
    private func dayPageView(for offset: Int) -> some View {
        let activeReadiness = offset == 0 ? (historyCache.snapshot(for: 0)?.readiness ?? readiness) : historyCache.snapshot(for: offset)?.readiness
        let activeNight = offset == 0 ? (historyCache.snapshot(for: 0)?.latestNight ?? latestNight) : historyCache.snapshot(for: offset)?.latestNight
        let isLoading = historyCache.isLoading(offset: offset)

        ScrollView {
            VStack(spacing: 14) {
                if offset < 0 && isLoading && activeNight == nil {
                    ProgressView("載入當日睡眠與生命徵象...")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                } else if offset < 0 && activeNight == nil && activeReadiness == nil {
                    ContentUnavailableView(
                        "當日無睡眠與夜間生命徵象紀錄",
                        systemImage: "moon.zzz",
                        description: Text("可能未配戴 Apple Watch 就寢，或尚未同步健康資料")
                    )
                    .padding(.vertical, 48)
                } else {
                    heroSummaryCard(readiness: activeReadiness)
                    SleepStagesChartCard(
                        night: activeNight,
                        highlightedStage: $highlightedStage,
                        inspectedDate: $inspectedDate,
                        inspectedSegment: $inspectedSegment,
                        lastHapticSegmentID: $lastHapticSegmentID
                    )
                    NightlyVitalsComparisonCard(
                        night: activeNight,
                        readiness: activeReadiness,
                        baseline: historyCache.snapshot(for: offset)?.baseline ?? baseline
                    )
                    factorsAndInsightCard(readiness: activeReadiness)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func heroSummaryCard(readiness: MorningReadiness?) -> some View {
        let isPending = readiness?.isPendingSleep ?? false
        let score = isPending ? 0.0 : (readiness?.score ?? 0)
        let level = readiness?.level ?? .moderate
        let multiplier = readiness?.sensitivityMultiplier ?? 1.0
        let isElevatedSensitivity = multiplier > 1.01

        return VStack(spacing: 16) {
            HStack {
                Label("恢復總覽", systemImage: "moon.stars.fill")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppTheme.sleepViolet)
                Spacer()
                if let date = readiness?.date {
                    Text(date.formatted(.dateTime.month().day()))
                        .font(.system(size: 13, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                }
            }

            HStack(spacing: 20) {
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.10), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    Circle()
                        .trim(from: 0, to: max(0, min(1, score / 100.0)))
                        .stroke(
                            AngularGradient(
                                colors: AppTheme.ringColors(for: level),
                                center: .center
                            ),
                            style: StrokeStyle(lineWidth: 12, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))

                    VStack(spacing: 0) {
                        Text((readiness != nil && !isPending) ? "\(Int(score.rounded()))" : "--")
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(isPending ? AppTheme.secondaryLabel : .white)
                        Text(isPending ? "待結算" : "分")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }
                }
                .frame(width: 104, height: 104)

                VStack(alignment: .leading, spacing: 8) {
                    Text(isPending ? "待結算" : (readiness != nil ? AppTheme.title(for: level) : "等待資料"))
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(isPending ? AppTheme.secondaryLabel : (level == .critical ? AppTheme.heartRed : .white))

                    let badgeColor = isElevatedSensitivity ? AppTheme.color(for: level) : AppTheme.mindTeal
                    HStack(spacing: 6) {
                        Image(systemName: isElevatedSensitivity ? "dial.high.fill" : "dial.medium.fill")
                            .font(.caption)
                            .foregroundStyle(badgeColor)
                        Text(
                            isElevatedSensitivity
                                ? "提高靈敏度（×\(String(format: "%.2f", multiplier))）"
                                : "標準偵測靈敏度（×1.00）"
                        )
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(badgeColor)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(badgeColor.opacity(0.14), in: Capsule())

                    Text("分數代表昨晚身心修復程度；睡不好時靈敏度自動提高，提早捕捉緊繃")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()
            }
        }
        .healthCardStyle()
    }

    private func factorsAndInsightCard(readiness: MorningReadiness?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("評估依據與系統簡評", systemImage: "text.alignleft")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(AppTheme.mindTeal)

            if let readiness {
                if readiness.isPendingSleep {
                    Text("睡眠資料待結算，完成後將更新影響因素與壓力靈敏度。")
                        .font(.system(size: 14, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                } else if readiness.contributingFactors.isEmpty {
                    Text("昨晚睡眠與各項夜間生命徵象皆落在個人 14 天典型區間內，自主神經恢復穩定，今日維持標準壓力偵測閾值。")
                        .font(.system(size: 14, design: .rounded))
                        .foregroundStyle(.white.opacity(0.88))
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(readiness.contributingFactors, id: \.self) { factor in
                            HStack(alignment: .top, spacing: 8) {
                                Circle()
                                    .fill(AppTheme.amberOrange)
                                    .frame(width: 6, height: 6)
                                    .padding(.top, 6)
                                Text(factor)
                                    .font(.system(size: 14, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.9))
                            }
                        }
                    }

                    Divider()
                        .overlay(Color.white.opacity(0.08))

                    if readiness.sensitivityMultiplier > 1.005 {
                        Text("因夜間出現恢復負荷訊號，系統已自動微調今日靈敏度倍率至 ×\(String(format: "%.2f", readiness.sensitivityMultiplier))，能更早捕捉靜止狀態下的緊繃上升。")
                            .font(.system(size: 13, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                    } else {
                        Text("整體恢復良好，今日維持標準壓力偵測靈敏度（×1.00）。")
                            .font(.system(size: 13, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }
                }
            } else {
                Text("尚無昨晚夜間生命徵象紀錄，待配戴手錶入睡後將自動建立晨間恢復評估。")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
        }
        .healthCardStyle()
    }
}
