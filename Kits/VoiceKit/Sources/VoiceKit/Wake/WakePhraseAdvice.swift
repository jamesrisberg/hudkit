import Foundation

/// Validation and coaching for a custom wake phrase before training.
///
/// Short or everyday phrases produce frequent stage-1 wakes during ordinary room speech, so
/// the enrolment flow warns when a phrase has fewer than 3 syllables, only one word, or matches
/// common conversational phrases.
public struct WakePhraseAdvice: Equatable, Sendable {
    public enum Severity: String, Codable, Equatable, Sendable {
        case ok, warning, invalid
    }

    public static let minimumRecommendedSyllables = 3
    public static let maximumWords = 6
    public static let maximumCharacters = 48

    public let normalized: String
    public let wordCount: Int
    public let syllableCount: Int
    public let severity: Severity
    public let warnings: [String]

    public var isValid: Bool { severity != .invalid }

    /// Everyday greetings and short words that occur often in normal speech and meetings.
    private static let commonPhrases: Set<String> = [
        "hello", "hi", "hey", "hey there", "hey you", "hey guys", "hey everyone", "hey folks",
        "good morning", "good afternoon", "good evening", "thank you", "excuse me", "hold on",
        "wait a second", "let me see", "okay", "ok", "yes", "no", "please", "sorry", "computer",
        "assistant", "mac", "hey mac", "hey hey", "open up", "wake up", "listen", "start",
    ]

    public static func assess(_ rawPhrase: String) -> WakePhraseAdvice {
        let trimmed = rawPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = TriggerPhrase.words(trimmed)
        let normalized = words.joined(separator: " ")

        guard !words.isEmpty else {
            return WakePhraseAdvice(
                normalized: "", wordCount: 0, syllableCount: 0, severity: .invalid,
                warnings: ["Enter a phrase with at least one spoken word."])
        }
        guard trimmed.count <= maximumCharacters, words.count <= maximumWords else {
            return WakePhraseAdvice(
                normalized: normalized, wordCount: words.count,
                syllableCount: words.reduce(0) { $0 + estimateSyllables($1) },
                severity: .invalid,
                warnings: ["Keep wake phrases short enough to say in one breath (at most \(maximumWords) words)."])
        }

        let syllables = words.reduce(0) { $0 + estimateSyllables($1) }
        var warnings: [String] = []

        if syllables < minimumRecommendedSyllables {
            warnings.append(
                "This phrase is about \(syllables) syllable\(syllables == 1 ? "" : "s"). "
                    + "Short phrases wake accidentally during normal conversation; aim for at least \(minimumRecommendedSyllables) syllables (such as “Hey Computer” or “Hey Lantern”)."
            )
        }
        if words.count == 1 {
            warnings.append(
                "A two-word phrase (for example, starting with “Hey” or “Okay”) is much less likely to fire by accident than a single word."
            )
        }
        if commonPhrases.contains(normalized) {
            warnings.append(
                "“\(trimmed)” is an everyday phrase that occurs often in normal conversation. Choose a more distinctive word."
            )
        }

        return WakePhraseAdvice(
            normalized: normalized,
            wordCount: words.count,
            syllableCount: syllables,
            severity: warnings.isEmpty ? .ok : .warning,
            warnings: warnings)
    }

    /// Lightweight English syllable counter (vowel groups with silent-e and `-le` adjustments).
    public static func estimateSyllables(_ word: String) -> Int {
        let letters = word.lowercased().filter { $0 >= "a" && $0 <= "z" }
        if letters.isEmpty {
            return word.isEmpty ? 0 : 1
        }
        if letters.count <= 3 { return 1 }

        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        let chars = Array(letters)
        var groups = 0
        var inVowelGroup = false
        for ch in chars {
            let isVowel = vowels.contains(ch)
            if isVowel && !inVowelGroup {
                groups += 1
            }
            inVowelGroup = isVowel
        }

        // Silent trailing "e" (unless consonant + "le", e.g. "table", "maple").
        if letters.hasSuffix("e") && !letters.hasSuffix("ee") && !letters.hasSuffix("ye") {
            let consonantLE = letters.hasSuffix("le") && chars.count >= 3 && !vowels.contains(chars[chars.count - 3])
            if !consonantLE && groups > 1 {
                groups -= 1
            }
        }
        // "-ed" after non-t/d is usually silent ("walked" = 1, "wanted" = 2).
        if letters.hasSuffix("ed") && chars.count >= 4 {
            let prev = chars[chars.count - 3]
            if prev != "t" && prev != "d" && !vowels.contains(prev) && groups > 1 {
                groups -= 1
            }
        }
        return max(1, groups)
    }
}
