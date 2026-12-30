import SwiftUI
import StressCore

/// 全專案 Apple Health / Vitals 深色設計系統色票、卡片樣式與狀態對應輔助。
enum AppTheme {
    // MARK: - 畫布與卡片層級
    static let canvasBlack = Color.black
    static let cardSurface = Color(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0)
    static let secondaryLabel = Color(red: 0x8E / 255.0, green: 0x8E / 255.0, blue: 0x93 / 255.0)

    // MARK: - Vitals / 生理狀態強調色
    static let vitalsBlue = Color(red: 0x59 / 255.0, green: 0xB3 / 255.0, blue: 0xFF / 255.0)
    static let vitalsBandBlue = Color(red: 0x23 / 255.0, green: 0x5A / 255.0, blue: 0x94 / 255.0)
    static let sleepViolet = Color(red: 0x7D / 255.0, green: 0x7A / 255.0, blue: 0xFF / 255.0)
    static let heartRed = Color(red: 0xFF / 255.0, green: 0x37 / 255.0, blue: 0x5F / 255.0)
    static let amberOrange = Color(red: 0xFF / 255.0, green: 0x9F / 255.0, blue: 0x0A / 255.0)
    static let mindTeal = Color(red: 0x00 / 255.0, green: 0xE5 / 255.0, blue: 0xC4 / 255.0)
    /// 沉穩低彩度墨綠（#3D7A62），用於活動過濾曲線與分佈標示。
    static let activityGreen = Color(red: 0x3D / 255.0, green: 0x7A / 255.0, blue: 0x62 / 255.0)
    /// 系統提示綠（#30D158），用於複製成功等操作提示。
    static let successGreen = Color(red: 0x30 / 255.0, green: 0xD1 / 255.0, blue: 0x58 / 255.0)

    // MARK: - 睡眠四軌識別色
    static let sleepAwakeCoral = Color(red: 0xFF / 255.0, green: 0x5E / 255.0, blue: 0x3A / 255.0)
    static let sleepREMTeal = Color(red: 0x38 / 255.0, green: 0xD2 / 255.0, blue: 0xFF / 255.0)
    static let sleepCoreBlue = Color(red: 0x0A / 255.0, green: 0x84 / 255.0, blue: 0xFF / 255.0)
    static let sleepDeepIndigo = Color(red: 0x5E / 255.0, green: 0x5C / 255.0, blue: 0xE6 / 255.0)

    static var cardChevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.35))
    }

    // MARK: - 狀態對應樣式與文字

    static func color(for state: StressState) -> Color {
        switch state {
        case .calm: vitalsBlue
        case .elevated: amberOrange
        case .strained: heartRed
        case .activeFiltered: activityGreen
        }
    }

    static func label(for state: StressState) -> String {
        switch state {
        case .calm: "平穩"
        case .elevated: "微幅波動"
        case .strained: "緊繃"
        case .activeFiltered: "活動過濾"
        }
    }

    static func color(for level: ReadinessLevel) -> Color {
        switch level {
        case .optimal: mindTeal
        case .moderate: vitalsBlue
        case .compromised: amberOrange
        case .critical: heartRed
        }
    }

    static func ringColors(for level: ReadinessLevel) -> [Color] {
        switch level {
        case .optimal, .moderate:
            return [sleepViolet, vitalsBlue, mindTeal, sleepViolet]
        case .compromised:
            return [sleepViolet, mindTeal, amberOrange]
        case .critical:
            return [heartRed, Color(red: 1.0, green: 0.42, blue: 0.45), heartRed]
        }
    }

    static func title(for level: ReadinessLevel) -> String {
        switch level {
        case .optimal: "良好"
        case .moderate: "一般"
        case .compromised: "偏低"
        case .critical: "極低"
        }
    }

    static func dailyScoreColor(for score: Int) -> Color {
        switch score {
        case 75...100: vitalsBlue
        case 60...74: Color(red: 0xFF / 255.0, green: 0xC4 / 255.0, blue: 0x4D / 255.0)
        case 40...59: amberOrange
        default: heartRed
        }
    }

    static func energyColor(for hp: Double) -> Color {
        switch hp {
        case 80.0...: mindTeal
        case 40.0..<80.0: vitalsBlue
        case 20.0..<40.0: amberOrange
        default: heartRed
        }
    }

    static func stageColor(for stage: SleepStageKind) -> Color {
        switch stage {
        case .awake: sleepAwakeCoral
        case .rem: sleepREMTeal
        case .core: sleepCoreBlue
        case .deep: sleepDeepIndigo
        case .asleepUnspecified: sleepCoreBlue.opacity(0.6)
        }
    }
}

/// 共用標準卡片容器修飾器。
struct HealthCardModifier: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(AppTheme.cardSurface, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

extension View {
    func healthCardStyle(cornerRadius: CGFloat = 22) -> some View {
        modifier(HealthCardModifier(cornerRadius: cornerRadius))
    }
}

/// 共用時間與時長格式化輔助。
enum TimeFormatHelper {
    static func hhmm(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }

    static func hourLabel(_ date: Date) -> String {
        let hour = Calendar.current.component(.hour, from: date)
        return String(format: "%02d:00", hour)
    }

    static func durationCompact(hours: Double) -> String {
        let totalMinutes = max(0, Int((hours * 60.0).rounded()))
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        if h > 0 {
            return "\(h)小時\(m)分"
        }
        return "\(m)分"
    }

    static func durationSpaced(seconds: TimeInterval) -> String {
        let totalMinutes = max(0, Int((seconds / 60.0).rounded()))
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        if h > 0 {
            return "\(h) 小時 \(m) 分"
        }
        return "\(m) 分"
    }
}
