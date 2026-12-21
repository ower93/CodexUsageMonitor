import AppKit
import CodexUsageUI
import Combine

@MainActor
final class StatusBarController: NSObject {
    private let store: UsageStore
    private let refresh: () -> Void
    private let statusItem: NSStatusItem
    private var panelController: TransparentUsagePanelController!
    private var analyticsController: AnalyticsWindowController?
    private var speedObserver: AnyCancellable?
    private let updater: AppUpdateController

    init(store: UsageStore, refresh: @escaping () -> Void) {
        self.store = store
        self.refresh = refresh
        updater = AppUpdateController(enabled: !store.isDemo)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        panelController = TransparentUsagePanelController(
            store: store,
            statusItem: statusItem,
            refresh: refresh,
            openAnalytics: { [weak self] in self?.openAnalytics() },
            visibilityDidChange: { [weak self] isVisible in
                self?.statusItem.button?.highlight(isVisible)
            }
        )
        configureStatusButton()
        observeTokenSpeed()
    }

    func presentDemoPanel() {
        if store.isDemo { panelController.toggle() }
    }

    func tearDown() {
        panelController.tearDown()
        analyticsController?.close()
        analyticsController = nil
        speedObserver?.cancel()
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        let image = NSImage(
            systemSymbolName: "gauge.with.dots.needle.67percent",
            accessibilityDescription: store.language.appTitle
        )
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading
        button.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        button.target = self
        button.action = #selector(handleStatusItemAction)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityIdentifier("tokenSpeed.menu")
    }

    private func observeTokenSpeed() {
        let isDemo = store.isDemo
        speedObserver = store.tokenSpeed.$snapshot
            .combineLatest(store.menuQuotaPublisher, store.$language.removeDuplicates())
            .map { snapshot, quota, language in
                UsageMenuPresentation(quota: quota, speed: snapshot, language: language, isDemo: isDemo)
            }
            .removeDuplicates()
            .sink { [weak self] presentation in
                // Use the published values: @Published emits in willSet.
                self?.applyStatusPresentation(presentation)
            }
    }

    private func applyStatusPresentation(_ presentation: UsageMenuPresentation) {
        guard let button = statusItem.button else { return }
        let title = " \(presentation.title)"
        if button.title != title { button.title = title }
        button.toolTip = presentation.tooltip
        button.setAccessibilityLabel(presentation.accessibilityLabel)
    }

    @objc
    private func handleStatusItemAction() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu()
        } else {
            panelController.toggle()
        }
    }

    private func showContextMenu() {
        let menu = NSMenu()
        let refresh = NSMenuItem(
            title: store.language.refreshUsage,
            action: #selector(refreshUsage),
            keyEquivalent: "r"
        )
        refresh.target = self
        menu.addItem(refresh)
        let analytics = NSMenuItem(title: store.language == .english ? "Open Analytics…" : "打开用量分析…",
                                   action: #selector(openAnalytics), keyEquivalent: "a")
        analytics.target = self
        menu.addItem(analytics)
        menu.addItem(updater.menuItem(english: store.language == .english))
        menu.addItem(.separator())
        let quit = NSMenuItem(
            title: store.language.quitApplication,
            action: #selector(quitApplication),
            keyEquivalent: "q"
        )
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc
    private func refreshUsage() {
        refresh()
    }

    @objc func openAnalytics() {
        if analyticsController == nil { analyticsController = AnalyticsWindowController(store: store, refresh: refresh) }
        analyticsController?.show()
    }

    @objc
    private func quitApplication() {
        NSApplication.shared.terminate(nil)
    }
}
