import XCTest
import AppKit
@testable import HUDKit

@MainActor
private final class CommandHost: HUDPanelHost {
    var visible = false
    var actions: [(String, [String: String])] = []
    var panelStates: [HUDPanelState] { [HUDPanelState(id: "main", visible: visible)] }
    func showPanel(_ id: String) throws { visible = true }
    func hidePanel(_ id: String) throws { visible = false }
    func performAction(_ name: String, args: [String: String], done: @escaping ([String: Any]) -> Void) {
        actions.append((name, args))
        done(["ok": true])
    }
    func quit() {}
}

/// `HUDCommandRunner` (a command id through the app's own router) and `HUDCommandHotKeys`
/// (the app's default shortcuts, only while MacHUD does not host them).
@MainActor
final class CommandHotKeysTests: XCTestCase {
    private static let ctrlOpt = ["control", "option"]
    private static let manifest = HUDManifest(id: "dev.test", name: "Test", socket: "test",
                                              panels: [HUDManifest.Panel(id: "main", title: "Main", verbs: ["reset", "wheel"],
                                                                         kind: .hover)], commands: [
        HUDCommand(id: "toggle", title: "Show", panel: "main", hotkey: HUDHotKey(key: "t", modifiers: ctrlOpt)),
        HUDCommand(id: "reset", title: "Reset", action: "reset", args: ["to": "0"]),
        HUDCommand(id: "wheel", title: "Wheel", action: "wheel", hotkey: HUDHotKey(key: "g", modifiers: ctrlOpt),
                   trigger: .hold, palette: false),
        HUDCommand(id: "broken", title: "Broken", panel: "nope", hotkey: HUDHotKey(key: "b", modifiers: ctrlOpt)),
    ])

    private var dir: URL!
    private var hostURL: URL { dir.appendingPathComponent("host.json") }
    private var host: CommandHost!
    private var server: HUDSocketServer!
    private var router: HUDControlRouter!
    private var runner: HUDCommandRunner!
    private var alive: Set<Int32> = []
    /// Fake hotkey center: id → (hotkey, press, release).
    private var held: [UInt32: (HUDHotKey, () -> Void, (() -> Void)?)] = [:]
    private var nextID: UInt32 = 1
    private var refuse: Set<String> = []

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("hudkit-cmd-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        host = CommandHost()
        server = HUDSocketServer(path: "/tmp/unused-cmd-\(getpid()).sock")
        router = HUDControlRouter(host: host, server: server, manifest: Self.manifest)
        runner = HUDCommandRunner(router: router)
        alive = []
        held = [:]
        refuse = []
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeHotKeys(enabled: Bool = true) -> HUDCommandHotKeys {
        let registrar = HUDCommandHotKeys.Registrar(register: { [unowned self] hotKey, press, release in
            if self.refuse.contains(hotKey.key) { return nil }
            let id = self.nextID
            self.nextID += 1
            self.held[id] = (hotKey, press, release)
            return id
        }, unregister: { [unowned self] id in self.held[id] = nil })
        return HUDCommandHotKeys(runner: runner, enabled: enabled, hostURL: hostURL, ownPID: 1,
                                 isAlive: { [unowned self] in self.alive.contains($0.pid) }, registrar: registrar)
    }

    private func writeHost(pid: Int32 = 4242, hostsHotkeys: Bool = true) throws {
        try HUDMenuHost(pid: pid, bundleID: "xyz.machud", hostsMenus: true, hostsHotkeys: hostsHotkeys).write(to: hostURL)
    }

    private func press(_ key: String) { held.values.first { $0.0.key == key }?.1() }
    private func release(_ key: String) { held.values.first { $0.0.key == key }?.2?() }

    // MARK: - Runner

    func testRunnerRoutesThroughTheRouter() {
        var replies: [[String: Any]] = []
        runner.run("toggle", origin: .hotkey) { replies.append($0) }
        XCTAssertTrue(host.visible)
        runner.run("toggle", origin: .hotkey) { replies.append($0) }
        XCTAssertFalse(host.visible, "a hotkey toggles")
        runner.run("toggle", origin: .palette) { replies.append($0) }
        runner.run("toggle", origin: .palette) { replies.append($0) }
        XCTAssertTrue(host.visible, "the palette only shows")
        runner.run("reset", origin: .palette) { replies.append($0) }
        XCTAssertEqual(host.actions.last?.0, "reset")
        XCTAssertEqual(host.actions.last?.1, ["to": "0"])
        runner.run("wheel", phase: .press) { replies.append($0) }
        XCTAssertEqual(host.actions.last?.1, ["phase": "press"])
        XCTAssertEqual(replies.count, 6)
        XCTAssertTrue(replies.allSatisfy { $0["ok"] as? Bool == true }, "\(replies)")

        var error: [String: Any] = [:]
        runner.run("nope") { error = $0 }
        XCTAssertEqual(error["error"] as? String, "no command nope")
        runner.run("broken") { error = $0 }
        XCTAssertEqual(error["error"] as? String, "no command broken", "invalid commands are not run")
        XCTAssertEqual(runner.commands.map(\.id), ["toggle", "reset", "wheel"])
    }

    // MARK: - Hosting

    func testHostingDecisionTable() {
        let host = HUDMenuHost(pid: 10, bundleID: "xyz.machud", hostsMenus: false, hostsHotkeys: true)
        let yes: (HUDMenuHost) -> Bool = { _ in true }, no: (HUDMenuHost) -> Bool = { _ in false }
        XCTAssertFalse(HUDCommandHotKeys.isHosted(host: nil, ownPID: 1, isAlive: yes))
        XCTAssertTrue(HUDCommandHotKeys.isHosted(host: host, ownPID: 1, isAlive: yes))
        XCTAssertFalse(HUDCommandHotKeys.isHosted(host: host, ownPID: 1, isAlive: no), "dead host")
        XCTAssertFalse(HUDCommandHotKeys.isHosted(host: host, ownPID: 10, isAlive: yes), "never hosted by itself")
        var off = host
        off.hostsHotkeys = false
        XCTAssertFalse(HUDCommandHotKeys.isHosted(host: off, ownPID: 1, isAlive: yes))
    }

    func testRegistersDefaultsWhileStandaloneAndReleasesThemForTheHost() throws {
        let keys = makeHotKeys()
        var changes = 0
        keys.onChange = { changes += 1 }
        keys.evaluate()
        XCTAssertFalse(keys.isHosted)
        XCTAssertEqual(keys.registered, ["toggle", "wheel"], "valid commands with a hotkey only")
        XCTAssertEqual(Set(held.values.map(\.0.key)), ["t", "g"])
        XCTAssertFalse(keys.isPolling)

        press("t")
        XCTAssertTrue(host.visible, "the default shortcut runs the command")
        press("g")
        release("g")
        XCTAssertEqual(host.actions.map { $0.1["phase"] }, ["press", "release"], "hold sends press and release")

        alive = [4242]
        try writeHost()
        keys.evaluate()
        XCTAssertTrue(keys.isHosted)
        XCTAssertEqual(keys.registered, [])
        XCTAssertTrue(held.isEmpty, "released for MacHUD")
        XCTAssertTrue(keys.isPolling, "watches for a crashed host while hosted")

        alive = []
        keys.evaluate()
        XCTAssertFalse(keys.isHosted, "the host died: the app takes its keys back")
        XCTAssertEqual(keys.registered, ["toggle", "wheel"])

        alive = [4242]
        keys.evaluate()
        try writeHost(hostsHotkeys: false)
        keys.evaluate()
        XCTAssertEqual(keys.registered, ["toggle", "wheel"], "MacHUD runs but does not host shortcuts")
        try FileManager.default.removeItem(at: hostURL)
        keys.evaluate()
        XCTAssertEqual(keys.registered, ["toggle", "wheel"])
        XCTAssertEqual(held.count, 2, "re-evaluating never registers twice")
        XCTAssertEqual(changes, 5)
    }

    func testAHeldKeyIsReleasedBeforeTheHandoff() throws {
        let keys = makeHotKeys()
        keys.evaluate()
        press("g")
        XCTAssertEqual(host.actions.map { $0.1["phase"] }, ["press"])
        alive = [4242]
        try writeHost()
        keys.evaluate()
        XCTAssertEqual(host.actions.map { $0.1["phase"] }, ["press", "release"],
                       "the wheel closes: its key-up will go to MacHUD, not to the app")
        keys.evaluate()
        XCTAssertEqual(host.actions.count, 2, "released once")

        // Released normally: nothing more to send at a handoff.
        alive = []
        keys.evaluate()
        press("g")
        release("g")
        alive = [4242]
        keys.evaluate()
        XCTAssertEqual(host.actions.map { $0.1["phase"] }, ["press", "release", "press", "release"])
    }

    func testAFailedRegistrationIsRetried() {
        refuse = ["g"]
        let keys = makeHotKeys()
        keys.evaluate()
        XCTAssertEqual(keys.failed, ["wheel"])
        refuse = []
        keys.evaluate()
        XCTAssertEqual(keys.registered, ["toggle", "wheel"])
        XCTAssertEqual(keys.failed, [])
        XCTAssertEqual(held.count, 2, "the one already held is not registered again")
    }

    func testTypedState() throws {
        let keys = makeHotKeys()
        router.commandHotKeys = keys
        keys.evaluate()
        XCTAssertNil(HUDCommandHotKeys.State(reply: ["ok": true]), "no hotkeys: the app registers its own")
        var state = try XCTUnwrap(HUDCommandHotKeys.State(reply: call("hello")))
        XCTAssertEqual(state, keys.state)
        XCTAssertFalse(state.hasReleased)
        XCTAssertEqual(state.registered, ["toggle", "wheel"])
        alive = [4242]
        try writeHost()
        keys.evaluate()
        state = try XCTUnwrap(HUDCommandHotKeys.State(reply: call("state")), "state carries it too")
        XCTAssertTrue(state.hasReleased)
        XCTAssertEqual(state.host?.pid, 4242)
        // An event line decodes the same way (its extra "event" key is ignored).
        var event = keys.json
        event["event"] = "hotkeys"
        XCTAssertEqual(try HUDCommandHotKeys.State.decode(event), state)
        XCTAssertThrowsError(try HUDCommandHotKeys.State.decode(["hosted": "yes"]))
    }

    func testNoRetainCycle() {
        weak var weakRouter: HUDControlRouter?
        weak var weakKeys: HUDCommandHotKeys?
        autoreleasepool {
            let r = HUDControlRouter(host: host, server: server, manifest: Self.manifest)
            let keys = HUDCommandHotKeys(runner: HUDCommandRunner(router: r), hostURL: hostURL, ownPID: 1,
                                         isAlive: { _ in false },
                                         registrar: .init(register: { _, _, _ in 1 }, unregister: { _ in }))
            r.commandHotKeys = keys
            weakRouter = r
            weakKeys = keys
        }
        XCTAssertNil(weakRouter)
        XCTAssertNil(weakKeys)
    }

    func testDisabledNeverRegistersAndReportsFailures() throws {
        let off = makeHotKeys(enabled: false)
        off.evaluate()
        XCTAssertEqual(off.registered, [])
        XCTAssertTrue(held.isEmpty)
        XCTAssertEqual(off.json["enabled"] as? Bool, false)

        refuse = ["g"]
        let keys = makeHotKeys()
        keys.evaluate()
        XCTAssertEqual(keys.registered, ["toggle"])
        XCTAssertEqual(keys.failed, ["wheel"])
        keys.stop()
        XCTAssertTrue(held.isEmpty, "stop releases everything")
    }

    func testAcknowledgementInHelloAndEvents() throws {
        XCTAssertNil(call("hello")["hotkeys"], "no hotkeys field before an app adopts HUDCommandHotKeys")
        let keys = makeHotKeys()
        router.commandHotKeys = keys
        keys.evaluate()
        var ack = try XCTUnwrap(call("hello")["hotkeys"] as? [String: Any])
        XCTAssertEqual(ack["hosted"] as? Bool, false)
        XCTAssertEqual(ack["registered"] as? [String], ["toggle", "wheel"])
        XCTAssertEqual(ack["failed"] as? [String], [])
        XCTAssertEqual(ack["enabled"] as? Bool, true)
        XCTAssertEqual(ack["hostFile"] as? String, hostURL.path)

        alive = [4242]
        try writeHost()
        keys.evaluate()
        ack = try XCTUnwrap(call("hello")["hotkeys"] as? [String: Any])
        XCTAssertEqual(ack["hosted"] as? Bool, true)
        XCTAssertEqual(ack["registered"] as? [String], [])
        XCTAssertEqual((ack["host"] as? [String: Any])?["pid"] as? Int, 4242)
        XCTAssertEqual((ack["host"] as? [String: Any])?["hostsHotkeys"] as? Bool, true)
    }

    func testAcknowledgementIsPublishedOverTheSocket() throws {
        let path = "/tmp/hudkit-cmd-\(getpid()).sock"
        let server = HUDSocketServer(path: path)
        let router = HUDControlRouter(host: host, server: server, manifest: Self.manifest)
        router.install()
        XCTAssertTrue(server.start())
        defer { server.stop() }
        let registrar = HUDCommandHotKeys.Registrar(register: { _, _, _ in 1 }, unregister: { _ in })
        let keys = HUDCommandHotKeys(runner: HUDCommandRunner(router: router), hostURL: hostURL, ownPID: 1,
                                     isAlive: { _ in true }, registrar: registrar)
        router.commandHotKeys = keys
        keys.evaluate()

        let received = Received()
        let subscription = try HUDSocketClient(path: path, timeout: 5).subscribe(events: ["hotkeys"]) { event in
            received.append(event)
        }
        defer { subscription.cancel() }
        try writeHost()
        keys.evaluate()
        let deadline = Date().addingTimeInterval(3)
        while received.events.isEmpty && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let event = try XCTUnwrap(received.events.first)
        XCTAssertEqual(event["event"] as? String, "hotkeys")
        XCTAssertEqual(event["hosted"] as? Bool, true)
        XCTAssertEqual(event["registered"] as? [String], [])
    }

    func testWatchesTheHostFile() throws {
        alive = [4242]
        let keys = makeHotKeys()
        keys.start()
        XCTAssertEqual(keys.registered, ["toggle", "wheel"])
        try writeHost()
        let deadline = Date().addingTimeInterval(3)
        while !keys.isHosted && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(keys.isHosted, "the file watch handed the keys over")
        HUDMenuHost.remove(at: hostURL, ifOwnedBy: 4242)
        let deadline2 = Date().addingTimeInterval(3)
        while keys.isHosted && Date() < deadline2 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(keys.registered, ["toggle", "wheel"], "MacHUD quit: the app took its keys back")
        keys.stop()
    }

    func testAttachWiresTheRouter() {
        let keys = HUDCommandHotKeys.attach(runner, enabled: false, hostURL: hostURL)
        XCTAssertTrue(router.commandHotKeys === keys)
        XCTAssertNotNil(call("hello")["hotkeys"])
        keys.stop()
    }

    private func call(_ verb: String, _ args: [String: String] = [:]) -> [String: Any] {
        var out: [String: Any] = [:]
        router.handle(verb, args: args) { out = $0 }
        return out
    }
}

private final class Received: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [[String: Any]] = []
    var events: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return stored }
    func append(_ event: [String: Any]) { lock.lock(); stored.append(event); lock.unlock() }
}
