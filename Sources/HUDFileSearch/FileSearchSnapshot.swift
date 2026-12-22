import Foundation

/// An ordered, bounded handoff to a file browser. No excerpts or document bytes cross the socket.
public struct FileSearchSnapshot: Codable, Sendable, Equatable {
    public static let limit = 100
    public let version: Int
    public let paths: [String]
    public let truncated: Bool

    public init(paths: [String], truncated: Bool) {
        version = 1
        self.paths = paths
        self.truncated = truncated
    }

    public func encoded() throws -> String {
        let data = try JSONEncoder().encode(self)
        try validate(size: data.count)
        return String(decoding: data, as: UTF8.self)
    }

    public static func decode(_ string: String) throws -> Self {
        let size = string.utf8.count
        guard size <= 256 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        let value = try JSONDecoder().decode(Self.self, from: Data(string.utf8))
        try value.validate(size: size)
        return value
    }

    private func validate(size: Int) throws {
        guard version == 1, size <= 256 * 1024, paths.count <= Self.limit,
              Set(paths).count == paths.count, paths.allSatisfy({ path in
                  path.hasPrefix("/") && !path.utf8.contains(0) && path.utf8.count < 1024 &&
                      (path as NSString).standardizingPath == path && FileNameQuery.includes(path)
              }) else { throw CocoaError(.fileReadCorruptFile) }
    }
}
