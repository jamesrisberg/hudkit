import AppKit

/// An app's own registration of its commands' default shortcuts, for when MacHUD is not there
/// to host them. While `host.json` (`HUDMenuHost`) says `hostsHotkeys: true` and its pid is
/// alive, MacHUD registers every app's shortcuts (with the user's changes) and runs the
/// commands over the socket, so the app holds none; when MacHUD quits, crashes or stops hosting,
/// the app registers its manifest defaults again.
///
/// ```swift
/// let runner = HUDCommandRunner(router: control.router)
/// HUDCommandHotKeys.attach(runner, enabled: AppEnvironment.hotKeysEnabled)
/// ```
///
/// A press command runs `runner.run(id, origin: .hotkey)`; a hold command runs with
/// `phase: .press` on key down and `phase: .release` on key up, exactly what MacHUD sends.
///
/// The handoff: the app reports its state in `hello` (`hotkeys`) and publishes every change as a
/// `hotkeys` event, `{"hosted": true, "registered": []}` once it has released its shortcuts.
/// MacHUD registers a running app's shortcuts only after that acknowledgement: macOS lets two
/// processes register the same chord, so MacHUD cannot tell from its own registration.
/// The fallback uses the manifest's defaults, not the user's changes in MacHUD.
@MainActor
public final class HUDCommandHotKeys {
    public static let pollInterval: TimeInterval = 5

    /// How shortcuts are registered: `HUDHotKeyCenter.shared` in an app, a fake in tests.
    public struct Registrar {
        public let register: (HUDHotKey, @escaping () -> Void, (() -> Void)?) -> UInt32?
        public let unregister: (UInt32) -> Void

        public init(register: @escaping (HUDHotKey, @escaping () -> Void, (() -> Void)?) -> UInt32?,
                    unregister: @escaping (UInt32) -> Void) {
            self.register = register
            self.unregister = unregister
        }

        public static var shared: Registrar {
            Registrar(register: { HUDHotKeyCenter.shared.register($0, onPress: $1, onRelease: $2) },
                      unregister: { HUDHotKeyCenter.shared.unregister($0) })
        }
    }

    public let runner: HUDCommandRunner
    /// False (the app's `<REPO>_NO_HOTKEYS`): never registers anything.
    public let enabled: Bool
    public let hostURL: URL
    private let ownPID: Int32
    private let isAlive: (HUDMenuHost) -> Bool
    private let registrar: Registrar
    private lazy var watch = HUDHostWatch(url: hostURL, pollInterval: Self.pollInterval) { [weak self] in self?.evaluate() }
    /// Command id → registration id.
    private var registrations: [String: UInt32] = [:]

    /// What `host.json` said at the last check.
    public private(set) var host: HUDMenuHost?
    /// Whether MacHUD hosts the shortcuts (the app holds none).
    public private(set) var isHosted = false
    /// The command ids whose shortcut the app holds, in manifest order.
    public private(set) var registered: [String] = []
    /// The command ids whose shortcut the app could not register while standalone.
    public private(set) var failed: [String] = []
    /// Called after every change of `isHosted`, `registered` or `failed` (after the router has
    /// published it).
    public var onChange: (() -> Void)?

    /// Registers the defaults unless MacHUD hosts them, keeps following `host.json`, and makes
    /// the runner's router report and publish the state.
    @discardableResult
    public static func attach(_ runner: HUDCommandRunner, enabled: Bool = true,
                              hostURL: URL = HUDMenuHost.defaultURL) -> HUDCommandHotKeys {
        let keys = HUDCommandHotKeys(runner: runner, enabled: enabled, hostURL: hostURL)
        runner.router.commandHotKeys = keys
        keys.start()
        return keys
    }

    /// For tests: `isAlive` replaces the pid check and `registrar` the hotkey center.
    public init(runner: HUDCommandRunner, enabled: Bool = true, hostURL: URL = HUDMenuHost.defaultURL,
                ownPID: Int32 = getpid(), isAlive: ((HUDMenuHost) -> Bool)? = nil, registrar: Registrar = .shared) {
        self.runner = runner
        self.enabled = enabled
        self.hostURL = hostURL
        self.ownPID = ownPID
        self.isAlive = isAlive ?? { host in MainActor.assumeIsolated { host.isAlive } }
        self.registrar = registrar
    }

    /// The decision, pure: hosted when a live host other than this process says it hosts
    /// shortcuts.
    public nonisolated static func isHosted(host: HUDMenuHost?, ownPID: Int32, isAlive: (HUDMenuHost) -> Bool) -> Bool {
        guard let host, host.hostsHotkeys, host.pid != ownPID else { return false }
        return isAlive(host)
    }

    /// Re-reads `host.json` and registers or releases the shortcuts to match.
    public func evaluate() {
        host = HUDMenuHost.read(from: hostURL)
        let hosted = Self.isHosted(host: host, ownPID: ownPID, isAlive: isAlive)
        let before = (isHosted, registered, failed)
        isHosted = hosted
        if hosted || !enabled {
            releaseAll()
            failed = []
        } else if registrations.isEmpty {
            registerDefaults()
        }
        watch.dependsOnHost = hosted
        if before != (isHosted, registered, failed) {
            runner.router.publishHotKeys()
            onChange?()
        }
    }

    /// Applies the current state and starts following `host.json`.
    public func start() {
        watch.start()
        evaluate()
    }

    /// Stops following `host.json` and releases every shortcut.
    public func stop() {
        watch.stop()
        releaseAll()
    }

    /// Whether the liveness poll is running (only while hosted).
    public var isPolling: Bool { watch.isPolling }

    private func registerDefaults() {
        failed = []
        for command in runner.commands {
            guard let hotkey = command.hotkey else { continue }
            let id = command.id
            let registration: UInt32?
            if command.trigger == .hold {
                registration = registrar.register(hotkey, { [weak self] in self?.runner.run(id, phase: .press) },
                                                  { [weak self] in self?.runner.run(id, phase: .release) })
            } else {
                registration = registrar.register(hotkey, { [weak self] in self?.runner.run(id, origin: .hotkey) }, nil)
            }
            if let registration { registrations[id] = registration } else { failed.append(id) }
        }
        registered = runner.commands.map(\.id).filter { registrations[$0] != nil }
    }

    private func releaseAll() {
        for registration in registrations.values { registrar.unregister(registration) }
        registrations = [:]
        registered = []
    }

    /// `hello`'s `hotkeys` and the `hotkeys` event's payload.
    public var json: [String: Any] {
        var d: [String: Any] = ["hosted": isHosted, "enabled": enabled, "registered": registered, "failed": failed,
                                "hostFile": hostURL.path]
        if let host {
            d["host"] = ["pid": Int(host.pid), "bundleID": host.bundleID, "hostsHotkeys": host.hostsHotkeys,
                         "alive": isAlive(host)]
        }
        return d
    }
}
