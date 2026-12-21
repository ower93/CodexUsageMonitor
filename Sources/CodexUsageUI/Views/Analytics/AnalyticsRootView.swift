import SwiftUI

public struct AnalyticsRootView: View {
    @ObservedObject private var usage: UsageStore
    @StateObject private var analytics: AnalyticsStore
    @AppStorage("display.privacyMode") private var privacy = true
    @State private var section: AnalyticsSection? = .overview
    @State private var selectedChat: String?
    @State private var exportError: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let refresh: () -> Void
    private var language: AppLanguage { usage.language }

    public init(store: UsageStore, refresh: @escaping () -> Void) {
        usage = store
        _analytics = StateObject(wrappedValue: AnalyticsStore(previewData: store.isDemo ? .demo() : nil))
        self.refresh = refresh
    }

    public var body: some View {
        NavigationSplitView {
            List(AnalyticsSection.allCases, selection: $section) { destination in
                Label(destination.title(language), systemImage: destination.symbol).tag(destination)
                    .accessibilityIdentifier("analytics.section.\(destination.rawValue)")
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 140, ideal: 180, max: 240)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 7) {
                    Label("Codex Usage", systemImage: "gauge.with.dots.needle.67percent")
                        .font(.system(size: 13, design: .rounded))
                    Text(usage.isDemo ? language.text("Demo · Synthetic data", "演示 · 虚构数据")
                         : language.text("Local data · USD estimates", "本机数据 · 美元估算"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        } detail: {
            VStack(spacing: 0) {
                if section != .health { filterBar }
                if let exportError {
                    Text(exportError).foregroundStyle(.red).padding(8)
                }
                if analytics.error != nil {
                    Label(language.text("Analytics could not refresh. Last loaded data is retained.", "分析数据刷新失败，保留上次读取的内容。"),
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange).padding(10)
                }
                switch section ?? .overview {
                case .overview:
                    AnalyticsOverviewView(analytics: analytics, language: language, privacy: privacy,
                        openChats: { id in selectedChat = id; section = .chats },
                        openModels: { section = .models })
                case .chats:
                    AnalyticsChatsView(analytics: analytics, language: language, privacy: privacy, selection: $selectedChat)
                case .models:
                    AnalyticsModelsView(result: analytics.focusedResult, language: language) { model in
                        let day = analytics.selectedDay
                        analytics.filter.model = model
                        analytics.selectedDay = day
                        selectedChat = nil
                        section = .chats
                    }
                case .health:
                    AnalyticsHealthView(usage: usage, analytics: analytics, privacy: privacy)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.21), value: section)
            .navigationTitle((section ?? .overview).title(language))
            .toolbar {
                ToolbarItemGroup {
                    Toggle(isOn: $privacy) { Image(systemName: privacy ? "eye.slash" : "eye") }
                        .help(language.text("Privacy mode: hide chat names", "隐私模式：隐藏聊天名称"))
                        .accessibilityLabel(language.text("Privacy mode", "隐私模式"))
                        .accessibilityIdentifier("analytics.privacy")
                        .toggleStyle(.button)
                    Button { refresh() } label: {
                        Image(systemName: "arrow.clockwise")
                            .rotationEffect(.degrees(!reduceMotion && usage.isRefreshing ? 360 : 0))
                            .animation(usage.isRefreshing ? .smooth(duration: 0.45) : nil, value: usage.isRefreshing)
                    }.disabled(usage.isRefreshing)
                        .help(language.refreshUsage).keyboardShortcut("r")
                        .accessibilityLabel(language.refreshUsage)
                        .accessibilityIdentifier("analytics.refresh")
                    Menu {
                        Button(language.text("Export filtered CSV…", "导出筛选后的 CSV…")) {
                            do { try AnalyticsExportPanel.saveCSV(analytics.focusedResult, data: analytics.data, privacy: privacy) }
                            catch { exportError = language.text("Export failed", "导出失败") }
                        }
                        Button(language.text("Export privacy-safe image…", "导出隐私保护图片…")) {
                            do { try AnalyticsExportPanel.saveImage(analytics.focusedResult, language: language) }
                            catch { exportError = language.text("Image export failed", "图片导出失败") }
                        }
                    } label: { Image(systemName: "square.and.arrow.up") }
                    .help(language.text("Export", "导出"))
                    .accessibilityLabel(language.text("Export", "导出"))
                }
            }
        }
        .font(UsageDesign.font(13, language: language))
        .fontWeight(.regular)
        .background(Color(nsColor: .windowBackgroundColor))
        .task { await analytics.reload() }
        .onChange(of: usage.costHealth.completedAt) { _, _ in Task { await analytics.reload() } }
    }

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    periodPicker.pickerStyle(.segmented).fixedSize()
                    periodPicker.pickerStyle(.menu).frame(width: 145)
                }
                Spacer(minLength: 0)
                if analytics.isLoading { ProgressView().controlSize(.small) }
                Picker(language.text("Model", "模型"), selection: $analytics.filter.model) {
                    Text(language.text("All models", "全部模型")).tag("")
                    if !analytics.filter.model.isEmpty, !analytics.modelChoices.contains(analytics.filter.model) {
                        Text(analytics.filter.model).tag(analytics.filter.model)
                    }
                    ForEach(analytics.modelChoices, id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(minWidth: 105, idealWidth: 145, maxWidth: 162)
                if usage.isDemo {
                    Text(language.text("Demo", "演示")).font(.caption).foregroundStyle(.blue)
                        .padding(.horizontal, 9).padding(.vertical, 4).background(.blue.opacity(0.09), in: Capsule())
                }
            }
            if analytics.filter.period == .custom {
                HStack {
                    TextField("YYYY-MM-DD", text: $analytics.filter.customStart)
                        .accessibilityLabel(language.text("From", "起始日期")).frame(width: 112)
                    Text("–")
                    TextField("YYYY-MM-DD", text: $analytics.filter.customEnd)
                        .accessibilityLabel(language.text("To", "结束日期")).frame(width: 112)
                    if !analytics.result.range.isValid { Text(language.text("Invalid dates", "日期范围无效")).foregroundStyle(.red) }
                }
            }
            if section == .chats || !analytics.filter.search.isEmpty || analytics.selectedDay != nil || analytics.filter.familyID != nil {
                HStack {
                    if section == .chats || !analytics.filter.search.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField(language.text("Search chats or IDs", "搜索聊天名称或编号"), text: $analytics.filter.search)
                                .textFieldStyle(.plain)
                            if !analytics.filter.search.isEmpty {
                                Button { analytics.filter.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).accessibilityLabel(language.text("Clear search", "清除搜索"))
                            }
                        }.padding(7).background(.quaternary.opacity(0.5), in: Capsule())
                    }
                    if let day = analytics.selectedDay {
                        Button { analytics.selectedDay = nil } label: { Label(day, systemImage: "xmark.circle.fill") }
                            .help(language.text("Clear selected day", "清除选中日期"))
                    }
                    if analytics.filter.familyID != nil {
                        Button(language.text("All families", "全部聊天组")) { analytics.filter.familyID = nil }
                    }
                }.controlSize(.small)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 14)
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: analytics.filter.period)
    }

    private var periodPicker: some View {
        Picker(language.text("Period", "期间"), selection: $analytics.filter.period) {
            ForEach(AnalyticsFilter.Period.allCases, id: \.self) { Text($0.title(language)).tag($0) }
        }
        .labelsHidden()
        .help(language.text("Weeks start Monday 00:00 · ", "周一 00:00 起算 · ") + TimeZone.current.identifier)
    }
}

private enum AnalyticsSection: String, CaseIterable, Identifiable {
    case overview, chats, models, health
    var id: String { rawValue }
    func title(_ language: AppLanguage) -> String {
        switch self {
        case .overview: language.text("Overview", "概览")
        case .chats: language.text("Chats", "聊天明细")
        case .models: language.text("Models", "模型")
        case .health: language.text("Data Health", "数据状态")
        }
    }
    var symbol: String {
        switch self {
        case .overview: "chart.bar.xaxis"
        case .chats: "bubble.left.and.bubble.right"
        case .models: "cpu"
        case .health: "checkmark.shield"
        }
    }
}
