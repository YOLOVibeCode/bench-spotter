import Foundation

/// Cuts an answer into sentences as it arrives, so the voice can start on the first one while the rest is
/// still being written.
///
/// A sentence ends at ". ", "! " or "? " (or a line break). It does not end:
/// - inside a number or a part name ("3.3 volts", "U7.2"): there is no space after the point;
/// - after a step heading ("Step 2 of 34. Unplug the cable." is one sentence);
/// - after a short opening ("Yes. It is the bulb." is one sentence) or an abbreviation ("e.g.");
/// - at the very end of what has arrived so far: more may follow, so `flush()` gives the rest.
public struct SentenceChunker: Sendable {
    /// Shorter openings stay attached to the sentence after them.
    public var minimumLength: Int
    private var pending = ""

    public init(minimumLength: Int = 12) {
        self.minimumLength = minimumLength
    }

    /// Takes the next piece of the answer. Returns the sentences it completed, ready to speak.
    public mutating func push(_ piece: String) -> [String] {
        pending += piece
        var out: [String] = []
        while let cut = boundary() {
            let sentence = Self.forTheEar(String(pending[..<cut]))
            pending = String(pending[cut...])
            if !sentence.isEmpty { out.append(sentence) }
        }
        return out
    }

    /// Call when the answer has ended: what is left is the last sentence.
    public mutating func flush() -> [String] {
        let rest = Self.forTheEar(pending)
        pending = ""
        return rest.isEmpty ? [] : [rest]
    }

    private static let abbreviations: Set<String> = ["e.g.", "i.e.", "vs.", "etc.", "approx.", "fig.", "ref.", "max.", "min."]
    private static let closers: Set<Character> = ["\"", "'", ")", "]", "\u{201D}", "\u{2019}"]

    private func boundary() -> String.Index? {
        var index = pending.startIndex
        while index < pending.endIndex {
            let character = pending[index]
            var after = pending.index(after: index)
            if character == "\n" {
                let head = pending[..<index]
                if !head.allSatisfy(\.isWhitespace), !Self.isStepHeading(head) { return after }
            } else if character == "." || character == "!" || character == "?" {
                while after < pending.endIndex, Self.closers.contains(pending[after]) { after = pending.index(after: after) }
                // A sentence ends only where white space follows. A mark at the end of what has arrived may
                // still be the point in "3.3".
                if after < pending.endIndex, pending[after].isWhitespace, endsSentence(pending[..<after], next: after) {
                    return after
                }
            }
            index = pending.index(after: index)
        }
        return nil
    }

    private func endsSentence(_ head: Substring, next: String.Index) -> Bool {
        let trimmed = head.drop(while: \.isWhitespace)
        guard trimmed.count >= minimumLength else { return false }
        // A step heading stays with its step, also behind a few words ("Going back. Step 2 of 34. ...").
        if Self.isStepHeading(Self.lastClause(of: trimmed)) { return false }
        let lastWord = trimmed.split(whereSeparator: \.isWhitespace).last.map { $0.lowercased() } ?? ""
        if Self.abbreviations.contains(lastWord) { return false }
        // "No. 5" is a number, "No. That is wrong." is a sentence.
        if lastWord == "no." {
            let rest = pending[next...].drop(while: \.isWhitespace)
            if rest.isEmpty || rest.first?.isNumber == true { return false }
        }
        return true
    }

    /// What follows the last sentence mark inside the text: for "Going back. Step 2 of 34." that is
    /// "Step 2 of 34.".
    private static func lastClause(of text: Substring) -> Substring {
        var index = text.endIndex
        // Skip the mark the text ends with.
        while index > text.startIndex, ".!?:\"')]".contains(text[text.index(before: index)]) { index = text.index(before: index) }
        while index > text.startIndex {
            let before = text.index(before: index)
            if text[before].isWhitespace, before > text.startIndex, ".!?".contains(text[text.index(before: before)]) {
                return text[index...]
            }
            index = before
        }
        return text
    }

    /// "Step 2", "Step 2 of 34", with or without a mark after it.
    static func isStepHeading(_ text: Substring) -> Bool {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: ".:,*#"))
        }.filter { !$0.isEmpty }
        func isCount(_ word: String) -> Bool { !word.isEmpty && word.allSatisfy(\.isNumber) }
        if words.count == 2 { return words[0] == "step" && isCount(words[1]) }
        if words.count == 4 { return words[0] == "step" && isCount(words[1]) && words[2] == "of" && isCount(words[3]) }
        return false
    }

    /// Takes out what a voice reads badly: marks for bold and code, heading marks, list bullets, line breaks.
    public static func forTheEar(_ text: String) -> String {
        var out = text
        for mark in ["**", "__", "`", "*"] { out = out.replacingOccurrences(of: mark, with: "") }
        out = out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while out.hasPrefix("#") { out.removeFirst() }
        for bullet in ["- ", "\u{2022} ", "\u{2013} "] where out.hasPrefix(bullet) { out.removeFirst(bullet.count) }
        return out.trimmingCharacters(in: .whitespaces)
    }
}
