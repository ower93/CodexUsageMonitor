import Foundation
import Testing
@testable import CodexUsageUI

struct RedesignPerformanceTests {
    // Opt-in, release only. Each pass uses the same 600 chats x 30 daily rows.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CODEX_USAGE_BENCHMARK_UI"] == "1"))
    @MainActor func redrawBenchmark() {
        let seed = AnalyticsData.demo()
        // Sort the fixture independently of the order used to present demo charts.
        let samples = seed.records.sorted { $0.value.usageDay > $1.value.usageDay }
        var data = AnalyticsData()
        for id in 0..<600 {
            let name = "fixture-\(id)"
            data.sessions[name] = AnalyticsSession(id: name, parentID: id % 3 == 0 ? nil : "fixture-\(id - id % 3)", title: "Chat \(id)")
            for day in 0..<30 {
                let source = samples[(day * 4 + id % 4) % samples.count].value
                let date = Calendar.current.date(byAdding: .day, value: -day, to: seed.importedAt!)!
                let record = APICostLedger.Record(sessionID: name, usageDay: AnalyticsFilter.day(date), model: source.model,
                    counts: source.counts, price: source.price, usd: source.usd, pricingBackfill: nil)
                data.records.append(AnalyticsRecord(id: Int64(data.records.count), value: record))
            }
        }
        let domain = "usage-benchmark-\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        for trial in 1...3 {
            let store = AnalyticsStore(defaults: defaults, previewData: data)
            var count = 0, tokens: Int64 = 0
            let clock = ProcessInfo.processInfo
            let start = clock.systemUptime
            for _ in 0..<12 {
                count += store.result.records.count
                tokens += store.focusedResult.totals.tokens
            }
            let elapsed = clock.systemUptime - start
            let cold = clock.systemUptime
            var filtered = 0
            for query in ["Chat 21", "Chat 9", "Chat 30", "Chat 50"] {
                store.filter.search = query
                filtered += store.result.records.count
            }
            let search = clock.systemUptime - cold
            #expect(count == 216000)
            #expect(tokens == data.records.reduce(Int64(0)) { $0 + $1.value.counts.totalTokens } * 12)
            print("BENCH trial=\(trial) redraw_ms=\(elapsed * 1000) search_ms=\(search * 1000) checks=\(count),\(tokens),\(filtered)")
        }
    }
}
