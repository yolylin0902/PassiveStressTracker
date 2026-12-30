import SwiftUI
import StressCore

/// 壓力曲線共用切段、活動期連續活動綠實線、長空窗細實線橋接與全域 Y 軸漸層切片輔助工具。
enum StressChartHelper {
    static let vitalsBlueRGB: (r: Double, g: Double, b: Double) = (0x59 / 255.0, 0xB3 / 255.0, 0xFF / 255.0)
    static let amberOrangeRGB: (r: Double, g: Double, b: Double) = (0xFF / 255.0, 0x9F / 255.0, 0x0A / 255.0)
    static let heartRedRGB: (r: Double, g: Double, b: Double) = (0xFF / 255.0, 0x37 / 255.0, 0x5F / 255.0)

    static let vitalsBlue = AppTheme.vitalsBlue
    static let amberOrange = AppTheme.amberOrange
    static let heartRed = AppTheme.heartRed
    static let activityGreen = AppTheme.activityGreen
    static let successGreen = AppTheme.successGreen

    enum RenderSegmentKind {
        case resting
        case activity
    }

    struct ChartRenderPoint: Identifiable {
        var id: Date { timestamp }
        let timestamp: Date
        let yValue: Double
        let originalPoint: TimelinePoint
    }

    struct RenderSegment: Identifiable {
        let id: Int
        let kind: RenderSegmentKind
        let points: [ChartRenderPoint]

        var minY: Double {
            points.map(\.yValue).min() ?? 0.0
        }

        var maxY: Double {
            points.map(\.yValue).max() ?? 0.0
        }
    }

    struct GapBridgeSegment: Identifiable {
        let id: String
        let startPoint: ChartRenderPoint
        let endPoint: ChartRenderPoint

        var endpoints: [ChartRenderPoint] {
            [startPoint, endPoint]
        }
    }

    struct SeamlessRenderData {
        let continuousSegments: [RenderSegment]
        let isolatedPoints: [ChartRenderPoint]
        let gapBridges: [GapBridgeSegment]
        let yByTimestamp: [Date: Double]
    }

    /// 將完整時間軸轉換為無縫銜接的「靜止分色段＋墨綠活動連續段＋長空窗低調細實線」。
    static func buildSeamlessRenderData(
        from allPoints: [TimelinePoint],
        baselineRHR: Double = 60.0
    ) -> SeamlessRenderData {
        let sorted = allPoints.sorted { $0.timestamp < $1.timestamp }
        guard !sorted.isEmpty else {
            return SeamlessRenderData(
                continuousSegments: [],
                isolatedPoints: [],
                gapBridges: [],
                yByTimestamp: [:]
            )
        }

        // 1. 先推算每個點的原始高度（活動點依心率相對基準高度計算，缺心率則以相鄰有效高度內插）
        var rawYs: [Double?] = sorted.map { point in
            if point.state != .activeFiltered {
                return point.stressScore
            }
            if let hr = point.audit.heartRateBPM {
                let offset = max(0.0, hr - baselineRHR)
                return min(0.88, max(0.14, 0.14 + (offset / 65.0) * 0.72))
            }
            return nil
        }

        for idx in rawYs.indices where rawYs[idx] == nil {
            let prevIdx = (0..<idx).last { rawYs[$0] != nil }
            let nextIdx = ((idx + 1)..<rawYs.count).first { rawYs[$0] != nil }
            switch (prevIdx, nextIdx) {
            case let (p?, n?):
                let totalSpan = sorted[n].timestamp.timeIntervalSince(sorted[p].timestamp)
                let ratio = totalSpan > 0
                    ? sorted[idx].timestamp.timeIntervalSince(sorted[p].timestamp) / totalSpan
                    : 0.5
                let pVal = rawYs[p] ?? 0.28
                let nVal = rawYs[n] ?? 0.28
                rawYs[idx] = pVal + (nVal - pVal) * ratio
            case let (p?, nil):
                rawYs[idx] = rawYs[p]
            case let (nil, n?):
                rawYs[idx] = rawYs[n]
            case (nil, nil):
                rawYs[idx] = 0.28
            }
        }

        // 2. 對連續活動點套用輕度 EMA 平滑（alpha = 0.45）
        var finalYs: [Double] = Array(repeating: 0.28, count: sorted.count)
        var activityEMA: Double?
        for idx in sorted.indices {
            let raw = rawYs[idx] ?? 0.28
            if sorted[idx].state == .activeFiltered {
                let smoothed = activityEMA.map { 0.45 * raw + 0.55 * $0 } ?? raw
                activityEMA = smoothed
                finalYs[idx] = smoothed
            } else {
                activityEMA = nil
                finalYs[idx] = raw
            }
        }

        var yByTimestamp: [Date: Double] = [:]
        let renderPoints: [ChartRenderPoint] = sorted.indices.map { idx in
            let pt = sorted[idx]
            let y = finalYs[idx]
            yByTimestamp[pt.timestamp] = y
            return ChartRenderPoint(timestamp: pt.timestamp, yValue: y, originalPoint: pt)
        }

        // 3. 切分為連續渲染段（靜止 / 活動），狀態切換且間隔 <= 45 分鐘時以前一段末點作為起點錨點
        var segments: [RenderSegment] = []
        var gapBridges: [GapBridgeSegment] = []
        var currentKind: RenderSegmentKind = renderPoints[0].originalPoint.state == .activeFiltered ? .activity : .resting
        var currentPoints: [ChartRenderPoint] = [renderPoints[0]]
        var nextSegmentID = 0

        for idx in 1..<renderPoints.count {
            let prev = renderPoints[idx - 1]
            let curr = renderPoints[idx]
            let currKind: RenderSegmentKind = curr.originalPoint.state == .activeFiltered ? .activity : .resting
            let gap = curr.timestamp.timeIntervalSince(prev.timestamp)

            if gap > 2700.0 {
                segments.append(RenderSegment(id: nextSegmentID, kind: currentKind, points: currentPoints))
                nextSegmentID += 1
                gapBridges.append(
                    GapBridgeSegment(
                        id: "\(Int(prev.timestamp.timeIntervalSince1970))-\(Int(curr.timestamp.timeIntervalSince1970))",
                        startPoint: prev,
                        endPoint: curr
                    )
                )
                currentKind = currKind
                currentPoints = [curr]
            } else if currKind != currentKind {
                segments.append(RenderSegment(id: nextSegmentID, kind: currentKind, points: currentPoints))
                nextSegmentID += 1
                currentKind = currKind
                currentPoints = [prev, curr]
            } else {
                currentPoints.append(curr)
            }
        }

        if !currentPoints.isEmpty {
            segments.append(RenderSegment(id: nextSegmentID, kind: currentKind, points: currentPoints))
        }

        let continuous = segments.filter { $0.points.count >= 2 }
        let isolated = segments.filter { $0.points.count == 1 }.compactMap { $0.points.first }

        return SeamlessRenderData(
            continuousSegments: continuous,
            isolatedPoints: isolated,
            gapBridges: gapBridges,
            yByTimestamp: yByTimestamp
        )
    }

    /// 全域 Y 軸（0.0...1.0）色彩映射函式。
    static func globalStressColor(at y: Double) -> Color {
        let clamped = max(0.0, min(1.0, y))
        if clamped <= 0.43 {
            return vitalsBlue
        } else if clamped < 0.48 {
            let t = (clamped - 0.43) / 0.05
            return interpolateColor(from: vitalsBlueRGB, to: amberOrangeRGB, t: t)
        } else if clamped <= 0.72 {
            return amberOrange
        } else if clamped < 0.78 {
            let t = (clamped - 0.72) / 0.06
            return interpolateColor(from: amberOrangeRGB, to: heartRedRGB, t: t)
        } else {
            return heartRed
        }
    }

    /// 針對單一線段的 [minY, maxY] 範圍切出對應全域 Y 軸高度的精準漸層。
    static func stressLineStyle(forMinY minY: Double, maxY: Double) -> AnyShapeStyle {
        let span = maxY - minY
        if span < 0.005 {
            return AnyShapeStyle(globalStressColor(at: (minY + maxY) * 0.5))
        }

        let breakpoints = [0.43, 0.48, 0.72, 0.78]
        var ys: [Double] = [minY]
        for bp in breakpoints where bp > minY && bp < maxY {
            ys.append(bp)
        }
        ys.append(maxY)

        let stops = ys.map { y in
            let loc = max(0.0, min(1.0, (y - minY) / span))
            return Gradient.Stop(color: globalStressColor(at: y), location: loc)
        }

        return AnyShapeStyle(
            LinearGradient(
                stops: stops,
                startPoint: .bottom,
                endPoint: .top
            )
        )
    }

    static func stateColor(for state: StressState) -> Color {
        AppTheme.color(for: state)
    }

    private static func interpolateColor(
        from c1: (r: Double, g: Double, b: Double),
        to c2: (r: Double, g: Double, b: Double),
        t: Double
    ) -> Color {
        let clamped = max(0.0, min(1.0, t))
        return Color(
            red: c1.r + (c2.r - c1.r) * clamped,
            green: c1.g + (c2.g - c1.g) * clamped,
            blue: c1.b + (c2.b - c1.b) * clamped
        )
    }
}
