import Charts
import SwiftUI

enum ActivityMetric: Hashable {
    case value, tokens

    func label(_ language: AppLanguage) -> String {
        self == .value ? language.text("Est. USD", "估算费用") : "Tokens"
    }
    func quantity(_ totals: AnalyticsTotals) -> Double? {
        switch self {
        case .value: return totals.pricedTokens > 0 ? totals.usd : nil
        case .tokens: return Double(totals.tokens)
        }
    }
    func formatted(_ totals: AnalyticsTotals) -> String {
        switch self {
        case .value: return totals.pricedTokens > 0 ? AnalyticsFormat.money(totals.usd) : "—"
        case .tokens: return AnalyticsFormat.compactTokens(totals.tokens)
        }
    }
    var tint: Color { self == .value ? .blue : .teal }
}

/// Hover updates only this chart; clicking commits a filter for the other views.
struct ActivityChart: View {
    let days: ArraySlice<AnalyticsDay>
    let language: AppLanguage
    let metric: ActivityMetric
    @Binding var selected: String?
    @State private var hover: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ticks: [String] {
        let stride = max(1, Int(ceil(Double(days.count) / 6)))
        return days.enumerated().compactMap { i, day in i % stride == 0 ? day.id : nil }
    }

    var body: some View {
        let highlight = hover ?? selected
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                if let day = days.first(where: { $0.id == highlight }) {
                    Text(day.id)
                    Text("·").foregroundStyle(.tertiary)
                    Text(ActivityMetric.value.formatted(day.totals)).foregroundStyle(.blue)
                    Text("·").foregroundStyle(.tertiary)
                    Text(AnalyticsFormat.tokens(day.totals.tokens) + " tokens")
                } else {
                    Image(systemName: "cursorarrow.click")
                    Text(language.text("Select a day to explore its chats", "点选日期，查看当天的聊天与模型"))
                }
                Spacer()
                Text(language.text("\(days.count) recorded days", "\(days.count) 个有记录日"))
            }.font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            Chart(days) { day in
                if let value = metric.quantity(day.totals) {
                    BarMark(x: .value("Day", day.id), y: .value(metric.label(language), value),
                            width: .ratio(days.count < 4 ? 0.36 : 0.68))
                        .cornerRadius(days.count > 45 ? 2 : 5)
                        .foregroundStyle(LinearGradient(colors: [metric.tint, metric.tint.opacity(0.58)],
                                                       startPoint: .top, endPoint: .bottom))
                        .opacity(highlight == nil || day.id == highlight ? 1 : 0.37)
                        .accessibilityLabel(day.id)
                        .accessibilityValue(metric == .value ? AnalyticsFormat.money(day.totals.usd) :
                                                AnalyticsFormat.tokens(day.totals.tokens))
                }
            }
            .chartXScale(domain: days.map(\.id))
            .chartXAxis {
                AxisMarks(values: ticks) { value in
                    AxisValueLabel { if let day = value.as(String.self) { Text(String(day.suffix(5))) } }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { tick in
                    AxisGridLine(stroke: .init(lineWidth: 0.65, dash: [3, 4]))
                    AxisValueLabel {
                        if let number = tick.as(Double.self) {
                            Text((metric == .value ? "$" : "") + number.formatted(.number.notation(.compactName)))
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    if let anchor = proxy.plotFrame {
                        let plot = geometry[anchor]
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .frame(width: plot.width, height: plot.height)
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let point): hover = proxy.value(atX: point.x, as: String.self)
                                case .ended: hover = nil
                                }
                            }
                            .onTapGesture { point in
                                let id = proxy.value(atX: point.x, as: String.self)
                                selected = selected == id ? nil : id
                                hover = nil
                            }
                            .offset(x: plot.minX, y: plot.minY)
                            .accessibilityHidden(true)
                    }
                }
            }
            .overlay {
                if metric == .value, days.allSatisfy({ $0.totals.pricedTokens == 0 }) {
                    Text(language.text("No priced records. Switch to tokens.", "没有计价记录，请切换至 Tokens。"))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 178)
            .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: metric)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: highlight)
        }
    }
}
