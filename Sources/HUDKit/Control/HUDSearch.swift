import Foundation

/// A `search` request: what the user typed in MacHUD's search bar and how many rows to return.
///
/// ```json
/// {"command": "search", "args": {"q": "gro", "limit": "8"}}
/// ```
public struct HUDSearchQuery: Equatable, Sendable {
    public static let defaultLimit = 10
    /// A larger `limit` is reduced to this.
    public static let maxLimit = 50

    /// The search text as typed (may be empty: an app may then offer recent rows, or none).
    public var text: String
    public var limit: Int

    public init(text: String, limit: Int = HUDSearchQuery.defaultLimit) {
        self.text = text
        self.limit = limit
    }

    /// Parses `q=` (default empty) and `limit=` (a whole number from 1, default
    /// `defaultLimit`, at most `maxLimit`).
    public init(args: [String: String]) throws {
        text = args["q"] ?? ""
        if let raw = args["limit"] {
            guard let n = Int(raw), n >= 1 else { throw HUDControlError.invalid("limit must be a whole number from 1") }
            limit = min(n, Self.maxLimit)
        } else {
            limit = Self.defaultLimit
        }
    }

    /// The wire arguments, for MacHUD's side.
    public var args: [String: String] { ["q": text, "limit": String(limit)] }
}

/// One row an app returns for `search`. Opening it runs `panel` (shows that panel) or `action`
/// with `args`, through the same requests as a command from the search bar
/// (`request()`).
///
/// ```json
/// {"id": "pad-3", "title": "Groceries", "subtitle": "milk, eggs", "kind": "pad",
///  "symbol": "note.text", "action": "open", "args": {"id": "3"}, "score": 0.8}
/// ```
public struct HUDSearchResult: Codable, Equatable, Sendable {
    /// Unique among the app's rows and stable across queries (MacHUD may remember picks by it).
    public var id: String
    public var title: String
    /// One line under the title.
    public var subtitle: String?
    /// What the row is, in the app's words (`snippet`, `image`, `pad`); MacHUD may group or
    /// rank by it.
    public var kind: String?
    /// Absolute path of an image file to show as the row's thumbnail.
    public var image: String?
    /// SF Symbol for the row when there is no image (else MacHUD uses the app's icon).
    public var symbol: String?
    /// The dock panel opening the row shows.
    public var panel: String?
    /// The action opening the row runs.
    public var action: String?
    public var args: [String: String]
    /// How well the row matches, from 0 to 1, so MacHUD can rank rows across apps. Rows without
    /// one keep the app's order.
    public var score: Double?

    public init(id: String, title: String, subtitle: String? = nil, kind: String? = nil, image: String? = nil,
                symbol: String? = nil, panel: String? = nil, action: String? = nil, args: [String: String] = [:],
                score: Double? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.image = image
        self.symbol = symbol
        self.panel = panel
        self.action = action
        self.args = args
        self.score = score
    }

    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, kind, image, symbol, panel, action, args, score
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        image = try c.decodeIfPresent(String.self, forKey: .image)
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
        panel = try c.decodeIfPresent(String.self, forKey: .panel)
        action = try c.decodeIfPresent(String.self, forKey: .action)
        args = try c.decodeIfPresent([String: String].self, forKey: .args) ?? [:]
        score = try c.decodeIfPresent(Double.self, forKey: .score)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(subtitle, forKey: .subtitle)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(image, forKey: .image)
        try c.encodeIfPresent(symbol, forKey: .symbol)
        try c.encodeIfPresent(panel, forKey: .panel)
        try c.encodeIfPresent(action, forKey: .action)
        if !args.isEmpty { try c.encode(args, forKey: .args) }
        try c.encodeIfPresent(score, forKey: .score)
    }

    /// The row as a JSON object, as `search` replies with it.
    public var json: [String: Any] {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? ["id": id, "title": title]
    }

    /// Reads a row from a `search` reply (MacHUD's side).
    public static func decode(_ object: [String: Any]) throws -> HUDSearchResult {
        try JSONDecoder().decode(HUDSearchResult.self, from: JSONSerialization.data(withJSONObject: object))
    }

    /// Why the row cannot be shown, or nil. The router leaves such rows out of its reply.
    public var problem: String? {
        if id.isEmpty { return "needs an id" }
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "needs a title" }
        let hasPanel = !(panel ?? "").isEmpty, hasAction = !(action ?? "").isEmpty
        if hasPanel == hasAction { return hasPanel ? "has both a panel and an action" : "needs a panel or an action" }
        if !HUDCommand.reservedArgs.isDisjoint(with: args.keys) { return "args may not use name, phase or _" }
        if let image, !image.hasPrefix("/") { return "image must be an absolute path" }
        if let score, !(0...1).contains(score) { return "score must be from 0 to 1" }
        return nil
    }

    /// The request that opens the row: `panel action=show id= reason=summon`, or
    /// `action name=<action>` plus `args`.
    public func request() throws -> HUDCommand.Request {
        if let problem { throw HUDControlError.invalid("search result \(id): \(problem)") }
        if let panel, !panel.isEmpty { return HUDCommand.panelRequest(panel, origin: .palette) }
        return HUDCommand.actionRequest(action ?? "", args: args)
    }
}
