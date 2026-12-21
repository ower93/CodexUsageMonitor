import SwiftUI

/// This observer is scoped to the task card. Quota, cost, and panel geometry
/// do not subscribe to the live timer.
struct LiveRecentTasksCard: View {
    @ObservedObject var speed: LiveTokenSpeedStore
    let tasks: [RecentTask]
    let language: AppLanguage
    let tuning: GlassTuning
    let privacy: Bool
    let isDemo: Bool

    var body: some View {
        RecentTasksContent(snapshot: speed.snapshot, tasks: tasks, language: language,
                           tuning: tuning, privacy: privacy, isDemo: isDemo)
    }
}

struct RecentTasksContent: View {
    let snapshot: TokenSpeedSnapshot
    let tasks: [RecentTask]
    let language: AppLanguage
    let tuning: GlassTuning
    let privacy: Bool
    let isDemo: Bool
    var initiallyExpanded = false

    var recentChats: [RecentTask] {
        // A chat currently represented by a speed row should appear only once
        // in this card. It can return to the recent list after the row expires.
        var liveThreadIDs: Set<String> = []
        func collect(_ rows: [TokenSpeedRow]) {
            for row in rows {
                if let id = row.threadID { liveThreadIDs.insert(id) }
                collect(row.children)
            }
        }
        collect(snapshot.groups)
        return tasks.filter { !liveThreadIDs.contains($0.id) }
    }

    @State private var showHistory = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let recent = recentChats
        let active = snapshot.groups.lazy.filter { $0.status == .active }.count
        let presentation = TokenSpeedMenuPresentation(snapshot: snapshot, language: language, isDemo: isDemo)
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Label(language.recentTasks, systemImage: "waveform")
                            .font(UsageDesign.font(13.5, weight: .medium, language: language))
                            .accessibilityAddTraits(.isHeader)
                        if active > 0 {
                            Text("\(active)").font(UsageDesign.number(10.5))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(.mint.opacity(0.16), in: Capsule())
                                .accessibilityLabel(language.text(active == 1 ? "1 active chat" : "\(active) active chats", "\(active) 个活跃聊天"))
                                .accessibilityIdentifier("tokenSpeed.activeChats")
                        }
                    }
                    Text(language.text("Local output · 30s avg.", "本机输出 · 30 秒均速"))
                        .font(UsageDesign.font(11, language: language)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text(presentation.title)
                    .font(UsageDesign.number(20)).rolling(presentation.title)
                    .foregroundStyle(TokenSpeedFormat.outputRate(for: snapshot) == nil ? Color.secondary : Color.primary)
                    .lineLimit(1).minimumScaleFactor(0.72).help(presentation.tooltip)
                    .accessibilityLabel(presentation.accessibilityLabel)
                    .accessibilityIdentifier("tokenSpeed.summary")
            }
            if let note = TokenSpeedFormat.stateNote(snapshot, language: language), !note.isEmpty {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            if !snapshot.groups.isEmpty {
                Divider()
                ForEach(snapshot.groups) { group in
                    TokenSpeedDisclosure(row: group, language: language, privacy: privacy, isDemo: isDemo,
                                         depth: 0, initiallyExpanded: initiallyExpanded)
                }
            }
            if !recent.isEmpty {
                if snapshot.groups.isEmpty {
                    history(recent)
                } else {
                    DisclosureGroup(isExpanded: $showHistory) {
                        history(recent)
                    } label: {
                        Text(language.text("Recent chats", "最近聊天") + " · \(recent.count)")
                            .font(UsageDesign.font(11.5, language: language)).foregroundStyle(.secondary)
                    }
                }
            } else if snapshot.groups.isEmpty {
                Text(language.text("No recent chats", "暂无最近聊天")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .background(GlassCardBackground(tuning: tuning))
        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: showHistory)
    }

    private func history(_ recent: [RecentTask]) -> some View {
        VStack(spacing: 8) {
            ForEach(recent) { task in
                HStack(spacing: 8) {
                    Text(task.time).font(.caption).foregroundStyle(.secondary)
                    Text(privacy ? TokenSpeedFormat.privateTitle(task.id, language: language) : task.title)
                        .font(UsageDesign.font(12, language: language)).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(task.tokenText).font(UsageDesign.number(12)).fixedSize()
                        .help(language.threadTotalTokens)
                }
                .accessibilityElement(children: .combine)
            }
        }.padding(.vertical, 3)
    }
}

private struct TokenSpeedDisclosure: View {
    let row: TokenSpeedRow
    let language: AppLanguage
    let privacy: Bool
    let isDemo: Bool
    let depth: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: Bool

    init(row: TokenSpeedRow, language: AppLanguage, privacy: Bool, isDemo: Bool,
         depth: Int, initiallyExpanded: Bool = false) {
        self.row = row
        self.language = language
        self.privacy = privacy
        self.isDemo = isDemo
        self.depth = depth
        _expanded = State(initialValue: initiallyExpanded)
    }

    private var key: String {
        isDemo ? row.id : String(AnalyticsExport.privateChatName(row.id).dropFirst("Chat ".count))
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                TokenSpeedDetails(row: row, language: language, key: key)
                if !row.children.isEmpty {
                    Text(language.text("Subagents · included above", "子任务 · 已计入上方速率"))
                        .font(UsageDesign.font(10.5, language: language))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(row.children) { child in
                        TokenSpeedDisclosure(row: child, language: language, privacy: privacy,
                                             isDemo: isDemo, depth: depth + 1)
                    }
                    .padding(.leading, depth < 2 ? 7 : 0)
                }
            }
            .padding(.vertical, 5)
        } label: {
            rowLabel
                .accessibilityIdentifier("tokenSpeed.\(depth == 0 ? "root" : "child").\(key)")
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.23), value: expanded)
    }

    private var rowLabel: some View {
        let title = TokenSpeedFormat.title(for: row, privacy: privacy, language: language)
        let status = TokenSpeedFormat.rowStatus(row, language: language)
        let rate = row.rate?.outputTokensPerSecond
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(UsageDesign.font(12.5, weight: .medium, language: language))
                    .lineLimit(1)
                Text(status)
                    .font(UsageDesign.font(10.5, language: language))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 3)
            Text(TokenSpeedFormat.rateText(rate, language: language))
                .font(UsageDesign.number(12.5))
                .rolling(TokenSpeedFormat.rateText(rate, language: language))
                .foregroundStyle(rate == nil ? Color.secondary : Color.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(status), \(TokenSpeedFormat.spokenRate(rate, language: language))")
    }
}

private struct TokenSpeedDetails: View {
    let row: TokenSpeedRow
    let language: AppLanguage
    let key: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 4) {
                GridRow {
                    Color.clear.frame(height: 1).accessibilityHidden(true)
                    Text(language.text("30s token/s", "30 秒 token/s"))
                    Text(language.text("Turn totals", "本轮累计"))
                }
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
                metric("input", language.text("Input (uncached)", "输入（未缓存）"),
                       row.rate?.inputTokensPerSecond, row.turnTotals?.inputTokens)
                metric("cache", language.text("Cached input", "缓存输入"),
                       row.rate?.cachedInputTokensPerSecond, row.turnTotals?.cachedInputTokens)
                metric("output", language.text("Output", "输出"),
                       row.rate?.outputTokensPerSecond, row.turnTotals?.outputTokens)
            }
            .monospacedDigit()
            let updated = row.lastUpdated.map {
                $0.formatted(.dateTime.month(.abbreviated).day().hour().minute().second().locale(language.locale))
            } ?? "—"
            Text(language.text("Last observed event: \(updated)", "最近观察到的事件：\(updated)"))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .accessibilityIdentifier("tokenSpeed.detail.freshness.\(key)")
            if !row.children.isEmpty {
                Text(language.text("Group totals include subagents.", "本组累计含子任务。"))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(UsageDesign.font(10.5, language: language))
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
    }

    private func metric(_ id: String, _ title: String, _ rate: Double?, _ total: Int64?) -> some View {
        GridRow {
            Text(title).gridColumnAlignment(.leading)
            Text(TokenSpeedFormat.rateNumber(rate, language: language))
                .accessibilityLabel(title + " · " + TokenSpeedFormat.spokenRate(rate, language: language))
                .accessibilityIdentifier("tokenSpeed.detail.\(id).\(key)")
            Text(TokenSpeedFormat.totalsNumber(total, language: language))
                .accessibilityLabel(title + " · " + language.text("Turn total", "本轮累计") + ": "
                    + TokenSpeedFormat.totalsNumber(total, language: language))
                .accessibilityIdentifier("tokenSpeed.detail.\(id).total.\(key)")
        }
    }
}
