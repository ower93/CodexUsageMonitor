import SwiftUI

struct AnalyticsOverviewView: View {
    @ObservedObject var analytics: AnalyticsStore
    let language: AppLanguage
    let privacy: Bool
    let openChats: (String?) -> Void
    let openModels: () -> Void
    @State private var metric = ActivityMetric.value
    @State private var showsDays = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let result = analytics.result
        let focused = analytics.focusedResult
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if result.records.isEmpty {
                    ContentUnavailableView(language.text("No local records", "暂无本机记录"), systemImage: "chart.bar.xaxis",
                        description: Text(language.text("Try a different date range or check Data Health.", "请尝试其他日期区间，或检查数据状态。")))
                        .frame(minHeight: 300)
                } else {
                    VStack(spacing: 18) {
                        header(focused)
                        ActivityChart(days: result.days.suffix(90), language: language, metric: metric, selected: $analytics.selectedDay)
                        if let comparison = result.comparison, analytics.selectedDay == nil {
                            comparisonLine(comparison)
                        }
                    }
                    .analyticsSurface()
                    HStack(alignment: .top, spacing: 16) {
                        rankings(focused, chats: true)
                        rankings(focused, chats: false)
                    }
                    DisclosureGroup(isExpanded: $showsDays) {
                        if showsDays { dailyRows(result) }
                    } label: {
                        Text(language.text("Daily breakdown", "每日明细")).font(UsageDesign.font(14, language: language))
                    }.padding(.horizontal, 4)
                }
                Text(language.text("API estimates from local records, not a bill. Up to 90 recorded days shown; totals use the full range. Missing days aren’t zero.",
                                   "本机记录按 API 价格估算，并非账单。图表最多显示 90 个有记录日，汇总按所选范围计算。缺失日期不代表零用量。"))
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
            .padding(.horizontal, 22).padding(.bottom, 24).padding(.top, 4)
            .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: showsDays)
        }
    }

    private func header(_ result: AnalyticsResult) -> some View {
        let totals = result.totals
        let other = metric == .value ? ActivityMetric.tokens : .value
        let big = metric.formatted(totals)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(metric == .value ? language.text("Estimated API cost", "API 费用估算") :
                                            language.text("Recorded tokens", "已记录 Tokens"))
                        .foregroundStyle(.secondary)
                    Text(big).font(UsageDesign.number(39)).rolling(big)
                        .lineLimit(1).minimumScaleFactor(0.65)
                }
                Spacer()
                Picker(language.text("Metric", "指标"), selection: $metric) {
                    Text(ActivityMetric.value.label(language)).tag(ActivityMetric.value)
                    Text("Tokens").tag(ActivityMetric.tokens)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 171)
            }
            HStack(spacing: 20) {
                stat(other.label(language), other.formatted(totals))
                stat(language.text("Cached input", "输入缓存率"), AnalyticsFormat.percent(totals.cacheShare))
                    .help(language.text("Valid input rows only", "仅统计分类有效的输入"))
                stat(language.text("Priced", "计价覆盖"), AnalyticsFormat.percent(totals.pricedShare))
            }
            Divider()
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            Text(value).font(UsageDesign.number(14)).rolling(value)
        }.accessibilityElement(children: .combine)
    }

    private func comparisonLine(_ c: AnalyticsComparison) -> some View {
        HStack {
            Image(systemName: "calendar")
            Text(language.text("First \(c.completedDays) full days · this / last week", "前 \(c.completedDays) 个完整日 · 本周 / 上周"))
                .foregroundStyle(.secondary)
            Spacer()
            Text(metric.formatted(c.current) + "  /  " + metric.formatted(c.previous)).monospacedDigit()
        }
        .font(.callout)
        .help(language.text("Today excluded. Coverage may differ.", "不含今天，两期的记录覆盖可能不同。"))
    }

    private struct Rank: Identifiable {
        let id: String
        let name: String
        let totals: AnalyticsTotals
    }

    private func rankings(_ result: AnalyticsResult, chats: Bool) -> some View {
        let items = chats ? result.chats.map {
            Rank(id: $0.id, name: privacy ? AnalyticsExport.privateChatName($0.id) : $0.title, totals: $0.totals)
        } : result.models.map { Rank(id: $0.id, name: $0.id, totals: $0.totals) }
        let ordered = items.sorted {
            let a = metric.quantity($0.totals) ?? -1, b = metric.quantity($1.totals) ?? -1
            return a != b ? a > b : $0.id < $1.id
        }
        let total = metric.quantity(result.totals) ?? 0
        let title = chats ? language.text("Top chats", "主要聊天") : language.text("Models", "模型分布")
        return VStack(spacing: 15) {
            HStack {
                Text(title).font(UsageDesign.font(15, weight: .medium, language: language))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(language.text("See all", "查看全部")) {
                    if chats { openChats(nil) } else { openModels() }
                }.buttonStyle(.link).font(.callout).accessibilityLabel(title + " · " + language.text("See all", "查看全部"))
            }
            ForEach(ordered.prefix(3)) { item in
                let value = metric.quantity(item.totals)
                let share = total > 0 ? (value ?? 0) / total : 0
                Button {
                    if chats {
                        openChats(item.id)
                    } else {
                        let day = analytics.selectedDay
                        analytics.filter.model = item.id
                        analytics.selectedDay = day
                        openChats(nil)
                    }
                } label: {
                    VStack(spacing: 7) {
                        HStack(spacing: 8) {
                            Text(item.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Text(metric.formatted(item.totals)).monospacedDigit().fixedSize()
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        }
                        ShareLine(share: share, tint: chats ? .blue : .teal)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(item.name + " · " + AnalyticsFormat.percent(value != nil && total > 0 ? share : nil))
                .accessibilityHint(language.text("View chat details", "查看聊天明细"))
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 156, alignment: .topLeading)
        .analyticsSurface()
    }

    private func dailyRows(_ result: AnalyticsResult) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 10) {
            GridRow {
                Text(language.text("Recorded day", "记录日期"))
                Text("Tokens")
                Text(ActivityMetric.value.label(language))
                Text(language.text("Priced", "计价覆盖"))
            }.foregroundStyle(.secondary)
            ForEach(result.days.suffix(90).reversed()) { day in
                GridRow {
                    Button(day.id) { analytics.selectedDay = day.id; openChats(nil) }.buttonStyle(.link)
                    Text(AnalyticsFormat.tokens(day.totals.tokens))
                    Text(ActivityMetric.value.formatted(day.totals))
                    Text(AnalyticsFormat.percent(day.totals.pricedShare))
                }
            }
        }.monospacedDigit().padding(14).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ShareLine: View {
    let share: Double
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(.primary.opacity(0.07))
                .overlay(alignment: .leading) {
                    Capsule().fill(tint.gradient).frame(width: proxy.size.width * max(0, min(1, share)))
                        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: share)
                }
        }
        .frame(height: 5).accessibilityHidden(true)
    }
}

extension View {
    func analyticsSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return self.padding(20)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.68), in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.065), lineWidth: 0.8))
    }
}
