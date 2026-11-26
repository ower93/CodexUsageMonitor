import Foundation

/// One presentation of the live snapshot for the existing AppKit status item.
public struct TokenSpeedMenuPresentation: Equatable {
    public let title: String
    public let tooltip: String
    public let accessibilityLabel: String

    public init(snapshot: TokenSpeedSnapshot, language: AppLanguage, isDemo: Bool = false) {
        let rate = TokenSpeedFormat.outputRate(for: snapshot)
        let hasPartialRate = rate != nil && snapshot.isPartial
        title = TokenSpeedFormat.rateText(rate, language: language) + (hasPartialRate ? " *" : "")
        let context = language.text(
            "Estimated output from local records over the last 30 seconds",
            "根据本机最近 30 秒的记录估算输出速率"
        )
        let explanation = language.text("Not live generation speed.", "不是实时生成速度。")
        let state = TokenSpeedFormat.stateNote(snapshot, language: language)
        let demo = isDemo ? language.text("Demo data", "演示数据") : nil
        tooltip = ([language.appTitle, "\(context): \(title)", explanation] + [state, demo].compactMap { $0 })
            .joined(separator: "\n")
        accessibilityLabel = ([language.appTitle, context, TokenSpeedFormat.spokenRate(rate, language: language), explanation]
            + [state, demo].compactMap { $0 }).joined(separator: language.text(", ", "，"))
    }
}

enum TokenSpeedFormat {
    static func outputRate(for snapshot: TokenSpeedSnapshot) -> Double? {
        // Even if a future caller carries old data across these states, it is not current output.
        guard snapshot.phase != .unavailable, snapshot.phase != .warmingUp else { return nil }
        return validRate(snapshot.rate?.outputTokensPerSecond)
    }

    static func rateText(_ value: Double?, language: AppLanguage) -> String {
        "\(rateNumber(value, language: language)) token/s"
    }

    static func rateNumber(_ value: Double?, language: AppLanguage) -> String {
        guard let value = validRate(value) else { return "—" }
        // The smallest positive count over 30 seconds must not read as zero.
        if value > 0, value < 0.1 { return "<0.1" }
        return value.formatted(.number.grouping(.never).precision(.fractionLength(0...1)).locale(language.locale))
    }

    static func spokenRate(_ value: Double?, language: AppLanguage) -> String {
        guard let value = validRate(value) else { return language.text("Rate unavailable", "速率未知") }
        let number = value > 0 && value < 0.1
            ? language.text("Less than 0.1", "不足 0.1")
            : rateNumber(value, language: language)
        return language.text("\(number) tokens per second", "每秒 \(number) 个 token")
    }

    static func totalsNumber(_ value: Int64?, language: AppLanguage) -> String {
        guard let value, value >= 0 else { return "—" }
        return value.formatted(.number.locale(language.locale))
    }

    static func stateNote(_ snapshot: TokenSpeedSnapshot, language: AppLanguage) -> String? {
        switch snapshot.phase {
        case .warmingUp:
            return language.text("Waiting for usage records", "正在等待用量记录")
        case .unavailable:
            return language.text("Usage records unavailable", "用量记录不可用")
        case .idle:
            if snapshot.isPartial {
                return language.text("No measurable recent rate · Partial data", "近期速率无法估算 · 部分数据缺失")
            }
            return language.text("No usage recorded in the last 30s", "最近 30 秒暂无用量记录")
        case .observing:
            let hasStale = snapshot.groups.contains(where: containsStale)
            if outputRate(for: snapshot) == nil {
                if hasStale {
                    return language.text("Turn status is stale; no measurable recent rate", "任务状态已过时，近期速率无法估算")
                }
                return snapshot.isPartial
                    ? language.text("No measurable recent rate · Partial data", "近期速率无法估算 · 部分数据缺失")
                    : language.text("No measurable recent rate yet", "暂无可估算的近期速率")
            }
            if snapshot.isPartial {
                return hasStale
                    ? language.text("Partial estimate · Some turn data is stale or missing", "部分估算 · 某些任务数据已过时或缺失")
                    : language.text("Partial estimate · Some usage data is missing", "部分估算 · 部分用量数据缺失")
            }
            if hasStale {
                return language.text("Some turn statuses are stale", "部分任务状态已过时")
            }
            return nil
        }
    }

    static func rowStatus(_ row: TokenSpeedRow, language: AppLanguage) -> String {
        let status: String
        switch row.status {
        case .active: status = language.text("Active", "进行中")
        case .recent: status = language.text("Finished", "已完成")
        case .stale: status = language.text("Stale", "状态已过时")
        case .unknown: status = language.text("Status unknown", "状态未知")
        }
        return row.isPartial ? status + language.text(" · Partial", " · 部分数据") : status
    }

    static func title(for row: TokenSpeedRow, privacy: Bool, language: AppLanguage) -> String {
        guard privacy else { return row.title }
        return privateTitle(row.threadID ?? row.id, language: language)
    }

    static func privateTitle(_ identifier: String, language: AppLanguage) -> String {
        let pseudonym = AnalyticsExport.privateChatName(identifier)
        return language.text(pseudonym, "聊天 " + String(pseudonym.dropFirst("Chat ".count)))
    }

    private static func containsStale(_ row: TokenSpeedRow) -> Bool {
        row.status == .stale || row.children.contains(where: containsStale)
    }

    private static func validRate(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value == 0 ? 0 : value
    }
}
