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
/// The handoff: the app reports its state (`State`) in `hello` and `state` (`hotkeys`) and
/// publishes every change as a `hotkeys` event; `State.hasReleased` once it has released its
/// shortcuts. MacHUD registers a running app's shortcuts only after that acknowledgement:
/// macOS lets two processes register the same chord, so MacHUD cannot tell from its own
/// registration. A hold key that is down when the app hands its shortcuts over gets its
/// `phase: .release` first, since its key-up will not reach the app.
/// The fallback uses the manifest's defaults, not the user's changes in MacHUD.
@MainActor
public final class HUDCommandHotKeys {
    public static let pollInterval: TimeInterval = 5

    /// `hello`'s and `state`'s `hotkeys`, and the `hotkeys` event's payload, typed for MacHUD.
    public struct State: Codable, Equatable, Sendable {
        /// MacHUD hosts the shortcuts.
        public var hosted: Bool
        /// False with `<REPO>_NO_HOTKEYS`: the app registers nothing.
        public var enabled: Bool
        /// Command ids whose shortcut the app holds.
        public var registered: [String]
        /// Command ids whose shortcut the app could not register.
        public var failed: [String]
        public var hostFile: String
        /// The `host.json` the app last read, if any.
        public var host: Host?

        public struct Host: Codable, Equatable, Sendable {
            public var pid: Int32
            public var bundleID: String
            public var hostsHotkeys: Bool
            public var alive: Bool
        }

        public init(hosted: Bool, enabled: Bool, registered: [String], failed: [String], hostFile: String, host: Host? = nil) {
            self.hosted = hosted
            self.enabled = enabled
            self.registered = registered
            self.failed = failed
            self.hostFile = hostFile
            self.host = host
        }

        /// The acknowledgement MacHUD waits for: the app holds none of its command shortcuts
        /// (it follows a host, or it registers nothing at all).
        public var hasReleased: Bool { registered.isEmpty && (hosted || !enabled) }

        /// Reads a `hotkeys` object or event (extra keys such as `event` are ignored).
        public static func decode(_ object: [String: Any]) throws -> State {
            try JSONDecoder().decode(State.self, from: JSONSerialization.data(withJSONObject: object))
        }

        /// The `hotkeys` of a `hello` or `state` reply; nil when it has none (the app registers
        /// its shortcuts itself) or it does not decode.
        public init?(reply: [String: Any]) {
            guard let object = reply["hotkeys"] as? [String: Any], let state = try? Self.decode(object) else { return nil }
            self = state
        }
    }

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
    /// Hold commands whose key is down (press sent, release not yet).
    private var pressed: Set<String> = []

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
        runner.router?.commandHotKeys = keys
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
        } else {
            registerMissing()
        }
        watch.dependsOnHost = hosted
        if before != (isHosted, registered, failed) {
            runner.router?.publishHotKeys()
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

    /// Registers every default not yet held (so a failed one is tried again at the next check).
    private func registerMissing() {
        failed = []
        for command in runner.commands where registrations[command.id] == nil {
            guard let hotkey = command.hotkey else { continue }
            let id = command.id
            let registration: UInt32?
            if command.trigger == .hold {
                registration = registrar.register(hotkey, { [weak self] in
                    self?.pressed.insert(id)
                    self?.runner.run(id, phase: .press)
                }, { [weak self] in
                    guard self?.pressed.remove(id) != nil else { return }
                    self?.runner.run(id, phase: .release)
                })
            } else {
                registration = registrar.register(hotkey, { [weak self] in self?.runner.run(id, origin: .hotkey) }, nil)
            }
            if let registration { registrations[id] = registration } else { failed.append(id) }
        }
        registered = runner.commands.map(\.id).filter { registrations[$0] != nil }
    }

    /// Ends any hold in progress (its key-up would not reach the app any more), then
    /// unregisters everything.
    private func releaseAll() {
        for id in runner.commands.map(\.id) where pressed.contains(id) { runner.run(id, phase: .release) }
        pressed = []
        for registration in registrations.values { registrar.unregister(registration) }
        registrations = [:]
        registered = []
    }

    /// The current state, as reported to MacHUD.
    public var state: State {
        State(hosted: isHosted, enabled: enabled, registered: registered, failed: failed, hostFile: hostURL.path,
              host: host.map { State.Host(pid: $0.pid, bundleID: $0.bundleID, hostsHotkeys: $0.hostsHotkeys, alive: isAlive($0)) })
    }

    /// `state` as JSON: `hello`'s and `state`'s `hotkeys`, and the `hotkeys` event's payload.
    public var json: [String: Any] {
        let data = (try? JSONEncoder().encode(state)) ?? Data()
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? ["hosted": isHosted]
    }
}
