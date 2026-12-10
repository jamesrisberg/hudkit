import XCTest
@testable import HUDKit

/// The manifest's `commands` and `search`: decoding, validation and the requests a command
/// turns into.
final class CommandTests: XCTestCase {
    static let example = """
    {
      "id": "xyz.machud.tallyhud", "name": "TallyHUD", "socket": "tallyhud",
      "panels": [{"id": "main", "title": "TallyHUD", "kind": "hover", "verbs": ["frame", "reset", "say", "wheel"]},
                 {"id": "clock", "kind": "widget"}],
      "commands": [
        {"id": "toggle", "title": "Show TallyHUD", "panel": "main",
         "hotkey": {"key": "h", "modifiers": ["control", "option"]}},
        {"id": "reset", "title": "Reset the count", "help": "Sets the count back to zero.",
         "action": "reset", "args": {"to": "0"}, "confirm": true, "keywords": ["zero", "clear"]},
        {"id": "say", "title": "Say something", "action": "say", "agents": false,
         "input": {"arg": "text", "placeholder": "What to say"}},
        {"id": "wheel", "title": "Quick wheel", "action": "wheel", "trigger": "hold", "palette": false,
         "hotkey": {"key": "g", "modifiers": ["control", "option"]}}
      ],
      "search": {"title": "Tallies"}
    }
    """

    private func manifest(_ json: String = example) throws -> HUDManifest {
        try HUDManifest.decode(Data(json.utf8))
    }

    // MARK: - Decoding

    func testDecodesCommandsAndSearch() throws {
        let m = try manifest()
        XCTAssertEqual(m.commands.map(\.id), ["toggle", "reset", "say", "wheel"])
        let toggle = try XCTUnwrap(m.command(id: "toggle"))
        XCTAssertEqual(toggle.title, "Show TallyHUD")
        XCTAssertEqual(toggle.panel, "main")
        XCTAssertNil(toggle.action)
        XCTAssertEqual(toggle.hotkey, HUDHotKey(key: "h", modifiers: ["control", "option"]))
        XCTAssertEqual(toggle.trigger, .press, "press is the default")
        XCTAssertFalse(toggle.confirm)
        XCTAssertTrue(toggle.palette, "commands show in the palette by default")
        XCTAssertTrue(toggle.agents, "agents (MCP) may list and run commands by default")
        XCTAssertEqual(toggle.args, [:])
        XCTAssertEqual(toggle.keywords, [])

        let reset = try XCTUnwrap(m.command(id: "reset"))
        XCTAssertEqual(reset.action, "reset")
        XCTAssertEqual(reset.args, ["to": "0"])
        XCTAssertTrue(reset.confirm)
        XCTAssertEqual(reset.help, "Sets the count back to zero.")
        XCTAssertEqual(reset.keywords, ["zero", "clear"])

        XCTAssertEqual(m.command(id: "say")?.input, HUDCommand.Input(arg: "text", placeholder: "What to say"))
        XCTAssertEqual(m.command(id: "say")?.agents, false)
        let wheel = try XCTUnwrap(m.command(id: "wheel"))
        XCTAssertEqual(wheel.trigger, .hold)
        XCTAssertFalse(wheel.palette)

        XCTAssertEqual(m.search, HUDSearchSpec(title: "Tallies"))
        XCTAssertEqual(m.problems, [])
        XCTAssertNoThrow(try m.validate())
        XCTAssertEqual(m.usableCommands.map(\.id), ["toggle", "reset", "say", "wheel"])
    }

    func testRoundTripAndBuiltinEquality() throws {
        let m = try manifest()
        XCTAssertEqual(try HUDManifest.decode(m.encoded()), m)
        let built = HUDManifest(id: "a.b", name: "A", socket: "a", panels: [HUDManifest.Panel(id: "main", title: "Main")], commands: [
            HUDCommand(id: "toggle", title: "Show A", panel: "main", hotkey: HUDHotKey(key: "a", modifiers: ["control", "option"])),
        ], search: HUDSearchSpec())
        XCTAssertEqual(try HUDManifest.decode(built.encoded()), built)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: built.encoded()) as? [String: Any])
        let command = try XCTUnwrap((object["commands"] as? [[String: Any]])?.first)
        XCTAssertEqual((command["hotkey"] as? [String: Any])?["key"] as? String, "a", "hotkey is HUDHotKey's object form")
        XCTAssertNil(command["confirm"], "defaults are left out")
        XCTAssertNil(command["palette"])
        XCTAssertNil(command["trigger"])
        XCTAssertNil(command["args"])
        XCTAssertNil(command["agents"])
    }

    func testManifestWithoutCommandsKeepsWorking() throws {
        let m = try manifest(#"{"id":"a.b","name":"A","socket":"a","panels":[{"id":"p"}]}"#)
        XCTAssertEqual(m.commands, [])
        XCTAssertNil(m.search)
        XCTAssertEqual(m.problems, [])
        XCTAssertNoThrow(try m.validate())
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: m.encoded()) as? [String: Any])
        XCTAssertNil(object["commands"], "an app without commands encodes as before")
        XCTAssertNil(object["search"])
    }

    func testAMalformedCommandIsSkippedNotTheApp() throws {
        let m = try manifest("""
        {"id":"a.b","name":"A","socket":"a","panels":[{"id":"p"}],
         "commands":[{"id":"ok","title":"Fine","panel":"p"},
                     {"id":"bad","title":"Bad","action":"x","args":{"all":1}},
                     {"id":"str","title":"String hotkey","panel":"p","hotkey":"control+option+s"},
                     "not an object"],
         "search": 3}
        """)
        XCTAssertEqual(m.commands.map(\.id), ["ok"], "the app stays; only the broken entries go")
        XCTAssertNil(m.search)
        let messages = m.problems.map(\.description)
        XCTAssertEqual(messages.count, 4, "\(messages)")
        XCTAssertTrue(messages[0].hasPrefix("commands[1]"), messages[0])
        XCTAssertTrue(messages[1].hasPrefix("commands[2]"), messages[1])
        XCTAssertTrue(messages[2].hasPrefix("commands[3]"), messages[2])
        XCTAssertTrue(messages[3].hasPrefix("search"), messages[3])
        XCTAssertThrowsError(try m.validate())
        XCTAssertEqual(m.usableCommands.map(\.id), ["ok"])

        let notArray = try manifest(#"{"id":"a.b","name":"A","socket":"a","commands":{"id":"x"}}"#)
        XCTAssertEqual(notArray.commands, [])
        XCTAssertEqual(notArray.problems.map(\.description), ["commands: must be an array"])
    }

    func testUnknownTriggerIsKeptButNotUsable() throws {
        let m = try manifest("""
        {"id":"a.b","name":"A","socket":"a","panels":[{"id":"p","verbs":["x"]}],
         "commands":[{"id":"x","title":"X","action":"x","trigger":"double"}]}
        """)
        XCTAssertEqual(m.commands.first?.trigger, .unknown("double"))
        XCTAssertEqual(try HUDManifest.decode(m.encoded()).commands.first?.trigger, .unknown("double"), "round-trips")
        XCTAssertEqual(m.usableCommands, [])
        XCTAssertEqual(m.problems.map(\.description), ["command x: unknown trigger double"])
    }

    // MARK: - Validation

    private func problems(_ commands: [HUDCommand],
                          panels: [HUDManifest.Panel] = [HUDManifest.Panel(id: "main", title: "Main", verbs: ["x"], kind: .hover)])
        -> [String] {
        HUDManifest(id: "a.b", name: "A", socket: "a", panels: panels, commands: commands).problems.map(\.description)
    }

    private let ctrlOpt = ["control", "option"]

    func testValidationRules() {
        func one(_ c: HUDCommand, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(problems([c]), [expected], file: file, line: line)
        }
        one(HUDCommand(id: "", title: "T", panel: "main"), "command : id must be lower-case letters, digits and dashes")
        one(HUDCommand(id: "Toggle", title: "T", panel: "main"), "command Toggle: id must be lower-case letters, digits and dashes")
        one(HUDCommand(id: "a/b", title: "T", panel: "main"), "command a/b: id must be lower-case letters, digits and dashes")
        one(HUDCommand(id: "t", title: " ", panel: "main"), "command t: needs a title")
        one(HUDCommand(id: "t", title: "T"), "command t: needs a panel or an action")
        one(HUDCommand(id: "t", title: "T", panel: "main", action: "x"), "command t: has both a panel and an action")
        one(HUDCommand(id: "t", title: "T", panel: "nope"), "command t: no dock panel nope")
        one(HUDCommand(id: "t", title: "T", panel: "clock"), "command t: no dock panel clock")
        one(HUDCommand(id: "t", title: "T", panel: "main", args: ["a": "1"]), "command t: a panel command takes no args")
        one(HUDCommand(id: "t", title: "T", panel: "main", input: .init(arg: "text")), "command t: a panel command takes no input")
        one(HUDCommand(id: "t", title: "T", action: ""), "command t: needs a panel or an action")
        one(HUDCommand(id: "t", title: "T", action: "x", args: ["name": "y"]), "command t: args may not use name, phase or _")
        one(HUDCommand(id: "t", title: "T", action: "x", args: ["phase": "y"]), "command t: args may not use name, phase or _")
        one(HUDCommand(id: "t", title: "T", action: "x", input: .init(arg: "")), "command t: input needs an arg")
        one(HUDCommand(id: "t", title: "T", action: "x", input: .init(arg: "phase")), "command t: input arg may not be name, phase or _")
        one(HUDCommand(id: "t", title: "T", action: "x", args: ["text": "a"], input: .init(arg: "text")),
            "command t: input arg text is also a fixed arg")
        one(HUDCommand(id: "t", title: "T", action: "x", hotkey: HUDHotKey(key: "nope", modifiers: ctrlOpt)),
            "command t: hotkey: unknown key nope")
        one(HUDCommand(id: "t", title: "T", action: "x", hotkey: HUDHotKey(key: "a", modifiers: ["hyper"])),
            "command t: hotkey: unknown modifier hyper")
        one(HUDCommand(id: "t", title: "T", action: "x", hotkey: HUDHotKey(key: "a", modifiers: ["shift"])),
            "command t: hotkey: needs control, option or command")
        one(HUDCommand(id: "t", title: "T", action: "x", hotkey: HUDHotKey.none),
            "command t: hotkey: leave hotkey out for no default shortcut")
        one(HUDCommand(id: "t", title: "T", action: "x", hotkey: HUDHotKey(key: "a", modifiers: ctrlOpt), confirm: true),
            "command t: a confirm command has no default hotkey")
        one(HUDCommand(id: "t", title: "T", action: "x", input: .init(arg: "text"), hotkey: HUDHotKey(key: "a", modifiers: ctrlOpt)),
            "command t: a command with input has no default hotkey")
        one(HUDCommand(id: "t", title: "T", panel: "main", hotkey: HUDHotKey(key: "a", modifiers: ctrlOpt), trigger: .hold, palette: false),
            "command t: a hold command needs an action")
        one(HUDCommand(id: "t", title: "T", action: "x", trigger: .hold, palette: false), "command t: a hold command needs a hotkey")
        one(HUDCommand(id: "t", title: "T", action: "undeclared"), "command t: action undeclared is not in any panel's verbs")
        one(HUDCommand(id: "t", title: "T", action: "x", hotkey: HUDHotKey(key: "a", modifiers: ctrlOpt), trigger: .hold),
            "command t: a hold command is shortcut-only: set palette to false")
        XCTAssertEqual(problems([HUDCommand(id: "t", title: "T", action: "x", hotkey: HUDHotKey(key: "f13", modifiers: []))]),
                       ["command t: hotkey: unknown key f13"])
        XCTAssertEqual(problems([HUDCommand(id: "t", title: "T", action: "x", hotkey: HUDHotKey(key: "f5", modifiers: []))]), [],
                       "a function key may stand alone")
        XCTAssertEqual(problems([HUDCommand(id: "t", title: "T", action: "x", hotkey: HUDHotKey(key: "/", modifiers: ["alt"]))]), [],
                       "one modifier is enough (Sift's ⌥/)")
    }

    func testDuplicatesMakeTheLaterCommandUnusable() {
        let m = HUDManifest(id: "a.b", name: "A", socket: "a",
                            panels: [HUDManifest.Panel(id: "main", title: "Main", verbs: ["x", "y"], kind: .hover)], commands: [
            HUDCommand(id: "toggle", title: "Show", panel: "main", hotkey: HUDHotKey(key: "h", modifiers: ["control", "option"])),
            HUDCommand(id: "toggle", title: "Again", action: "x"),
            HUDCommand(id: "other", title: "Other", action: "y", hotkey: HUDHotKey(key: "H", modifiers: ["alt", "ctrl"])),
        ])
        XCTAssertEqual(m.problems.map(\.description), [
            "command toggle: duplicate id",
            "command other: hotkey ⌃⌥H is also toggle's",
        ])
        XCTAssertEqual(m.usableCommands.map(\.title), ["Show"])
        XCTAssertThrowsError(try m.validate()) { error in
            XCTAssertTrue("\(error)".contains("duplicate id"), "\(error)")
        }
    }

    func testAnInvalidCommandClaimsNoIdOrChord() {
        let chord = HUDHotKey(key: "h", modifiers: ["control", "option"])
        let m = HUDManifest(id: "a.b", name: "A", socket: "a",
                            panels: [HUDManifest.Panel(id: "main", title: "Main", verbs: ["x"], kind: .hover)], commands: [
            HUDCommand(id: "toggle", title: "", panel: "main", hotkey: chord),
            HUDCommand(id: "toggle", title: "Show", panel: "main", hotkey: chord),
        ])
        XCTAssertEqual(m.problems.map(\.description), ["command toggle: needs a title"])
        XCTAssertEqual(m.usableCommands.map(\.title), ["Show"], "the valid command keeps its id and chord")
    }

    // MARK: - Requests

    func testPanelCommandRequests() throws {
        let toggle = try XCTUnwrap(try manifest().command(id: "toggle"))
        XCTAssertEqual(try toggle.request(origin: .hotkey),
                       HUDCommand.Request(verb: "panel", args: ["action": "toggle", "id": "main", "reason": "summon"]))
        XCTAssertEqual(try toggle.request(origin: .palette),
                       HUDCommand.Request(verb: "panel", args: ["action": "show", "id": "main", "reason": "summon"]),
                       "the palette shows: it never hides a panel that is already up")
        XCTAssertEqual(try toggle.request(origin: .hotkey).json as NSDictionary,
                       ["command": "panel", "args": ["action": "toggle", "id": "main", "reason": "summon"]] as NSDictionary)
    }

    func testActionCommandRequests() throws {
        let m = try manifest()
        let reset = try XCTUnwrap(m.command(id: "reset"))
        XCTAssertEqual(try reset.request(origin: .palette), HUDCommand.Request(verb: "action", args: ["name": "reset", "to": "0"]))
        let say = try XCTUnwrap(m.command(id: "say"))
        XCTAssertEqual(try say.request(origin: .palette, input: "hi there"),
                       HUDCommand.Request(verb: "action", args: ["name": "say", "text": "hi there"]))
        XCTAssertEqual(try say.request(origin: .palette), HUDCommand.Request(verb: "action", args: ["name": "say"]),
                       "no input: the arg is left out and the app decides")
        let wheel = try XCTUnwrap(m.command(id: "wheel"))
        XCTAssertEqual(try wheel.request(origin: .hotkey, phase: .press),
                       HUDCommand.Request(verb: "action", args: ["name": "wheel", "phase": "press"]))
        XCTAssertEqual(try wheel.request(origin: .hotkey, phase: .release),
                       HUDCommand.Request(verb: "action", args: ["name": "wheel", "phase": "release"]))
        XCTAssertThrowsError(try wheel.request(origin: .hotkey), "a hold command needs its phase")
        XCTAssertThrowsError(try reset.request(origin: .hotkey, phase: .press), "only hold commands take a phase")
        XCTAssertThrowsError(try HUDCommand(id: "x", title: "X").request(origin: .palette))
        XCTAssertThrowsError(try HUDCommand(id: "x", title: "X", action: "y", trigger: .unknown("double")).request(origin: .palette))
    }

    // MARK: - Hotkey encoding

    func testHotKeyCanonicalFormAndProblems() throws {
        let a = HUDHotKey(key: "S", modifiers: ["alt", "ctrl", "ctrl"])
        XCTAssertEqual(a.canonical, HUDHotKey(key: "s", modifiers: ["control", "option"]))
        XCTAssertEqual(HUDHotKey(key: "enter", modifiers: ["cmd", "shift"]).canonical,
                       HUDHotKey(key: "return", modifiers: ["shift", "command"]))
        XCTAssertTrue(a.sameChord(as: HUDHotKey(key: "s", modifiers: ["option", "control"])))
        XCTAssertFalse(a.sameChord(as: HUDHotKey(key: "s", modifiers: ["option"])))
        XCTAssertNil(a.problem)
        XCTAssertEqual(HUDHotKey(key: "", modifiers: []).problem, "leave hotkey out for no default shortcut")
        XCTAssertTrue(HUDHotKey.none.isNone)
        XCTAssertFalse(a.isNone)
        // An override that turns a shortcut off is `{"key": ""}`: modifiers may be left out.
        XCTAssertEqual(try JSONDecoder().decode(HUDHotKey.self, from: Data(#"{"key":""}"#.utf8)), .none)
        XCTAssertEqual(HUDHotKey(key: "s", modifiers: ["control", "option"]).display, "⌃⌥S")
    }

    // MARK: - Search

    func testSearchResultShapeAndRequest() throws {
        let row = HUDSearchResult(id: "pad-3", title: "Groceries", subtitle: "milk, eggs", kind: "pad",
                                  image: "/tmp/thumb.png", symbol: "note.text", action: "open", args: ["id": "3"])
        let json = row.json
        XCTAssertEqual(json["id"] as? String, "pad-3")
        XCTAssertEqual(json["args"] as? [String: String], ["id": "3"])
        XCTAssertEqual(try HUDSearchResult.decode(json), row)
        XCTAssertEqual(try row.request(), HUDCommand.Request(verb: "action", args: ["name": "open", "id": "3"]))
        let panelRow = HUDSearchResult(id: "main", title: "Open", panel: "main")
        XCTAssertEqual(try panelRow.request(), HUDCommand.Request(verb: "panel", args: ["action": "show", "id": "main", "reason": "summon"]))
        XCTAssertNil(panelRow.json["args"], "empty args are left out")
        XCTAssertNil(HUDSearchResult(id: "x", title: "X", action: "y").problem)
        XCTAssertEqual(HUDSearchResult(id: "", title: "X", action: "y").problem, "needs an id")
        XCTAssertEqual(HUDSearchResult(id: "x", title: "", action: "y").problem, "needs a title")
        XCTAssertEqual(HUDSearchResult(id: "x", title: "X").problem, "needs a panel or an action")
        XCTAssertEqual(HUDSearchResult(id: "x", title: "X", image: "thumb.png", action: "y").problem, "image must be an absolute path")
        let scored = HUDSearchResult(id: "s", title: "S", action: "y", score: 0.75)
        XCTAssertEqual(scored.json["score"] as? Double, 0.75)
        XCTAssertEqual(try HUDSearchResult.decode(scored.json), scored)
        XCTAssertNil(row.json["score"], "no score: the app's order stands")
        XCTAssertEqual(HUDSearchResult(id: "s", title: "S", action: "y", score: 1.5).problem, "score must be from 0 to 1")
        XCTAssertEqual(HUDSearchResult(id: "s", title: "S", action: "y", score: .nan).problem, "score must be from 0 to 1")
    }

    func testSearchQueryParsing() throws {
        XCTAssertEqual(try HUDSearchQuery(args: ["q": "gro", "limit": "5"]), HUDSearchQuery(text: "gro", limit: 5))
        XCTAssertEqual(try HUDSearchQuery(args: [:]), HUDSearchQuery(text: "", limit: HUDSearchQuery.defaultLimit))
        XCTAssertEqual(try HUDSearchQuery(args: ["q": "x", "limit": "500"]).limit, HUDSearchQuery.maxLimit)
        XCTAssertThrowsError(try HUDSearchQuery(args: ["q": "x", "limit": "0"]))
        XCTAssertThrowsError(try HUDSearchQuery(args: ["q": "x", "limit": "lots"]))
        XCTAssertEqual(HUDSearchQuery(text: "a b", limit: 3).args, ["q": "a b", "limit": "3"])
    }
}
