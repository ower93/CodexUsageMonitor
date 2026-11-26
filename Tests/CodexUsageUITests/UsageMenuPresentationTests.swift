import Combine
import Foundation
import Testing
@testable import CodexUsageUI

struct UsageMenuPresentationTests {
    @Test func combinesRemainingQuotaAndSpeedInBothLanguages() {
        for language in AppLanguage.allCases {
            let snapshot = UsageSnapshot.preview(language: language)
            let quota = MenuQuotaSnapshot(snapshot: snapshot, selectedQuotaID: "", health: .init(state: .demo))
            let menu = UsageMenuPresentation(quota: quota, speed: .demo, language: language, isDemo: true)
            #expect(menu.title == "78% · 24 token/s")
            #expect(menu.tooltip.contains(snapshot.periods[0].title))
            #expect(menu.accessibilityLabel.contains(language.remainingAccessibilityLabel(percent: 78)))
            #expect(menu.accessibilityLabel.contains(language.text("Demo data", "演示数据")))
        }
    }

    @Test func quotaAndSpeedHaveIndependentUnavailableStates() {
        let snapshot = UsageSnapshot.preview(language: .english)
        let unknown = MenuQuotaSnapshot(snapshot: snapshot, selectedQuotaID: "", health: .loading)
        let known = MenuQuotaSnapshot(snapshot: snapshot, selectedQuotaID: "", health: .success(at: Date()))
        #expect(UsageMenuPresentation(quota: unknown, speed: .demo, language: .english).title == "—% · 24 token/s")
        #expect(UsageMenuPresentation(quota: known, speed: .unavailable, language: .english).title == "78% · — token/s")
        #expect(UsageMenuPresentation(quota: unknown, speed: .empty, language: .english).title == "—% · — token/s")
    }

    @Test func staleQuotaDoesNotHidePartialSpeedAndZeroQuotaIsReal() {
        var snapshot = UsageSnapshot.preview(language: .english)
        snapshot.periods[0].remainingPercent = 0
        let quota = MenuQuotaSnapshot(snapshot: snapshot, selectedQuotaID: "", health: .init(state: .stale))
        let partial = TokenSpeedSnapshot(groups: [], phase: .observing,
            rate: .init(inputTokensPerSecond: 0, cachedInputTokensPerSecond: 0, outputTokensPerSecond: 12),
            isPartial: true, needsTick: true)
        let menu = UsageMenuPresentation(quota: quota, speed: partial, language: .english)
        #expect(menu.title == "0% ! · 12 token/s *")
        #expect(menu.tooltip.contains("Stale quota"))
        #expect(menu.accessibilityLabel.contains("Partial estimate"))
        snapshot.periods[0].remainingPercent = 101
        let invalid = MenuQuotaSnapshot(snapshot: snapshot, selectedQuotaID: "", health: .success(at: Date()))
        #expect(invalid.remainingPercent == nil)
    }

    @Test @MainActor func publisherHonorsSelectionFallbackAndLanguageWithoutDuplicateQuotaUpdates() throws {
        let name = "UsageMenuPresentationTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = UsageStore(autoRefresh: false, previewOnly: true, language: .english, defaults: defaults)
        var received: [MenuQuotaSnapshot] = []
        let subscription = store.menuQuotaPublisher.sink { received.append($0) }
        defer { subscription.cancel() }
        #expect(received.last?.remainingPercent == 78)
        store.selectedQuotaID = "seven-day"
        #expect(received.last?.remainingPercent == 72)
        let count = received.count
        store.selectedQuotaID = "seven-day"
        #expect(received.count == count)
        store.setLanguage(.simplifiedChinese)
        #expect(received.last?.periodTitle == "7 天额度")
        store.selectedQuotaID = "retired-bucket"
        #expect(received.last?.remainingPercent == 78)
    }
}
