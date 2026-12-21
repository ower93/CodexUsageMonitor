import SwiftUI

struct QuotaOverview: View {
    let snapshot: UsageSnapshot
    let language: AppLanguage
    let tuning: GlassTuning
    let animateEntry: Bool

    var body: some View {
        VStack(spacing: 12) {
            if snapshot.periods.isEmpty {
                Label(language.text("Quota unavailable", "暂无额度数据"), systemImage: "questionmark.circle")
                    .foregroundStyle(.secondary).padding(20)
            } else {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: min(2, snapshot.periods.count))
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(Array(snapshot.periods.enumerated()), id: \.element.id) { index, period in
                        QuotaDial(period: period, language: language, alternate: !index.isMultiple(of: 2),
                                  animateEntry: animateEntry)
                    }
                }
            }
            if !snapshot.metrics.isEmpty {
                Divider()
                HStack(spacing: 0) {
                    ForEach(snapshot.metrics) { metric in
                        VStack(spacing: 3) {
                            Text(metric.value).font(UsageDesign.number(17)).rolling(metric.value)
                            Text(metric.label).font(UsageDesign.font(11, language: language)).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                    }
                }
                .help(language.text("Token counts", "Token 数量"))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 15)
        .background(GlassCardBackground(tuning: tuning))
    }
}

private struct QuotaDial: View {
    let period: UsagePeriod
    let language: AppLanguage
    let alternate: Bool
    let animateEntry: Bool
    @State private var entered = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var fraction: CGFloat { CGFloat(max(0, min(100, period.remainingPercent))) / 100 }
    private var palette: [Color] {
        if fraction <= 0.1 { return [.orange, .red] }
        return alternate ? [Color(red: 0, green: 0.55, blue: 0.62), .mint]
                         : [Color(red: 0.22, green: 0.31, blue: 0.97), .cyan]
    }
    private var reset: String {
        let parts = period.resetText.components(separatedBy: " (")
        if hovering, parts.count == 2, parts[1].hasSuffix(")") { return String(parts[1].dropLast()) }
        let short = parts.first ?? period.resetText
        guard language == .simplifiedChinese, short.hasPrefix("重置 ") else { return short }
        return String(short.dropFirst(3)) + "重置"
    }
    var body: some View {
        let visible = entered || reduceMotion || !animateEntry
        VStack(spacing: 3) {
            Text(period.title)
                .font(UsageDesign.font(13.5, weight: .medium, language: language))
                .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.84)
            ZStack {
                let stroke = StrokeStyle(lineWidth: 9, lineCap: .round)
                Circle().trim(from: 0, to: 0.75)
                    .stroke(Color.primary.opacity(contrast == .increased ? 0.22 : 0.075), style: stroke)
                    .rotationEffect(.degrees(135))
                if fraction > 0 {
                    Circle().trim(from: 0, to: visible ? fraction * 0.75 : 0)
                        .stroke(AngularGradient(colors: palette, center: .center,
                                                startAngle: .zero, endAngle: .degrees(270)), style: stroke)
                        .rotationEffect(.degrees(135))
                        .animation(reduceMotion ? nil : .smooth(duration: 0.52), value: fraction)
                }
                VStack(spacing: 1) {
                    Text("\(period.remainingPercent)%")
                        .font(UsageDesign.number(30)).rolling("\(period.remainingPercent)")
                    Text(language.remaining)
                        .font(UsageDesign.font(11, language: language)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 110, height: 110).padding(.top, 8).padding(.bottom, -13)
            .scaleEffect(hovering && !reduceMotion ? 1.025 : 1)
            Text(reset).font(UsageDesign.font(11, language: language))
                .foregroundStyle(hovering ? .primary : .secondary).lineLimit(1).minimumScaleFactor(0.8)
                .contentTransition(.opacity)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: hovering)
        .help(period.resetText)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(period.title)
        .accessibilityValue("\(language.remaining) \(period.remainingPercent)%, \(period.resetText)")
        .accessibilityIdentifier("quota.\(period.id)")
        .onAppear {
            guard !entered, animateEntry, !reduceMotion else { return }
            withAnimation(.smooth(duration: 0.56).delay(alternate ? 0.06 : 0)) { entered = true }
        }
    }
}
