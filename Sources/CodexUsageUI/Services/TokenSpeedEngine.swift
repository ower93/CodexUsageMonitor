import Foundation

/// In-memory, replay-safe projection of completed response usage. This state
/// is separate from the accounting ledger and never writes to a Codex file.
struct TokenSpeedEngine: Sendable {
    private static let window = TokenSpeedSnapshot.windowSeconds
    private static let staleAfter: TimeInterval = 5 * 60
    private static let retainedFor: TimeInterval = 15 * 60
    private static let futureTolerance: TimeInterval = 5

    private var startedAt: Date
    private var coverageBeganAt: Date?
    private var lastSnapshotAt: Date?
    private var threads: [String: Thread] = [:]
    private var turns: [String: Turn] = [:]
    private var legacy: [String: Date] = [:]
    private var titles: [String: String] = [:]
    // The upstream response ID, not a file path, line offset, timestamp, or
    // counter value. A copied/rotated file or paired token_count is not work.
    private var seenResponses: [String: Date] = [:]
    private(set) var acceptedUsageEvents = 0
    private(set) var duplicateUsageEvents = 0

    init(startedAt: Date) {
        self.startedAt = startedAt
        coverageBeganAt = startedAt
    }

    mutating func updateTitles(_ titles: [String: String]) {
        for (id, name) in titles { self.titles[id] = Self.displayName(name) }
    }

    mutating func ingest(_ record: TokenSpeedLogRecord, sessionID: String? = nil, mode: TokenSpeedIngestionMode) {
        let stamp = Stamp(date: record.timestamp, ordinal: record.ordinal ?? 0)
        let threadID = record.threadID ?? sessionID
        switch record.kind {
        case .metadata(let parentThreadID, let agentName):
            guard let threadID, threads[threadID]?.metadataAt ?? .distantPast <= stamp.date else { return }
            var thread = threads[threadID] ?? Thread()
            thread.metadataAt = stamp.date
            thread.parentID = parentThreadID == threadID ? nil : parentThreadID
            thread.agentName = agentName.flatMap(Self.displayName)
            threads[threadID] = thread

        case .context(let turnID, let rootTurnID, let model):
            if turnID == nil, let threadID, threads[threadID]?.model?.stamp ?? .oldest <= stamp {
                threads[threadID, default: Thread()].model = Timed(stamp: stamp, value: model)
            }
            if let turnID {
                updateTurn(turnID, threadID: threadID, rootTurnID: rootTurnID, stamp: stamp) { turn in
                    if turn.model?.stamp ?? .oldest <= stamp {
                        turn.model = Timed(stamp: stamp, value: model)
                    }
                }
            }

        case .started(let turnID, let rootTurnID):
            updateTurn(turnID, threadID: threadID, rootTurnID: rootTurnID, stamp: stamp) { turn in
                turn.started = max(turn.started ?? .oldest, stamp)
                turn.activity = max(turn.activity ?? .oldest, stamp)
            }

        case .finished(let turnID, let rootTurnID):
            updateTurn(turnID, threadID: threadID, rootTurnID: rootTurnID, stamp: stamp) { turn in
                turn.finished = max(turn.finished ?? .oldest, stamp)
                turn.activity = max(turn.activity ?? .oldest, stamp)
            }

        case .usage(let turnID, let rootTurnID, let responseID, let counts, let turnTotals):
            let countInWindow = mode == .live && record.timestamp >= startedAt
            if let responseID, counts != nil {
                guard seenResponses[responseID] == nil else {
                    if mode == .live { duplicateUsageEvents += 1 }
                    return
                }
                seenResponses[responseID] = record.timestamp
                if countInWindow { acceptedUsageEvents += 1 }
            }
            if let threadID { threads[threadID, default: Thread()].hasCanonicalUsage = true }
            updateTurn(turnID, threadID: threadID, rootTurnID: rootTurnID, stamp: stamp) { turn in
                turn.activity = max(turn.activity ?? .oldest, stamp)
                guard responseID != nil, let counts else {
                    if countInWindow { turn.invalidRecord = max(turn.invalidRecord ?? .oldest, stamp) }
                    return
                }
                let turnTotals = turnTotals.flatMap { $0.isAtLeast(counts) ? $0 : nil }
                turn.canonicalUsage = min(turn.canonicalUsage ?? stamp, stamp)
                if turn.total?.stamp ?? .oldest < stamp {
                    // A counter reset is not incremental work. Use the latest
                    // same-turn snapshot only if it did not move backwards.
                    if let previous = turn.total?.value, let turnTotals,
                       !turnTotals.isAtLeast(previous) {
                        turn.totalReset = true
                    }
                    turn.total = Timed(stamp: stamp, value: turnTotals)
                } else if let previous = turn.total, previous.stamp > stamp, let newer = previous.value,
                          let turnTotals, !newer.isAtLeast(turnTotals) {
                    turn.totalReset = true
                }
                if countInWindow {
                    turn.samples.append(Timed(stamp: stamp, value: counts))
                }
            }

        case .legacy:
            // No response identity or safe per-turn attribution. Detect an
            // unsupported source without differentiating cumulative snapshots.
            guard let threadID else { return }
            legacy[threadID] = max(legacy[threadID] ?? .distantPast, record.timestamp)
        }
    }

    /// Probe-only reconciliation; independent of the divided UI rates.
    func windowOutputTokens(at now: Date) -> Int64? {
        let cutoff = now.addingTimeInterval(-Self.window)
        let samples = turns.values.flatMap(\.samples)
            .filter { $0.stamp.date > cutoff && $0.stamp.date <= now }
        return Self.sumTotals(samples.map(\.value))?.outputTokens
    }

    mutating func snapshot(at now: Date, sourceAvailable: Bool = true, sourcePartial: Bool = false) -> TokenSpeedSnapshot {
        if let lastSnapshotAt, now < lastSnapshotAt.addingTimeInterval(-Self.futureTolerance) {
            // Wall-clock rollback: retain replay identities but discard the
            // old time-domain projection and establish a fresh rate baseline.
            // The monitor still owns the existing byte cursors.
            startedAt = now
            coverageBeganAt = now
            turns.removeAll()
            legacy.removeAll()
            seenResponses = seenResponses.mapValues { min($0, now) }
            self.lastSnapshotAt = now
        } else {
            lastSnapshotAt = max(now, lastSnapshotAt ?? now)
        }
        prune(at: now)
        guard sourceAvailable else {
            coverageBeganAt = nil
            return .unavailable
        }
        let coverageStart = min(coverageBeganAt ?? now, now)
        coverageBeganAt = coverageStart
        let cutoff = now.addingTimeInterval(-Self.window)
        let warm = coverageStart <= cutoff

        let lastStarts = turns.values.reduce(into: [String: Stamp]()) { result, turn in
            guard let threadID = turn.threadID, let started = turn.started, started.date <= now else { return }
            result[threadID] = max(result[threadID] ?? .oldest, started)
        }
        let grouped = Dictionary(grouping: turns.filter { Self.activity(of: $0.value, through: now) != nil },
                                 by: { $0.value.rootID ?? $0.key })
        var projected: [Projection] = []
        var seenThreads: Set<String> = []
        for (rootID, members) in grouped {
            let sorted = members.sorted { $0.key < $1.key }
            guard sorted.contains(where: { _, turn in Self.isVisible(turn, cutoff: cutoff, now: now) }) else { continue }
            let parent = sorted.first(where: { $0.key == rootID })?.value
            let children = sorted.filter { $0.key != rootID }.map { id, turn in
                Projection(row: makeRow(id: id, turn: turn, child: true, cutoff: cutoff, now: now, warm: warm,
                                        sourcePartial: sourcePartial, lastStarts: lastStarts),
                           order: Self.order(of: turn, through: now), children: [])
            }
            let childRows = children.map(\.row)
            let parentRow = parent.map {
                makeRow(id: rootID, turn: $0, child: false, cutoff: cutoff, now: now, warm: warm,
                        sourcePartial: sourcePartial, lastStarts: lastStarts)
            }
            let components = (parentRow.map { [$0] } ?? []) + childRows
            let rates = components.compactMap(\.rate)
            let totals = components.compactMap(\.turnTotals)
            let rootRate = Self.sumRates(rates)
            let rootTotal = Self.sumTotals(totals)
            let rootThreadID = parent?.threadID ?? inferredRootThread(from: childRows)
            let row = TokenSpeedRow(
                id: rootID, threadID: rootThreadID,
                title: parentRow?.title ?? title(for: rootThreadID, turnID: rootID, child: false),
                model: parentRow?.model, status: Self.status(of: components), rate: rootRate, turnTotals: rootTotal,
                lastUpdated: components.compactMap(\.lastUpdated).max(),
                isPartial: sourcePartial || parentRow == nil || rates.count != components.count
                    || totals.count != components.count || (rootTotal == nil && !totals.isEmpty)
                    || components.contains(where: \.isPartial)
            )
            // A late response changes a rate, not which turn is "this turn".
            let order = parent.map { Self.order(of: $0, through: now) } ?? children.map(\.order).min() ?? .oldest
            projected.append(Projection(row: row, order: order, children: children))
            if let rootThreadID { seenThreads.insert(rootThreadID) }
            seenThreads.formUnion(components.compactMap(\.threadID))
        }

        // Rates cover all in-window turns on one chat. Current-turn totals
        // come only from the latest root turn, with its own child turns.
        var groups = Dictionary(grouping: projected, by: { $0.row.threadID ?? $0.row.id })
            .values.compactMap { Self.chatRow(for: $0) }
        for (threadID, time) in legacy
            where time > cutoff && time <= now && !seenThreads.contains(threadID) && threads[threadID]?.hasCanonicalUsage != true {
            groups.append(TokenSpeedRow(
                id: threadID, threadID: threadID,
                title: title(for: threadID, turnID: threadID, child: false), model: threads[threadID]?.model?.value,
                status: .unknown, rate: nil, turnTotals: nil, lastUpdated: time, isPartial: true
            ))
        }
        groups.sort(by: Self.rowOrder)
        let rate = Self.sumRates(groups.compactMap(\.rate))
            ?? (groups.isEmpty && warm && !sourcePartial ? Self.zeroRate : nil)
        let phase: TokenSpeedPhase = groups.isEmpty ? (warm ? .idle : .warmingUp) : .observing
        return TokenSpeedSnapshot(
            groups: groups, phase: phase, rate: rate,
            isPartial: !warm || sourcePartial || groups.contains(where: \.isPartial),
            needsTick: !warm || turns.values.contains { ($0.activity?.date ?? .distantPast) > now }
                || legacy.values.contains { $0 > now } || groups.contains { row in
                row.rate != nil || row.status == .active || row.status == .unknown
                    || (row.status == .recent && (row.lastUpdated ?? .distantPast) > cutoff)
            }
        )
    }

    private mutating func updateTurn(_ id: String, threadID: String?, rootTurnID: String?, stamp: Stamp,
                                     update: (inout Turn) -> Void) {
        var turn = turns[id] ?? Turn()
        if let threadID, turn.threadAt ?? .oldest <= stamp {
            turn.threadID = threadID
            turn.threadAt = stamp
        }
        if let rootTurnID, turn.rootAt ?? .oldest <= stamp {
            turn.rootID = rootTurnID
            turn.rootAt = stamp
        }
        update(&turn)
        turns[id] = turn
    }

    private mutating func prune(at now: Date) {
        let cutoff = now.addingTimeInterval(-Self.window)
        let expired = now.addingTimeInterval(-Self.retainedFor)
        let horizon = now.addingTimeInterval(Self.futureTolerance)
        let recentRoots = Set(turns.compactMap { id, turn -> String? in
            let latest = Self.activity(of: turn, through: horizon)?.date
                ?? Self.before(turn.model?.stamp, horizon)?.date ?? .distantPast
            return latest > expired ? (turn.rootID ?? id) : nil
        })
        turns = turns.filter { recentRoots.contains($0.value.rootID ?? $0.key) }
        for id in turns.keys {
            guard var turn = turns[id] else { continue }
            turn.activity = Self.activity(of: turn, through: horizon)
            turn.samples.removeAll { $0.stamp.date <= cutoff || $0.stamp.date > horizon }
            turn.started = Self.before(turn.started, horizon)
            turn.finished = Self.before(turn.finished, horizon)
            turn.canonicalUsage = Self.before(turn.canonicalUsage, horizon)
            turn.invalidRecord = Self.before(turn.invalidRecord, horizon)
            if (turn.total?.stamp.date ?? .distantPast) > horizon {
                turn.total = nil
                turn.totalReset = false
            }
            turns[id] = turn
        }
        seenResponses = seenResponses.filter { $0.value > expired }.mapValues { min($0, horizon) }
        legacy = legacy.filter { $0.value > cutoff && $0.value <= horizon }
    }

    private static func isVisible(_ turn: Turn, cutoff: Date, now: Date) -> Bool {
        guard let activity = activity(of: turn, through: now)?.date else { return false }
        if before(turn.finished, now) != nil { return activity > cutoff }
        // A missing finish is distinct from an active turn indefinitely. Keep
        // a bounded stale row, but do not force a fast ticker on its behalf.
        return activity > now.addingTimeInterval(-retainedFor)
    }

    private func makeRow(id: String, turn: Turn, child: Bool, cutoff: Date, now: Date, warm: Bool,
                         sourcePartial: Bool, lastStarts: [String: Stamp]) -> TokenSpeedRow {
        let observed = Self.activity(of: turn, through: now)
        let latest = observed?.date
        let started = Self.before(turn.started, now)
        let finished = Self.before(turn.finished, now)
        let superseded = turn.threadID.flatMap { lastStarts[$0] }
            .map { $0 > (started ?? observed ?? .oldest) } ?? false
        let status: TokenSpeedStatus
        if let finished, finished >= (started ?? .oldest) {
            status = .recent
        } else if superseded || (latest ?? .distantPast) <= now.addingTimeInterval(-Self.staleAfter) {
            status = .stale
        } else {
            status = started == nil ? .unknown : .active
        }
        let samples = turn.samples.filter { $0.stamp.date > cutoff && $0.stamp.date <= now }.map(\.value)
        let invalidInWindow = (Self.before(turn.invalidRecord, now)?.date ?? .distantPast) > cutoff
        let sampleTotal = Self.sumTotals(samples)
        let canShowZero = warm && !sourcePartial && !invalidInWindow && Self.before(turn.canonicalUsage, now) != nil
            && (status == .active || status == .recent)
        let rate = sampleTotal.map(Self.asRate) ?? (samples.isEmpty && canShowZero ? Self.zeroRate : nil)
        let totals = turn.totalReset || (turn.total?.stamp.date ?? .distantPast) > now ? nil : turn.total?.value
        let model = turn.model.flatMap { $0.stamp.date <= now ? $0.value : nil } ?? turn.threadID.flatMap { threadID in
            // Do not assign the model of a later turn to an older one.
            guard let timed = threads[threadID]?.model, timed.stamp <= (observed ?? .oldest) else { return nil }
            return timed.value
        }
        return TokenSpeedRow(
            id: id, threadID: turn.threadID, title: title(for: turn.threadID, turnID: id, child: child), model: model,
            status: status, rate: rate, turnTotals: totals, lastUpdated: latest,
            isPartial: !warm || sourcePartial || invalidInWindow || rate == nil || totals == nil
        )
    }

    private static func before(_ stamp: Stamp?, _ time: Date) -> Stamp? {
        stamp.flatMap { $0.date <= time ? $0 : nil }
    }

    private static func activity(of turn: Turn, through time: Date) -> Stamp? {
        if let latest = before(turn.activity, time) { return latest }
        // The read can race an append after the caller captured `now`.
        // Keep earlier evidence visible and defer that new sample to a tick.
        let prior = [turn.started, turn.finished, turn.canonicalUsage, turn.invalidRecord, turn.total?.stamp]
            .compactMap { before($0, time) }.max()
        let sample = turn.samples.lazy.map(\.stamp).filter { $0.date <= time }.max()
        return [prior, sample].compactMap { $0 }.max()
    }

    private static func order(of turn: Turn, through time: Date) -> Stamp {
        before(turn.started, time) ?? activity(of: turn, through: time) ?? .oldest
    }

    private func inferredRootThread(from children: [TokenSpeedRow]) -> String? {
        var ancestors: Set<String> = []
        for child in children {
            guard let threadID = child.threadID, var parentID = threads[threadID]?.parentID else { continue }
            var visited: Set<String> = [threadID]
            while true {
                guard visited.insert(parentID).inserted else { return nil }
                guard let next = threads[parentID]?.parentID else { break }
                parentID = next
            }
            ancestors.insert(parentID)
        }
        return ancestors.count == 1 ? ancestors.first : nil
    }

    private func title(for threadID: String?, turnID: String, child: Bool) -> String {
        if let threadID {
            if child, let nickname = threads[threadID]?.agentName { return nickname }
            if let title = titles[threadID] { return title }
        }
        return String((threadID ?? turnID).prefix(12))
    }

    private static func displayName(_ value: String) -> String? {
        let name = value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return name.isEmpty ? nil : String(name.prefix(160))
    }

    private static func rowOrder(_ lhs: TokenSpeedRow, _ rhs: TokenSpeedRow) -> Bool {
        let left = statusPriority(lhs.status)
        let right = statusPriority(rhs.status)
        return left == right ? lhs.id < rhs.id : left < right
    }

    private static func statusPriority(_ status: TokenSpeedStatus) -> Int {
        switch status {
        case .active: 0
        case .unknown: 1
        case .recent: 2
        case .stale: 3
        }
    }

    private static func status(of rows: [TokenSpeedRow]) -> TokenSpeedStatus {
        rows.map(\.status).min(by: { statusPriority($0) < statusPriority($1) }) ?? .unknown
    }

    private static func chatRow(for projections: [Projection]) -> TokenSpeedRow? {
        guard let current = mostRecent(projections) else { return nil }
        let all = projections.sorted { $0.row.id < $1.row.id }
        let childTurns = all.flatMap { $0.row.id == current.row.id ? $0.children : $0.children.filter { $0.row.rate != nil } }
        let children = Dictionary(grouping: childTurns, by: { $0.row.threadID ?? $0.row.id }).values
            .compactMap { turns in mostRecent(turns).map { mergeRows(turns, latest: $0, children: []) } }
            .sorted(by: rowOrder)
        return mergeRows(all, latest: current, children: children)
    }

    private static func mostRecent(_ rows: [Projection]) -> Projection? {
        rows.max { lhs, rhs in lhs.order == rhs.order ? lhs.row.id < rhs.row.id : lhs.order < rhs.order }
    }

    private static func mergeRows(_ projections: [Projection], latest: Projection, children: [TokenSpeedRow]) -> TokenSpeedRow {
        let rows = projections.map(\.row)
        let row = latest.row
        return TokenSpeedRow(
            id: row.threadID ?? row.id, threadID: row.threadID, title: row.title, model: row.model,
            status: status(of: rows), rate: sumRates(rows.compactMap(\.rate)), turnTotals: row.turnTotals, children: children,
            lastUpdated: rows.compactMap(\.lastUpdated).max(), isPartial: rows.contains(where: \.isPartial)
        )
    }

    private static let zeroRate = TokenSpeedRate(inputTokensPerSecond: 0, cachedInputTokensPerSecond: 0, outputTokensPerSecond: 0)

    private static func asRate(_ counts: TokenSpeedTotals) -> TokenSpeedRate {
        .init(inputTokensPerSecond: Double(counts.inputTokens) / window,
              cachedInputTokensPerSecond: Double(counts.cachedInputTokens) / window,
              outputTokensPerSecond: Double(counts.outputTokens) / window)
    }

    private static func sumRates(_ rates: [TokenSpeedRate]) -> TokenSpeedRate? {
        guard !rates.isEmpty else { return nil }
        return rates.reduce(zeroRate) { a, b in
            .init(inputTokensPerSecond: a.inputTokensPerSecond + b.inputTokensPerSecond,
                  cachedInputTokensPerSecond: a.cachedInputTokensPerSecond + b.cachedInputTokensPerSecond,
                  outputTokensPerSecond: a.outputTokensPerSecond + b.outputTokensPerSecond)
        }
    }

    private static func sumTotals(_ totals: [TokenSpeedTotals]) -> TokenSpeedTotals? {
        guard !totals.isEmpty else { return nil }
        var total = TokenSpeedTotals(inputTokens: 0, cachedInputTokens: 0, outputTokens: 0)
        for value in totals {
            let input = total.inputTokens.addingReportingOverflow(value.inputTokens)
            let cached = total.cachedInputTokens.addingReportingOverflow(value.cachedInputTokens)
            let output = total.outputTokens.addingReportingOverflow(value.outputTokens)
            guard !input.overflow, !cached.overflow, !output.overflow else { return nil }
            total = .init(inputTokens: input.partialValue, cachedInputTokens: cached.partialValue, outputTokens: output.partialValue)
        }
        return total
    }

    private struct Stamp: Comparable, Sendable {
        static let oldest = Self(date: .distantPast, ordinal: 0)
        let date: Date
        let ordinal: UInt64

        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.date == rhs.date ? lhs.ordinal < rhs.ordinal : lhs.date < rhs.date
        }
    }

    private struct Timed<Value: Sendable>: Sendable {
        let stamp: Stamp
        let value: Value
    }

    private struct Projection {
        let row: TokenSpeedRow
        let order: Stamp
        let children: [Projection]
    }

    private struct Thread: Sendable {
        var parentID: String?
        var agentName: String?
        var metadataAt: Date?
        var model: Timed<String>?
        var hasCanonicalUsage = false
    }

    private struct Turn: Sendable {
        var threadID: String?
        var threadAt: Stamp?
        var rootID: String?
        var rootAt: Stamp?
        var started: Stamp?
        var finished: Stamp?
        var activity: Stamp?
        var model: Timed<String>?
        var canonicalUsage: Stamp?
        var invalidRecord: Stamp?
        var total: Timed<TokenSpeedTotals?>?
        var totalReset = false
        var samples: [Timed<TokenSpeedTotals>] = []
    }
}

private extension TokenSpeedTotals {
    func isAtLeast(_ old: Self) -> Bool {
        inputTokens >= old.inputTokens && cachedInputTokens >= old.cachedInputTokens && outputTokens >= old.outputTokens
    }
}
