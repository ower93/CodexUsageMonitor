import AppKit
import SwiftUI

public struct UsagePanelView: View {
    @ObservedObject var store: UsageStore
    @AppStorage("display.showUsageSummaryCard") private var storedShowUsageSummary = true
    @AppStorage("display.showRecentTasksCard") private var storedShowRecentTasks = true
    @AppStorage("display.showAPICostCard") private var storedShowAPICost = true
    @AppStorage("display.privacyMode") private var privacyMode = true
    @State private var isShowingSettings: Bool

    let tuning: GlassTuning
    private let preferencesEnabled: Bool
    private let onRefresh: (() -> Void)?
    private let onOpenAnalytics: (() -> Void)?
    private let onHeightChange: ((CGFloat) -> Void)?
    private let previewHeight: CGFloat?

    public init(
        store: UsageStore,
        tuning: GlassTuning,
        preferencesEnabled: Bool = true,
        settingsInitiallyPresented: Bool = false,
        onRefresh: (() -> Void)? = nil,
        onOpenAnalytics: (() -> Void)? = nil,
        previewHeight: CGFloat? = nil,
        onHeightChange: ((CGFloat) -> Void)? = nil
    ) {
        self.store = store
        self.tuning = tuning
        self.preferencesEnabled = preferencesEnabled
        self.onRefresh = onRefresh
        self.onOpenAnalytics = onOpenAnalytics
        self.onHeightChange = onHeightChange
        self.previewHeight = previewHeight
        _isShowingSettings = State(initialValue: settingsInitiallyPresented)
    }

    private var showUsageSummary: Bool {
        preferencesEnabled ? storedShowUsageSummary : true
    }

    private var showRecentTasks: Bool {
        preferencesEnabled ? storedShowRecentTasks : true
    }

    private var showAPICost: Bool {
        preferencesEnabled ? storedShowAPICost : true
    }

    private var preferredHeight: CGFloat {
        UsagePanelMetrics.preferredHeight(
            showUsageSummary: showUsageSummary,
            showRecentTasks: showRecentTasks,
            showAPICost: showAPICost
        )
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var measuredHeight: CGFloat = 0
    private var language: AppLanguage { store.language }
    private var displayedHeight: CGFloat {
        let estimate = isShowingSettings ? UsagePanelMetrics.settingsMinimumHeight : preferredHeight
        let natural = measuredHeight > 0 ? measuredHeight : estimate
        return min(store.panelMaximumHeight, max(135, previewHeight ?? natural))
    }

    public var body: some View {
        ScrollView(.vertical) {
            Group {
                if isShowingSettings {
                    UsageSettingsCard(
                        showUsageSummary: $storedShowUsageSummary, showRecentTasks: $storedShowRecentTasks,
                        showAPICost: $storedShowAPICost,
                        language: Binding(get: { language }, set: { store.setLanguage($0) }),
                        tuning: tuning, quotaSelection: $store.selectedQuotaID, quotaOptions: store.snapshot.periods,
                        close: { isShowingSettings = false }
                    )
                    .transition(reduceMotion ? .identity : .move(edge: .trailing).combined(with: .opacity))
                } else {
                    overview
                        .transition(reduceMotion ? .identity : .move(edge: .leading).combined(with: .opacity))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                if previewHeight == nil, height > 0 { measuredHeight = height }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .frame(width: UsagePanelMetrics.width, height: displayedHeight, alignment: .top)
        .background(BalancedPanelTint(tuning: tuning))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
            .strokeBorder(.white.opacity(0.27), lineWidth: 0.8).allowsHitTesting(false))
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: isShowingSettings)
        .onChange(of: displayedHeight, initial: true) { _, height in onHeightChange?(height) }
    }

    private var overview: some View {
        VStack(spacing: 10) {
            header.padding(.horizontal, 5).padding(.vertical, 5)
            if showUsageSummary {
                QuotaOverview(snapshot: store.snapshot, language: language, tuning: tuning,
                              animateEntry: preferencesEnabled)
                sourceWarnings([.limits, .account])
            }
            if showRecentTasks {
                LiveRecentTasksCard(speed: store.tokenSpeed, tasks: store.snapshot.recentTasks,
                                    language: language, tuning: tuning,
                                    privacy: privacyMode && (preferencesEnabled || !store.isDemo), isDemo: store.isDemo)
                sourceWarnings([.threads])
            }
            if showAPICost {
                APICostEstimateCard(estimate: store.snapshot.apiCostEstimate, language: language,
                                    tuning: tuning, issueCount: store.costHealth.issues.count)
                sourceWarnings([.cost])
            }
            footer
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "gauge.with.dots.needle.67percent")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.blue.gradient)
                .frame(width: 40, height: 40)
                .background(.blue.opacity(0.11), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 7) {
                    Text(language.appTitle)
                        .font(UsageDesign.font(18, weight: .medium, language: language))
                        .accessibilityAddTraits(.isHeader)
                    if store.snapshot.planLabel != "CODEX" {
                        Text(store.snapshot.planLabel)
                            .font(.system(size: 10, design: .rounded)).tracking(0.5)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.primary.opacity(0.07), in: Capsule())
                    }
                }
                HStack(spacing: 5) {
                    Circle().fill(store.isDemo ? .blue : (store.hasCurrentQuota ? .green : .orange))
                        .frame(width: 6, height: 6)
                    Text(store.statusText)
                        .font(UsageDesign.font(11.5, language: language))
                        .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                        .help(store.lastError ?? store.statusText)
                }
            }
            Spacer(minLength: 0)
            if #available(macOS 26, *) {
                GlassEffectContainer(spacing: 6) { actions }
            } else { actions }
        }
    }

    private var actions: some View {
        HStack(spacing: 7) {
            Button {
                if let onRefresh { onRefresh() } else { Task { await store.refresh() } }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(!reduceMotion && store.isRefreshing ? 360 : 0))
                    .animation(store.isRefreshing ? .smooth(duration: 0.48) : nil, value: store.isRefreshing)
                    .frame(width: 18, height: 18)
            }
            .panelButton().disabled(store.isRefreshing)
            .accessibilityLabel(language.refreshUsage).help(language.refreshUsage)
            .accessibilityHint(store.lastError ?? language.refreshFromAccountHint)
            .keyboardShortcut("r")
            Button { isShowingSettings = true } label: {
                Image(systemName: "gearshape").frame(width: 18, height: 18)
            }
            .panelButton().help(language.showSettings).accessibilityLabel(language.showSettings)
            .keyboardShortcut(",")
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if let onOpenAnalytics {
                Button(action: onOpenAnalytics) {
                    HStack(spacing: 5) {
                        Image(systemName: "chart.xyaxis.line")
                        Text(language.text("Analytics", "用量分析"))
                        Image(systemName: "arrow.up.right").font(.caption)
                    }
                    .padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.blue)
                .keyboardShortcut("a", modifiers: [.command, .shift])
            }
            Spacer(minLength: 0)
            if let count = store.snapshot.availableResets {
                Text(language.availableResets(count)).foregroundStyle(.secondary)
                Text("·").foregroundStyle(.tertiary)
            }
            Text(language.updatedAt(store.snapshot.updatedAt?.formatted(.dateTime.hour().minute().locale(language.locale)) ?? "—"))
                .foregroundStyle(.secondary).monospacedDigit()
        }
        .font(UsageDesign.font(11.5, language: language)).lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal, 8)
        .contextMenu {
            Button(language.quitApplication) { NSApp.terminate(nil) }
        }
    }

    /// Self-contained fixture for rendering and inspecting the card without
    /// reading any live sessions or preferences.
    public static func recentTasksPreview(language: AppLanguage, tuning: GlassTuning) -> some View {
        RecentTasksContent(snapshot: .demo, tasks: UsageSnapshot.preview(language: language).recentTasks,
                           language: language, tuning: tuning, privacy: false, isDemo: true,
                           initiallyExpanded: true)
    }

    private func sourceWarnings(_ sources: [UsageSource]) -> some View {
        ForEach(sources, id: \.self) { source in
            if let health = store.sourceHealth[source], health.state == .stale || health.state == .unavailable {
                HStack {
                    Label(source.title(store.language) + " · " + health.title(store.language), systemImage: "exclamationmark.circle")
                    Spacer()
                    if let last = health.lastSuccess { Text(last.formatted(date: .omitted, time: .shortened)) }
                }
                .font(UsageDesign.font(10, language: store.language))
                .foregroundStyle(.orange)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct APICostEstimateCard: View {
    let estimate: APICostEstimateSnapshot?
    let language: AppLanguage
    let tuning: GlassTuning
    var issueCount: Int = 0

    private var currentWeekValue: String {
        guard let estimate, estimate.currentWeekHasPricedUsage else { return "—" }
        return Self.currency(estimate.currentWeekUSD)
    }

    private var lifetimeValue: String {
        guard let estimate, estimate.hasPricedUsage else { return "—" }
        return Self.currency(estimate.lifetimeUSD)
    }

    var body: some View {
        VStack(spacing: 9) {
            HStack {
                Label(language.text("API cost estimate", "API 费用估算"), systemImage: "dollarsign.circle")
                    .font(UsageDesign.font(13.5, weight: .medium, language: language))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(estimate.map { language.pricedCoverage($0.coveragePercent) } ?? "—")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                amount(currentWeekValue, label: language.metricCurrentWeek, leading: true)
                    .help(language.currentWeekCostHint)
                Spacer(minLength: 8)
                amount(lifetimeValue, label: language.lifetimeCost, leading: false)
            }
            if issueCount > 0 {
                Label(language.text("\(issueCount) issues · See Data Health", "\(issueCount) 项异常 · 查看数据状态"),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .background(GlassCardBackground(tuning: tuning))
        .help(language.standardAPIRates + " · " + language.costDisclaimer)
        .accessibilityHint(language.costDisclaimer)
    }

    private func amount(_ value: String, label: String, leading: Bool) -> some View {
        VStack(alignment: leading ? .leading : .trailing, spacing: 2) {
            Text(value).font(UsageDesign.number(22)).rolling(value)
                .foregroundStyle(leading ? Color.blue : Color.primary)
            Text(label).font(UsageDesign.font(11, language: language)).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
    }

    private static func currency(_ value: Double) -> String {
        if value >= 1_000_000 {
            return String(format: "$%.2fM", value / 1_000_000)
        }
        if value >= 1_000 {
            return String(format: "$%.2fK", value / 1_000)
        }
        return String(format: "$%.2f", value)
    }
}
