import Foundation

public extension HUDManifest {
    /// Something wrong with the manifest's `commands` or `search`.
    struct Problem: Equatable, Sendable, CustomStringConvertible {
        /// The command's id, when the problem is one command's.
        public var command: String?
        public var message: String

        public init(command: String?, message: String) {
            self.command = command
            self.message = message
        }

        public var description: String { command.map { "command \($0): \(message)" } ?? message }
    }

    /// The manifest's problems: invalid entries left out while decoding, then each command's own
    /// (`HUDCommand.problems(panels:)`), then a repeated id or a hotkey another command already
    /// has. Empty for a manifest without commands.
    var problems: [Problem] { decodingProblems + checkedCommands.flatMap(\.problems) }

    /// Throws `ValidationError` listing every problem. An app's manifest test calls it.
    func validate() throws {
        let problems = problems
        if !problems.isEmpty { throw ValidationError(problems: problems) }
    }

    struct ValidationError: Error, CustomStringConvertible, Equatable {
        public var problems: [Problem]
        public var description: String { problems.map(\.description).joined(separator: "; ") }
    }

    /// The commands MacHUD offers and runs: those without a problem of their own, the first
    /// valid one of any repeated id, and none whose hotkey an earlier valid command already has.
    var usableCommands: [HUDCommand] { checkedCommands.filter(\.problems.isEmpty).map(\.command) }

    /// The usable command with this id.
    func command(id: String) -> HUDCommand? { usableCommands.first { $0.id == id } }

    private var checkedCommands: [(command: HUDCommand, problems: [Problem])] {
        var ids = Set<String>()
        var chords: [HUDHotKey: String] = [:]
        // Only a valid command claims its id and chord: a broken one never makes a good one unusable.
        return commands.map { command in
            var messages = command.problems(panels: panels)
            if messages.isEmpty {
                if ids.contains(command.id) { messages.append("duplicate id") }
                if let chord = command.hotkey?.canonical, let owner = chords[chord] {
                    messages.append("hotkey \(chord.display) is also \(owner)'s")
                }
                if messages.isEmpty {
                    ids.insert(command.id)
                    if let chord = command.hotkey?.canonical { chords[chord] = command.id }
                }
            }
            return (command, messages.map { Problem(command: command.id, message: $0) })
        }
    }
}
