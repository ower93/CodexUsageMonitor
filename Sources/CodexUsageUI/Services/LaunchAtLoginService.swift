import Foundation
import ServiceManagement

public enum LaunchAtLoginState: String, Equatable, Sendable {
    case disabled
    case enabled
    case requiresApproval

    var isOn: Bool {
        self != .disabled
    }
}

@MainActor
public enum LaunchAtLoginService {
    public static var state: LaunchAtLoginState {
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        default:
            return .disabled
        }
    }

    @discardableResult
    public static func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginState {
        let service = SMAppService.mainApp
        if enabled {
            switch service.status {
            case .notRegistered, .notFound:
                try service.register()
            case .enabled, .requiresApproval:
                break
            @unknown default:
                try service.register()
            }
        } else {
            switch service.status {
            case .enabled, .requiresApproval:
                try service.unregister()
            case .notRegistered, .notFound:
                break
            @unknown default:
                try service.unregister()
            }
        }
        return state
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// Explicit opt-in for local installation tooling. Preview/test bundles and
/// normal launches cannot silently register a temporary login item.
public enum LaunchAtLoginRequest {
    public static func shouldEnable(arguments: [String], bundleIdentifier: String?,
                                    bundlePath: String, isDemo: Bool) -> Bool {
        !isDemo && arguments.contains("--enable-launch-at-login")
            && bundleIdentifier == "com.kevinchen.CodexUsageMonitor"
            && URL(fileURLWithPath: bundlePath).resolvingSymlinksInPath().path
                == "/Applications/CodexUsageMonitor.app"
    }
}
