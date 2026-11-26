import Darwin
import Foundation
import Testing
@testable import CodexUsageUI

/// Opt-in, read-only component profiling. This does not launch an app-server,
/// read a cost ledger, change the network, or measure battery energy.
struct TokenSpeedResourceTests {
    @Test func readOnlyObserverResourceSample() async throws {
        guard ProcessInfo.processInfo.environment["CODEX_TOKEN_SPEED_RESOURCE_AUDIT"] == "1" else { return }
        let baselineCPU = Self.cpuSeconds()
        let baselineStart = ContinuousClock.now
        try await Task.sleep(for: .seconds(5))
        let baselineDuration = Self.seconds(baselineStart.duration(to: .now))
        let idleCPUPercent = (Self.cpuSeconds() - baselineCPU) / baselineDuration * 100
        let initialRSS = Self.rssBytes()
        let initialFD = Self.fileDescriptors()
        let worker = TokenSpeedLogMonitor(home: CodexEnvironment.home())
        let startup = ContinuousClock.now
        await worker.start()
        let startupSeconds = Self.seconds(startup.duration(to: .now))
        let baseline = await worker.readAudit
        let sampleCPU = Self.cpuSeconds()
        let sampleStart = ContinuousClock.now
        var peakRSS = Self.rssBytes()
        var peakFD = Self.fileDescriptors()
        var positiveWindows = 0
        for _ in 0..<20 {
            try await Task.sleep(for: .seconds(2))
            peakRSS = max(peakRSS, Self.rssBytes())
            peakFD = max(peakFD, Self.fileDescriptors())
            let observed = await worker.auditObservation()
            if let value = observed.outputTokens, value > 0 {
                positiveWindows += 1
                let scaled = try #require(observed.rateTimesWindow)
                #expect(abs(scaled - Double(value)) < 0.001)
            }
        }
        let elapsed = Self.seconds(sampleStart.duration(to: .now))
        let cpuPercent = (Self.cpuSeconds() - sampleCPU) / elapsed * 100
        let final = await worker.readAudit
        await worker.stop()
        try await Task.sleep(for: .milliseconds(100))
        let finalFD = Self.fileDescriptors()
        #expect(final.openReadHandles == 0)
        #expect(finalFD <= initialFD + 2)
        // Summaries only: no thread names, IDs, paths, or transcript content.
        print("TOKEN_SPEED_RESOURCE samples=20 elapsed_s=\(elapsed) startup_s=\(startupSeconds) idle_cpu_percent=\(idleCPUPercent) observer_cpu_percent=\(cpuPercent) initial_rss_bytes=\(initialRSS) peak_rss_bytes=\(peakRSS) rss_growth_bytes=\(Int64(peakRSS) - Int64(initialRSS)) initial_fd=\(initialFD) peak_fd=\(peakFD) stopped_fd=\(finalFD) baseline_files=\(baseline.baselineFiles) baseline_rollout_bytes=\(baseline.baselineBytes) changed_bytes=\(final.changedBytes) positive_windows=\(positiveWindows) source_gaps=\(final.sourceGaps)")
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    private static func rssBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(info.resident_size) : 0
    }

    private static func fileDescriptors() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
