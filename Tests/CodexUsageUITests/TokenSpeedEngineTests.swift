import Foundation
import Testing
@testable import CodexUsageUI

struct TokenSpeedEngineTests {
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func startupBaselinesAreNotConsumptionAndReplayDoesNotSpike() throws {
        var engine = TokenSpeedEngine(startedAt: time(0))
        engine.ingest(start("root", at: -90), sessionID: "chat", mode: .baseline)
        engine.ingest(usage("root", at: -1, response: "old", output: 9_000, total: 9_000), mode: .baseline)
        let baseline = engine.snapshot(at: time(1))
        #expect(baseline.rate == nil)
        #expect(baseline.isPartial)
        #expect(baseline.groups.first?.turnTotals?.outputTokens == 9_000)
        let fresh = usage("root", at: 4, response: "new", output: 60, total: 9_060)
        engine.ingest(fresh, mode: .live)
        engine.ingest(fresh, mode: .live)
        engine.ingest(usage("root", at: -1, response: "old", output: 9_000, total: 9_000), mode: .live)
        engine.ingest(record(at: 5, kind: .legacy), mode: .live)
        let live = engine.snapshot(at: time(5))
        #expect(live.rate?.outputTokensPerSecond == 2)
        #expect(live.groups.count == 1)
        #expect(engine.acceptedUsageEvents == 1)
        #expect(engine.duplicateUsageEvents == 2)
        #expect(engine.windowOutputTokens(at: time(5)) == 60)
        #expect(live.groups.first?.turnTotals?.outputTokens == 9_060)
        // Restart/stream replacement establishes a new cursor, not a backlog.
        var resumed = TokenSpeedEngine(startedAt: time(6))
        resumed.ingest(fresh, mode: .baseline)
        #expect(resumed.snapshot(at: time(7)).rate == nil)
    }

    @Test func windowUsesRecordTimeNotReadTimeAndAgesToRecordedZero() {
        var engine = TokenSpeedEngine(startedAt: time(0))
        engine.ingest(start("root", at: 0), mode: .live)
        engine.ingest(usage("root", at: 5, response: "late", output: 90), mode: .live)
        let almostExpired = engine.snapshot(at: time(34.9))
        #expect(almostExpired.rate?.outputTokensPerSecond == 3)
        #expect(almostExpired.rate?.inputTokensPerSecond == 1)
        #expect(almostExpired.rate?.cachedInputTokensPerSecond == 2)
        #expect(engine.snapshot(at: time(35)).rate?.outputTokensPerSecond == 0)
        let late = usage("root", at: 8, response: "late-later", output: 30, total: 120)
        engine.ingest(late, mode: .live)
        #expect(engine.snapshot(at: time(39)).rate?.outputTokensPerSecond == 0)
        let gap = engine.snapshot(at: time(40), sourcePartial: true)
        #expect(gap.rate == nil)
        #expect(gap.isPartial)
        #expect(engine.snapshot(at: time(41), sourceAvailable: false) == .unavailable)
        #expect(engine.snapshot(at: time(42)).rate == nil)
    }

    @Test func sourceUnavailableLegacyAndUnknownDoNotInventRates() throws {
        var engine = TokenSpeedEngine(startedAt: time(0))
        engine.ingest(start("legacy", at: 1, thread: "legacy-chat"), mode: .live)
        engine.ingest(record(at: 35, thread: "legacy-chat", kind: .legacy), mode: .live)
        engine.ingest(start("wait", at: 32, thread: "waiting"), mode: .live)
        let observing = engine.snapshot(at: time(38))
        #expect(observing.phase == .observing)
        #expect(observing.rate == nil)
        #expect(observing.isPartial)
        #expect(observing.groups.map(\.id).sorted() == ["legacy-chat", "waiting"])
        let stale = engine.snapshot(at: time(350))
        #expect(stale.groups.allSatisfy { $0.status == .stale && $0.rate == nil })
        #expect(!stale.needsTick)
        let idle = engine.snapshot(at: time(1_000))
        #expect(idle.phase == .idle)
        #expect(idle.rate?.outputTokensPerSecond == 0)
        #expect(engine.snapshot(at: time(1_001), sourcePartial: true).rate == nil)
    }

    @Test func slightlyFutureAppendDefersOnlyTheNewSampleAndFarFutureCannotKeepTicking() {
        var engine = TokenSpeedEngine(startedAt: time(0))
        engine.ingest(usage("root", at: 28, response: "already-recorded", output: 30), mode: .live)
        engine.ingest(usage("root", at: 31.1, response: "raced-read", output: 60, total: 90), mode: .live)
        let beforeAppend = engine.snapshot(at: time(31))
        #expect(beforeAppend.rate?.outputTokensPerSecond == 1)
        #expect(beforeAppend.needsTick)
        #expect(engine.windowOutputTokens(at: time(31)) == 30)
        #expect(engine.snapshot(at: time(31.2)).rate?.outputTokensPerSecond == 3)

        var tooFar = TokenSpeedEngine(startedAt: time(0))
        tooFar.ingest(usage("future", at: 300, response: "clock-skewed", output: 3_000), mode: .live)
        let idle = tooFar.snapshot(at: time(31))
        #expect(idle.groups.isEmpty)
        #expect(idle.rate?.outputTokensPerSecond == 0)
        #expect(!idle.needsTick)
        #expect(tooFar.snapshot(at: time(300)).rate?.outputTokensPerSecond == 0)
    }

    @Test func clockRollbackEstablishesANewBaselineWithoutForgettingReplayIDs() {
        var engine = TokenSpeedEngine(startedAt: time(100))
        let before = usage("first", at: 101, response: "before-rollback", output: 60)
        engine.ingest(before, mode: .live)
        #expect(engine.snapshot(at: time(102)).rate?.outputTokensPerSecond == 2)
        let rewound = engine.snapshot(at: time(30))
        #expect(rewound.phase == .warmingUp)
        #expect(rewound.rate == nil)
        engine.ingest(before, mode: .live)
        engine.ingest(usage("new", at: 31, response: "after-rollback", output: 90), mode: .live)
        #expect(engine.snapshot(at: time(32)).rate?.outputTokensPerSecond == 3)
        #expect(engine.duplicateUsageEvents == 1)
        #expect(!engine.snapshot(at: time(350)).needsTick)
    }

    @Test func parentsAggregateTheirChildrenExactlyOnceAcrossConcurrentRoots() throws {
        var engine = TokenSpeedEngine(startedAt: time(0))
        engine.updateTitles(["chat": " Original   name "])
        engine.updateTitles(["chat": " Portfolio   review ", "other": "Other"])
        engine.updateTitles(["unused": "Incremental title delta"])
        engine.ingest(start("root", at: 1), mode: .live)
        engine.ingest(start("otherRoot", at: 2, thread: "other"), mode: .live)
        engine.ingest(start("agent", at: 3, thread: "child", root: "root"), mode: .live)
        engine.ingest(start("deepAgent", at: 4, thread: "deep", root: "root"), mode: .live)
        engine.ingest(record(at: 3, thread: "child", kind: .metadata(parentThreadID: "chat", agentName: "Researcher")), mode: .live)
        engine.ingest(record(at: 4, thread: "deep", kind: .metadata(parentThreadID: "child", agentName: "Reader")), mode: .live)
        engine.ingest(usage("root", at: 21, response: "p", output: 90), mode: .live)
        engine.ingest(usage("agent", at: 22, thread: "child", root: "root", response: "c", output: 60), mode: .live)
        engine.ingest(usage("deepAgent", at: 23, thread: "deep", root: "root", response: "g", output: 30), mode: .live)
        engine.ingest(usage("otherRoot", at: 24, thread: "other", response: "o", output: 120), mode: .live)
        let snapshot = engine.snapshot(at: time(34))
        let root = try #require(snapshot.groups.first { $0.id == "chat" })
        #expect(root.title == "Portfolio review")
        #expect(root.rate?.outputTokensPerSecond == 6)
        #expect(root.turnTotals?.outputTokens == 180)
        #expect(Set(root.children.map(\.title)) == ["Researcher", "Reader"])
        #expect(snapshot.groups.count == 2)
        #expect(snapshot.rate?.outputTokensPerSecond == 10)
        #expect(snapshot.rate?.outputTokensPerSecond == snapshot.groups.compactMap { $0.rate?.outputTokensPerSecond }.reduce(0, +))
        #expect(!snapshot.isPartial)
    }

    @Test func consecutiveTurnsShareOneChatRowWhileTotalsFollowTheNewTurn() throws {
        var engine = TokenSpeedEngine(startedAt: time(0))
        engine.ingest(start("first", at: 1), mode: .live)
        engine.ingest(start("firstChild", at: 2, thread: "child", root: "first"), mode: .live)
        engine.ingest(start("second", at: 20), mode: .live)
        engine.ingest(start("secondChild", at: 21, thread: "child", root: "second"), mode: .live)
        engine.ingest(record(at: 22, kind: .finished(turnID: "first", rootTurnID: "first")), mode: .live)
        engine.ingest(usage("second", at: 23, response: "current", output: 30), mode: .live)
        engine.ingest(usage("secondChild", at: 23, thread: "child", root: "second", response: "currentChild", output: 15), mode: .live)
        engine.ingest(usage("first", at: 24, response: "old-late", output: 60, total: 160), mode: .live)
        engine.ingest(usage("firstChild", at: 25, thread: "child", root: "first", response: "old-late-child", output: 30), mode: .live)
        let snapshot = engine.snapshot(at: time(34))
        #expect(snapshot.groups.count == 1)
        let chat = try #require(snapshot.groups.first)
        #expect(chat.id == "chat")
        #expect(chat.status == .active)
        #expect(chat.rate?.outputTokensPerSecond == 4.5)
        #expect(chat.turnTotals?.outputTokens == 45)
        #expect(chat.children.count == 1)
        #expect(chat.children.first?.id == "child")
        #expect(chat.children.first?.turnTotals?.outputTokens == 15)
        #expect(chat.children.first?.rate?.outputTokensPerSecond == 1.5)
    }

    @Test func rootAttributionDoesNotRequireParentFileOrTraverseACycle() throws {
        var engine = TokenSpeedEngine(startedAt: time(0))
        engine.ingest(record(at: 1, thread: "c1", kind: .metadata(parentThreadID: "c2", agentName: nil)), mode: .baseline)
        engine.ingest(record(at: 2, thread: "c2", kind: .metadata(parentThreadID: "c1", agentName: nil)), mode: .baseline)
        engine.ingest(usage("a", at: 22, thread: "c1", root: "missingRoot", response: "a", output: 90), mode: .live)
        engine.ingest(usage("b", at: 23, thread: "c2", root: "missingRoot", response: "b", output: 30), mode: .live)
        let snapshot = engine.snapshot(at: time(34))
        let root = try #require(snapshot.groups.first)
        #expect(snapshot.groups.count == 1)
        #expect(root.id == "missingRoot")
        #expect(root.threadID == nil)
        #expect(root.rate?.outputTokensPerSecond == 4)
        #expect(root.children.count == 2)
        #expect(root.isPartial)
    }

    @Test func lateBaselinesDoNotOverrideCurrentTotalsAndCounterResetDoesNotAddOutput() {
        var engine = TokenSpeedEngine(startedAt: time(0))
        engine.ingest(start("root", at: 0), mode: .live)
        engine.ingest(usage("root", at: 17, response: "a", output: 90, total: 500), mode: .live)
        engine.ingest(usage("root", at: 10, response: "old-baseline", output: 400, total: 410), mode: .baseline)
        let first = engine.snapshot(at: time(20))
        #expect(first.rate?.outputTokensPerSecond == 3)
        #expect(first.groups.first?.turnTotals?.outputTokens == 500)
        engine.ingest(usage("root", at: 21, response: "new-after-reset", output: 30, total: 30), mode: .live)
        let reset = engine.snapshot(at: time(34))
        #expect(reset.rate?.outputTokensPerSecond == 4)
        #expect(reset.groups.first?.turnTotals == nil)
        #expect(reset.isPartial)
    }

    @Test func selectiveParserUsesEnvelopeTimestampAndOutputOnce() throws {
        let valid = #"{"timestamp":"2026-11-09T07:48:45.032Z","ordinal":7,"type":"token_usage_record","payload":{"thread_id":"chat","turn_id":"root","root_turn_id":"root","response_id":"resp_1","usage":{"input_tokens":30029,"cached_input_tokens":8704,"output_tokens":285,"reasoning_output_tokens":128,"total_tokens":30314},"turn_token_usage":{"input_tokens":30029,"cached_input_tokens":8704,"output_tokens":285},"thread_token_usage":{"input_tokens":999999,"cached_input_tokens":0,"output_tokens":888888}}}"#
        let decoded = try #require(parse(valid))
        #expect(decoded.ordinal == 7)
        #expect(decoded.threadID == "chat")
        #expect(abs(decoded.timestamp.timeIntervalSince1970 - 1_794_210_525.032) < 0.000_01)
        guard case .usage(_, _, _, let usage, let cumulative) = decoded.kind else {
            Issue.record("Expected canonical response usage")
            return
        }
        #expect(usage?.inputTokens == 21_325)
        #expect(usage?.cachedInputTokens == 8_704)
        #expect(usage?.outputTokens == 285)
        #expect(cumulative?.outputTokens == 285)
        #expect(parse(#"{"timestamp":"2026-11-09T07:48:45Z","type":"response_item","payload":{"type":"token_usage_record","content":"not meter metadata"}}"#) == nil)
        #expect(parse(#"{"timestamp":"2026-11-09T07:48:45Z","type":"event_msg","payload":{"type":"token_count","info":null}}"#) == nil)
        #expect(parse(String(valid.dropLast())) == nil)
    }

    @Test func absentOrImpossibleCacheIsUnknownAndAbortEndsTheTurn() throws {
        let line = #"{"timestamp":"2026-11-09T07:48:45Z","type":"token_usage_record","payload":{"thread_id":"chat","turn_id":"root","root_turn_id":"root","response_id":"bad","usage":{"input_tokens":3,"cached_input_tokens":7,"output_tokens":285}}}"#
        let invalid = try #require(parse(line))
        let missing = try #require(parse(line.replacingOccurrences(of: "\"cached_input_tokens\":7,", with: "")))
        for record in [invalid, missing] {
            guard case .usage(_, _, _, let counts, _) = record.kind else { Issue.record("Expected an invalid usage envelope"); return }
            #expect(counts == nil)
        }
        let abort = try #require(parse(#"{"timestamp":"2026-11-09T07:48:46Z","type":"event_msg","payload":{"type":"turn_aborted","turn_id":"root","root_turn_id":"root","last_agent_message":"do not decode"}}"#))
        var engine = TokenSpeedEngine(startedAt: invalid.timestamp.addingTimeInterval(-40))
        engine.ingest(TokenSpeedLogRecord(timestamp: invalid.timestamp.addingTimeInterval(-2), ordinal: nil,
                                           threadID: "chat", kind: .started(turnID: "root", rootTurnID: "root")), mode: .live)
        engine.ingest(invalid, mode: .live)
        engine.ingest(abort, sessionID: "chat", mode: .live)
        let snapshot = engine.snapshot(at: abort.timestamp)
        #expect(snapshot.groups.first?.status == .recent)
        #expect(snapshot.rate == nil)
        #expect(snapshot.isPartial)
        #expect(engine.snapshot(at: abort.timestamp.addingTimeInterval(31)).phase == .idle)
    }

    private func parse(_ json: String) -> TokenSpeedLogRecord? { TokenSpeedLogParser.parse(Data(json.utf8)) }
    private func time(_ seconds: Double) -> Date { epoch.addingTimeInterval(seconds) }

    private func record(at offset: Double, thread: String? = "chat", kind: TokenSpeedLogKind) -> TokenSpeedLogRecord {
        TokenSpeedLogRecord(timestamp: time(offset), ordinal: nil, threadID: thread, kind: kind)
    }

    private func start(_ id: String, at offset: Double, thread: String? = "chat", root: String? = nil) -> TokenSpeedLogRecord {
        record(at: offset, thread: thread, kind: .started(turnID: id, rootTurnID: root ?? id))
    }

    private func usage(_ id: String, at offset: Double, thread: String = "chat", root: String? = nil, response: String,
                       output: Int64, total: Int64? = nil) -> TokenSpeedLogRecord {
        record(at: offset, thread: thread, kind: .usage(
            turnID: id, rootTurnID: root ?? id, responseID: response,
            counts: .init(inputTokens: 30, cachedInputTokens: 60, outputTokens: output),
            turnTotals: .init(inputTokens: 3_000, cachedInputTokens: 6_000, outputTokens: total ?? output)
        ))
    }
}
