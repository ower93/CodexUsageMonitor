import Testing
@testable import CodexUsageUI

struct LaunchAtLoginRequestTests {
    @Test func onlyAnExplicitInstalledNonDemoLaunchCanRegister() {
        let path = "/Applications/CodexUsageMonitor.app"
        let id = "com.kevinchen.CodexUsageMonitor"
        let request = ["CodexUsageMonitor", "--enable-launch-at-login"]
        #expect(LaunchAtLoginRequest.shouldEnable(arguments: request, bundleIdentifier: id, bundlePath: path, isDemo: false))
        #expect(!LaunchAtLoginRequest.shouldEnable(arguments: [], bundleIdentifier: id, bundlePath: path, isDemo: false))
        #expect(!LaunchAtLoginRequest.shouldEnable(arguments: request, bundleIdentifier: id, bundlePath: path, isDemo: true))
        #expect(!LaunchAtLoginRequest.shouldEnable(arguments: request, bundleIdentifier: id, bundlePath: "/tmp/CodexUsageMonitor.app", isDemo: false))
        #expect(!LaunchAtLoginRequest.shouldEnable(arguments: request, bundleIdentifier: id + ".qa", bundlePath: path, isDemo: false))
    }
}
