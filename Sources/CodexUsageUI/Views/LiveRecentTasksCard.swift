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

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(language.recentTasks, systemImage: "list.bullet.rectangle")
                    .font(UsageDesign.font(15, weight: .bold, language: language))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 3)
                let active = snapshot.groups.filter { $0.status == .active }.count
                if active > 0 {
                    Text(language.text(active == 1 ? "1 active chat" : "\(active) active chats", "\(active) 个活跃聊天"))
                        .font(UsageDesign.font(10.5, language: language))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .accessibilityIdentifier("tokenSpeed.activeChats")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)
            .padding(.bottom, 9)

            VStack(alignment: .leading, spacing: 7) {
                speedSummary
                // Use the existing bounded panel scroll view, with no nested
                // scroller competing for wheel or keyboard input.
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(snapshot.groups) { group in
                        TokenSpeedDisclosure(row: group, language: language, privacy: privacy,
                                             isDemo: isDemo, depth: 0, initiallyExpanded: initiallyExpanded)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            let recent = recentChats
            if !recent.isEmpty || tasks.isEmpty {
                Divider().opacity(0.32).padding(.horizontal, 14)
                HStack {
                    Text(language.text("Recent chats", "最近聊天"))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if !recent.isEmpty { Text(language.threadTotalTokens) }
                }
                .font(UsageDesign.font(10.5, language: language))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, 8)
                if recent.isEmpty {
                    Text(language.text("No chat data returned", "暂无聊天数据"))
                        .font(UsageDesign.font(12, language: language))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                } else {
                    ForEach(Array(recent.enumerated()), id: \.element.id) { index, task in
                        RecentChatRow(task: task, language: language, privacy: privacy)
                        if index < recent.count - 1 {
                            Divider().opacity(0.30).padding(.horizontal, 14)
                        }
                    }
                }
            }
        }
        .background(GlassCardBackground(tuning: tuning))
    }

    private var speedSummary: some View {
        let rate = TokenSpeedFormat.outputRate(for: snapshot)
        let presentation = TokenSpeedMenuPresentation(snapshot: snapshot, language: language, isDemo: isDemo)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(language.text("Local output est. · 30s", "本机输出估算 · 30 秒"), systemImage: "waveform")
                    .font(UsageDesign.font(12, weight: .medium, language: language))
                Spacer(minLength: 3)
                Text(presentation.title)
                    .font(UsageDesign.font(15, weight: .medium, language: language))
                    .monospacedDigit()
                    .foregroundStyle(rate == nil ? Color.secondary : Color.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            let note = [isDemo ? language.text("Demo data", "演示数据") : nil,
                        TokenSpeedFormat.stateNote(snapshot, language: language)].compactMap { $0 }.joined(separator: " · ")
            if !note.isEmpty {
                Text(note)
                    .font(UsageDesign.font(10.5, language: language))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help(presentation.tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel)
        .accessibilityIdentifier("tokenSpeed.summary")
    }
}

private struct TokenSpeedDisclosure: View {
    let row: TokenSpeedRow
    let language: AppLanguage
    let privacy: Bool
    let isDemo: Bool
    let depth: Int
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
                .font(UsageDesign.font(12.5, language: language))
                .monospacedDigit()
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

private struct RecentChatRow: View {
    let task: RecentTask
    let language: AppLanguage
    let privacy: Bool

    var body: some View {
        VStack(spacing: 7) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(privacy ? TokenSpeedFormat.privateTitle(task.id, language: language) : task.title)
                        .font(UsageDesign.font(14, weight: .bold, language: language))
                        .lineLimit(1)
                    Text(task.time)
                        .font(UsageDesign.font(10.5, language: language))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(task.tokenText)
                    .font(UsageDesign.font(14.5, weight: .bold, language: language))
                    .foregroundStyle(UsageDesign.blue)
                    .monospacedDigit()
            }

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.secondary.opacity(0.10))
                    if task.progress > 0 {
                        Rectangle()
                            .fill(UsageDesign.blue.opacity(0.72))
                            .frame(width: proxy.size.width * task.progress)
                    }
                }
            }
            .frame(height: 2.5)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
