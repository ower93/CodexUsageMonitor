import Darwin
import Foundation
import OSLog

/// A disposable, read-only cursor for speed. It is intentionally independent
/// of the historical cost cursor, database, and app-server quota connection.
actor TokenSpeedLogMonitor {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.kevinchen.CodexUsageMonitor",
                                    category: "LiveTokenSpeed")
    private static let headBytes = 32 * 1024
    private static let tailBytes = 128 * 1024
    private static let appendBytes = 512 * 1024
    private static let lineBytes = 64 * 1024
    private static let continuityBytes = 64
    private static let initialHotFiles = 16
    private static let hotProbeLimit = 32
    private static let coldProbeLimit = 256
    private static let batchFiles = 12
    private static let titleIndexBytes = 512 * 1024

    struct ReadAudit: Sendable {
        fileprivate(set) var baselineFiles = 0
        fileprivate(set) var baselineBytes = 0
        fileprivate(set) var changedBytes = 0
        fileprivate(set) var metadataBytes = 0
        fileprivate(set) var sourceGaps = 0
        fileprivate(set) var openReadHandles = 0
        fileprivate(set) var peakReadHandles = 0
        fileprivate(set) var metadataProbes = 0
        fileprivate(set) var probeChanges = 0
    }

    struct ObservationAudit: Sendable {
        let accepted: Int
        let duplicates: Int
        let groups: Int
        let outputTokens: Int64?
        let rateTimesWindow: Double?
    }

    private let configuredHome: URL
    private let startedAt: Date
    private let automatic: Bool
    private let watchFileEvents: Bool
    private let deliver: @Sendable (TokenSpeedSnapshot) -> Void
    private var engine: TokenSpeedEngine
    private var homePath: String
    private var roots: [String] = []
    private var started = false
    private var stopped = false
    private var lowPower: Bool
    private var sourceAvailable = false
    private var reconciliationPartial = false
    private var gapUntil: Date = .distantPast
    private var watcher: TokenSpeedFileWatcher?
    private var batchTask: Task<Void, Never>?
    private var reconcileTask: Task<Void, Never>?
    private var reconcileSoonTask: Task<Void, Never>?
    private var gapExpiryTask: Task<Void, Never>?
    private var hotProbeTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var lastReconciliation: Date = .distantPast
    private var pending: Set<String> = []
    private var paths: [String: Identity] = [:]
    private var cursors: [Identity: Cursor] = [:]
    private var hotProbePaths: [String: Date] = [:]
    private var knownProbePaths: [String] = []
    private var coldProbeIndex = 0
    private var lastPublished: TokenSpeedSnapshot?
    private var titleCursor: TitleCursor?
    private(set) var readAudit = ReadAudit()

    init(home: URL, startedAt: Date = Date(), automatic: Bool = true, lowPower: Bool = false,
         watchFileEvents: Bool = true,
         deliver: @escaping @Sendable (TokenSpeedSnapshot) -> Void = { _ in }) {
        configuredHome = home
        homePath = home.path
        self.startedAt = startedAt
        self.automatic = automatic
        self.watchFileEvents = watchFileEvents
        self.lowPower = lowPower
        self.deliver = deliver
        engine = TokenSpeedEngine(startedAt: startedAt)
    }

    func start(at now: Date = Date()) {
        guard !started, !stopped else { return }
        started = true
        // Foundation can shorten /private/var back to /var, whereas FSEvents
        // reports the actual POSIX path. Resolve it once before registering.
        homePath = Self.canonicalPath(configuredHome)
        roots = ["sessions", "archived_sessions"].map { homePath + "/" + $0 }
        if automatic { ensureWatcher() }
        reconcile(initial: true, at: now)
        if automatic, !Task.isCancelled {
            schedulePeriodicReconciliation()
            Self.log.debug("Live token observer started (watching: \(self.watcher?.isActive == true, privacy: .public))")
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        batchTask?.cancel(); batchTask = nil
        reconcileTask?.cancel(); reconcileTask = nil
        reconcileSoonTask?.cancel(); reconcileSoonTask = nil
        gapExpiryTask?.cancel(); gapExpiryTask = nil
        hotProbeTask?.cancel(); hotProbeTask = nil
        tickTask?.cancel(); tickTask = nil
        watcher?.stop(); watcher = nil
        pending.removeAll()
        paths.removeAll()
        cursors.removeAll()
        hotProbePaths.removeAll()
        knownProbePaths.removeAll()
        if automatic, started { Self.log.debug("Live token observer stopped") }
    }

    func setLowPower(_ value: Bool) {
        guard value != lowPower, !stopped else { return }
        lowPower = value
        if started && automatic {
            schedulePeriodicReconciliation()
            hotProbeTask?.cancel(); hotProbeTask = nil
            scheduleHotProbe()
        }
    }

    func refresh() {
        guard started, !stopped else { return }
        let now = Date()
        guard watcher?.isActive != true || now.timeIntervalSince(lastReconciliation) >= 1 else {
            publish(at: now)
            return
        }
        reconcileSoonTask?.cancel(); reconcileSoonTask = nil
        reconcile(initial: false, at: now)
    }

    func auditObservation(at now: Date = Date()) -> ObservationAudit {
        let value = currentSnapshot(at: now)
        return ObservationAudit(accepted: engine.acceptedUsageEvents, duplicates: engine.duplicateUsageEvents,
                                groups: value.groups.count, outputTokens: engine.windowOutputTokens(at: now),
                                rateTimesWindow: value.rate.map { $0.outputTokensPerSecond * TokenSpeedSnapshot.windowSeconds })
    }

    private func ensureWatcher() {
        guard watchFileEvents, watcher?.isActive != true else { return }
        watcher = TokenSpeedFileWatcher(homePath: homePath) { [weak self] changes in
            Task.detached(priority: .utility) { [weak self] in await self?.receive(changes) }
        }
    }

    func receive(_ changes: TokenSpeedFileWatcher.Changes, at now: Date = Date()) {
        guard started, !stopped else { return }
        if changes.rootChanged {
            watcher?.stop(); watcher = nil
            sourceAvailable = false
            hotProbePaths.removeAll()
            knownProbePaths.removeAll()
            coldProbeIndex = 0
        }
        var overflow = changes.lostEvents || changes.rootChanged
        for path in changes.paths {
            if pending.count < TokenSpeedFileWatcher.pathLimit {
                pending.insert(path)
            } else if !pending.contains(path) {
                overflow = true
            }
        }
        if overflow {
            markGap(at: now)
            // A dropped-event callback may contain no paths to drive a batch.
            // Immediately withdraw a previously observed zero, before repair.
            publish(at: now)
        }
        if overflow || changes.needsReconcile { scheduleReconciliationSoon() }
        scheduleBatch()
    }

    private func scheduleBatch() {
        guard automatic, !pending.isEmpty, batchTask == nil else { return }
        batchTask = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
            await self?.drainBatch()
        }
    }

    private func drainBatch() {
        batchTask = nil
        guard !stopped else { return }
        let batch = Array(pending.prefix(Self.batchFiles))
        pending.subtract(batch)
        _ = readChangedPaths(batch, at: Date())
        scheduleBatch()
    }

    private func scheduleReconciliationSoon() {
        guard automatic, reconcileSoonTask == nil else { return }
        let earliest = lastReconciliation.addingTimeInterval(lowPower ? 30 : 12)
        let delay = max(0.7, earliest.timeIntervalSinceNow)
        reconcileSoonTask = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            await self?.reconcileAfterEvent()
        }
    }

    private func reconcileAfterEvent() {
        reconcileSoonTask = nil
        reconcile(initial: false, at: Date())
    }

    private func schedulePeriodicReconciliation() {
        reconcileTask?.cancel()
        let interval: Duration = .seconds(watcher?.isActive == true ? (lowPower ? 300 : 120) : (lowPower ? 90 : 45))
        reconcileTask = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: interval) } catch { return }
            await self?.reconcilePeriodically()
        }
    }

    private func reconcilePeriodically() {
        guard !stopped else { return }
        // A directory-change repair may have just done the same work.
        if Date().timeIntervalSince(lastReconciliation) >= 12 {
            reconcile(initial: false, at: Date())
        }
        schedulePeriodicReconciliation()
    }

    private func probeInterval(at now: Date) -> Double {
        let recent = hotProbePaths.values.max().map { now.timeIntervalSince($0) < 60 } ?? false
        return recent ? (lowPower ? 3.0 : 1.5) : (lowPower ? 10.0 : 5.0)
    }

    /// FSEvents discovers paths but does not reliably emit appends while the
    /// writer retains its FD. Check recent paths plus a rotating slice of
    /// known colder paths; an unchanged file opens no descriptor and does not
    /// publish a snapshot. This timer is separate from the active 1Hz UI tick.
    private func scheduleHotProbe() {
        guard automatic, !stopped, hotProbeTask == nil,
              !hotProbePaths.isEmpty || !knownProbePaths.isEmpty else { return }
        let seconds = probeInterval(at: Date())
        hotProbeTask = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            await self?.probeHotPaths()
        }
    }

    private func probeHotPaths() {
        guard !Task.isCancelled, !stopped else { return }
        hotProbeTask = nil
        let now = Date()
        let hot = Set(hotProbePaths.keys)
        var immediateReads = 0
        for path in hot { probe(path, at: now, immediateReads: &immediateReads) }
        if !knownProbePaths.isEmpty {
            var cold = 0
            var advanced = 0
            while cold < Self.coldProbeLimit && advanced < knownProbePaths.count {
                coldProbeIndex %= knownProbePaths.count
                let path = knownProbePaths[coldProbeIndex]
                coldProbeIndex += 1
                advanced += 1
                guard !hot.contains(path) else { continue }
                cold += 1
                probe(path, at: now, immediateReads: &immediateReads)
            }
        }
        if immediateReads > 0 { publish(at: Date()) }
        scheduleBatch()
        scheduleHotProbe()
    }

    private func probe(_ path: String, at now: Date, immediateReads: inout Int) {
        readAudit.metadataProbes += 1
        guard let facts = Facts(path: path) else {
            if errno == ENOENT { hotProbePaths.removeValue(forKey: path) }
            return
        }
        guard cursors[facts.identity]?.facts != facts || paths[path] != facts.identity else { return }
        readAudit.probeChanges += 1
        rememberProbePath(path, modifiedAt: facts.modifiedAt)
        if immediateReads < Self.batchFiles {
            immediateReads += 1
            process(path: path, at: now, probedFacts: facts)
        } else {
            addRepairPath(path, at: now)
        }
    }

    private func rememberProbePath(_ path: String, modifiedAt: Date) {
        if hotProbePaths[path] == nil, hotProbePaths.count >= Self.hotProbeLimit {
            guard let oldest = hotProbePaths.min(by: { $0.value < $1.value }), modifiedAt > oldest.value else { return }
            hotProbePaths.removeValue(forKey: oldest.key)
        }
        hotProbePaths[path] = modifiedAt
    }

    /// Reconciliation enumerates names and stats only except for the capped
    /// startup hot set. No full rollout is ever read, including after overflow.
    private func reconcile(initial: Bool, at now: Date) {
        guard !stopped else { return }
        if automatic && !initial {
            let resolved = Self.canonicalPath(configuredHome)
            if resolved != homePath { watcher?.stop(); watcher = nil }
            homePath = resolved
            roots = ["sessions", "archived_sessions"].map { homePath + "/" + $0 }
            ensureWatcher()
        }
        lastReconciliation = now
        var discovered: [String: Identity] = [:]
        var hot: [(path: String, facts: Facts)] = []
        var available = false
        var enumerationError = false
        for root in roots {
            guard let directory = Self.fileStat(root) else {
                if errno != ENOENT { enumerationError = true }
                continue
            }
            guard directory.st_mode & S_IFMT == S_IFDIR,
                  Darwin.access(root, R_OK | X_OK) == 0,
                  let files = FileManager.default.enumerator(at: URL(fileURLWithPath: root, isDirectory: true),
                      includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants],
                      errorHandler: { _, _ in enumerationError = true; return true }) else {
                enumerationError = true
                continue
            }
            available = true
            for case let url as URL in files {
                guard !Task.isCancelled else { return }
                let path = normalizedPath(url.path)
                guard path.hasSuffix(".jsonl"), let facts = Facts(path: path) else { continue }
                discovered[path] = facts.identity
                rememberProbePath(path, modifiedAt: facts.modifiedAt)
                if let cursor = cursors[facts.identity] {
                    if cursor.facts != facts { addRepairPath(path, at: now) }
                } else if initial || facts.modifiedAt <= startedAt {
                    // Historical paths cost no body reads unless recently hot
                    // or subsequently changed. Old creation dates aren't skipped.
                    cursors[facts.identity] = Cursor(facts: facts, offset: facts.size, needsBaseline: true,
                                                    sessionID: Self.fallbackID(path))
                    if initial && now.timeIntervalSince(facts.modifiedAt) < 120 {
                        hot.append((path, facts))
                        if hot.count > Self.initialHotFiles * 2 {
                            hot = Array(hot.sorted { $0.facts.modifiedAt > $1.facts.modifiedAt }.prefix(Self.initialHotFiles))
                        }
                    }
                } else {
                    addRepairPath(path, at: now)
                }
            }
        }
        if initial { readAudit.baselineFiles = discovered.count }
        if available {
            // Retain moved/unlinked identities for one reconciliation grace
            // interval so archive renames never replay already-observed lines.
            let seen = Set(discovered.values).union(paths.values)
            cursors = cursors.filter { seen.contains($0.key) }
            paths = discovered
            hotProbePaths = hotProbePaths.filter { discovered[$0.key] != nil }
            knownProbePaths = discovered.keys.sorted()
        }
        sourceAvailable = available
        reconciliationPartial = enumerationError
        if enumerationError { markGap(at: now) }
        for item in hot.sorted(by: { $0.facts.modifiedAt > $1.facts.modifiedAt }).prefix(Self.initialHotFiles) {
            guard !Task.isCancelled else { return }
            guard var cursor = cursors[item.facts.identity] else { continue }
            let fd = openFile(item.path)
            guard fd >= 0 else { markGap(at: now); continue }
            defer { closeFile(fd) }
            guard let opened = Facts(descriptor: fd), opened.identity == item.facts.identity,
                  opened.size >= cursor.offset else { continue }
            if seed(fd, cursor: &cursor) { cursors[opened.identity] = cursor } else { markGap(at: now) }
        }
        readTitles()
        publish(at: now)
        scheduleBatch()
        scheduleHotProbe()
    }

    private func addRepairPath(_ path: String, at now: Date) {
        if pending.count < TokenSpeedFileWatcher.pathLimit {
            pending.insert(path)
        } else if !pending.contains(path) {
            markGap(at: now)
        }
    }

    /// Also the deterministic input seam for synthetic tests. All supplied
    /// paths are still confined to the two rollout roots and regular files.
    @discardableResult
    func readChangedPaths(_ changedPaths: [String], at now: Date) -> TokenSpeedSnapshot {
        guard started, !stopped else { return .unavailable }
        for path in changedPaths.prefix(Self.batchFiles) { process(path: path, at: now) }
        scheduleHotProbe()
        return publish(at: automatic ? Date() : now)
    }

    private func process(path suppliedPath: String, at now: Date, probedFacts: Facts? = nil) {
        let path = normalizedPath(suppliedPath)
        if path == homePath + "/session_index.jsonl" { readTitles(); return }
        guard path.hasSuffix(".jsonl"), !path.split(separator: "/").contains(".."),
              roots.contains(where: { path.hasPrefix($0 + "/") }) else { return }
        guard let facts = probedFacts ?? Facts(path: path) else {
            // Keep the last identity through the next directory reconciliation.
            // Rename events can arrive as unlink followed by create.
            if let stat = Self.fileStat(path), stat.st_mode & S_IFMT == S_IFREG { markGap(at: now) }
            return
        }
        let previousPathIdentity = paths[path]
        rememberProbePath(path, modifiedAt: facts.modifiedAt)
        if let cursor = cursors[facts.identity], cursor.facts == facts, cursor.offset == facts.size {
            if previousPathIdentity == nil { knownProbePaths.append(path) }
            paths[path] = facts.identity
            sourceAvailable = true
            return
        }
        let fd = openFile(path)
        guard fd >= 0 else { markGap(at: now); return }
        defer { closeFile(fd) }
        guard let opened = Facts(descriptor: fd), opened.identity == facts.identity else {
            // The writer rotated between lstat and open. Retry via reconciliation.
            markGap(at: now)
            scheduleReconciliationSoon()
            return
        }
        sourceAvailable = true
        let unknownOldFile = cursors[opened.identity] == nil && opened.modifiedAt <= startedAt
        var cursor = cursors[opened.identity] ?? Cursor(facts: opened, offset: unknownOldFile ? opened.size : 0,
                                                        needsBaseline: unknownOldFile, sessionID: Self.fallbackID(path))
        let rewritten = opened.size < cursor.offset || (cursor.offset > 0 && !hasContinuity(fd, cursor: cursor))
        let replaced = previousPathIdentity.map { $0 != opened.identity } ?? false
        if rewritten || (replaced && cursors[opened.identity] == nil) {
            // A replaced file may be a copied continuation. Re-establish a
            // bounded baseline, never replay replacement history.
            cursor = Cursor(facts: opened, offset: opened.size, needsBaseline: true,
                            sessionID: Self.fallbackID(path))
            markGap(at: now)
        }
        if cursor.needsBaseline && !seed(fd, cursor: &cursor) { markGap(at: now); return }
        if opened.size - cursor.offset > Int64(Self.appendBytes) {
            // Tool transcripts can append megabytes at once. Do not stream
            // their backlog or discard supported new records at the end.
            if cursor.offset == 0 { _ = seedMetadata(fd, through: opened.size, cursor: &cursor) }
            cursor.offset = opened.size - Int64(Self.appendBytes)
            cursor.partial = Data()
            cursor.droppingLine = Self.read(fd, offset: cursor.offset - 1, count: 1)?.first != 0x0a
            markGap(at: now)
        }
        if opened.size > cursor.offset {
            let count = Int(opened.size - cursor.offset)
            guard let bytes = Self.read(fd, offset: cursor.offset, count: count) else { markGap(at: now); return }
            readAudit.changedBytes += bytes.count
            ingest(bytes, cursor: &cursor, mode: .live)
            cursor.offset = opened.size
            cursor.edge = Self.read(fd, offset: max(0, cursor.offset - Int64(Self.continuityBytes)),
                                    count: min(Int(cursor.offset), Self.continuityBytes))
        }
        cursor.facts = opened
        if previousPathIdentity == nil { knownProbePaths.append(path) }
        paths[path] = opened.identity
        cursors[opened.identity] = cursor
    }

    private func seed(_ fd: Int32, cursor: inout Cursor) -> Bool {
        // Parse just the head metadata first, then the newest bounded tail
        // observations. A baseline updates counters only, never live speed.
        let tailCount = Int(min(cursor.offset, Int64(Self.tailBytes)))
        let start = cursor.offset - Int64(tailCount)
        guard let tail = Self.read(fd, offset: start, count: tailCount) else { return false }
        readAudit.baselineBytes += tail.count
        if start > 0 && !seedMetadata(fd, through: cursor.offset, cursor: &cursor) { return false }
        // The first tail byte can be mid-line. Check one preceding byte so
        // a real boundary won't drop the first complete observation.
        cursor.partial = Data()
        cursor.droppingLine = start > 0 && Self.read(fd, offset: start - 1, count: 1)?.first != 0x0a
        ingest(tail, cursor: &cursor, mode: .baseline)
        cursor.edge = Data(tail.suffix(Self.continuityBytes))
        cursor.needsBaseline = false
        return true
    }

    private func seedMetadata(_ fd: Int32, through limit: Int64, cursor: inout Cursor) -> Bool {
        let count = Int(min(limit, Int64(Self.headBytes)))
        guard let head = Self.read(fd, offset: 0, count: count) else { return false }
        readAudit.baselineBytes += head.count
        var metadataCursor = Cursor(facts: cursor.facts, offset: 0, needsBaseline: false, sessionID: cursor.sessionID)
        ingest(head, cursor: &metadataCursor, mode: .baseline, onlyMetadata: true)
        cursor.sessionID = metadataCursor.sessionID
        return true
    }

    private func hasContinuity(_ fd: Int32, cursor: Cursor) -> Bool {
        guard let edge = cursor.edge, !edge.isEmpty else { return true }
        return Self.read(fd, offset: cursor.offset - Int64(edge.count), count: edge.count) == edge
    }

    private func ingest(_ data: Data, cursor: inout Cursor, mode: TokenSpeedIngestionMode, onlyMetadata: Bool = false) {
        var begin = data.startIndex
        while begin < data.endIndex {
            let newline = data[begin...].firstIndex(of: 0x0a)
            let end = newline ?? data.endIndex
            if !cursor.droppingLine {
                if cursor.partial.count + (end - begin) > Self.lineBytes {
                    // Large response/tool payloads are not token records. Do
                    // not buffer them or mistake their suffix for a record.
                    cursor.partial = Data()
                    cursor.droppingLine = true
                } else {
                    cursor.partial.append(contentsOf: data[begin..<end])
                    if newline != nil, let record = TokenSpeedLogParser.parse(cursor.partial) {
                        if case .metadata = record.kind {
                            cursor.sessionID = record.threadID ?? cursor.sessionID
                            engine.ingest(record, sessionID: cursor.sessionID, mode: mode)
                        } else if !onlyMetadata {
                            engine.ingest(record, sessionID: cursor.sessionID, mode: mode)
                        }
                    }
                }
            }
            guard let newline else { break }
            cursor.partial = Data()
            cursor.droppingLine = false
            begin = data.index(after: newline)
        }
    }

    private func markGap(at now: Date) {
        readAudit.sourceGaps += 1
        gapUntil = max(gapUntil, now.addingTimeInterval(TokenSpeedSnapshot.windowSeconds))
        scheduleGapExpiry()
    }

    private func scheduleGapExpiry() {
        guard automatic, gapExpiryTask == nil else { return }
        let remaining = max(0, gapUntil.timeIntervalSinceNow)
        gapExpiryTask = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            await self?.expireGap()
        }
    }

    private func expireGap() {
        gapExpiryTask = nil
        guard !stopped else { return }
        let now = Date()
        if now < gapUntil { scheduleGapExpiry() }
        else { publish(at: now) }
    }

    /// Read just the whitelisted `id`/`thread_name` records, never prompts or
    /// the state DB. The ordinary small index is read once; subsequent reads
    /// start at the last complete line. Oversized indexes are tail-bounded.
    private func readTitles() {
        let path = homePath + "/session_index.jsonl"
        guard let facts = Facts(path: path), facts != titleCursor?.facts else { return }
        let fd = openFile(path)
        guard fd >= 0 else { return }
        defer { closeFile(fd) }
        guard let opened = Facts(descriptor: fd), opened.identity == facts.identity else { return }
        var offset = max(0, opened.size - Int64(Self.titleIndexBytes))
        var atBoundary = offset == 0
        if let previous = titleCursor, previous.facts.identity == opened.identity,
           previous.completeOffset >= offset, previous.completeOffset <= opened.size,
           previous.edge == Self.read(fd, offset: previous.completeOffset - Int64(previous.edge.count), count: previous.edge.count) {
            offset = previous.completeOffset
            atBoundary = true
        }
        guard let bytes = Self.read(fd, offset: offset, count: Int(opened.size - offset)) else { return }
        readAudit.metadataBytes += bytes.count
        if !atBoundary { atBoundary = Self.read(fd, offset: offset - 1, count: 1)?.first == 0x0a }
        let last = bytes.lastIndex(of: 0x0a)
        let completeOffset = last.map { offset + Int64($0 + 1) } ?? (atBoundary ? offset : 0)
        if let last {
            let start = atBoundary ? bytes.startIndex : bytes.index(after: bytes.firstIndex(of: 0x0a) ?? last)
            var titles: [String: String] = [:]
            for line in bytes[start..<bytes.index(after: last)].split(separator: 0x0a) where line.count <= Self.lineBytes {
                guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      let id = object["id"] as? String, !id.isEmpty, id.count <= 256,
                      let title = object["thread_name"] as? String, !title.isEmpty else { continue }
                titles[id] = String(title.prefix(500))
            }
            if !titles.isEmpty { engine.updateTitles(titles) }
        }
        let edgeCount = Int(min(completeOffset, Int64(Self.continuityBytes)))
        if let edge = Self.read(fd, offset: completeOffset - Int64(edgeCount), count: edgeCount) {
            titleCursor = TitleCursor(facts: opened, completeOffset: completeOffset, edge: edge)
        }
    }

    @discardableResult
    private func publish(at now: Date) -> TokenSpeedSnapshot {
        let value = currentSnapshot(at: now)
        if value != lastPublished {
            lastPublished = value
            deliver(value)
        }
        if automatic && value.needsTick && tickTask == nil {
            tickTask = Task(priority: .utility) { [weak self] in
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                await self?.tick()
            }
        } else if !value.needsTick {
            tickTask?.cancel()
            tickTask = nil
        }
        return value
    }

    private func currentSnapshot(at now: Date) -> TokenSpeedSnapshot {
        let coldCount = max(0, knownProbePaths.count - hotProbePaths.count)
        let coldCycles = ceil(Double(coldCount) / Double(Self.coldProbeLimit))
        let incompleteSweep = automatic && coldCycles * probeInterval(at: now) > TokenSpeedSnapshot.windowSeconds
        return engine.snapshot(at: now, sourceAvailable: sourceAvailable,
                               sourcePartial: reconciliationPartial || now < gapUntil || incompleteSweep
                                   || (automatic && watcher?.isActive != true))
    }

    private func tick() {
        tickTask = nil
        guard !stopped else { return }
        publish(at: Date())
    }

    private static func canonicalPath(_ url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { pointer -> String in
            guard let pointer, let resolved = Darwin.realpath(pointer, nil) else { return url.path }
            defer { free(resolved) }
            return String(cString: resolved)
        }
    }

    private func normalizedPath(_ path: String) -> String {
        if path.hasPrefix(configuredHome.path + "/"), configuredHome.path != homePath {
            return homePath + path.dropFirst(configuredHome.path.count)
        }
        if homePath.hasPrefix("/private/"), path.hasPrefix(homePath.dropFirst(8) + "/") {
            return "/private" + path
        }
        return path
    }

    private static func fallbackID(_ path: String) -> String {
        let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let candidate = String(stem.suffix(36))
        return UUID(uuidString: candidate) != nil ? candidate : stem
    }

    private static func fileStat(_ path: String) -> stat? {
        var info = stat()
        return Darwin.lstat(path, &info) == 0 ? info : nil
    }

    private func openFile(_ path: String) -> Int32 {
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if fd >= 0 {
            readAudit.openReadHandles += 1
            readAudit.peakReadHandles = max(readAudit.peakReadHandles, readAudit.openReadHandles)
        }
        return fd
    }

    private func closeFile(_ fd: Int32) {
        Darwin.close(fd)
        readAudit.openReadHandles -= 1
    }

    private static func read(_ fd: Int32, offset: Int64, count: Int) -> Data? {
        guard count > 0 else { return Data() }
        var bytes = Data(count: count)
        let success = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return false }
            var copied = 0
            while copied < count {
                let read = Darwin.pread(fd, base.advanced(by: copied), count - copied, offset + Int64(copied))
                if read < 0 && errno == EINTR { continue }
                guard read > 0 else { return false }
                copied += read
            }
            return true
        }
        return success ? bytes : nil
    }

    private struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
        let birthSeconds: Int
        let birthNanoseconds: Int
    }

    private struct Facts: Equatable {
        let identity: Identity
        let size: Int64
        let modifiedAt: Date

        init?(path: String) {
            guard let info = TokenSpeedLogMonitor.fileStat(path) else { return nil }
            self.init(info)
        }

        init?(descriptor: Int32) {
            var info = stat()
            guard Darwin.fstat(descriptor, &info) == 0 else { return nil }
            self.init(info)
        }

        private init?(_ info: stat) {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { return nil }
            identity = Identity(device: info.st_dev, inode: info.st_ino, birthSeconds: info.st_birthtimespec.tv_sec,
                                birthNanoseconds: info.st_birthtimespec.tv_nsec)
            size = info.st_size
            modifiedAt = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
        }
    }

    private struct Cursor {
        var facts: Facts
        var offset: Int64
        var needsBaseline: Bool
        var sessionID: String
        var edge: Data?
        var partial = Data()
        var droppingLine = false
    }

    private struct TitleCursor {
        let facts: Facts
        let completeOffset: Int64
        let edge: Data
    }
}
