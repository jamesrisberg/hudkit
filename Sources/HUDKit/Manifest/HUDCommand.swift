import Foundation

/// One entry of the manifest's `commands`: something the user can run from MacHUD's search bar
/// or a shortcut, declared statically so MacHUD knows it without launching the app.
///
/// ```json
/// {"id": "toggle", "title": "Show TallyHUD", "panel": "main",
///  "hotkey": {"key": "h", "modifiers": ["control", "option"]}}
/// {"id": "reset", "title": "Reset the count", "action": "reset", "args": {"to": "0"}, "confirm": true}
/// {"id": "say", "title": "Say something", "action": "say", "input": {"arg": "text", "placeholder": "What to say"}}
/// {"id": "wheel", "title": "Quick wheel", "action": "wheel", "trigger": "hold", "palette": false,
///  "hotkey": {"key": "g", "modifiers": ["control", "option"]}}
/// ```
///
/// A command either toggles a dock panel (`panel`) or runs an action (`action` plus fixed
/// `args`, optionally one text `input` the search bar asks for). `request(origin:input:phase:)`
/// is the socket request that runs it, the same for MacHUD and for the app's own fallback
/// shortcuts (`HUDCommandRunner`). `HUDManifest.problems` lists what is wrong with a command;
/// only `HUDManifest.usableCommands` are offered or run.
public struct HUDCommand: Codable, Equatable, Sendable {
    /// Unique within the app: lower-case letters, digits and dashes. MacHUD names it
    /// `<app id>/<command id>`.
    public var id: String
    /// What the search bar and the Shortcuts page show ("Show servers", "New Scratch pad").
    public var title: String
    /// One line saying what it does.
    public var help: String?
    /// The dock panel the command toggles (a hotkey) or shows (the search bar).
    public var panel: String?
    /// The action the command runs: `action name=<action>` plus `args`.
    public var action: String?
    /// Fixed arguments sent with `action`.
    public var args: [String: String]
    /// The one text argument the search bar asks for before running.
    public var input: Input?
    /// The default shortcut. MacHUD registers it (and the user may change it); the app only
    /// registers it itself while MacHUD does not host shortcuts (`HUDCommandHotKeys`).
    public var hotkey: HUDHotKey?
    /// `press` (run once on key down) or `hold` (the action receives `phase=press` on key
    /// down and `phase=release` on key up).
    public var trigger: Trigger
    /// Destructive: the search bar asks before running it, and MacHUD's MCP tools need an
    /// explicit confirmation.
    public var confirm: Bool
    /// Whether the search bar offers it (false: shortcut only).
    public var palette: Bool
    /// Whether agents may list and run it through MacHUD's MCP tools (false: never offered to
    /// them, e.g. a command that types into a shell).
    public var agents: Bool
    /// Extra words the search bar matches besides the title and the app's name.
    public var keywords: [String]

    public init(id: String, title: String, help: String? = nil, panel: String? = nil, action: String? = nil,
                args: [String: String] = [:], input: Input? = nil, hotkey: HUDHotKey? = nil,
                trigger: Trigger = .press, confirm: Bool = false, palette: Bool = true, agents: Bool = true,
                keywords: [String] = []) {
        self.id = id
        self.title = title
        self.help = help
        self.panel = panel
        self.action = action
        self.args = args
        self.input = input
        self.hotkey = hotkey
        self.trigger = trigger
        self.confirm = confirm
        self.palette = palette
        self.agents = agents
        self.keywords = keywords
    }

    /// The text argument of an `input` command.
    public struct Input: Codable, Equatable, Sendable {
        /// The action argument the typed text is sent as.
        public var arg: String
        /// Shown in the empty field.
        public var placeholder: String?

        public init(arg: String, placeholder: String? = nil) {
            self.arg = arg
            self.placeholder = placeholder
        }
    }

    /// How a shortcut runs the command. A trigger this HUDKit does not know (a newer
    /// contract's) is kept verbatim as `unknown`, round-trips, and makes the command unusable.
    public enum Trigger: Hashable, Sendable, Codable, RawRepresentable, CustomStringConvertible {
        case press, hold
        case unknown(String)

        public init(rawValue: String) {
            switch rawValue {
            case "press": self = .press
            case "hold": self = .hold
            default: self = .unknown(rawValue)
            }
        }

        public var rawValue: String {
            switch self {
            case .press: return "press"
            case .hold: return "hold"
            case .unknown(let raw): return raw
            }
        }

        public var description: String { rawValue }

        public init(from decoder: Decoder) throws {
            self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }
    }

    /// Who runs the command. A `hotkey` toggles a panel; the `palette` (the search bar, MCP,
    /// anything that runs it once on request) shows it, so it never hides a panel already up.
    public enum Origin: String, Sendable {
        case hotkey, palette
    }

    /// Key down or key up, for a `hold` command.
    public enum Phase: String, Sendable {
        case press, release
    }

    /// A socket request: `{"command": verb, "args": args}`.
    public struct Request: Equatable, Sendable {
        public var verb: String
        public var args: [String: String]

        public init(verb: String, args: [String: String]) {
            self.verb = verb
            self.args = args
        }

        /// The line's JSON object, for a `HUDSocketClient` or a raw socket write.
        public var json: [String: Any] { ["command": verb, "args": args] }
    }

    /// Argument names a command's `args` and `input` may not use: the router's own (`name`,
    /// `_`) and the hold phase.
    public static let reservedArgs: Set<String> = ["name", "_", "phase"]

    /// The request that runs the command:
    ///
    /// - panel: `panel action=toggle id=<panel> reason=summon` from a hotkey, `action=show`
    ///   from the palette;
    /// - action: `action name=<action>` plus `args`, plus `<input.arg>=<input>` when given,
    ///   plus `phase=press|release` for a hold command (required for one, refused otherwise).
    public func request(origin: Origin, input: String? = nil, phase: Phase? = nil) throws -> Request {
        if case .unknown(let raw) = trigger { throw HUDControlError.invalid("unknown trigger \(raw)") }
        switch (trigger, phase) {
        case (.hold, nil): throw HUDControlError.invalid("command \(id) is a hold command: send phase=press or release")
        case (.press, _?): throw HUDControlError.invalid("command \(id) takes no phase")
        default: break
        }
        if let panel, !panel.isEmpty, action == nil || action?.isEmpty == true {
            return Self.panelRequest(panel, origin: origin)
        }
        guard let action, !action.isEmpty, panel == nil || panel?.isEmpty == true else {
            throw HUDControlError.invalid("command \(id) needs a panel or an action")
        }
        var args = args
        if let input, let arg = self.input?.arg, !arg.isEmpty { args[arg] = input }
        if let phase { args["phase"] = phase.rawValue }
        return Self.actionRequest(action, args: args)
    }

    static func panelRequest(_ panel: String, origin: Origin) -> Request {
        Request(verb: "panel", args: ["action": origin == .hotkey ? "toggle" : "show", "id": panel, "reason": "summon"])
    }

    static func actionRequest(_ action: String, args: [String: String]) -> Request {
        var all = args
        all["name"] = action
        return Request(verb: "action", args: all)
    }

    // MARK: - Codable (defaults are left out when encoding)

    enum CodingKeys: String, CodingKey {
        case id, title, help, panel, action, args, input, hotkey, trigger, confirm, palette, agents, keywords
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        help = try c.decodeIfPresent(String.self, forKey: .help)
        panel = try c.decodeIfPresent(String.self, forKey: .panel)
        action = try c.decodeIfPresent(String.self, forKey: .action)
        args = try c.decodeIfPresent([String: String].self, forKey: .args) ?? [:]
        input = try c.decodeIfPresent(Input.self, forKey: .input)
        hotkey = try c.decodeIfPresent(HUDHotKey.self, forKey: .hotkey)
        trigger = try c.decodeIfPresent(Trigger.self, forKey: .trigger) ?? .press
        confirm = try c.decodeIfPresent(Bool.self, forKey: .confirm) ?? false
        palette = try c.decodeIfPresent(Bool.self, forKey: .palette) ?? true
        agents = try c.decodeIfPresent(Bool.self, forKey: .agents) ?? true
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(help, forKey: .help)
        try c.encodeIfPresent(panel, forKey: .panel)
        try c.encodeIfPresent(action, forKey: .action)
        if !args.isEmpty { try c.encode(args, forKey: .args) }
        try c.encodeIfPresent(input, forKey: .input)
        try c.encodeIfPresent(hotkey, forKey: .hotkey)
        if trigger != .press { try c.encode(trigger, forKey: .trigger) }
        if confirm { try c.encode(true, forKey: .confirm) }
        if !palette { try c.encode(false, forKey: .palette) }
        if !agents { try c.encode(false, forKey: .agents) }
        if !keywords.isEmpty { try c.encode(keywords, forKey: .keywords) }
    }

    /// The JSON object form.
    public var json: [String: Any] {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? ["id": id, "title": title]
    }

    // MARK: - Validation

    /// What is wrong with the command on its own (`panels` are the manifest's: a `panel` must be
    /// one of its dock panels, and an `action` must be in some panel's `verbs`, the static
    /// declaration that the app answers it). Duplicates are the manifest's to find.
    public func problems(panels: [HUDManifest.Panel]) -> [String] {
        var out: [String] = []
        if id.range(of: #"^[a-z0-9][a-z0-9-]*$"#, options: .regularExpression) == nil {
            out.append("id must be lower-case letters, digits and dashes")
        }
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append("needs a title") }
        let panel = self.panel.flatMap { $0.isEmpty ? nil : $0 }
        let action = self.action.flatMap { $0.isEmpty ? nil : $0 }
        switch (panel, action) {
        case (nil, nil): out.append("needs a panel or an action")
        case (_?, _?): out.append("has both a panel and an action")
        case (let p?, nil):
            if !panels.contains(where: { $0.id == p && $0.kind.isDockKind }) { out.append("no dock panel \(p)") }
            if !args.isEmpty { out.append("a panel command takes no args") }
            if input != nil { out.append("a panel command takes no input") }
        case (nil, let a?):
            if !panels.contains(where: { $0.verbs.contains(a) }) { out.append("action \(a) is not in any panel's verbs") }
            if !Self.reservedArgs.isDisjoint(with: args.keys) { out.append("args may not use name, phase or _") }
        }
        if let input {
            if input.arg.isEmpty {
                out.append("input needs an arg")
            } else if Self.reservedArgs.contains(input.arg) {
                out.append("input arg may not be name, phase or _")
            } else if args[input.arg] != nil {
                out.append("input arg \(input.arg) is also a fixed arg")
            }
        }
        if let hotkey {
            if let problem = hotkey.problem { out.append("hotkey: \(problem)") }
            if confirm { out.append("a confirm command has no default hotkey") }
            if input != nil { out.append("a command with input has no default hotkey") }
        }
        switch trigger {
        case .press: break
        case .hold:
            if action == nil { out.append("a hold command needs an action") }
            if hotkey == nil { out.append("a hold command needs a hotkey") }
            if palette { out.append("a hold command is shortcut-only: set palette to false") }
        case .unknown(let raw): out.append("unknown trigger \(raw)")
        }
        return out
    }
}

/// The manifest's `search`: the app answers the `search` verb with rows for MacHUD's search
/// bar (see `HUDSearchQuery`, `HUDSearchResult`, `HUDControlRouter.searchHandler`).
///
/// ```json
/// "search": {"title": "Scratch pads"}
/// ```
public struct HUDSearchSpec: Codable, Equatable, Sendable {
    /// What the rows are, for MacHUD's settings ("Include Scratch pads in search"); the app's
    /// name when absent.
    public var title: String?

    public init(title: String? = nil) {
        self.title = title
    }
}
