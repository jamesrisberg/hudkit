import Foundation

/// `Contents/Resources/machud.json`: what a MacHUD-aware app offers, readable without launching it.
///
/// ```json
/// {"id": "xyz.viawormhole.wormhole", "name": "Wormhole", "socket": "wormhole", "iconName": "circle.dotted",
///  "panels": [{"id": "portal", "title": "Portal", "symbol": "circle.dotted", "kind": "hover", "order": 1,
///              "defaultSize": [220, 220], "compactSize": [72, 72],
///              "capabilities": ["acceptsFileDrop"], "verbs": ["show", "hide", "toggle"],
///              "settingsSchema": "settings.json"}],
///  "commands": [{"id": "toggle", "title": "Show Wormhole", "panel": "portal",
///                "hotkey": {"key": "p", "modifiers": ["control", "option"]}}]}
/// ```
///
/// `commands` (`HUDCommand`) and `search` (`HUDSearchSpec`) are read leniently: an entry that
/// does not decode is left out and reported in `problems`, never failing the whole manifest.
public struct HUDManifest: Codable, Equatable, Sendable {
    public static let fileName = "machud.json"

    /// Bundle identifier of the app.
    public var id: String
    public var name: String
    /// Socket name; the path is `HUDSocket.path(for: socket)`. An absolute path is used as is.
    public var socket: String
    public var panels: [Panel]
    /// SF Symbol MacHUD shows for the app when its bundle icon is missing.
    public var iconName: String?
    /// What the user can run from MacHUD's search bar and shortcuts (see `HUDCommand`).
    public var commands: [HUDCommand]
    /// Present when the app answers the `search` verb with rows for MacHUD's search bar.
    public var search: HUDSearchSpec?
    /// Entries of `commands` or `search` that did not decode (never encoded).
    public var decodingProblems: [Problem]

    public init(id: String, name: String, socket: String, panels: [Panel] = [], iconName: String? = nil,
                commands: [HUDCommand] = [], search: HUDSearchSpec? = nil) {
        self.id = id
        self.name = name
        self.socket = socket
        self.panels = panels
        self.iconName = iconName
        self.commands = commands
        self.search = search
        self.decodingProblems = []
    }

    enum CodingKeys: String, CodingKey {
        case id, name, socket, panels, iconName, commands, search
    }

    public struct Panel: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        /// SF Symbol name.
        public var symbol: String?
        public var defaultSize: HUDSize?
        public var compactSize: HUDSize?
        public var capabilities: [String]
        /// Verbs the panel accepts beyond the required set (and the required ones it supports).
        public var verbs: [String]
        /// Path of a settings schema, relative to `Contents/Resources`.
        public var settingsSchema: String?
        /// How MacHUD presents the panel: `windowed` panels are placed, parked, dismissed and
        /// summoned by click; `hover` panels drop down while the pointer is over their dock
        /// button and go away when it leaves; `widget` panels are widget types MacHUD places on
        /// the desktop (no dock button; see `widget` and `HUDWidgetHost`).
        public var kind: Kind
        /// Sort key within its `kind` group on the MacHUD dock (ascending; panels without one
        /// come after those with one, in manifest order).
        public var order: Int?
        /// The widget type's description; set for (and only meaningful on) `kind: widget`
        /// panels, which always have one (the defaults when the manifest leaves it out).
        public var widget: HUDWidgetSpec?

        /// A panel kind. Decoding never fails on a kind this HUDKit does not know (a newer
        /// contract's): it is kept verbatim as `unknown`, round-trips, and is never treated as
        /// windowed or listed among dock panels. A missing or non-string `kind` is `windowed`
        /// (manifests from before kinds existed).
        public enum Kind: Hashable, Sendable, Codable, RawRepresentable, CustomStringConvertible {
            case windowed, hover, widget
            case unknown(String)

            public init(rawValue: String) {
                switch rawValue {
                case "windowed": self = .windowed
                case "hover": self = .hover
                case "widget": self = .widget
                default: self = .unknown(rawValue)
                }
            }

            public var rawValue: String {
                switch self {
                case .windowed: return "windowed"
                case .hover: return "hover"
                case .widget: return "widget"
                case .unknown(let raw): return raw
                }
            }

            public var description: String { rawValue }

            /// Whether this HUDKit knows the kind.
            public var isKnown: Bool {
                if case .unknown = self { return false }
                return true
            }

            /// Whether MacHUD's tool dock shows panels of this kind (hover and windowed).
            public var isDockKind: Bool { self == .hover || self == .windowed }

            public init(from decoder: Decoder) throws {
                self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
            }

            public func encode(to encoder: Encoder) throws {
                var c = encoder.singleValueContainer()
                try c.encode(rawValue)
            }
        }

        public init(id: String, title: String, symbol: String? = nil, defaultSize: HUDSize? = nil,
                    compactSize: HUDSize? = nil, capabilities: [String] = [], verbs: [String] = [],
                    settingsSchema: String? = nil, kind: Kind = .windowed, order: Int? = nil,
                    widget: HUDWidgetSpec? = nil) {
            self.id = id
            self.title = title
            self.symbol = symbol
            self.defaultSize = defaultSize
            self.compactSize = compactSize
            self.capabilities = capabilities
            self.verbs = verbs
            self.settingsSchema = settingsSchema
            self.kind = kind
            self.order = order
            self.widget = kind == .widget ? (widget ?? HUDWidgetSpec()) : widget
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? id
            symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
            defaultSize = try c.decodeIfPresent(HUDSize.self, forKey: .defaultSize)
            compactSize = try c.decodeIfPresent(HUDSize.self, forKey: .compactSize)
            capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
            verbs = try c.decodeIfPresent([String].self, forKey: .verbs) ?? []
            settingsSchema = try c.decodeIfPresent(String.self, forKey: .settingsSchema)
            kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .windowed
            order = try? c.decodeIfPresent(Int.self, forKey: .order)
            // Lenient like `order`: a malformed widget object reads as the defaults.
            let spec = try? c.decodeIfPresent(HUDWidgetSpec.self, forKey: .widget)
            widget = kind == .widget ? (spec ?? HUDWidgetSpec()) : spec
        }

        /// The JSON object form used by `hello`.
        public var json: [String: Any] {
            let data = (try? JSONEncoder().encode(self)) ?? Data()
            return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? ["id": id, "title": title]
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        socket = try c.decode(String.self, forKey: .socket)
        panels = try c.decodeIfPresent([Panel].self, forKey: .panels) ?? []
        iconName = try? c.decodeIfPresent(String.self, forKey: .iconName)
        var problems: [Problem] = []
        commands = []
        if c.contains(.commands), (try? c.decodeNil(forKey: .commands)) != true {
            if let entries = try? c.decode([Lossy].self, forKey: .commands) {
                for (index, entry) in entries.enumerated() {
                    switch entry.result {
                    case .success(let command): commands.append(command)
                    case .failure(let error):
                        problems.append(Problem(command: nil, message: "commands[\(index)]: \(Self.describe(error, dropping: 2))"))
                    }
                }
            } else {
                problems.append(Problem(command: nil, message: "commands: must be an array"))
            }
        }
        do {
            search = try c.decodeIfPresent(HUDSearchSpec.self, forKey: .search)
        } catch {
            search = nil
            problems.append(Problem(command: nil, message: "search: \(Self.describe(error, dropping: 1))"))
        }
        decodingProblems = problems
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(socket, forKey: .socket)
        try c.encode(panels, forKey: .panels)
        try c.encodeIfPresent(iconName, forKey: .iconName)
        if !commands.isEmpty { try c.encode(commands, forKey: .commands) }
        try c.encodeIfPresent(search, forKey: .search)
    }

    /// One `commands` element: decoding it always succeeds and keeps the element's own error.
    private struct Lossy: Decodable {
        let result: Result<HUDCommand, Error>
        init(from decoder: Decoder) throws { result = Result { try HUDCommand(from: decoder) } }
    }

    /// A decoding error in a line: the key path below the first `dropping` keys and what was wrong.
    static func describe(_ error: Error, dropping: Int) -> String {
        func path(_ context: DecodingError.Context) -> String {
            let keys = context.codingPath.dropFirst(dropping).map { $0.intValue.map(String.init) ?? $0.stringValue }
            return keys.isEmpty ? "" : keys.joined(separator: ".") + ": "
        }
        switch error as? DecodingError {
        case .typeMismatch(let type, let context)?: return "\(path(context))expected \(Self.typeName(type))"
        case .valueNotFound(let type, let context)?: return "\(path(context))expected \(Self.typeName(type))"
        case .keyNotFound(let key, let context)?: return "\(path(context))missing \(key.stringValue)"
        case .dataCorrupted(let context)?: return "\(path(context))\(context.debugDescription)"
        default: return "\(error)"
        }
    }

    private static func typeName(_ type: Any.Type) -> String {
        switch type {
        case is String.Type: return "a string"
        case is Bool.Type: return "true or false"
        case is [String].Type, is [Any].Type: return "an array"
        case is [String: Any].Type, is [String: String].Type: return "an object"
        default: return "an object"
        }
    }

    public func panel(id: String) -> Panel? { panels.first { $0.id == id } }

    /// The panels MacHUD's tool dock shows (hover and windowed), in `dockSorted` order. Empty
    /// for an app that only serves widgets: such an app has no dock button.
    public var dockPanels: [Panel] { Self.dockSorted(panels) }

    /// The widget types the app serves (`kind: widget` panels), in manifest order.
    public var widgetPanels: [Panel] { panels.filter { $0.kind == .widget } }

    /// MacHUD dock order: hover panels first, then windowed; within a kind by `order`
    /// (panels without one last), ties kept in their given order. Widget panels and kinds
    /// this HUDKit does not know are left out: they never get a dock button.
    public static func dockSorted(_ panels: [Panel]) -> [Panel] {
        panels.filter(\.kind.isDockKind).enumerated().sorted { a, b in
            let ka = a.element.kind == .hover ? 0 : 1, kb = b.element.kind == .hover ? 0 : 1
            if ka != kb { return ka < kb }
            switch (a.element.order, b.element.order) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// Where this app's control socket lives.
    public var socketPath: String {
        socket.hasPrefix("/") ? socket : HUDSocket.path(for: socket)
    }

    // MARK: - Loading

    public static func decode(_ data: Data) throws -> HUDManifest {
        try JSONDecoder().decode(HUDManifest.self, from: data)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// `<bundle>/Contents/Resources/machud.json`.
    public static func manifestURL(inBundleAt bundleURL: URL) -> URL {
        bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true).appendingPathComponent(fileName)
    }

    /// Reads the manifest of the app bundle at `bundleURL`.
    public static func load(fromBundleAt bundleURL: URL) throws -> HUDManifest {
        try decode(Data(contentsOf: manifestURL(inBundleAt: bundleURL)))
    }

    /// The running app's own manifest, if its bundle has one.
    public static var main: HUDManifest? {
        try? load(fromBundleAt: Bundle.main.bundleURL)
    }
}

/// A width/height pair encoded as a two-element JSON array: `[220, 220]`.
public struct HUDSize: Codable, Equatable, Hashable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    public init(_ size: CGSize) { self.init(width: Double(size.width), height: Double(size.height)) }

    public var cgSize: CGSize { CGSize(width: width, height: height) }

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        width = try c.decode(Double.self)
        height = try c.decode(Double.self)
        if !c.isAtEnd {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "size must be [width, height]")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(width)
        try c.encode(height)
    }
}
