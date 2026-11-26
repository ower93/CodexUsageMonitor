import Testing
@testable import CodexUsageUI

struct TokenSpeedPresentationTests {
    @Test
    func menuUsesRecordedOutputAndCountsTheGroupOnce() {
        for language in AppLanguage.allCases {
            let menu = TokenSpeedMenuPresentation(snapshot: .demo, language: language, isDemo: true)
            #expect(menu.title == "24 token/s")
            #expect(menu.tooltip.contains("30"))
            #expect(menu.tooltip.contains(language.text("local records", "本机")))
            #expect(menu.tooltip.contains(language.text("Not live generation speed", "不是实时生成速度")))
            #expect(menu.accessibilityLabel.contains(language.text("24 tokens per second", "每秒 24 个 token")))
            #expect(menu.accessibilityLabel.contains(language.text("Demo data", "演示数据")))
        }
    }

    @Test
    func unavailableIdleAndWarmingUpDoNotShowZero() {
        let idle = TokenSpeedSnapshot(groups: [], phase: .idle, rate: nil, isPartial: false, needsTick: false)
        let warmingUp = TokenSpeedMenuPresentation(snapshot: .empty, language: .english)
        let unavailable = TokenSpeedMenuPresentation(snapshot: .unavailable, language: .english)
        let noRecords = TokenSpeedMenuPresentation(snapshot: idle, language: .english)
        for menu in [warmingUp, unavailable, noRecords] { #expect(menu.title == "— token/s") }
        #expect(warmingUp.accessibilityLabel.contains("Waiting for usage records"))
        #expect(unavailable.accessibilityLabel.contains("Usage records unavailable"))
        #expect(noRecords.accessibilityLabel.contains("No usage recorded"))
        let partialIdle = TokenSpeedSnapshot(groups: [], phase: .idle, rate: nil, isPartial: true, needsTick: false)
        let incomplete = TokenSpeedMenuPresentation(snapshot: partialIdle, language: .english)
        #expect(incomplete.title == "— token/s")
        #expect(incomplete.tooltip.contains("Partial data"))
        #expect(!incomplete.tooltip.contains("No usage recorded"))
    }

    @Test
    func showsNumericZeroOnlyFromKnownRateAndDoesNotRoundActivityToZero() {
        let zero = TokenSpeedSnapshot(groups: [], phase: .observing, rate: rate(0), isPartial: false, needsTick: true)
        let healthyIdle = TokenSpeedSnapshot(groups: [], phase: .idle,
            rate: .init(inputTokensPerSecond: 0, cachedInputTokensPerSecond: 0, outputTokensPerSecond: 0),
            isPartial: false, needsTick: false)
        #expect(TokenSpeedMenuPresentation(snapshot: zero, language: .english).title == "0 token/s")
        #expect(TokenSpeedMenuPresentation(snapshot: healthyIdle, language: .english).title == "0 token/s")
        #expect(TokenSpeedFormat.rateNumber(1.0 / 30, language: .english) == "<0.1")
        #expect(TokenSpeedFormat.rateNumber(1.26, language: .simplifiedChinese) == "1.3")
        #expect(TokenSpeedFormat.rateNumber(.infinity, language: .english) == "—")
        #expect(TokenSpeedFormat.rateNumber(-1, language: .english) == "—")
        #expect(TokenSpeedFormat.totalsNumber(nil, language: .english) == "—")
        #expect(TokenSpeedFormat.totalsNumber(0, language: .english) == "0")
    }

    @Test
    func staleTurnWithNoRecentRateUsesPlaceholderButPartialDataKeepsKnownRate() {
        let row = makeRow(id: "stale", threadID: "stale-chat", status: .stale)
        let stale = TokenSpeedSnapshot(groups: [row], phase: .observing, rate: nil, isPartial: true, needsTick: false)
        let partial = TokenSpeedSnapshot(groups: [row], phase: .observing, rate: rate(12.3), isPartial: true, needsTick: true)
        let staleMenu = TokenSpeedMenuPresentation(snapshot: stale, language: .english)
        let partialMenu = TokenSpeedMenuPresentation(snapshot: partial, language: .english)
        #expect(staleMenu.title == "— token/s")
        #expect(staleMenu.tooltip.contains("Turn status is stale"))
        #expect(partialMenu.title == "12.3 token/s *")
        #expect(partialMenu.accessibilityLabel.contains("Partial estimate"))
    }

    @Test
    func redactsBothThreadAndTurnOnlyTitles() {
        let withThread = makeRow(id: "turn", threadID: "private-thread")
        let withoutThread = makeRow(id: "orphan-turn", threadID: nil)
        #expect(TokenSpeedFormat.title(for: withThread, privacy: false, language: .english) == "Private title")
        #expect(TokenSpeedFormat.title(for: withThread, privacy: true, language: .english) == AnalyticsExport.privateChatName("private-thread"))
        #expect(TokenSpeedFormat.title(for: withoutThread, privacy: true, language: .english) == AnalyticsExport.privateChatName("orphan-turn"))
        #expect(TokenSpeedFormat.title(for: withoutThread, privacy: true, language: .simplifiedChinese).hasPrefix("聊天 "))
    }

    @Test @MainActor
    func liveGroupsAndDisclosedChildrenAreNotDuplicatedInRecentChats() {
        let child = makeRow(id: "child-turn", threadID: "child-chat")
        let finishedRoot = makeRow(id: "root-turn", threadID: "root-chat", status: .recent, children: [child])
        let tasks = ["other-chat", "root-chat", "child-chat", "another-chat"].map {
            RecentTask(id: $0, title: "Private title", time: "", tokenText: "—", progress: 0)
        }
        let live = TokenSpeedSnapshot(groups: [finishedRoot], phase: .observing, rate: nil, isPartial: true, needsTick: true)
        let content = RecentTasksContent(snapshot: live, tasks: tasks, language: .english, tuning: .final, privacy: true, isDemo: false)
        let expired = RecentTasksContent(snapshot: .empty, tasks: tasks, language: .english, tuning: .final, privacy: true, isDemo: false)
        #expect(content.recentChats.map(\.id) == ["other-chat", "another-chat"])
        #expect(expired.recentChats.map(\.id) == tasks.map(\.id))
    }

    private func rate(_ output: Double) -> TokenSpeedRate {
        TokenSpeedRate(inputTokensPerSecond: 3_000, cachedInputTokensPerSecond: 4_000, outputTokensPerSecond: output)
    }

    private func makeRow(id: String, threadID: String?, status: TokenSpeedStatus = .active,
                         children: [TokenSpeedRow] = []) -> TokenSpeedRow {
        TokenSpeedRow(id: id, threadID: threadID, title: "Private title", model: nil, status: status,
                      rate: nil, turnTotals: nil, children: children, lastUpdated: nil)
    }
}
