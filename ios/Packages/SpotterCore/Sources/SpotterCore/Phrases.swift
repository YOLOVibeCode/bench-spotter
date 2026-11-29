import Foundation

/// The fixed phrases of the README table "What you can say". A phrase counts only when it is the whole of
/// what was said: "next" is a command, "next to it is a red wire" is not.
enum Phrases {
    static let lists: [(VoiceCommand, [String])] = [
        (.next, ["next", "next step", "next one", "done", "that's done", "okay", "go on", "continue", "keep going"]),
        (.back, ["go back", "back", "go back one", "previous", "previous step", "the step before"]),
        (.whereWasI, ["where was i", "where am i", "where were we", "where are we", "what step am i on", "which step am i on"]),
        (.look, ["look", "look now", "look at this", "look at that", "take a look", "have a look", "look again"]),
        (.again, ["say that again", "say again", "say it again", "again", "repeat", "repeat that", "one more time", "what was that"]),
        (.more, ["tell me more", "more", "more detail", "more details", "explain", "the long answer"]),
        (.leave, [
            "leave this walk", "leave the walk", "leave walk", "leave this walkthrough", "leave the walkthrough",
            "end this walk", "end the walk", "stop the walk", "stop this walk", "quit the walk", "exit the walk",
        ]),
        (.stop, ["stop", "stop stop", "stop it", "stop talking", "be quiet", "quiet", "enough", "that's enough", "shut up"]),
        (.goodbye, [
            "goodbye", "good bye", "bye", "bye bye", "end session", "end the session", "end this session",
            "that's all", "we're done", "we are done",
        ]),
    ]

    private static let table: [String: VoiceCommand] = {
        var table: [String: VoiceCommand] = [:]
        for (command, phrases) in lists {
            for phrase in phrases { table[phrase] = command }
        }
        return table
    }()

    /// Short words worth hinting to a recogniser.
    static let vocabulary = [
        "next", "done", "go back", "where was I", "look", "say that again", "tell me more", "leave this walk", "stop",
        "goodbye",
    ]

    /// Small words in front of a phrase that change nothing ("um, next").
    static let fillers: Set<String> = ["um", "uh", "er", "oh", "well", "so", "and", "now", "okay", "hey", "please", "yeah"]

    /// The command these words are, when they are exactly one of the phrases.
    static func command(_ words: [String]) -> VoiceCommand? {
        guard !words.isEmpty, words.count <= 7 else { return nil }
        if let found = table[words.joined(separator: " ")] { return found }
        let bare = strip(words)
        guard bare != words, !bare.isEmpty else { return nil }
        return table[bare.joined(separator: " ")]
    }

    /// The words without the small words in front and "please" behind.
    static func strip(_ words: [String]) -> [String] {
        var out = words[...]
        while let first = out.first, fillers.contains(first) { out = out.dropFirst() }
        while let last = out.last, last == "please" { out = out.dropLast() }
        return Array(out)
    }

    private static let guideLeads: [[String]] = [
        ["guide", "me"], ["walk", "me", "through"], ["take", "me", "through"], ["talk", "me", "through"],
        ["step", "by", "step"],
    ]

    /// True when the wearer asks to be guided ("guide me through checking the cable").
    static func asksForGuide(_ words: [String]) -> Bool {
        guideLeads.contains { lead in
            guard lead.count <= words.count else { return false }
            return (0...(words.count - lead.count)).contains { Array(words[$0..<$0 + lead.count]) == lead }
        }
    }

    private static let unfinishedEndings: Set<String> = [
        "and", "but", "or", "so", "because", "um", "uh", "er", "the", "a", "an", "if", "then", "also", "plus", "well",
    ]

    /// True when the words stop in a way that shows more is coming ("I'm looking at this board and").
    static func endsUnfinished(_ words: [String]) -> Bool {
        guard let last = words.last else { return false }
        return unfinishedEndings.contains(last)
    }

    private static let readThat: Set<String> = ["read that", "read this", "read it", "read the label", "read that label"]

    /// True for "read that": the question that wants a full-size photo, when that switch is on.
    static func asksToRead(_ words: [String]) -> Bool {
        readThat.contains(strip(words).joined(separator: " "))
    }
}
