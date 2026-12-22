import Foundation

/// Shared by the launcher and Sift. Spotlight rejects single-child AND predicates.
public enum FileNameQuery {
    public static func terms(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public static func predicate(_ text: String) -> NSPredicate {
        let terms = terms(text).map { NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, $0) }
        switch terms.count {
        case 0: return NSPredicate(value: false)
        case 1: return terms[0]
        default: return NSCompoundPredicate(andPredicateWithSubpredicates: terms)
        }
    }

    /// Launcher searches exclude app bundles even when the Finder hides their extension.
    public static func launcherPredicate(_ text: String) -> NSPredicate {
        NSCompoundPredicate(andPredicateWithSubpredicates: [
            predicate(text), NSPredicate(format: "NOT (%K == %@)", "kMDItemContentType", "com.apple.application-bundle")
        ])
    }

    public static func includes(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        !path.hasPrefix(home + "/Library/") && !path.contains("/.") &&
            !path.contains("/node_modules/") && !path.hasSuffix("/node_modules") && path != home + "/Library"
    }
}
