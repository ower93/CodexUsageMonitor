import Foundation

/// A small derived value for the menu bar, not another copy of the usage store.
public struct MenuQuotaSnapshot: Equatable, Sendable {
    let periodTitle: String?
    let remainingPercent: Int?
    let isStale: Bool

    init(snapshot: UsageSnapshot, selectedQuotaID: String, health: SourceHealth?) {
        let period = snapshot.periods.first { $0.id == selectedQuotaID } ?? snapshot.periods.first
        let hasUsableState = [.live, .stale, .demo].contains(health?.state ?? .loading)
        periodTitle = period?.title
        if hasUsableState, let percent = period?.remainingPercent, (0...100).contains(percent) {
            remainingPercent = percent
        } else {
            remainingPercent = nil
        }
        isStale = health?.state == .stale
    }
}

public struct UsageMenuPresentation: Equatable {
    public let title: String
    public let tooltip: String
    public let accessibilityLabel: String

    public init(quota: MenuQuotaSnapshot, speed: TokenSpeedSnapshot,
                language: AppLanguage, isDemo: Bool = false) {
        let speed = TokenSpeedMenuPresentation(snapshot: speed, language: language, isDemo: isDemo)
        let quotaTitle: String
        let quotaDescription: String
        if let percent = quota.remainingPercent {
            quotaTitle = "\(percent)%" + (quota.isStale ? " !" : "")
            quotaDescription = language.remainingAccessibilityLabel(percent: percent)
                + (quota.isStale ? language.text(" · Stale quota", " · 额度为旧数据") : "")
        } else {
            quotaTitle = "—%"
            quotaDescription = language.text("Quota unavailable", "额度未知")
        }
        let description = [quota.periodTitle, quotaDescription].compactMap { $0 }.joined(separator: " · ")
        title = "\(quotaTitle) · \(speed.title)"
        tooltip = description + "\n" + speed.tooltip
        accessibilityLabel = description + language.text(", ", "，") + speed.accessibilityLabel
    }
}
