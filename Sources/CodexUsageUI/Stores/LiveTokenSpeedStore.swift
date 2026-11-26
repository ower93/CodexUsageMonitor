import Combine
import Foundation

/// Owns only live speed presentation state. Observing this child does not
/// trigger quota, historical cost, analytics, or whole-popover updates.
@MainActor
public final class LiveTokenSpeedStore: ObservableObject {
    @Published public private(set) var snapshot: TokenSpeedSnapshot

    private let previewOnly: Bool
    private let home: URL
    private var enabled = false
    private var sleeping = false
    private var lowPower = false
    private var generation = UUID()
    private var worker: TokenSpeedLogMonitor?
    private var launch: Task<Void, Never>?
    private var shutdown: Task<Void, Never>?

    /// `home` is the Codex data directory (usually ~/.codex), not the user's
    /// home directory. Demo mode never starts or reads a local watcher.
    public init(previewOnly: Bool = false, home: URL? = nil) {
        self.previewOnly = previewOnly
        self.home = home ?? CodexEnvironment.home()
        snapshot = previewOnly ? .demo : .empty
    }

    public func start() {
        guard !previewOnly else { return }
        enabled = true
        activateIfNeeded()
    }

    public func stop() async {
        guard !previewOnly else { return }
        enabled = false
        await deactivate()
    }

    public func setSleeping(_ sleeping: Bool) async {
        guard !previewOnly, self.sleeping != sleeping else { return }
        self.sleeping = sleeping
        if sleeping {
            await deactivate()
        } else {
            activateIfNeeded()
        }
    }

    public func setLowPower(_ enabled: Bool) {
        lowPower = enabled
        guard let worker else { return }
        Task.detached(priority: .utility) { await worker.setLowPower(enabled) }
    }

    public func refresh() async {
        guard !previewOnly, enabled, !sleeping, let worker else { return }
        await worker.refresh()
    }

    private func activateIfNeeded() {
        guard enabled, !sleeping, worker == nil, shutdown == nil else { return }
        let generation = UUID()
        self.generation = generation
        if snapshot != .empty { snapshot = .empty }
        let worker = TokenSpeedLogMonitor(home: home, lowPower: lowPower) { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation, self.snapshot != value else { return }
                self.snapshot = value
            }
        }
        self.worker = worker
        launch = Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return }
            await worker.start()
        }
    }

    private func deactivate() async {
        generation = UUID()
        let worker = self.worker
        self.worker = nil
        launch?.cancel()
        launch = nil
        if snapshot != .unavailable { snapshot = .unavailable }
        if let worker {
            let shutdown = Task.detached(priority: .utility) { await worker.stop() }
            self.shutdown = shutdown
            await shutdown.value
            self.shutdown = nil
            activateIfNeeded()
        } else if let shutdown {
            await shutdown.value
        }
    }
}
