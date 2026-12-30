import SwiftUI
import HealthKit
import WatchKit

// MARK: - 前景即時光學心率追蹤器（HKWorkoutSession + discardWorkout 不留紀錄）

@MainActor
final class BreathingLiveWorkoutTracker: NSObject, ObservableObject, HKLiveWorkoutBuilderDelegate {
    @Published private(set) var firstLiveHR: Double?
    @Published private(set) var latestLiveHR: Double?

    private let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?

    func start() async -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        firstLiveHR = nil
        latestLiveHR = nil

        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .mindAndBody
        configuration.locationType = .indoor

        do {
            let newSession = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
            let newBuilder = newSession.associatedWorkoutBuilder()
            newBuilder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: configuration)
            newBuilder.delegate = self

            self.session = newSession
            self.builder = newBuilder

            let startDate = Date()
            newSession.startActivity(with: startDate)
            try await newBuilder.beginCollection(at: startDate)
            return true
        } catch {
            self.session = nil
            self.builder = nil
            return false
        }
    }

    func stopAndDiscard() async {
        guard let activeSession = session, let activeBuilder = builder else { return }
        self.session = nil
        self.builder = nil
        activeSession.end()
        try? await activeBuilder.endCollection(at: Date())
        activeBuilder.discardWorkout()
    }

    nonisolated func workoutBuilder(
        _ workoutBuilder: HKLiveWorkoutBuilder,
        didCollectDataOf collectedTypes: Set<HKSampleType>
    ) {
        let hrType = HKQuantityType(.heartRate)
        guard collectedTypes.contains(hrType),
              let stats = workoutBuilder.statistics(for: hrType),
              let quantity = stats.mostRecentQuantity() else {
            return
        }
        let bpm = quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        Task { @MainActor in
            if self.firstLiveHR == nil {
                self.firstLiveHR = bpm
            }
            self.latestLiveHR = bpm
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
}

// MARK: - 1 分鐘吸 4 吐 6 呼吸引導子視圖

struct BreathingGuideView: View {
    let accentColor: Color

    @StateObject private var workoutTracker = BreathingLiveWorkoutTracker()
    @State private var isRunning = false
    @State private var cycleIndex = 0
    @State private var phaseLabel = "吸 4 吐 6 驗證"
    @State private var circleScale: CGFloat = 0.55
    @State private var preHR: Double?
    @State private var postHR: Double?
    @State private var breathingTask: Task<Void, Never>?

    private let totalCycles = 6

    var body: some View {
        VStack(spacing: 8) {
            Text(phaseLabel)
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(accentColor)
                .minimumScaleFactor(0.8)

            ZStack {
                Circle()
                    .fill(accentColor.opacity(0.24))
                    .frame(width: 72, height: 72)
                    .scaleEffect(circleScale)

                Circle()
                    .stroke(accentColor, lineWidth: 2)
                    .frame(width: 72, height: 72)
                    .scaleEffect(circleScale)

                if isRunning {
                    VStack(spacing: 1) {
                        Text("\(cycleIndex)/\(totalCycles)")
                            .font(.system(.caption2, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                        if let liveHR = workoutTracker.latestLiveHR {
                            Text("\(Int(liveHR.rounded()))")
                                .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(accentColor)
                        }
                    }
                }
            }
            .frame(height: 80)

            if let preHR, let postHR, !isRunning {
                let diff = Int((postHR - preHR).rounded())
                Text("心率：\(Int(preHR)) → \(Int(postHR)) (\(diff >= 0 ? "+\(diff)" : "\(diff)"))")
                    .font(.system(size: 11, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
            }

            Button(isRunning ? "停止" : "開始 1 分鐘") {
                if isRunning {
                    stopSession()
                } else {
                    startSession()
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(accentColor)
            .foregroundStyle(.black)
        }
        .onDisappear {
            stopSession()
        }
    }

    private func startSession() {
        isRunning = true
        preHR = nil
        postHR = nil
        breathingTask = Task {
            let liveStarted = await workoutTracker.start()
            if !liveStarted {
                preHR = try? await HealthKitManager.shared.fetchLatestHeartRate()?.bpm
            }
            WKInterfaceDevice.current().play(.start)

            for cycle in 1...totalCycles {
                if Task.isCancelled { break }
                await MainActor.run {
                    cycleIndex = cycle
                    phaseLabel = "吸氣 4 秒"
                    WKInterfaceDevice.current().play(.directionUp)
                    withAnimation(.easeInOut(duration: 4.0)) {
                        circleScale = 1.0
                    }
                }
                try? await Task.sleep(for: .seconds(4))

                if Task.isCancelled { break }
                await MainActor.run {
                    phaseLabel = "吐氣 6 秒"
                    WKInterfaceDevice.current().play(.directionDown)
                    withAnimation(.easeInOut(duration: 6.0)) {
                        circleScale = 0.50
                    }
                }
                try? await Task.sleep(for: .seconds(6))
            }

            await workoutTracker.stopAndDiscard()

            if !Task.isCancelled {
                if let first = workoutTracker.firstLiveHR, let last = workoutTracker.latestLiveHR {
                    preHR = first
                    postHR = last
                } else {
                    if preHR == nil {
                        preHR = try? await HealthKitManager.shared.fetchLatestHeartRate()?.bpm
                    }
                    postHR = try? await HealthKitManager.shared.fetchLatestHeartRate()?.bpm
                }
                await MainActor.run {
                    WKInterfaceDevice.current().play(.success)
                    phaseLabel = "呼吸完成"
                    isRunning = false
                }
            }
        }
    }

    private func stopSession() {
        breathingTask?.cancel()
        breathingTask = nil
        Task { await workoutTracker.stopAndDiscard() }
        isRunning = false
        phaseLabel = "吸 4 吐 6 驗證"
        withAnimation(.easeOut(duration: 0.3)) {
            circleScale = 0.55
        }
    }
}
