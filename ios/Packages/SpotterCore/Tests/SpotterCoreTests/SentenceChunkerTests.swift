import Foundation
import Testing
@testable import SpotterCore

@Suite("Cutting an answer into sentences for the ear")
struct SentenceChunkerTests {
    /// Feeds a text in pieces of a given size and returns every sentence, the flushed rest included.
    private func chunk(_ text: String, pieceSize: Int) -> [String] {
        var chunker = SentenceChunker()
        var out: [String] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            let piece = rest.prefix(pieceSize)
            rest = rest.dropFirst(piece.count)
            out += chunker.push(String(piece))
        }
        return out + chunker.flush()
    }

    static let texts: [(String, [String])] = [
        (
            "That is the charging connector. It has four pins. Pin one is ground.",
            ["That is the charging connector.", "It has four pins.", "Pin one is ground."]
        ),
        (
            // A point inside a number is not the end of a sentence.
            "The rail should read 3.3 volts. Anything under 3.0 volts is too low.",
            ["The rail should read 3.3 volts.", "Anything under 3.0 volts is too low."]
        ),
        (
            // A step heading stays with its step, with a full stop or a colon after it.
            "Step 2 of 34. Unplug the cable from the base. Say next when it is out.",
            ["Step 2 of 34. Unplug the cable from the base.", "Say next when it is out."]
        ),
        (
            "Step 1 of 34: unplug the cable. Then wait ten seconds.",
            ["Step 1 of 34: unplug the cable.", "Then wait ten seconds."]
        ),
        (
            // Also when a few words come before the heading.
            "Going back. Step 2 of 34. Unplug the cable. Good, that is done. Step 3 of 34. Wait.",
            ["Going back. Step 2 of 34. Unplug the cable.", "Good, that is done.", "Step 3 of 34. Wait."]
        ),
        (
            "Step 12 of 34.\nCheck the switch on the cord.",
            ["Step 12 of 34. Check the switch on the cord."]
        ),
        (
            // A short opening stays with what follows.
            "Yes. It is the bulb. Check it with the meter!",
            ["Yes. It is the bulb.", "Check it with the meter!"]
        ),
        (
            "Is the light on? If it is, say yes.",
            ["Is the light on?", "If it is, say yes."]
        ),
        (
            "Use a small tool, e.g. a plastic pick. Part U7.2 sits next to it.",
            ["Use a small tool, e.g. a plastic pick.", "Part U7.2 sits next to it."]
        ),
        (
            "The label says No. 5 on the left side. That is the one.",
            ["The label says No. 5 on the left side.", "That is the one."]
        ),
        (
            "Is the bulb firm? The answer is no. Then screw it in.",
            ["Is the bulb firm?", "The answer is no.", "Then screw it in."]
        ),
        (
            "The notes say \"do not pull the cord.\" Hold the plug instead.",
            ["The notes say \"do not pull the cord.\"", "Hold the plug instead."]
        ),
        (
            // What a voice reads badly is taken out.
            "**Step 3 of 5.** Turn the `bulb` to the right.\n- Then say next.",
            ["Step 3 of 5. Turn the bulb to the right.", "Then say next."]
        ),
        (
            "One sentence with no full stop",
            ["One sentence with no full stop"]
        ),
    ]

    @Test("sentences, whatever the size of the pieces", arguments: texts.indices)
    func sentences(_ index: Int) {
        let (text, expected) = Self.texts[index]
        for size in [1, 3, 7, 16, 1000] {
            #expect(chunk(text, pieceSize: size) == expected, "pieces of \(size)")
        }
    }

    @Test("the first sentence is handed over as soon as the space after it arrives")
    func firstSentenceEarly() {
        var chunker = SentenceChunker()
        #expect(chunker.push("That is the charging connector.") == [])  // more may follow: "3." could be "3.3"
        #expect(chunker.push(" ") == ["That is the charging connector."])
        #expect(chunker.push("It has") == [])
        #expect(chunker.flush() == ["It has"])
        #expect(chunker.flush() == [])
    }

    @Test("a number cut in two by the network is put together again")
    func numberAcrossPieces() {
        var chunker = SentenceChunker()
        #expect(chunker.push("The rail should read 3.") == [])
        #expect(chunker.push("3 volts. ") == ["The rail should read 3.3 volts."])
    }

    @Test("word by word, as the brain sends it")
    func wordByWord() {
        var chunker = SentenceChunker()
        var out: [String] = []
        for word in "Step 2 of 5. Check the bulb. Is it screwed in firmly?".split(separator: " ") {
            out += chunker.push(word + " ")
        }
        out += chunker.flush()
        #expect(out == ["Step 2 of 5. Check the bulb.", "Is it screwed in firmly?"])
    }

    @Test("empty pieces and white space give nothing")
    func nothing() {
        var chunker = SentenceChunker()
        #expect(chunker.push("") == [])
        #expect(chunker.push("  \n ") == [])
        #expect(chunker.flush() == [])
    }

    @Test("step headings")
    func headings() {
        #expect(SentenceChunker.isStepHeading("Step 2 of 34."))
        #expect(SentenceChunker.isStepHeading("step 2 of 34:"))
        #expect(SentenceChunker.isStepHeading("Step 7"))
        #expect(!SentenceChunker.isStepHeading("Step 2 of 34. Unplug it."))
        #expect(!SentenceChunker.isStepHeading("Stop 2 of 34."))
    }
}
