import Foundation

/// The shapes of an answer to the guide's own question (README: "Yes", "no", a reading, "it says ...").
///
/// Which shape is accepted depends on what the guide said it expects:
/// - `yesno`: short, and it starts with yes or no ("yes", "no it's still there", "it did", "I do", "I can't",
///   "I don't hear it").
/// - `reading`: short, and it has a number in it ("three point three volts") or says what a screen shows
///   ("it says low battery").
/// - `choice`: short, and it picks one ("the first one", "both"), or uses a word the guide just offered.
public enum ReplyGrammar {
    static let yes: Set<String> = ["yes", "yeah", "yep", "yup", "correct", "affirmative", "right", "sure"]
    static let no: Set<String> = ["no", "nope", "nah", "negative"]
    /// How a reply may begin when it is a yes with no "yes" in it. To "Do you hear the tone?" people say "I do",
    /// "I can", "I hear it". These are only the first two or three words: "I need the other screwdriver" begins
    /// with none of them.
    private static let yesLeads: Set<String> = [
        "it did", "it does", "it is", "it has", "it was", "they are", "they do",
        "i do", "i can", "i did", "i have", "i hear it", "i see it",
    ]
    /// The same for a no. A no is looked for first, so "I do not" is not taken for "I do".
    private static let noLeads: Set<String> = [
        "it didn't", "it doesn't", "it isn't", "it hasn't", "it wasn't", "it did not", "it does not", "it is not",
        "it has not", "it was not", "not yet", "they aren't", "they don't", "they are not", "they do not",
        "i don't", "i can't", "i cannot", "i didn't", "i haven't", "i do not", "i can not", "i did not", "i have not",
    ]
    private static let softeners: Set<String> = ["um", "uh", "er", "oh", "well", "so", "okay"]
    private static let readingVerbs: Set<String> = ["says", "say", "reads", "read", "reading", "shows", "showing", "displays"]
    private static let emptyReadings: Set<String> = ["nothing", "blank", "none"]
    private static let picks: Set<String> = [
        "first", "second", "third", "fourth", "fifth", "last", "one", "two", "three", "four", "five", "either",
        "both", "neither", "none", "left", "right", "top", "bottom", "former", "latter",
    ]
    private static let small: Set<String> = [
        "the", "this", "that", "these", "those", "with", "from", "have", "what", "which", "when", "then", "your",
        "them", "they", "there", "here", "does", "will", "want", "would", "like", "into", "over", "about",
    ]

    /// True when the words have the shape of an answer to what the guide expects.
    ///
    /// - Parameters:
    ///   - offered: the words of what the guide just said, for `choice`.
    ///   - maxWords: longer speech is not a reply. With the key word there is no limit: pass `Int.max`.
    public static func fits(_ words: [String], expect: Expect, offered: Set<String> = [], maxWords: Int) -> Bool {
        guard !words.isEmpty, words.count <= maxWords else { return false }
        switch expect {
        case .none: return false
        case .yesno: return yesOrNo(words) != nil
        case .reading: return isReading(words)
        case .choice: return isChoice(words, offered: offered)
        }
    }

    /// `true` for yes, `false` for no, `nil` when the words are neither.
    public static func yesOrNo(_ words: [String]) -> Bool? {
        var rest = words[...]
        while let first = rest.first, softeners.contains(first), rest.count > 1 { rest = rest.dropFirst() }
        guard let first = rest.first else { return nil }
        if yes.contains(first) { return true }
        if no.contains(first) { return false }
        if rest.count >= 2 {
            let two = rest.prefix(2).joined(separator: " ")
            let three = rest.prefix(3).joined(separator: " ")
            if noLeads.contains(two) || noLeads.contains(three) { return false }
            if yesLeads.contains(two) || yesLeads.contains(three) { return true }
        }
        return nil
    }

    static func isReading(_ words: [String]) -> Bool {
        if words.contains(where: Words.isNumber) { return true }
        if words.prefix(4).contains(where: readingVerbs.contains) { return true }
        return words.count <= 3 && words.contains(where: emptyReadings.contains)
    }

    static func isChoice(_ words: [String], offered: Set<String>) -> Bool {
        if yesOrNo(words) != nil { return true }
        if words.contains(where: { picks.contains($0) || Words.isNumber($0) }) { return true }
        return words.contains { $0.count >= 4 && !small.contains($0) && offered.contains($0) }
    }
}
