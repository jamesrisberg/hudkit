import AppKit
import ApplicationServices

/// The macOS permission to see and control other apps (moving windows, posting keys, a
/// filtering event tap): whether this app has it, how far it reaches, and where the user
/// grants it. The pane and the way to ask differ between macOS releases.
public enum HUDAccessibility {
    /// Whether this app holds the permission for at least one app.
    public static var isTrusted: Bool { AXIsProcessTrusted() }

    /// How far the grant reaches. From macOS 27.3 it can cover only the apps the user chose, and
    /// `isTrusted` is true for those too.
    public enum Scope: String, Sendable {
        case none, selectedApps, systemWide

        public static var current: Scope {
            guard HUDAccessibility.isTrusted else { return .none }
            if #available(macOS 27.3, *) {
                let options = [kAXTrustedCheckOptionTargetBundleIdentifier as String:
                               kAXTrustedCheckTargetAllApplications] as CFDictionary
                if !AXIsProcessTrustedWithOptions(options) { return .selectedApps }
            }
            return .systemWide
        }

        public var description: String {
            switch self {
            case .none: return "missing"
            case .selectedApps: return "selected apps"
            case .systemWide: return "system-wide"
            }
        }
    }

    /// The pane's name in System Settings › Privacy & Security.
    public static var paneName: String {
        if #available(macOS 27.3, *) { return "System & App Protection Override" }
        if #available(macOS 27, *) { return "Device Control and Data Access" }
        return "Accessibility"
    }

    /// Where to grant it, for the app named `app`.
    public static func instructions(for app: String) -> String {
        "In Privacy & Security › \(paneName), enable \(app). If it’s missing, click + and select \(app)."
    }

    /// Whether asking means opening System Settings: on macOS 27.3 the system prompt alone can
    /// silently leave the app off the list.
    public static var usesSettingsForRequests: Bool {
        if #available(macOS 27.3, *) { return true }
        return false
    }

    /// Asks for the permission after something the user did. It can open System Settings, which
    /// takes the focus, so never call it at launch. `repeated`: the system prompt was shown
    /// before (macOS shows it once per app).
    @MainActor
    public static func requestFromUser(repeated: Bool = false) {
        if usesSettingsForRequests || repeated { openSettings() } else { requestTrust() }
    }

    /// Shows the system prompt where macOS supports it. Returns whether the app is trusted now.
    @discardableResult
    public static func requestTrust() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Opens the permission's pane in System Settings.
    @MainActor
    public static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
