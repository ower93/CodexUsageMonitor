import Foundation

public enum TokenSpeedPhase: Equatable, Sendable {
    case warmingUp
    case observing
    case idle
    case unavailable
}

public enum TokenSpeedStatus: Equatable, Sendable {
    case active
    /// A finished turn kept with a visible root or a recent recorded event.
    case recent
    case stale
    case unknown
}

public struct TokenSpeedTotals: Equatable, Sendable {
    /// Ordinary (uncached) input. Cached input is shown separately.
    public let inputTokens: Int64
    public let cachedInputTokens: Int64
    /// Recorded output includes any reasoning subset reported by the provider.
    public let outputTokens: Int64

    public init(inputTokens: Int64, cachedInputTokens: Int64, outputTokens: Int64) {
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
    }
}

public struct TokenSpeedRate: Equatable, Sendable {
    /// Ordinary (uncached) input, recorded tokens per second over the fixed window.
    public let inputTokensPerSecond: Double
    public let cachedInputTokensPerSecond: Double
    /// Recorded output, including any reasoning subset, not live stream throughput.
    public let outputTokensPerSecond: Double

    public init(inputTokensPerSecond: Double, cachedInputTokensPerSecond: Double, outputTokensPerSecond: Double) {
        self.inputTokensPerSecond = inputTokensPerSecond
        self.cachedInputTokensPerSecond = cachedInputTokensPerSecond
        self.outputTokensPerSecond = outputTokensPerSecond
    }
}

public struct TokenSpeedRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let threadID: String?
    public let title: String
    public let model: String?
    public let status: TokenSpeedStatus
    public let rate: TokenSpeedRate?
    public let turnTotals: TokenSpeedTotals?
    /// A root's rates/totals already include these rows.
    public let children: [TokenSpeedRow]
    public let lastUpdated: Date?
    /// Known data may be incomplete, e.g. a descendant has no supported record.
    public let isPartial: Bool

    public init(id: String, threadID: String?, title: String, model: String?, status: TokenSpeedStatus,
                rate: TokenSpeedRate?, turnTotals: TokenSpeedTotals?, children: [TokenSpeedRow] = [],
                lastUpdated: Date?, isPartial: Bool = false) {
        self.id = id
        self.threadID = threadID
        self.title = title
        self.model = model
        self.status = status
        self.rate = rate
        self.turnTotals = turnTotals
        self.children = children
        self.lastUpdated = lastUpdated
        self.isPartial = isPartial
    }
}

public struct TokenSpeedSnapshot: Equatable, Sendable {
    public static let windowSeconds: TimeInterval = 30

    public let groups: [TokenSpeedRow]
    public let phase: TokenSpeedPhase
    public let rate: TokenSpeedRate?
    public let isPartial: Bool
    public let needsTick: Bool

    public init(groups: [TokenSpeedRow], phase: TokenSpeedPhase, rate: TokenSpeedRate?, isPartial: Bool, needsTick: Bool) {
        self.groups = groups
        self.phase = phase
        self.rate = rate
        self.isPartial = isPartial
        self.needsTick = needsTick
    }

    public static let empty = Self(groups: [], phase: .warmingUp, rate: nil, isPartial: true, needsTick: false)
    public static let unavailable = Self(groups: [], phase: .unavailable, rate: nil, isPartial: true, needsTick: false)

    public static let demo: Self = {
        let time = Date()
        let child = TokenSpeedRow(
            id: "demo-child", threadID: nil, title: "Research agent", model: "gpt-6.1-sol", status: .active,
            rate: .init(inputTokensPerSecond: 60, cachedInputTokensPerSecond: 120, outputTokensPerSecond: 8),
            turnTotals: .init(inputTokens: 1_800, cachedInputTokens: 3_600, outputTokens: 240),
            lastUpdated: time
        )
        let rootRate = TokenSpeedRate(inputTokensPerSecond: 200, cachedInputTokensPerSecond: 320, outputTokensPerSecond: 24)
        let root = TokenSpeedRow(
            id: "demo-root", threadID: nil, title: "Portfolio research", model: "gpt-6.1-sol", status: .active,
            rate: rootRate, turnTotals: .init(inputTokens: 6_000, cachedInputTokens: 9_600, outputTokens: 720),
            children: [child], lastUpdated: time
        )
        return Self(groups: [root], phase: .observing, rate: rootRate, isPartial: false, needsTick: false)
    }()
}
