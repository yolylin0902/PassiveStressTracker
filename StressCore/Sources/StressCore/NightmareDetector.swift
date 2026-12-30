import Foundation

/// 疑似惡夢／REM 驚醒偵測引擎：結合快速動眼期窗口、心率突升幅度、清醒轉換與步數過濾排除誤報。
public struct NightmareDetector: Sendable {
    public let config: AlgorithmConfig

    public init(config: AlgorithmConfig = .default) {
        self.config = config
    }

    public func detectSuspectedNightmares(
        sleepStageSegments: [SleepStageInterval],
        heartRates: [HeartRateSample],
        stepSamples: [StepCountSample],
        primaryStart: Date,
        primaryEnd: Date
    ) -> [SuspectedNightmareEvent] {
        let sleepHRs = heartRates
            .filter { $0.timestamp >= primaryStart && $0.timestamp <= primaryEnd }
            .sorted { $0.timestamp < $1.timestamp }

        guard sleepHRs.count >= 5 else { return [] }

        let nightMedianHR = median(of: sleepHRs.map(\.bpm))
        let alarmCutoff = primaryEnd.addingTimeInterval(-5.0 * 60.0)
        let remSegments = sleepStageSegments.filter { $0.stage == .rem }
        let awakeSegments = sleepStageSegments.filter { $0.stage == .awake }

        guard !remSegments.isEmpty else { return [] }

        struct Hit {
            let timestamp: Date
            let bpm: Double
            let deltaFromMedian: Double
            let localDelta: Double
            let followedByAwake: Bool
            let confidence: NightmareConfidence
        }

        var hits: [Hit] = []

        for sample in sleepHRs {
            // 1. 鬧鐘驚醒保護：排除起床前最後 5 分鐘
            guard sample.timestamp < alarmCutoff else { continue }

            // 2. REM 窗口鎖定：落在 .rem 區段內或 .rem 結束後 5 分鐘內
            let inREMWindow = remSegments.contains { seg in
                sample.timestamp >= seg.startDate && sample.timestamp <= seg.endDate.addingTimeInterval(5.0 * 60.0)
            }
            guard inREMWindow else { continue }

            // 3. 如廁／起身步數過濾
            let winStart = sample.timestamp.addingTimeInterval(-5.0 * 60.0)
            let winEnd = sample.timestamp.addingTimeInterval(5.0 * 60.0)
            let steps = stepSamples
                .filter { $0.endDate >= winStart && $0.startDate <= winEnd }
                .reduce(0) { $0 + $1.steps }
            guard steps <= config.nightmareMaxStepsInWindow else { continue }

            // 4. 心率突刺與驚醒判定
            let deltaFromMedian = sample.bpm - nightMedianHR

            let localStart = sample.timestamp.addingTimeInterval(-25.0 * 60.0)
            let localEnd = sample.timestamp.addingTimeInterval(-3.0 * 60.0)
            let localWindowHRs = sleepHRs
                .filter { $0.timestamp >= localStart && $0.timestamp <= localEnd }
                .map(\.bpm)
            let localPrevHR = localWindowHRs.isEmpty ? nightMedianHR : median(of: localWindowHRs)
            let localDelta = sample.bpm - localPrevHR

            let awakeCheckStart = sample.timestamp.addingTimeInterval(-3.0 * 60.0)
            let awakeCheckEnd = sample.timestamp.addingTimeInterval(6.0 * 60.0)
            let followedByAwake = awakeSegments.contains { seg in
                seg.endDate >= awakeCheckStart && seg.startDate <= awakeCheckEnd
            }

            let confidence: NightmareConfidence
            if followedByAwake,
               deltaFromMedian >= config.nightmareHRSpikeFromMedianBPM,
               localDelta >= config.nightmareLocalHRSpikeBPM {
                confidence = .high
            } else if deltaFromMedian >= config.nightmareModerateHRSpikeFromMedianBPM,
                      localDelta >= config.nightmareModerateLocalHRSpikeBPM {
                confidence = .moderate
            } else {
                continue
            }

            hits.append(Hit(
                timestamp: sample.timestamp,
                bpm: sample.bpm,
                deltaFromMedian: deltaFromMedian,
                localDelta: localDelta,
                followedByAwake: followedByAwake,
                confidence: confidence
            ))
        }

        guard !hits.isEmpty else { return [] }

        // 5. 事件聚合：相距 <= 15 分鐘的命中點合併為單一事件
        var clusters: [[Hit]] = []
        for hit in hits {
            if let lastCluster = clusters.last,
               let lastTime = lastCluster.last?.timestamp,
               hit.timestamp.timeIntervalSince(lastTime) <= 15.0 * 60.0 {
                clusters[clusters.count - 1].append(hit)
            } else {
                clusters.append([hit])
            }
        }

        return clusters.compactMap { cluster in
            guard let peakHit = cluster.max(by: { $0.bpm < $1.bpm }) else { return nil }
            let hasHigh = cluster.contains { $0.confidence == .high }
            let hasAwake = cluster.contains { $0.followedByAwake }
            let finalConfidence: NightmareConfidence = hasHigh ? .high : .moderate

            let peakInt = Int(peakHit.bpm.rounded())
            let deltaInt = Int(peakHit.deltaFromMedian.rounded())
            let reason: String
            if hasAwake {
                reason = "快速動眼期心率突升至 \(peakInt) bpm（較睡眠中位數 +\(deltaInt) bpm），隨後伴隨短暫驚醒且無起身走動。"
            } else {
                reason = "快速動眼期心率突升至 \(peakInt) bpm（較睡眠中位數 +\(deltaInt) bpm），無起身走動。"
            }

            return SuspectedNightmareEvent(
                id: "nightmare-\(Int(peakHit.timestamp.timeIntervalSince1970))",
                timestamp: peakHit.timestamp,
                peakHeartRateBPM: peakHit.bpm,
                baselineSleepHeartRateBPM: nightMedianHR,
                deltaBPM: peakHit.deltaFromMedian,
                localDeltaBPM: peakHit.localDelta,
                precedingStage: .rem,
                followedByAwake: hasAwake,
                confidence: finalConfidence,
                reason: reason
            )
        }
    }

    private func median(of values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0.0 }
        let mid = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return sorted[mid]
    }
}
