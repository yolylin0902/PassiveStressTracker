import Foundation

/// 通知與睡前摘要文案結構。
public struct NotificationCopy: Codable, Sendable, Equatable {
    public let title: String
    public let body: String

    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

/// 睡前自動整理統計與文案輸出。
public struct BedtimeSummary: Codable, Sendable, Equatable {
    public let totalStrainedMinutes: Int
    public let totalElevatedMinutes: Int
    public let activeFilteredMinutes: Int
    public let isPreBedtimeCalm: Bool
    public let summaryText: String
    public let dailyStressScore: Int
    public let dailyStressGrade: String
    public let peakStressScore: Int
    public let peakStressTime: Date?
    public let hasSufficientDailyData: Bool

    public init(
        totalStrainedMinutes: Int,
        totalElevatedMinutes: Int,
        activeFilteredMinutes: Int,
        isPreBedtimeCalm: Bool,
        summaryText: String,
        dailyStressScore: Int = 100,
        dailyStressGrade: String = "平穩",
        peakStressScore: Int = 0,
        peakStressTime: Date? = nil,
        hasSufficientDailyData: Bool = true
    ) {
        self.totalStrainedMinutes = totalStrainedMinutes
        self.totalElevatedMinutes = totalElevatedMinutes
        self.activeFilteredMinutes = activeFilteredMinutes
        self.isPreBedtimeCalm = isPreBedtimeCalm
        self.summaryText = summaryText
        self.dailyStressScore = dailyStressScore
        self.dailyStressGrade = dailyStressGrade
        self.peakStressScore = peakStressScore
        self.peakStressTime = peakStressTime
        self.hasSufficientDailyData = hasSufficientDailyData
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.totalStrainedMinutes = try c.decode(Int.self, forKey: .totalStrainedMinutes)
        self.totalElevatedMinutes = try c.decode(Int.self, forKey: .totalElevatedMinutes)
        self.activeFilteredMinutes = try c.decode(Int.self, forKey: .activeFilteredMinutes)
        self.isPreBedtimeCalm = try c.decode(Bool.self, forKey: .isPreBedtimeCalm)
        self.summaryText = try c.decode(String.self, forKey: .summaryText)
        self.dailyStressScore = try c.decodeIfPresent(Int.self, forKey: .dailyStressScore) ?? 100
        self.dailyStressGrade = try c.decodeIfPresent(String.self, forKey: .dailyStressGrade) ?? "平穩"
        self.peakStressScore = try c.decodeIfPresent(Int.self, forKey: .peakStressScore) ?? 0
        self.peakStressTime = try c.decodeIfPresent(Date.self, forKey: .peakStressTime)
        self.hasSufficientDailyData = try c.decodeIfPresent(Bool.self, forKey: .hasSufficientDailyData) ?? true
    }
}

/// 根據當日曲線與睡前狀態，產出中性、支持性語氣的繁體中文通知與整理摘要。
public struct WrapUpGenerator: Sendable {
    public init() {}

    /// 產出日間高壓提醒文案。
    public func generateDaytimeAlertCopy(
        triggerPoint: TimelinePoint?,
        sustainedMinutes: Int
    ) -> NotificationCopy {
        let durationText = sustainedMinutes > 0 ? "約 \(sustainedMinutes) 分鐘" : "一段時間"
        let hrHint: String
        if let hr = triggerPoint?.audit.heartRateBPM {
            hrHint = "目前靜止心率約 \(Int(hr.rounded())) bpm。"
        } else {
            hrHint = ""
        }

        return NotificationCopy(
            title: "生理緊繃提醒",
            body: "偵測到你在靜止狀態下已持續緊繃\(durationText)，\(hrHint)方便的話，不妨花 1 分鐘做個吸 4 吐 6 慢呼吸，或起來倒杯水走動一下。"
        )
    }

    /// 產出早上起床後的晨間恢復度通知文案（嚴格控制在 2 句以內）。
    public func generateMorningReadinessCopy(readiness: MorningReadiness) -> NotificationCopy {
        let scoreInt = Int(readiness.score.rounded())
        let levelLabel: String = switch readiness.level {
        case .optimal: "良好"
        case .moderate: "一般"
        case .compromised: "偏低"
        case .critical: "極低"
        }

        let sleepHoursStr = readiness.sleepDurationHours.map { String(format: "%.1f", $0) } ?? "--"
        let windowPart: String
        if let start = readiness.sleepStartDate, let end = readiness.wakeDate {
            windowPart = "（\(formatHHmm(start))～\(formatHHmm(end))）"
        } else {
            windowPart = ""
        }

        let sentence1 = "昨晚睡眠 \(sleepHoursStr) 小時\(windowPart)。"
        let sentence2: String
        if let topFactor = readiness.contributingFactors.first {
            sentence2 = "主要影響：\(topFactor)。"
        } else {
            sentence2 = "各項夜間生命徵象與作息皆穩定，今天維持正常節奏即可。"
        }

        return NotificationCopy(
            title: "晨間恢復度：\(scoreInt) 分（\(levelLabel)）",
            body: "\(sentence1)\(sentence2)"
        )
    }

    /// 產出睡前自動整理摘要（嚴格控制在 3 句以內），並計算排除睡眠與活動偽影的全日綜合壓力評分。
    public func generateBedtimeSummary(
        points: [TimelinePoint],
        bedtimeDate: Date,
        readiness: MorningReadiness? = nil
    ) -> BedtimeSummary {
        let sorted = points.sorted { $0.timestamp < $1.timestamp }
        let wakeCutoff = readiness?.wakeDate

        // 排除睡眠時段（早於 wakeDate）、超過結算時間（晚於 bedtimeDate）與活動偽影（.activeFiltered），僅對清醒靜止點位計算全日評分
        let awakeAllPoints = sorted.filter { point in
            if point.timestamp > bedtimeDate {
                return false
            }
            if let wakeCutoff, point.timestamp < wakeCutoff {
                return false
            }
            return true
        }
        let durations = accumulateDurations(points: awakeAllPoints)
        let dailyMetrics = computeDailyStressMetrics(from: awakeAllPoints)

        let preBedWindowStart = bedtimeDate.addingTimeInterval(-2.0 * 3600.0)
        let preBedPoints = sorted.filter {
            $0.timestamp >= preBedWindowStart && $0.timestamp <= bedtimeDate && $0.state != .activeFiltered
        }

        let isPreBedtimeCalm: Bool
        if preBedPoints.isEmpty {
            isPreBedtimeCalm = true
        } else {
            let nonCalmCount = preBedPoints.filter { $0.state == .elevated || $0.state == .strained }.count
            let ratio = Double(nonCalmCount) / Double(preBedPoints.count)
            isPreBedtimeCalm = ratio < 0.40
        }

        let peakTimeText = dailyMetrics.peakTime.map { formatHHmm($0) }
        let sentence1: String
        if durations.strainedMinutes >= 30 {
            if let peakTimeText {
                sentence1 = "今天累計約 \(durations.strainedMinutes) 分鐘處於靜止緊繃狀態，壓力高峰落在 \(peakTimeText)（\(dailyMetrics.peakScore) 分）。"
            } else {
                sentence1 = "今天累計約 \(durations.strainedMinutes) 分鐘處於靜止緊繃狀態，身體承受了較多負荷。"
            }
        } else if durations.elevatedMinutes >= 45 || dailyMetrics.peakScore >= 56 {
            if let peakTimeText {
                sentence1 = "今天壓力高峰出現於 \(peakTimeText)（\(dailyMetrics.peakScore) 分），累計偏高負荷約 \(durations.elevatedMinutes + durations.strainedMinutes) 分鐘。"
            } else {
                sentence1 = "今天有約 \(durations.elevatedMinutes) 分鐘生理指標略為偏高，整體仍在可調適範圍內。"
            }
        } else {
            sentence1 = "今天整體生理節律相當平穩，大部分清醒時段都維持在你的個人典型區間內。"
        }

        let sentence2 = isPreBedtimeCalm
            ? "睡前兩小時的心率與恢復趨勢已順利回穩。"
            : "值得注意的是，睡前兩小時你的心率仍略高於基準，身體尚未完全沉澱下來。"

        let sentence3 = isPreBedtimeCalm
            ? "今晚可以安心休息，維持目前的好節奏。"
            : "睡前不妨放下手機、做 1 分鐘吸 4 吐 6 慢呼吸，幫助神經系統切換回休息模式。"

        return BedtimeSummary(
            totalStrainedMinutes: durations.strainedMinutes,
            totalElevatedMinutes: durations.elevatedMinutes,
            activeFilteredMinutes: durations.filteredMinutes,
            isPreBedtimeCalm: isPreBedtimeCalm,
            summaryText: "\(sentence1)\(sentence2)\(sentence3)",
            dailyStressScore: dailyMetrics.dailyScore,
            dailyStressGrade: dailyMetrics.grade,
            peakStressScore: dailyMetrics.peakScore,
            peakStressTime: dailyMetrics.peakTime,
            hasSufficientDailyData: dailyMetrics.hasSufficientData
        )
    }

    private func computeDailyStressMetrics(
        from sortedAwakePoints: [TimelinePoint]
    ) -> (dailyScore: Int, grade: String, peakScore: Int, peakTime: Date?, hasSufficientData: Bool) {
        // 僅針對「清醒且靜止」點位做時間加權計算
        var restingSlices: [(excess: Double, state: StressState, score100: Double, weightSec: Double, timestamp: Date)] = []

        for index in sortedAwakePoints.indices {
            let point = sortedAwakePoints[index]
            guard point.state != .activeFiltered else { continue }

            let deltaSec: Double
            if index + 1 < sortedAwakePoints.count {
                deltaSec = min(900.0, max(60.0, sortedAwakePoints[index + 1].timestamp.timeIntervalSince(point.timestamp)))
            } else {
                deltaSec = 300.0
            }
            let clampedScore = max(0.0, min(1.0, point.stressScore))
            let excess = max(0.0, (clampedScore - 0.30) / 0.70) * 100.0
            let score100 = clampedScore * 100.0
            restingSlices.append((
                excess: excess,
                state: point.state,
                score100: score100,
                weightSec: deltaSec,
                timestamp: point.timestamp
            ))
        }

        guard !restingSlices.isEmpty else {
            return (100, "平穩", 0, nil, false)
        }

        let rawTotalWeight = restingSlices.reduce(0.0) { $0 + $1.weightSec }
        let hasSufficientData = rawTotalWeight >= 3600.0
        let totalWeight = max(1.0, rawTotalWeight)
        let timeWeightedExcess = restingSlices.reduce(0.0) { $0 + ($1.excess * $1.weightSec) } / totalWeight

        let elevatedSec = restingSlices.filter { $0.state == .elevated }.reduce(0.0) { $0 + $1.weightSec }
        let strainedSec = restingSlices.filter { $0.state == .strained }.reduce(0.0) { $0 + $1.weightSec }
        let elevatedRatio = elevatedSec / totalWeight
        let strainedRatio = strainedSec / totalWeight
        let strainBurden = min(100.0, (elevatedRatio * 0.40 + strainedRatio * 1.00) * 100.0)

        let penalty = 0.85 * (0.55 * timeWeightedExcess + 0.45 * strainBurden)
        let dailyScore = max(0, min(100, Int((100.0 - penalty).rounded())))
        let grade = gradeLabel(for: dailyScore)

        let peakSlice = restingSlices.max { $0.score100 < $1.score100 }
        let peakScore = peakSlice.map { Int($0.score100.rounded()) } ?? 0

        return (dailyScore, grade, peakScore, peakSlice?.timestamp, hasSufficientData)
    }

    private func gradeLabel(for score: Int) -> String {
        switch score {
        case 75...100: "平穩"
        case 60...74: "輕度負荷"
        case 40...59: "中度緊繃"
        default: "高壓負荷"
        }
    }

    private func formatHHmm(_ date: Date) -> String {
        let calendar = Calendar.current
        let h = calendar.component(.hour, from: date)
        let m = calendar.component(.minute, from: date)
        return String(format: "%02d:%02d", h, m)
    }

    private func accumulateDurations(points: [TimelinePoint]) -> (strainedMinutes: Int, elevatedMinutes: Int, filteredMinutes: Int) {
        guard !points.isEmpty else { return (0, 0, 0) }
        var strainedSec = 0.0
        var elevatedSec = 0.0
        var filteredSec = 0.0

        for index in points.indices {
            let deltaSec: Double
            if index + 1 < points.count {
                // 單點間隔上限 15 分鐘，避免跨大斷層誤算時長
                deltaSec = min(900.0, max(60.0, points[index + 1].timestamp.timeIntervalSince(points[index].timestamp)))
            } else {
                deltaSec = 300.0
            }

            switch points[index].state {
            case .strained:
                strainedSec += deltaSec
            case .elevated:
                elevatedSec += deltaSec
            case .activeFiltered:
                filteredSec += deltaSec
            case .calm:
                break
            }
        }

        return (
            Int((strainedSec / 60.0).rounded()),
            Int((elevatedSec / 60.0).rounded()),
            Int((filteredSec / 60.0).rounded())
        )
    }
}
