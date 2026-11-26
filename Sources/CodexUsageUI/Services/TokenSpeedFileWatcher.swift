import CoreServices
import Foundation

/// One path-granular stream for both rollout roots. No file-level descriptors
/// are retained, and the callback never opens files or forwards unrelated paths.
final class TokenSpeedFileWatcher {
    struct Changes: Sendable {
        var paths: Set<String> = []
        var needsReconcile = false
        var lostEvents = false
        var rootChanged = false
    }

    static let pathLimit = 256
    private var stream: FSEventStreamRef?
    var isActive: Bool { stream != nil }

    init(homePath: String, changed: @escaping @Sendable (Changes) -> Void) {
        guard FileManager.default.fileExists(atPath: homePath) else { return }
        let callback = Callback(home: homePath, changed: changed)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(callback).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<Callback>.fromOpaque(pointer).retain()
                return pointer
            }, release: { pointer in
                if let pointer { Unmanaged<Callback>.fromOpaque(pointer).release() }
            }, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            guard let info else { return }
            let callback = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
            let values = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            var result = Changes()
            let lossFlags = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs
                | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged)
            let directoryFlags = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated
                | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed)
            for index in 0..<count {
                let flag = flags[index]
                if flag & lossFlags != 0 {
                    result.needsReconcile = true
                    result.lostEvents = true
                }
                if flag & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0 { result.rootChanged = true }
                let path = String(cString: values[index])
                guard callback.includes(path) else { continue }
                if path.hasSuffix(".jsonl") && flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) == 0 {
                    if result.paths.count < TokenSpeedFileWatcher.pathLimit {
                        result.paths.insert(path)
                    } else if !result.paths.contains(path) {
                        result.needsReconcile = true
                        result.lostEvents = true
                    }
                } else if flag & directoryFlags != 0 {
                    result.needsReconcile = true
                }
            }
            if !result.paths.isEmpty || result.needsReconcile { callback.changed(result) }
        }, &context, [homePath] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.45, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "com.kevinchen.CodexUsageMonitor.token-speed-files", qos: .utility))
        if !FSEventStreamStart(stream) { stop() }
    }

    deinit { stop() }

    func stop() {
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private final class Callback {
        let roots: [String]
        let titleIndex: String
        let changed: @Sendable (Changes) -> Void

        init(home: String, changed: @escaping @Sendable (Changes) -> Void) {
            roots = [home + "/sessions", home + "/archived_sessions"]
            titleIndex = home + "/session_index.jsonl"
            self.changed = changed
        }

        func includes(_ path: String) -> Bool {
            path == titleIndex || roots.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
    }
}
