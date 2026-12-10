import Foundation

/// Runs the manifest's commands inside the app, through the app's own router: a command
/// becomes the same `panel` or `action` request MacHUD would send (`HUDCommand.request`), so
/// the app's code for it lives in one place, its `HUDPanelHost`. The manifest is the routing
/// table; the app writes no per-command code.
///
/// ```swift
/// let runner = HUDCommandRunner(router: control.router)
/// HUDCommandHotKeys.attach(runner, enabled: AppEnvironment.hotKeysEnabled)  // fallback shortcuts
/// runner.run("toggle", origin: .palette)                                     // e.g. from a menu item
/// ```
@MainActor
public final class HUDCommandRunner {
    /// Weak: the router owns `HUDCommandHotKeys`, which owns the runner.
    public private(set) weak var router: HUDControlRouter?
    /// The usable commands of the manifest (`HUDManifest.usableCommands`).
    public let commands: [HUDCommand]

    /// `manifest` defaults to the router's.
    public init(router: HUDControlRouter, manifest: HUDManifest? = nil) {
        self.router = router
        commands = (manifest ?? router.manifest)?.usableCommands ?? []
    }

    public func command(_ id: String) -> HUDCommand? { commands.first { $0.id == id } }

    /// Runs command `id` (see `HUDCommand.request(origin:input:phase:)`). `done` gets the
    /// router's reply; without one, a failure is logged.
    public func run(_ id: String, origin: HUDCommand.Origin = .hotkey, input: String? = nil,
                    phase: HUDCommand.Phase? = nil, done: (([String: Any]) -> Void)? = nil) {
        let reply = done ?? { response in
            if response["ok"] as? Bool != true { NSLog("HUDKit: command %@ failed: %@", id, "\(response["error"] ?? response)") }
        }
        guard let command = command(id) else { reply(["ok": false, "error": "no command \(id)"]); return }
        guard let router else { reply(["ok": false, "error": "router gone"]); return }
        do {
            let request = try command.request(origin: origin, input: input, phase: phase)
            router.handle(request.verb, args: request.args, done: reply)
        } catch {
            reply(["ok": false, "error": "\(error)"])
        }
    }
}
