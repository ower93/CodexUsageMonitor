import SwiftUI

struct AnalyticsModelsView: View {
    let result: AnalyticsResult
    let language: AppLanguage
    let select: (String) -> Void
    @State private var selectedModel: String?
    @State private var metric: ActivityMetric = .value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var rows: [AnalyticsModel] {
        if metric == .value { return result.models }
        return result.models.sorted {
            $0.totals.tokens == $1.totals.tokens ? $0.id < $1.id : $0.totals.tokens > $1.totals.tokens
        }
    }

    var body: some View {
        let ordered = rows
        let total = metric.quantity(result.totals) ?? 0
        VStack(alignment: .leading, spacing: 15) {
            if ordered.isEmpty {
                ContentUnavailableView(language.text("No matching models", "没有匹配的模型"), systemImage: "cpu")
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(language.text("Model mix", "模型占比")).font(UsageDesign.font(18, language: language))
                        Text(language.text("Select a model to inspect its chats", "点选模型，查看相关聊天"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker(language.text("Compare by", "对比指标"), selection: $metric) {
                        Text(ActivityMetric.value.label(language)).tag(ActivityMetric.value)
                        Text("Tokens").tag(ActivityMetric.tokens)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 174)
                }.padding(.horizontal, 22)
                Table(ordered, selection: $selectedModel) {
                    TableColumn(language.text("Model", "模型")) { row in
                        let amount = metric.quantity(row.totals)
                        let share = amount.map { $0 / max(total, .leastNonzeroMagnitude) }
                        VStack(spacing: 7) {
                            HStack {
                                Text(row.id).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text(AnalyticsFormat.percent(total > 0 ? share : nil))
                                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                            ShareLine(share: share ?? 0, tint: metric.tint)
                        }.padding(.vertical, 9)
                    }.width(min: 165, ideal: 270)
                    TableColumn("Tokens") { Text(AnalyticsFormat.compactTokens($0.totals.tokens)).monospacedDigit() }.width(85)
                    TableColumn(language.text("Est. USD", "估算美元")) {
                        Text(ActivityMetric.value.formatted($0.totals)).monospacedDigit()
                    }.width(95)
                    TableColumn(language.text("Cached", "缓存占比")) { Text(AnalyticsFormat.percent($0.totals.cacheShare)) }.width(75)
                    TableColumn(language.text("Priced", "计价覆盖")) { Text(AnalyticsFormat.percent($0.totals.pricedShare)) }.width(70)
                }
                .onChange(of: selectedModel) { _, model in if let model { select(model) } }
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: metric)
                Text(language.text("Cache share uses valid input rows. Cost uses each record’s frozen rate.",
                                   "缓存占比仅统计分类有效的输入，费用按每条记录的冻结单价计算。"))
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 22).padding(.bottom, 12)
            }
        }
    }
}
