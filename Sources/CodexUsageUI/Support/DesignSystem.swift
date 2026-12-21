import AppKit
import SwiftUI

public enum UsagePanelMetrics {
    public static let width: CGFloat = 392
    public static let height: CGFloat = 634
    public static let settingsMinimumHeight: CGFloat = 470

    public static func preferredHeight(showUsageSummary: Bool, showRecentTasks: Bool, showAPICost: Bool) -> CGFloat {
        // Initial estimate only. The content reports its natural height after layout.
        122 + (showUsageSummary ? 245 : 0) + (showRecentTasks ? 162 : 0) + (showAPICost ? 105 : 0)
    }
}

enum UsageDesign {
    static let blue = Color.blue
    static let green = Color.green
    private static let hasYaHei = NSFont(name: "MicrosoftYaHei", size: 13) != nil

    static func font(_ size: CGFloat, weight: Font.Weight = .regular, language: AppLanguage = .simplifiedChinese) -> Font {
        if language == .english { return .system(size: size, design: .rounded) }
        if hasYaHei { return .custom("MicrosoftYaHei", size: size) }
        return .system(size: size, weight: weight)
    }

    static func number(_ size: CGFloat) -> Font {
        .system(size: size, design: .rounded).monospacedDigit()
    }
}

extension View {
    func rolling(_ value: String) -> some View {
        modifier(RollingValue(value: value))
    }

    @ViewBuilder func panelButton() -> some View {
        if #available(macOS 26, *) {
            self.foregroundStyle(.primary).buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
        } else {
            self.buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.large)
        }
    }
}

private struct RollingValue: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: String
    func body(content: Content) -> some View {
        content.contentTransition(reduceMotion ? .identity : .numericText())
            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: value)
    }
}

/// The panel owns the single behind-window blur. Interior surfaces only blend
/// color and a hairline, avoiding separate backdrop filters for every card.
struct GlassCardBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let tuning: GlassTuning

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let dark = scheme == .dark
        shape.fill(.white.opacity(tuning.cardWhiteLayerPercent / 100 * (dark ? 0.17 : 1)))
            .overlay(shape.strokeBorder(
                contrast == .increased ? Color.primary.opacity(0.5) :
                    Color.white.opacity(tuning.cardBorderPercent / 100 * (dark ? 0.09 : 0.56)),
                lineWidth: contrast == .increased ? 1 : 0.7))
    }
}

struct BalancedPanelTint: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    let tuning: GlassTuning

    var body: some View {
        let dark = scheme == .dark
        let solid = opaque || contrast == .increased
        ZStack {
            (dark ? Color(white: 0.09) : Color(white: 0.965))
                .opacity(solid ? 1 : min(1, tuning.panelTintPercent / 100 + (dark ? 0.32 : 0.23)))
            if !solid {
                LinearGradient(colors: [.blue.opacity(0.105), .clear, .mint.opacity(0.045)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .opacity(tuning.panelGradientPercent / 100)
            }
        }
    }
}
