import Foundation
import Testing
@testable import CodexUsageUI

struct AnalyticsDatabaseTests {
    @Test
    func importsFrozenRecordsExactlyAndDoesNotDuplicateOnRescan() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = AnalyticsDatabase(url: directory.appendingPathComponent("analytics.sqlite"))
        let ledger = makeLedger()
        let sessions = [AnalyticsSession(id: "root", title: "Private root title"),
                        AnalyticsSession(id: "child", parentID: "root", title: "Private child title")]
        #expect(try database.synchronize(ledger: ledger, sessions: sessions))
        #expect(try !database.synchronize(ledger: ledger, sessions: sessions))
        let data = try database.read()
        #expect(data.records.count == ledger.records.count)
        #expect(data.records.map(\.value) == ledger.records)
        #expect(data.records.reduce(0) { $0 + $1.value.usd } == ledger.records.reduce(0) { $0 + $1.usd })
        #expect(data.rootID(for: "child") == "root")
        #expect(data.importedAt != nil)
        #expect(try database.read(model: "'; DELETE FROM records; --").records.isEmpty)
        #expect(try database.read().records.count == 2)
        #expect(try database.read(startDay: "2026-10-06").records.count == 1)
        #expect(try database.read(endDay: "2026-10-05").records.count == 1)
    }

    @Test
    func failedImportRollsBackTheWholeTransaction() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = AnalyticsDatabase(url: directory.appendingPathComponent("analytics.sqlite"))
        let original = makeLedger()
        try database.synchronize(ledger: original, sessions: [])
        enum Abort: Error { case test }
        #expect(throws: Abort.self) {
            try database.synchronize(ledger: APICostLedger(), sessions: [], beforeCommit: { throw Abort.test })
        }
        #expect(try database.read().records.map(\.value) == original.records)
        // A changed payload with the same revision must not be mistaken for a
        // completed import after restoring an older ledger backup.
        #expect(try database.synchronize(ledger: APICostLedger(), sessions: []))
        #expect(try database.read().records.isEmpty)
    }

    @Test
    func rejectsUnknownFutureSchema() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = AnalyticsDatabase(url: directory.appendingPathComponent("analytics.sqlite"))
        try database.synchronize(ledger: makeLedger(), sessions: [])
        let connection = try SQLiteConnection(url: database.url)
        try connection.execute("UPDATE metadata SET value='99' WHERE key='schema'")
        #expect(throws: AnalyticsDatabase.Failure.self) { try database.read() }
        #expect(throws: AnalyticsDatabase.Failure.self) { try database.synchronize(ledger: APICostLedger(), sessions: []) }
    }

    @Test
    func fullReadSkipsExactDuplicatesButNotRenamesOrRemovedFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = AnalyticsDatabase(url: directory.appendingPathComponent("analytics.sqlite"))
        let ledger = makeLedger()
        try database.synchronize(ledger: ledger, sessions: [AnalyticsSession(id: "root", title: "First")])
        let first = try #require(try database.readIfChanged(since: nil))
        let fingerprint = try #require(first.fingerprint)
        #expect(try database.readIfChanged(since: fingerprint) == nil)
        #expect(try database.read(model: "unknown").fingerprint == nil)
        try database.synchronize(ledger: ledger, sessions: [AnalyticsSession(id: "root", title: "Renamed")])
        let next = try #require(try database.readIfChanged(since: fingerprint))
        #expect(next.sessions["root"]?.title == "Renamed")
        #expect(next.records.map(\.value) == ledger.records)
        #expect(next.fingerprint != fingerprint)
        try FileManager.default.removeItem(at: database.url)
        let reset = try #require(try database.readIfChanged(since: next.fingerprint))
        #expect(reset.fingerprint == nil && reset.records.isEmpty)
    }

    @MainActor @Test
    func cachedResultsTrackSelectionAndReloadWithoutRepricing() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let domain = "analytics-test-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: domain)
        }
        let database = AnalyticsDatabase(url: directory.appendingPathComponent("analytics.sqlite"))
        let store = AnalyticsStore(defaults: defaults, databaseURL: database.url)
        store.filter.period = .allTime
        let ledger = makeLedger()
        try database.synchronize(ledger: ledger, sessions: [])
        await store.reload()
        #expect(store.result.records.count == 2)
        #expect(store.modelChoices == ["test", "unknown"])
        store.selectedDay = "2026-10-06"
        #expect(store.focusedResult.totals.pricedTokens == 0)
        #expect(store.result.totals.pricedTokens == 1100)
        store.selectedDay = "2026-10-05"
        #expect(store.focusedResult.totals.usd == ledger.records[0].usd)
        store.filter.ascending.toggle()
        #expect(store.selectedDay == "2026-10-05")
        store.filter.model = "test"
        #expect(store.selectedDay == nil)
        #expect(store.focusedResult.records.count == 1)
        store.filter.search = "Updated"
        #expect(store.result.records.isEmpty)
        try database.synchronize(ledger: ledger, sessions: [AnalyticsSession(id: "root", title: "Updated")])
        await store.reload()
        #expect(store.result.chats.first?.title == "Updated")
        try database.synchronize(ledger: APICostLedger(), sessions: [])
        await store.reload()
        #expect(store.focusedResult.records.isEmpty)
        #expect(store.modelChoices.isEmpty)
    }

    private func makeLedger() -> APICostLedger {
        var ledger = APICostLedger()
        let historical = APIModelPrice(version: "frozen-old", displayName: "Old Rate", inputPerMillion: 7,
                                       cachedInputPerMillion: 0.7, outputPerMillion: 21)
        ledger.observe(sessionID: "root", summary: SessionTokenSummary(model: "test", inputTokens: 1000,
            cachedInputTokens: 500, outputTokens: 100, totalTokens: 1100),
            initialUsageDay: "2026-10-05", incrementalUsageDay: "2026-10-05", price: historical)
        ledger.observe(sessionID: "child", summary: SessionTokenSummary(model: "unknown", inputTokens: 100,
            cachedInputTokens: 0, outputTokens: 10, totalTokens: 110),
            initialUsageDay: "2026-10-06", incrementalUsageDay: "2026-10-06", price: nil)
        return ledger
    }
}
