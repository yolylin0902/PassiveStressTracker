import SwiftUI
import Charts
import UIKit

/// 統一圖表長按查值與左右滑換日之間的手勢互斥狀態。
@MainActor
final class ChartScrubCoordinator {
    static let shared = ChartScrubCoordinator()
    var isScrubbing: Bool = false
    var lastScrubEndedAt: Date = .distantPast
    private init() {}
}

/// 統一四子頁（能量／睡眠／壓力／心率）的「0.22s 長按接續拖曳＋輕震動入場」UIKit 橋接手勢疊層。
struct ChartScrubOverlay: View {
    let proxy: ChartProxy
    @Binding var isScrubbing: Bool
    let onDateChanged: (Date) -> Void
    let onEnded: () -> Void

    var body: some View {
        GeometryReader { geo in
            LongPressScrubRepresentable(
                proxy: proxy,
                geoSize: geo.size,
                plotFrame: proxy.plotFrame.map { geo[$0] },
                isScrubbing: $isScrubbing,
                onDateChanged: onDateChanged,
                onEnded: onEnded
            )
        }
    }
}

private struct LongPressScrubRepresentable: UIViewRepresentable {
    let proxy: ChartProxy
    let geoSize: CGSize
    let plotFrame: CGRect?
    @Binding var isScrubbing: Bool
    let onDateChanged: (Date) -> Void
    let onEnded: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = false

        let recognizer = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        recognizer.minimumPressDuration = 0.22
        recognizer.allowableMovement = 10
        recognizer.cancelsTouchesInView = true
        recognizer.delegate = context.coordinator
        view.addGestureRecognizer(recognizer)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: LongPressScrubRepresentable

        init(_ parent: LongPressScrubRepresentable) {
            self.parent = parent
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        @MainActor
        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard let view = recognizer.view else { return }
            switch recognizer.state {
            case .began:
                ChartScrubCoordinator.shared.isScrubbing = true
                if !parent.isScrubbing {
                    parent.isScrubbing = true
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                emitDate(at: recognizer.location(in: view))

            case .changed:
                ChartScrubCoordinator.shared.isScrubbing = true
                emitDate(at: recognizer.location(in: view))

            case .ended, .cancelled, .failed:
                let wasScrubbing = parent.isScrubbing || ChartScrubCoordinator.shared.isScrubbing
                ChartScrubCoordinator.shared.isScrubbing = false
                if wasScrubbing {
                    ChartScrubCoordinator.shared.lastScrubEndedAt = Date()
                }
                parent.isScrubbing = false
                parent.onEnded()

            default:
                break
            }
        }

        private func emitDate(at location: CGPoint) {
            guard let frame = parent.plotFrame, frame.width > 0 else { return }
            let xInPlot = max(0, min(frame.width, location.x - frame.origin.x))
            guard let rawDate = parent.proxy.value(atX: xInPlot, as: Date.self) else { return }
            parent.onDateChanged(rawDate)
        }
    }
}

/// 統一細節頁的「左右滑換日」手勢修飾器（含長按查值互斥鎖與左緣返回保護，不阻擋外層垂直捲動）。
struct DaySwipePagingModifier: ViewModifier {
    @Binding var dayOffset: Int
    let minOffset: Int
    let isEnabled: Bool
    let onChanged: () -> Void

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    guard isEnabled else { return }
                    guard value.startLocation.x >= 28 else { return }
                    if ChartScrubCoordinator.shared.isScrubbing
                        || Date().timeIntervalSince(ChartScrubCoordinator.shared.lastScrubEndedAt) < 0.25 {
                        return
                    }
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dx) > 55, abs(dx) > abs(dy) * 1.5 else { return }
                    if dx > 55, dayOffset > minOffset {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.25)) {
                            onChanged()
                            dayOffset -= 1
                        }
                    } else if dx < -55, dayOffset < 0 {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.25)) {
                            onChanged()
                            dayOffset += 1
                        }
                    }
                }
        )
    }
}

extension View {
    func daySwipePaging(
        dayOffset: Binding<Int>,
        minOffset: Int = -13,
        isEnabled: Bool = true,
        onChanged: @escaping () -> Void = {}
    ) -> some View {
        modifier(DaySwipePagingModifier(dayOffset: dayOffset, minOffset: minOffset, isEnabled: isEnabled, onChanged: onChanged))
    }
}
