import XCTest
@testable import HUDKit

@MainActor
private final class SearchHost: HUDPanelHost {
    var actions: [String] = []
    var panelStates: [HUDPanelState] { [HUDPanelState(id: "main", visible: false)] }
    func showPanel(_ id: String) throws {}
    func hidePanel(_ id: String) throws {}
    func performAction(_ name: String, args: [String: String], done: @escaping ([String: Any]) -> Void) {
        actions.append(name)
        done(["ok": true, "action": name])
    }
    func quit() {}
}

/// The `search` verb: app-provided rows for MacHUD's search bar (`router.searchHandler`).
@MainActor
final class SearchVerbTests: XCTestCase {
    private var host: SearchHost!
    private var router: HUDControlRouter!

    override func setUp() {
        host = SearchHost()
        router = HUDControlRouter(host: host, server: HUDSocketServer(path: "/tmp/unused-search-\(getpid()).sock"),
                                  manifest: HUDManifest(id: "dev.test", name: "Test", socket: "test"))
    }

    private func call(_ verb: String, _ args: [String: String] = [:]) -> [String: Any] {
        var out: [String: Any] = [:]
        router.handle(verb, args: args) { out = $0 }
        return out
    }

    func testWithoutAHandler() {
        XCTAssertFalse((call("hello")["verbs"] as? [String] ?? []).contains("search"))
        XCTAssertEqual(call("search", ["q": "x"])["error"] as? String, "no search")
        XCTAssertEqual(host.actions, [], "never falls through to an app action named search")
    }

    func testHandlerRowsAreCheckedAndLimited() throws {
        var asked: [HUDSearchQuery] = []
        router.searchHandler = { query, reply in
            asked.append(query)
            reply([
                HUDSearchResult(id: "a", title: "Alpha", subtitle: "first", kind: "pad", action: "open", args: ["id": "a"]),
                HUDSearchResult(id: "", title: "No id", action: "open"),
                HUDSearchResult(id: "a", title: "Duplicate", action: "open"),
                HUDSearchResult(id: "b", title: "Beta", panel: "main"),
                HUDSearchResult(id: "c", title: "Gamma", action: "open"),
            ])
        }
        XCTAssertEqual(call("hello")["verbs"] as? [String], HUDControlRouter.requiredVerbs + ["search"])
        let r = call("search", ["q": "al", "limit": "2"])
        XCTAssertEqual(r["ok"] as? Bool, true)
        XCTAssertEqual(asked, [HUDSearchQuery(text: "al", limit: 2)])
        let rows = try XCTUnwrap(r["results"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["id"] as? String }, ["a", "b"], "bad and duplicate rows dropped, then the limit")
        XCTAssertEqual(rows.first?["subtitle"] as? String, "first")
        XCTAssertEqual(rows.first?["args"] as? [String: String], ["id": "a"])
        XCTAssertEqual(try HUDSearchResult.decode(rows[1]), HUDSearchResult(id: "b", title: "Beta", panel: "main"))
        XCTAssertEqual(host.actions, [])

        XCTAssertEqual(call("search", ["q": "x", "limit": "zero"])["ok"] as? Bool, false)
    }

    func testAsyncHandler() {
        var pending: (([HUDSearchResult]) -> Void)?
        router.searchHandler = { _, reply in pending = reply }
        var out: [String: Any]?
        router.handle("search", args: ["q": "x"]) { out = $0 }
        XCTAssertNil(out, "the reply waits for the handler")
        pending?([HUDSearchResult(id: "x", title: "X", action: "open")])
        XCTAssertEqual((out?["results"] as? [[String: Any]])?.count, 1)
    }
}
