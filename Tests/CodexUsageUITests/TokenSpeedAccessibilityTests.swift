import AppKit
import SwiftUI
import Testing
@testable import CodexUsageUI

/// Read the test process's own SwiftUI accessibility tree. Never query a
/// production app or require system Accessibility permissions.
@Suite(.serialized)
struct TokenSpeedAccessibilityTests {
    @Test @MainActor
    func namedDisclosureAndExpandedMetricsAreReachableInBothLanguages() async throws {
        guard ProcessInfo.processInfo.environment["CODEX_USAGE_NATIVE_AX_TESTS"] == "1" else { return }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        for language in AppLanguage.allCases {
            let collapsed = try await inspect(language: language, expanded: false)
            let expanded = try await inspect(language: language, expanded: true)
            let disclosure = "tokenSpeed.root.demo-root"
            let output = "tokenSpeed.detail.output.demo-root"
            let collapsedRow = try #require(collapsed[disclosure])
            #expect(collapsedRow.contains("Portfolio research"))
            #expect(collapsed[output] == nil)
            #expect(expanded[disclosure] != nil)
            #expect(expanded["tokenSpeed.child.demo-child"] != nil)

            let summary = try #require(expanded["tokenSpeed.summary"])
            #expect(summary.contains(language.text("local records", "本机")))
            #expect(summary.contains(language.text("24 tokens per second", "每秒 24 个 token")))
            let metrics = [
                ("input", language.text("Input (uncached)", "输入（未缓存）"), 200.0, 6_000 as Int64),
                ("cache", language.text("Cached input", "缓存输入"), 320.0, 9_600 as Int64),
                ("output", language.text("Output", "输出"), 24.0, 720 as Int64)
            ]
            for (id, name, expectedRate, expectedTotal) in metrics {
                let rate = try #require(expanded["tokenSpeed.detail.\(id).demo-root"])
                #expect(rate.contains(name))
                #expect(rate.contains(TokenSpeedFormat.spokenRate(expectedRate, language: language)))
                let total = try #require(expanded["tokenSpeed.detail.\(id).total.demo-root"])
                #expect(total.contains(name))
                #expect(total.contains(TokenSpeedFormat.totalsNumber(expectedTotal, language: language)))
            }
            let freshness = try #require(expanded["tokenSpeed.detail.freshness.demo-root"])
            #expect(freshness.contains(language.text("Last observed event", "最近观察到的事件")))
        }
    }

    @MainActor
    private func inspect(language: AppLanguage, expanded: Bool) async throws -> [String: String] {
        let content = RecentTasksContent(snapshot: .demo, tasks: [], language: language, tuning: .final,
                                         privacy: false, isDemo: true, initiallyExpanded: expanded)
        let width: CGFloat = 338
        let height: CGFloat = 410
        let host = NSHostingView(rootView: content
            .environment(\.accessibilityEnabled, true)
            .frame(width: width, height: height))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()

        var stack: [NSObject] = [host]
        var visited: Set<ObjectIdentifier> = []
        var result: [String: String] = [:]
        let debug = ProcessInfo.processInfo.environment["CODEX_USAGE_NATIVE_AX_DEBUG"] == "1"
        if debug { print("NATIVE_SPEED_AX language=\(language.rawValue) expanded=\(expanded)") }
        while let node = stack.popLast() {
            guard visited.insert(ObjectIdentifier(node)).inserted else { continue }
            try #require(visited.count <= 2_048, "The owned accessibility tree must be bounded")
            if let id = getter(node, "accessibilityIdentifier") as? String, id.hasPrefix("tokenSpeed.") {
                let label = getter(node, "accessibilityLabel") as? String ?? ""
                let value = getter(node, "accessibilityValue")
                let text = value as? String ?? (value as? NSAttributedString)?.string ?? ""
                result[id, default: ""] += "\n\(label)\n\(text)"
            }
            if debug {
                print("AX role=\(getter(node, "accessibilityRole") ?? "-") id=\(getter(node, "accessibilityIdentifier") ?? "-") label=\(getter(node, "accessibilityLabel") ?? "-") value=\(getter(node, "accessibilityValue") ?? "-")")
            }
            for relationship in ["accessibilityChildren", "accessibilityContents", "accessibilityVisibleChildren",
                                 "accessibilityChildrenInNavigationOrder", "accessibilityDisclosedRows"] {
                if let children = getter(node, relationship) as? [NSObject] {
                    stack.append(contentsOf: children.reversed())
                }
            }
        }
        return result
    }

    @MainActor
    private func getter(_ node: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard node.responds(to: selector) else { return nil }
        return node.perform(selector)?.takeUnretainedValue()
    }
}
