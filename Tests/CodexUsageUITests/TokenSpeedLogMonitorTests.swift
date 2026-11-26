import Darwin
import Foundation
import Testing
@testable import CodexUsageUI

struct TokenSpeedLogMonitorTests {
    @Test func baselinePartialLinesAndArchiveRenameDoNotReplayOutput() async throws {
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appending(path: "sessions/2026/01/02/old.jsonl")
        let archived = home.appending(path: "archived_sessions/old.jsonl")
        let started = Date()
        let historic = Self.usage(at: started.addingTimeInterval(-5), thread: "old", response: "history", output: 9_000)
        try historic.write(to: file)
        // A rollout's date directory and mtime do not limit discovery.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file.path)
        let monitor = TokenSpeedLogMonitor(home: home, startedAt: started, automatic: false)
        await monitor.start(at: started)
        let initial = await monitor.readAudit
        #expect(initial.baselineFiles == 1)
        #expect(initial.baselineBytes == 0)
        let oldPartial = Self.usage(at: started.addingTimeInterval(-1), thread: "old", response: "late-completion", output: 400)
        try Self.append(Data(oldPartial.dropLast()), to: file)
        let partial = await monitor.readChangedPaths([file.path], at: started.addingTimeInterval(1))
        #expect(partial.rate == nil)
        try Self.append(Data([10]), to: file)
        let completedHistorical = await monitor.readChangedPaths([file.path], at: started.addingTimeInterval(2))
        #expect(completedHistorical.rate == nil)

        let live = Self.usage(at: started.addingTimeInterval(3), thread: "old", response: "live", output: 60)
        try Self.append(live, to: file)
        let observed = await monitor.readChangedPaths([file.path], at: started.addingTimeInterval(4))
        #expect(observed.rate?.outputTokensPerSecond == 2)
        try FileManager.default.moveItem(at: file, to: archived)
        let moved = await monitor.readChangedPaths([file.path, archived.path, archived.path], at: started.addingTimeInterval(5))
        #expect(moved.rate?.outputTokensPerSecond == 2)
        // Old offsets are not carried across truncation or fed back as new work.
        try historic.write(to: archived)
        let truncated = await monitor.readChangedPaths([archived.path], at: started.addingTimeInterval(6))
        #expect(truncated.rate?.outputTokensPerSecond == 2)
        #expect(truncated.isPartial)
        let audit = await monitor.auditObservation(at: started.addingTimeInterval(6))
        #expect(audit.accepted == 1)
        #expect(audit.outputTokens == 60)
        let handles = await monitor.readAudit
        #expect(handles.openReadHandles == 0)
        #expect(handles.peakReadHandles == 1)
        await monitor.stop()
    }

    @Test func nativeFileEventsReadOldDateAndNewFileWithoutRetainingHandles() async throws {
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let old = home.appending(path: "sessions/2026/01/02/old.jsonl")
        let new = home.appending(path: "archived_sessions/new.jsonl")
        let started = Date().addingTimeInterval(-0.5)
        let oldHistory = Self.usage(at: started.addingTimeInterval(-90), thread: "old", response: "history", output: 9_000)
        try oldHistory.write(to: old)
        let capture = Capture()
        let monitor = TokenSpeedLogMonitor(home: home, startedAt: started, deliver: capture.receive)
        await monitor.start()
        let initial = await monitor.readAudit
        let live = Self.usage(at: Date(), thread: "old", response: "old-append", output: 30)
        try Self.append(Data(live.dropLast()), to: old)
        let partialDeadline = ContinuousClock.now.advanced(by: .seconds(8))
        while ContinuousClock.now < partialDeadline {
            let audit = await monitor.readAudit
            if audit.changedBytes > initial.changedBytes { break }
            try await Task.sleep(for: .milliseconds(80))
        }
        let partial = await monitor.readAudit
        #expect(partial.changedBytes > initial.changedBytes)
        #expect(capture.snapshot.rate == nil)
        try Self.append(Data([10]), to: old)
        try Self.usage(at: Date(), thread: "new", response: "new-created", output: 60).write(to: new)
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while capture.snapshot.rate?.outputTokensPerSecond != 3, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(80))
        }
        #expect(capture.snapshot.rate?.outputTokensPerSecond == 3)
        #expect(capture.snapshot.groups.count == 2)
        let audit = await monitor.readAudit
        #expect(audit.openReadHandles == 0)
        #expect(audit.peakReadHandles == 1)
        await monitor.stop()
    }

    @Test(arguments: [false, true]) func heldOpenWriterIsObservedWithoutWaitingForClose(cold: Bool) async throws {
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appending(path: "sessions/2026/01/02/long-open.jsonl")
        let started = Date().addingTimeInterval(-0.5)
        let history = Self.usage(at: started.addingTimeInterval(-90), thread: "long-open", response: "historic", output: 9_000)
        try history.write(to: file)
        if cold {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file.path)
            for index in 0..<40 {
                let newer = home.appending(path: "archived_sessions/newer-\(index).jsonl")
                try Data("{}\n".utf8).write(to: newer)
            }
        }
        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }
        try writer.seekToEnd()
        let capture = Capture()
        let monitor = TokenSpeedLogMonitor(home: home, startedAt: started, watchFileEvents: false, deliver: capture.receive)
        await monitor.start()
        try await Task.sleep(for: .milliseconds(900))
        let live = Self.usage(at: Date(), thread: "long-open", response: "before-close", output: 90)
        try writer.write(contentsOf: live)
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber
        #expect(size?.intValue == history.count + live.count)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while capture.snapshot.rate?.outputTokensPerSecond != 3, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(80))
        }
        #expect(capture.snapshot.rate?.outputTokensPerSecond == 3)
        let audit = await monitor.readAudit
        #expect(audit.changedBytes == live.count)
        #expect(audit.metadataProbes > 0)
        #expect(audit.probeChanges > 0)
        #expect(audit.openReadHandles == 0)
        await monitor.stop()
    }

    @Test func newlyCreatedRolloutIsDiscoveredWhileItsWriterStaysOpen() async throws {
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appending(path: "sessions/2026/01/02/new-open.jsonl")
        let capture = Capture()
        let monitor = TokenSpeedLogMonitor(home: home, deliver: capture.receive)
        await monitor.start()
        try await Task.sleep(for: .milliseconds(900))
        let fd = Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(S_IRUSR | S_IWUSR))
        try #require(fd >= 0)
        let writer = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? writer.close() }
        let live = Self.usage(at: Date(), thread: "new-open", response: "newly-created", output: 120)
        try writer.write(contentsOf: live)
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while capture.snapshot.rate?.outputTokensPerSecond != 4, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(80))
        }
        #expect(capture.snapshot.rate?.outputTokensPerSecond == 4)
        let audit = await monitor.readAudit
        #expect(audit.changedBytes == live.count)
        #expect(audit.openReadHandles == 0)
        await monitor.stop()
    }

    @Test func largeToolPayloadSkipsOnlyBacklogAndPreservesNewUsageInTail() async throws {
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appending(path: "sessions/2026/01/02/busy.jsonl")
        let started = Date()
        try Self.usage(at: started.addingTimeInterval(-10), thread: "busy", response: "history", output: 9_000).write(to: file)
        let monitor = TokenSpeedLogMonitor(home: home, startedAt: started, automatic: false)
        await monitor.start(at: started)
        var append = Data(repeating: 0x78, count: 2 * 1024 * 1024)
        append.append(10)
        append.append(Self.usage(at: started.addingTimeInterval(40), thread: "busy", response: "new-tail", output: 60))
        try Self.append(append, to: file)
        let snapshot = await monitor.readChangedPaths([file.path], at: started.addingTimeInterval(41))
        #expect(snapshot.rate?.outputTokensPerSecond == 2)
        #expect(snapshot.isPartial)
        let audit = await monitor.readAudit
        #expect(audit.changedBytes <= 512 * 1024)
        #expect(audit.sourceGaps == 1)
        await monitor.stop()
    }

    @Test func sessionTitlesAreReadFromTheBoundedIndexAndUpdatedIncrementally() async throws {
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let names = home.appending(path: "session_index.jsonl")
        let file = home.appending(path: "sessions/2026/01/02/known.jsonl")
        let started = Date()
        let original = Data((#"{"id":"known","thread_name":"Fixture Chat"}"# + "\n").utf8)
        try original.write(to: names)
        let monitor = TokenSpeedLogMonitor(home: home, startedAt: started, automatic: false)
        await monitor.start(at: started)
        let live = Self.usage(at: started.addingTimeInterval(1), thread: "known", response: "name-first", output: 30)
        try live.write(to: file)
        let named = await monitor.readChangedPaths([file.path], at: started.addingTimeInterval(2))
        #expect(named.groups.first?.title == "Fixture Chat")
        let renamed = Data((#"{"id":"known","thread_name":"Renamed Fixture"}"# + "\n").utf8)
        try Self.append(renamed, to: names)
        let changed = await monitor.readChangedPaths([names.path], at: started.addingTimeInterval(3))
        #expect(changed.groups.first?.title == "Renamed Fixture")
        let audit = await monitor.readAudit
        #expect(audit.metadataBytes == original.count + renamed.count)
        await monitor.stop()
    }

    @Test func eventLossWithdrawsHealthyIdleZeroImmediatelyForOneWindow() async throws {
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let started = Date()
        let capture = Capture()
        let monitor = TokenSpeedLogMonitor(home: home, startedAt: started, automatic: false, deliver: capture.receive)
        await monitor.start(at: started)
        let healthy = await monitor.readChangedPaths([], at: started.addingTimeInterval(40))
        #expect(healthy.rate?.outputTokensPerSecond == 0)
        #expect(!healthy.isPartial)
        await monitor.receive(.init(lostEvents: true), at: started.addingTimeInterval(41))
        #expect(capture.snapshot.rate == nil)
        #expect(capture.snapshot.isPartial)
        let stillPartial = await monitor.readChangedPaths([], at: started.addingTimeInterval(70))
        #expect(stillPartial.isPartial)
        let expired = await monitor.readChangedPaths([], at: started.addingTimeInterval(72))
        #expect(!expired.isPartial)
        #expect(expired.rate?.outputTokensPerSecond == 0)
        await monitor.receive(.init(rootChanged: true), at: started.addingTimeInterval(73))
        #expect(capture.snapshot == .unavailable)
        await monitor.stop()
    }

    @Test @MainActor func previewNeverReplacesItsIllustrativeSnapshot() async {
        let store = LiveTokenSpeedStore(previewOnly: true, home: URL(fileURLWithPath: "/does-not-exist"))
        store.start()
        await store.setSleeping(true)
        await store.setSleeping(false)
        await store.stop()
        #expect(store.snapshot == .demo)
    }

    @Test func readOnlyLiveTokenSpeedAudit() async throws {
        guard ProcessInfo.processInfo.environment["CODEX_TOKEN_SPEED_LIVE_AUDIT"] == "1" else { return }
        let started = Date()
        let monitor = TokenSpeedLogMonitor(home: CodexEnvironment.home(), startedAt: started)
        await monitor.start()
        let baseline = await monitor.readAudit
        let deadline = ContinuousClock.now.advanced(by: .seconds(45))
        var observation = await monitor.auditObservation()
        var checkedPositiveWindow = false
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .seconds(1))
            observation = await monitor.auditObservation()
            if let output = observation.outputTokens, let scaled = observation.rateTimesWindow, output > 0 {
                #expect(abs(Double(output) - scaled) < 0.001)
                checkedPositiveWindow = true
                break
            }
        }
        let final = await monitor.readAudit
        await monitor.stop()
        let elapsed = Date().timeIntervalSince(started)
        let outcome = checkedPositiveWindow ? "verified" : "no-positive-window-observed"
        let rawOutput = observation.outputTokens.map(String.init) ?? "unavailable"
        let scaled = observation.rateTimesWindow.map { String(format: "%.6f", $0) } ?? "unavailable"
        // No names, IDs, file paths, or event payloads are emitted.
        print("TOKEN_SPEED_LIVE_AUDIT \(outcome) elapsed_s=\(String(format: "%.2f", elapsed)) baseline_files=\(baseline.baselineFiles) baseline_rollout_bytes=\(baseline.baselineBytes) extra_baseline_bytes=\(final.baselineBytes - baseline.baselineBytes) changed_bytes=\(final.changedBytes) title_index_bytes=\(final.metadataBytes) accepted_events=\(observation.accepted) duplicate_events=\(observation.duplicates) groups=\(observation.groups) output_window_tokens=\(rawOutput) rate_times_30=\(scaled) source_gaps=\(final.sourceGaps) open_read_handles=\(final.openReadHandles) metadata_probes=\(final.metadataProbes) probe_changes=\(final.probeChanges)")
        #expect(final.openReadHandles == 0)
    }

    private static func temporaryHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        for path in ["sessions/2026/01/02", "archived_sessions"] {
            try FileManager.default.createDirectory(at: home.appending(path: path), withIntermediateDirectories: true)
        }
        return home
    }

    private static func append(_ data: Data, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    private static func usage(at date: Date, thread: String, response: String, output: Int) -> Data {
        let stamp = date.ISO8601Format(.init(includingFractionalSeconds: true))
        let payload = #"{"timestamp":"\#(stamp)","type":"token_usage_record","payload":{"thread_id":"\#(thread)","turn_id":"\#(thread)-turn","root_turn_id":"\#(thread)-turn","response_id":"\#(response)","usage":{"input_tokens":5,"cached_input_tokens":2,"output_tokens":\#(output)},"turn_token_usage":{"input_tokens":5,"cached_input_tokens":2,"output_tokens":\#(output)}}}"#
        return Data((payload + "\n").utf8)
    }

    private final class Capture: @unchecked Sendable {
        private let lock = NSLock()
        private var value = TokenSpeedSnapshot.empty
        var snapshot: TokenSpeedSnapshot { lock.withLock { value } }
        func receive(_ snapshot: TokenSpeedSnapshot) { lock.withLock { value = snapshot } }
    }
}
