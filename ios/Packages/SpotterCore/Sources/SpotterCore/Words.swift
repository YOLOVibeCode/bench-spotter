import Foundation

/// One word of what was heard, and where it began in the text it came from.
struct Token: Sendable, Equatable {
    var word: String
    var start: String.Index
}

/// Turning what a recogniser wrote into plain words that can be compared.
enum Words {
    /// The words of a text, lower case, without punctuation. Apostrophes inside a word stay ("that's"), and so
    /// does the point inside a number ("3.3"). "OK" and "O.K." become "okay".
    static func tokens(_ text: String) -> [Token] {
        var out: [Token] = []
        var word = ""
        var wordStart = text.startIndex
        func close() {
            while word.hasSuffix("'") { word.removeLast() }
            if !word.isEmpty { out.append(Token(word: word, start: wordStart)) }
            word = ""
        }
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if character.isLetter || character.isNumber {
                if word.isEmpty { wordStart = index }
                word += character.lowercased()
            } else if character == "'" || character == "\u{2019}" {
                if !word.isEmpty { word += "'" }
            } else if character == ".", let last = word.last, last.isNumber, next < text.endIndex, text[next].isNumber {
                word += "."
            } else {
                close()
            }
            index = next
        }
        close()
        return okay(out)
    }

    static func words(_ text: String) -> [String] { tokens(text).map(\.word) }

    /// The text from the word at `index` to the end, as it was written.
    static func text(_ source: String, from index: Int, in tokens: [Token]) -> String {
        guard index < tokens.count else { return "" }
        return String(source[tokens[index].start...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "ok" and "o k" are the same word as "okay".
    private static func okay(_ tokens: [Token]) -> [Token] {
        var out: [Token] = []
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if token.word == "o", index + 1 < tokens.count, tokens[index + 1].word == "k" {
                out.append(Token(word: "okay", start: token.start))
                index += 2
            } else {
                out.append(token.word == "ok" ? Token(word: "okay", start: token.start) : token)
                index += 1
            }
        }
        return out
    }

    /// How many single-letter changes turn one word into the other.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var previous = Array(0...y.count)
        for i in 1...x.count {
            var current = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[y.count]
    }

    static func commonPrefix(_ a: [String], _ b: [String]) -> Int {
        var count = 0
        while count < a.count, count < b.count, a[count] == b[count] { count += 1 }
        return count
    }

    private static let numberWords: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty",
        "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "half",
    ]

    /// True for "3.3", "12", "5v" and for number words such as "three".
    static func isNumber(_ word: String) -> Bool {
        if let first = word.first, first.isNumber { return true }
        return numberWords.contains(word)
    }
}
