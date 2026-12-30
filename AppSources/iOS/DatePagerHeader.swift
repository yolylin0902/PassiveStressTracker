import SwiftUI
import UIKit

/// 仿 Apple 健康／睡眠頂部日期切換列，支援 `-13...0` 跨日切換與「回到今天」快捷鍵。
public struct DatePagerHeader: View {
    @Binding public var dayOffset: Int
    public let minOffset: Int

    public init(dayOffset: Binding<Int>, minOffset: Int = -13) {
        self._dayOffset = dayOffset
        self.minOffset = minOffset
    }

    private var targetDate: Date {
        let today = Calendar.current.startOfDay(for: Date())
        return Calendar.current.date(byAdding: .day, value: dayOffset, to: today) ?? today
    }

    private var formattedTitle: String {
        let md = targetDate.formatted(.dateTime.month(.defaultDigits).day(.defaultDigits))
        if dayOffset == 0 {
            return "今天 · \(md)"
        } else if dayOffset == -1 {
            return "昨天 · \(md)"
        } else {
            let weekday = targetDate.formatted(.dateTime.weekday(.abbreviated))
            return "\(md) \(weekday)"
        }
    }

    public var body: some View {
        HStack(spacing: 10) {
            Button {
                step(by: -1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 32, height: 32)
                    .background(AppTheme.cardSurface, in: Circle())
            }
            .disabled(dayOffset <= minOffset)
            .opacity(dayOffset <= minOffset ? 0.35 : 1.0)

            Spacer()

            VStack(spacing: 2) {
                Text(formattedTitle)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
            }

            if dayOffset < 0 {
                Button {
                    jumpToToday()
                } label: {
                    Text("回到今天")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(AppTheme.vitalsBlue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(AppTheme.vitalsBlue.opacity(0.16), in: Capsule())
                }
                .transition(.scale.combined(with: .opacity))
            }

            Spacer()

            Button {
                step(by: 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 32, height: 32)
                    .background(AppTheme.cardSurface, in: Circle())
            }
            .disabled(dayOffset >= 0)
            .opacity(dayOffset >= 0 ? 0.35 : 1.0)
        }
        .foregroundStyle(.white)
        .padding(.vertical, 4)
    }

    private func step(by delta: Int) {
        let next = min(0, max(minOffset, dayOffset + delta))
        guard next != dayOffset else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy(duration: 0.25)) {
            dayOffset = next
        }
    }

    private func jumpToToday() {
        guard dayOffset != 0 else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy(duration: 0.25)) {
            dayOffset = 0
        }
    }
}
