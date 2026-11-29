import Foundation

/// Finds the key word in what a recogniser wrote, however it spelled it.
///
/// - The key word itself, and any spelling of two or more words, is accepted anywhere in the text
///   ("That's fine. Okay Spotter, what is this?").
/// - A spelling of one word ("Spotter") is accepted only at the start, so that "the spotter said" does nothing.
/// - A near miss, one letter away from the key word's last word, is accepted at the start when the key word's
///   first words come before it ("Okay Sputter", "Okay spot her").
public struct KeyWordMatcher: Sendable {
    private let anywhere: [[String]]
    private let atStart: [[String]]
    private let lead: [String]
    private let core: String
    private let fuzzy: Bool

    /// Words people put in front of what they say. Up to two of them are skipped at the start.
    static let openers: Set<String> = ["hey", "hi", "um", "uh", "er", "oh", "so", "and", "well", "now", "okay"]

    public init(keyWord: String, spellings: [String] = [], fuzzy: Bool = true) {
        let main = Words.words(keyWord)
        var anywhere: [[String]] = main.isEmpty ? [] : [main]
        var atStart: [[String]] = []
        for spelling in spellings {
            let words = Words.words(spelling)
            guard !words.isEmpty, words != main else { continue }
            if words.count >= 2 {
                if !anywhere.contains(words) { anywhere.append(words) }
            } else if !atStart.contains(words) {
                atStart.append(words)
            }
        }
        self.anywhere = anywhere
        self.atStart = atStart
        self.lead = Array(main.dropLast())
        self.core = main.last ?? ""
        self.fuzzy = fuzzy
    }

    public init(settings: SpotterSettings) {
        self.init(keyWord: settings.keyWord, spellings: settings.keyWordSpellings, fuzzy: settings.keyWordFuzzy)
    }

    /// Where the key word is in a text. The wearer's own words begin at the end of the range.
    public func match(in text: String) -> Range<Int>? { match(Words.words(text)) }

    /// Where the key word is in a list of plain words.
    func match(_ words: [String]) -> Range<Int>? {
        // Anywhere: the last place a full spelling appears.
        var best: Range<Int>?
        for phrase in anywhere where phrase.count <= words.count {
            for start in stride(from: words.count - phrase.count, through: 0, by: -1)
            where Array(words[start..<start + phrase.count]) == phrase {
                if best == nil || start + phrase.count > best!.upperBound { best = start..<start + phrase.count }
                break
            }
        }
        if let best { return best }

        // At the start, after an opener or two.
        for skipped in 0...2 {
            guard skipped < words.count else { break }
            if skipped > 0, !Self.openers.contains(words[skipped - 1]) { break }
            for phrase in atStart where words[skipped] == phrase[0] {
                return skipped..<skipped + 1
            }
        }
        return fuzzy ? nearMiss(words) : nil
    }

    /// True when these words are how the key word begins and nothing more ("okay" for "Okay Spotter").
    func isStartOfKeyWord(_ words: [String]) -> Bool {
        guard !words.isEmpty else { return false }
        return (anywhere + atStart).contains { $0.count > words.count && Array($0.prefix(words.count)) == words }
    }

    private func nearMiss(_ words: [String]) -> Range<Int>? {
        guard core.count >= 5 else { return nil }
        // The key word's first words have to be there, at the start. A key word of one word has none.
        var start = 0
        if lead.isEmpty {
            while start < 2, start < words.count, Self.openers.contains(words[start]) { start += 1 }
        } else {
            var found: Int?
            for skipped in 0...2 where skipped + lead.count <= words.count {
                if skipped > 0, !Self.openers.contains(words[skipped - 1]) { break }
                if Array(words[skipped..<skipped + lead.count]) == lead { found = skipped + lead.count }
            }
            guard let found else { return nil }
            start = found
        }
        guard start < words.count else { return nil }
        if isClose(words[start]) { return 0..<start + 1 }
        if start + 1 < words.count, isClose(words[start] + words[start + 1]) { return 0..<start + 2 }
        return nil
    }

    private func isClose(_ word: String) -> Bool {
        word.count >= core.count - 1 && word.first == core.first && Words.editDistance(word, core) <= 1
    }
}
