import Foundation
import Testing
@testable import SpotterCore

/// One row of a table: in this situation, when this is heard, the parser makes this of it.
struct Row: Sendable, CustomTestStringConvertible {
    var name: String
    var context: ParserContext
    var heard: [Heard]
    var expect: [VoiceIntent]
    var settings = SpotterSettings()

    init(_ name: String, in context: ParserContext = Situation.fresh, _ heard: [Heard], _ expect: [VoiceIntent]) {
        self.name = name
        self.context = context
        self.heard = heard
        self.expect = expect
    }

    init(_ name: String, in context: ParserContext = Situation.fresh, _ text: String, _ expect: [VoiceIntent]) {
        self.init(name, in: context, [.final(0, text)], expect)
    }

    var testDescription: String { name }
}

private let stepWithNext = "Step 3 of 5. Move to the plug. Say next when you are there."

@Suite("What you can say: every row of the README table")
struct WhatYouCanSay {
    static let rows: [Row] = [
        // Key word, then a question | Any time
        Row("key word, then a question", "Okay Spotter, what is this connector for?",
            [.wake, .question("what is this connector for?")]),
        Row("a question keeps part names and numbers as they were written", "Okay Spotter, is U7 fed from the 3.3 volt rail?",
            [.wake, .question("is U7 fed from the 3.3 volt rail?")]),
        Row("a question in the middle of a walkthrough", in: Situation.walk(), "Okay Spotter, what does that switch do?",
            [.wake, .question("what does that switch do?")]),

        // Key word, guide me through ... | Any time
        Row("key word, guide me through", "Okay Spotter, guide me through checking the cable.",
            [.wake, .guide("guide me through checking the cable.")]),
        Row("the owner's own way of asking for a walk",
            "Okay Spotter, I'm looking at this and I want to figure out how the signal goes from the gun to the front. Guide me through it.",
            [.wake, .guide("I'm looking at this and I want to figure out how the signal goes from the gun to the front. Guide me through it.")]),

        // A follow-up with no key word | For 12 seconds after an answer
        Row("a follow-up 4 seconds after an answer", in: Situation.afterAnswer(endedAgo: 4), "And the one next to it?",
            [.wake, .followUp("And the one next to it?")]),
        Row("no follow-up 13 seconds after an answer", in: Situation.afterAnswer(endedAgo: 13), "And the one next to it?", []),
        Row("a follow-up needs two words", in: Situation.afterAnswer(endedAgo: 4), "Why?", []),

        // "Next" (also "done", "okay") | In a walkthrough
        Row("next, in a walkthrough", in: Situation.walk(), "Next.", [.command(.next)]),
        Row("done, in a walkthrough", in: Situation.walk(), "Done.", [.command(.next)]),
        Row("okay, in a walkthrough", in: Situation.walk(), "Okay.", [.command(.next)]),
        Row("um, next", in: Situation.walk(), "Um, next.", [.command(.next)]),

        // "Go back" | In a walkthrough
        Row("go back, in a walkthrough", in: Situation.walk(), "Go back.", [.command(.back)]),

        // "Where was I" | In a walkthrough
        Row("where was I, in a walkthrough", in: Situation.walk(), "Where was I?", [.command(.whereWasI)]),

        // "Look" | In a walkthrough, or after the key word
        Row("look, in a walkthrough", in: Situation.walk(), "Look.", [.command(.look)]),
        Row("look, after the key word, outside a walkthrough", "Okay Spotter, look.", [.wake, .command(.look)]),

        // "Yes", "no", a reading, "it says ..." | After the guide asked for it, for two minutes
        Row("yes, after a yes-or-no question", in: Situation.walk(expect: .yesno), "Yes.", [.reply("Yes.")]),
        Row("no, with a few more words", in: Situation.walk(expect: .yesno), "No, it's still there.", [.reply("No, it's still there.")]),
        Row("I do, to \"Do you hear the tone?\"", in: Situation.walk(expect: .yesno), "I do.", [.reply("I do.")]),
        Row("I don't hear it", in: Situation.walk(expect: .yesno), "I don't hear it.", [.reply("I don't hear it.")]),
        Row("I can't, written with a curly apostrophe", in: Situation.walk(expect: .yesno), "I can\u{2019}t.",
            [.reply("I can\u{2019}t.")]),
        Row("a reading in words", in: Situation.walk(expect: .reading), "Three point three volts.",
            [.wake, .reply("Three point three volts.")]),
        Row("a reading in digits", in: Situation.walk(expect: .reading), "3.3 volts", [.wake, .reply("3.3 volts")]),
        Row("what a screen says", in: Situation.walk(expect: .reading), "It says low battery.", [.wake, .reply("It says low battery.")]),
        Row("a choice", in: Situation.walk(expect: .choice), "The second one.", [.wake, .reply("The second one.")]),
        Row("a yes 90 seconds after the question", in: Situation.walk(expect: .yesno, endedAgo: 90), "Yes.", [.reply("Yes.")]),
        Row("a yes after two minutes needs the key word", in: Situation.walk(expect: .yesno, endedAgo: 121), "Yes.", []),
        Row("after two minutes, with the key word", in: Situation.walk(expect: .yesno, endedAgo: 300), "Okay Spotter, yes.",
            [.wake, .reply("yes.")]),
        Row("a long reply needs the key word", in: Situation.walk(expect: .yesno, endedAgo: 30),
            "Yes well it went away when I pushed the plug in but then it came back a moment later", []),
        Row("a long reply with the key word", in: Situation.walk(expect: .yesno, endedAgo: 30),
            "Okay Spotter, yes well it went away when I pushed the plug in but then it came back a moment later",
            [.wake, .reply("yes well it went away when I pushed the plug in but then it came back a moment later")]),
        Row("a long reply that starts with I can needs the key word", in: Situation.walk(expect: .yesno, endedAgo: 30),
            "I can hear it but only when I push the plug in all the way", []),
        Row("the same long reply with the key word", in: Situation.walk(expect: .yesno, endedAgo: 30),
            "Okay Spotter, I can hear it but only when I push the plug in all the way",
            [.wake, .reply("I can hear it but only when I push the plug in all the way")]),
        Row("a yes when a reading was asked for is not taken", in: Situation.walk(expect: .reading, endedAgo: 30), "Yes.", []),

        // "Say that again" | After an answer
        Row("say that again, just after an answer", in: Situation.afterAnswer(endedAgo: 4), "Say that again.", [.command(.again)]),
        Row("say that again, in a walkthrough", in: Situation.walk(endedAgo: 60), "Say that again.", [.command(.again)]),

        // "Tell me more" | After an answer
        Row("tell me more, just after an answer", in: Situation.afterAnswer(endedAgo: 4), "Tell me more.", [.command(.more)]),
        Row("tell me more, in a walkthrough", in: Situation.walk(endedAgo: 60), "Tell me more.", [.command(.more)]),

        // "Leave this walk" | In a walkthrough
        Row("leave this walk", in: Situation.walk(), "Leave this walk.", [.command(.leave)]),

        // Key word, "stop" | While the guide is speaking
        Row("key word, stop, while the guide speaks", in: Situation.speaking("Step 2 of 5. Check the cable."),
            [.partial(0, "Okay Spotter, stop")], [.wake, .command(.stop)]),

        // Key word, "goodbye" (also "end session") | Any time
        Row("key word, goodbye", "Okay Spotter, goodbye.", [.wake, .command(.goodbye)]),
        Row("key word, end session", "Okay Spotter, end session.", [.wake, .command(.goodbye)]),
        Row("key word, goodbye, in a walkthrough", in: Situation.walk(), "Okay Spotter, goodbye.", [.wake, .command(.goodbye)]),
        Row("key word, goodbye, while the guide speaks", in: Situation.speaking("Step 2 of 5. Check the cable."),
            "Okay Spotter, goodbye.", [.wake, .command(.goodbye)]),
    ]

    @Test("says", arguments: rows)
    func row(_ row: Row) {
        #expect(intents(row.heard, in: row.context, settings: row.settings) == row.expect)
    }
}

/// People answer in the seconds after a question, and they use its words. None of this may be taken for the
/// guide's own voice coming back through the microphones.
@Suite("Replies and follow-ups that use the guide's own words, a few seconds after it spoke")
struct TheWearersOwnWords {
    private static let bulb = "Step 1 of 5. Check the bulb. Is it screwed in firmly?"
    private static let redLight = "Is the red light on?"
    private static let choice = "Do you want the measuring procedure or the tour by eye?"
    private static let fuse = "That is the fuse holder. It protects the charging circuit."
    private static let neighbour = "That is the charging connector. The one next to it is for data."

    static let rows: [Row] = [
        Row("yes, it is", in: Situation.walk(expect: .yesno, endedAgo: 4, said: bulb), "Yes, it is.", [.reply("Yes, it is.")]),
        Row("it is, three seconds after", in: Situation.walk(expect: .yesno, endedAgo: 3, said: bulb), "It is screwed in firmly.",
            [.reply("It is screwed in firmly.")]),
        Row("no, with the question's words", in: Situation.walk(expect: .yesno, endedAgo: 4, said: redLight),
            "No, the light is off.", [.reply("No, the light is off.")]),
        Row("yes, with the question's words", in: Situation.walk(expect: .yesno, endedAgo: 5, said: "Did the message go away?"),
            "Yes, the message went away.", [.reply("Yes, the message went away.")]),
        Row("the question's words in another order", in: Situation.walk(expect: .yesno, endedAgo: 4, said: redLight),
            "The red light is on.", [.wake, .followUp("The red light is on.")]),
        Row("a choice among the words the guide offered", in: Situation.walk(expect: .choice, endedAgo: 4, said: choice),
            "The measuring one.", [.wake, .reply("The measuring one.")]),
        Row("a follow-up about the thing the answer named", in: Situation.afterAnswer(fuse, endedAgo: 4),
            "Where is the fuse?", [.wake, .followUp("Where is the fuse?")]),
        Row("another one, six seconds after", in: Situation.afterAnswer(fuse, endedAgo: 6),
            "What is the fuse rated?", [.wake, .followUp("What is the fuse rated?")]),
        Row("the README's own follow-up, when the answer named the neighbour", in: Situation.afterAnswer(neighbour, endedAgo: 4),
            "And the one next to it?", [.wake, .followUp("And the one next to it?")]),
        Row("say that again, after a step that says \"say next\"",
            in: Situation.walk(endedAgo: 4, said: "Check that the cable is firm. Say next when you are there."),
            "Say that again.", [.command(.again)]),
        Row("look at this, after a step that says \"look at the switch\"",
            in: Situation.walk(endedAgo: 4, said: "Look at the switch on the cord, and say look when you have it in view."),
            "Look at this.", [.command(.look)]),
    ]

    @Test("is taken", arguments: rows)
    func row(_ row: Row) {
        #expect(intents(row.heard, in: row.context, settings: row.settings) == row.expect)
    }

    @Test("the share of words that may differ is a setting")
    func overlapIsASetting() {
        // One word in three differs. With the first guess that is the wearer; set looser, it is the guide.
        let context = Situation.walk(endedAgo: 4, said: "Look at the switch on the cord.")
        #expect(said("Look at this.", in: context) == [.command(.look)])
        var loose = SpotterSettings()
        loose.ownVoiceOverlap = 0.6
        #expect(said("Look at this.", in: context, settings: loose) == [])
    }
}

@Suite("The key word in one piece of text, the rest in the next")
struct KeyWordInAPieceOfItsOwn {
    private static let pins = "That is the charging connector. It has four pins."

    static let rows: [Row] = [
        Row("stop, while the guide speaks", in: Situation.speaking(pins),
            [.final(1.0, "Okay Spotter."), .final(1.6, "Stop.")], [.wake, .command(.stop)]),
        Row("stop, from text that is not finished", in: Situation.speaking(pins),
            [.final(1.0, "Okay Spotter."), .partial(1.6, "stop")], [.wake, .command(.stop)]),
        Row("goodbye, while the guide speaks", in: Situation.speaking(pins),
            [.final(1.0, "Okay Spotter."), .final(1.6, "Goodbye.")], [.wake, .command(.goodbye)]),
        Row("the guide's own words in between do not stop it", in: Situation.speaking(pins),
            [.final(1.0, "Okay Spotter."), .final(1.5, "It has four pins.")], [.wake, .discarded]),
        Row("a question, while the guide speaks, is still not taken", in: Situation.speaking(pins),
            [.final(1.0, "Okay Spotter."), .final(1.6, "What is the other one?")], [.wake, .discarded]),
        Row("a question half a second after an answer", in: Situation.afterAnswer(pins, endedAgo: 0.5),
            [.final(0, "Okay Spotter."), .final(0.6, "What is the other one?")], [.wake, .question("What is the other one?")]),
        Row("a question that uses the answer's words, four seconds after it", in: Situation.afterAnswer(pins, endedAgo: 4),
            [.final(0, "Okay Spotter."), .final(0.6, "What is the charging connector for?")],
            [.wake, .question("What is the charging connector for?")]),
        Row("the guide's last words arriving late do not get into the question", in: Situation.afterAnswer(pins, endedAgo: 0.5),
            [.final(0, "Okay Spotter."), .final(0.4, "It has four pins."), .final(1.0, "What is the other one?")],
            [.wake, .question("What is the other one?")]),
    ]

    @Test("works", arguments: rows)
    func row(_ row: Row) {
        #expect(intents(row.heard, in: row.context, settings: row.settings) == row.expect)
    }
}

@Suite("What the guide must not act on")
struct WhatIsNotActedOn {
    static let rows: [Row] = [
        // "The guide never hears a bare "next" or "yes" outside a walkthrough"
        Row("a bare next outside a walkthrough", "Next.", []),
        Row("a bare next just after an answer, outside a walkthrough", in: Situation.afterAnswer(endedAgo: 4), "Next.", []),
        Row("a bare yes outside a walkthrough", "Yes.", []),
        Row("a bare yes in a walkthrough when nothing was asked", in: Situation.walk(), "Yes.", []),
        Row("a bare look outside a walkthrough", "Look.", []),
        Row("a bare go back outside a walkthrough", "Go back.", []),
        Row("a bare say that again long after the answer", in: Situation.afterAnswer(endedAgo: 60), "Say that again.", []),
        Row("say that again with nothing to repeat", in: {
            var context = Situation.walk()
            context.hasAnswer = false
            return context
        }(), "Say that again.", []),

        // "Stop" and "goodbye" only after the key word
        Row("a bare stop while the guide speaks", in: Situation.speaking("That is the charging connector."), "Stop.", []),
        Row("a bare stop in a walkthrough", in: Situation.walk(), "Stop.", []),
        Row("a bare goodbye", in: Situation.walk(), "Goodbye.", []),
        Row("a bare goodbye just after an answer", in: Situation.afterAnswer(endedAgo: 4), "Bye bye.", []),

        // Room chatter
        Row("room chatter", "Pass me the small screwdriver, would you?", []),
        Row("room chatter in a walkthrough", in: Situation.walk(), "Pass me the small screwdriver, would you?", []),
        Row("bench talk that starts with I, while the guide waits for a yes or a no", in: Situation.walk(expect: .yesno),
            "I need the other screwdriver.", []),
        Row("more bench talk that starts with I", in: Situation.walk(expect: .yesno), "I think this is the wrong board.", []),
        Row("I do, when the guide asked nothing", in: Situation.walk(), "I do.", []),
        Row("I can't, when the guide asked for a reading", in: Situation.walk(expect: .reading), "I can't.", []),
        Row("a sentence that begins with next", in: Situation.walk(),
            [.partial(0, "Next"), .final(0.8, "Next to it is a red wire.")], []),
        Row("a sentence that only mentions the spotter", in: Situation.walk(), "I spotted a crack near the spanner.", []),
        Row("the key word's second half alone, in the middle of a sentence", "The spotter said to wait.", []),

        // Walkthrough words only while the app is idle
        Row("next while the answer is being fetched", in: Situation.working(), "Next.", []),
        Row("next while the guide speaks", in: Situation.speaking(stepWithNext, walk: true), "Next.", []),

        // While it speaks, only the key word with "stop" (or "goodbye")
        Row("a question with the key word while the guide speaks", in: Situation.speaking("That is the charging connector."),
            "Okay Spotter, what is this?", [.wake, .discarded]),
        Row("key word, next, while the guide speaks", in: Situation.speaking(stepWithNext, walk: true),
            "Okay Spotter, next.", [.wake, .discarded]),

        // The guide's own voice
        Row("its own sentence heard while it speaks", in: Situation.speaking(stepWithNext, walk: true),
            "Say next when you are there.", []),
        Row("its own sentence heard just after it stopped", in: Situation.walk(endedAgo: 0.8, said: stepWithNext),
            "Say next when you are there.", []),
        Row("the last word of its own sentence, just after it stopped", in: Situation.walk(endedAgo: 0.8, said: stepWithNext),
            "Next.", []),
        Row("its own sentence arriving late, after the short time", in: Situation.walk(endedAgo: 4, said: stepWithNext),
            "Say next when you are there.", []),
        Row("its own answer coming back as a follow-up", in: Situation.afterAnswer("That is the charging connector.", endedAgo: 3),
            "That is the charging connector.", []),
    ]

    @Test("ignores", arguments: rows)
    func row(_ row: Row) {
        #expect(intents(row.heard, in: row.context, settings: row.settings) == row.expect)
    }

    /// Echoes that must still be dropped after the short time, by their words: they repeat a run of what the
    /// guide said, from one of its words on.
    static let echoes: [Row] = [
        Row("a whole sentence of the answer, 3.8 seconds after it", in: Situation.walk(endedAgo: 3.8, said: stepWithNext),
            "Say next when you are there.", []),
        Row("the middle of a sentence", in: Situation.walk(endedAgo: 4, said: stepWithNext), "next when you are", []),
        Row("the end of one sentence and the start of the next", in: Situation.walk(endedAgo: 4, said: stepWithNext),
            "to the plug say next", []),
        Row("an echo with one word misheard", in: Situation.walk(endedAgo: 4, said: stepWithNext),
            "Say next when you are their.", []),
        Row("an echo as a follow-up, with one word misheard",
            in: Situation.afterAnswer("That is the charging connector. It has four pins.", endedAgo: 3),
            "That is the charging collector. It has four pins.", []),
        Row("the guide's own last words, which no reply can be told from",
            in: Situation.afterAnswer("Do you want the measuring procedure or the tour by eye?", endedAgo: 4, expect: .choice),
            "The tour by eye.", []),
    ]

    @Test("still drops the guide's own words", arguments: echoes)
    func echo(_ row: Row) {
        #expect(intents(row.heard, in: row.context, settings: row.settings) == row.expect)
    }

    @Test("the wearer's own next gets through once the guide has been quiet for the short time")
    func nextAfterTheTail() {
        // The guide said "say next"; the wearer says "next" three seconds later. It is one word, so it is not
        // judged by its words, only by the time.
        #expect(said("Next.", in: Situation.walk(endedAgo: 3, said: stepWithNext)) == [.command(.next)])
    }

    @Test("a low-confidence bare word is dropped when the floor is set")
    func confidenceFloor() {
        var settings = SpotterSettings()
        settings.bareWordMinimumConfidence = 0.5
        #expect(intents([.final(0, "Next.", confidence: 0.2)], in: Situation.walk(), settings: settings) == [])
        #expect(intents([.final(0, "Next.", confidence: 0.9)], in: Situation.walk(), settings: settings) == [.command(.next)])
        #expect(intents([.final(0, "Next.")], in: Situation.walk(), settings: settings) == [.command(.next)])
        // The key word is never held to the floor.
        #expect(intents([.final(0, "Okay Spotter, look.", confidence: 0.2)], settings: settings) == [.wake, .command(.look)])
    }
}

@Suite("The key word and its spellings")
struct KeyWordTests {
    @Test("heard as the key word", arguments: [
        "Okay Spotter, what is this?",
        "Okay, spotter, what is this?",
        "OK Spotter what is this",
        "O.K. Spotter, what is this?",
        "Hey Spotter, what is this?",
        "Hey, spotter. What is this?",
        "Spotter, what is this?",
        "Um, Spotter, what is this?",
        "Hey sputter, what is this?",  // measured: one of three voices
        "Okay Sputter, what is this?",
        "Okay spotted, what is this?",  // one letter away
        "Okay spot her, what is this?",  // two words for one
        "Okay Spencer, what is this?",  // measured for the bare word
        "That's fine. Okay Spotter, what is this?",  // not at the start
    ])
    func heardAs(_ text: String) {
        let got = said(text)
        guard got.count == 2, got[0] == .wake, case .question(let question) = got[1] else {
            Issue.record("\(text) gave \(got)")
            return
        }
        #expect(Words.words(question) == ["what", "is", "this"])
    }

    @Test("not heard as the key word", arguments: [
        "I spotted a crack near the spanner.",
        "Spotted it, what is this?",  // a near miss needs "okay" in front
        "Smelter, what is this?",
        "Okay, what is this?",
        "It is okay to spot her from here.",
        "Hey Meta, what is this?",
    ])
    func notHeardAs(_ text: String) {
        #expect(said(text) == [])
    }

    @Test("the list of spellings is a setting")
    func spellingsAreASetting() {
        var settings = SpotterSettings()
        #expect(said("Okay Smelter, what is this?", settings: settings) == [])
        settings.keyWordSpellings.append("okay smelter")
        #expect(said("Okay Smelter, what is this?", settings: settings) == [.wake, .question("what is this?")])
    }

    @Test("another key word can be chosen")
    func anotherKeyWord() {
        var settings = SpotterSettings()
        settings.keyWord = "Computer"
        settings.keyWordSpellings = []
        #expect(said("Computer, what is this?", settings: settings) == [.wake, .question("what is this?")])
        #expect(said("Right. Computer, what is this?", settings: settings) == [.wake, .question("what is this?")])
        #expect(said("Okay Spotter, what is this?", settings: settings) == [])
    }

    @Test("near misses can be switched off")
    func fuzzyOff() {
        var settings = SpotterSettings()
        settings.keyWordFuzzy = false
        #expect(said("Okay spotted, what is this?", settings: settings) == [])
        #expect(said("Okay Sputter, what is this?", settings: settings) == [.wake, .question("what is this?")])  // in the list
    }

    @Test("okay alone is held, in case the key word follows")
    func okayIsHeld() {
        // "Okay." and then, in a new piece of text, "Spotter, what is this?": a question, not "next".
        let split = intents([.final(0, "Okay."), .final(0.7, "Spotter, what is this?")], in: Situation.walk())
        #expect(split == [.wake, .question("what is this?")])
        // "Okay." and then nothing: "next", after the hold.
        let alone = play([.final(0, "Okay.")], in: Situation.walk())
        #expect(alone.map(\.intent) == [.command(.next)])
        #expect(abs((alone.first?.at ?? 0) - 1.2) < 0.11)
        // "Okay." and then other talk: it was the start of a sentence.
        #expect(intents([.final(0, "Okay."), .final(0.6, "Let me see here.")], in: Situation.walk(endedAgo: 60)) == [])
    }
}

@Suite("How a recogniser really writes")
struct RecogniserShapes {
    @Test("the text grows piece by piece, then is finished")
    func growingText() {
        let got = play([
            .partial(1.1, "Okay"), .partial(1.1, "Okay Spotter"), .partial(2.0, "Okay Spotter, what is this connector"),
            .final(3.2, "Okay Spotter, what is this connector for?"),
        ])
        #expect(got.map(\.intent) == [.wake, .question("what is this connector for?")])
        #expect(got.first?.at == 1.1)  // the key word is noticed as soon as it is written
    }

    @Test("the finished text lost the key word (seen with the iPhone recogniser)")
    func finalLostTheKeyWord() {
        let got = intents([
            .partial(1.0, "Okay Spotter, what is this connector for?"), .final(1.5, ". what is this connector for?"),
        ])
        #expect(got == [.wake, .question("what is this connector for?")])
    }

    @Test("the finished text re-spelled the key word")
    func finalRespelledTheKeyWord() {
        let got = intents([.partial(1.0, "Okay Spotter, which pin is"), .final(1.8, "Okay Smelter, which pin is ground?")])
        #expect(got == [.wake, .question("which pin is ground?")])
    }

    @Test("a question in two finished pieces")
    func twoPieces() {
        let got = intents([
            .final(1.0, "Okay Spotter, I'm looking at the base of the lamp."), .partial(1.6, " How does"),
            .final(2.4, " How does the power get to the bulb?"),
        ])
        #expect(got == [.wake, .question("I'm looking at the base of the lamp. How does the power get to the bulb?")])
    }

    @Test("no finished text ever comes")
    func neverFinished() {
        let got = play([.partial(1.0, "Okay Spotter what is this")])
        #expect(got.map(\.intent) == [.wake, .question("what is this")])
        #expect(abs((got.last?.at ?? 0) - 3.5) < 0.11)  // the 2.5 seconds for text that is never finished
        #expect(intents([.partial(0, "Next")], in: Situation.walk()) == [.command(.next)])
    }

    @Test("text that is finished late is not acted on a second time")
    func lateFinal() {
        // "Next" was taken after 2.5 seconds unfinished. Its finished version arrives a second later.
        #expect(intents([.partial(0, "Next"), .final(3.5, "Next.")], in: Situation.walk()) == [.command(.next)])
        // The same for a question.
        let question = intents([.partial(1.0, "Okay Spotter what is this"), .final(4.4, "Okay Spotter, what is this?")])
        #expect(question == [.wake, .question("what is this")])
        // New words are new speech, at once.
        let next = intents([.partial(0, "Next"), .final(3.5, "Go back.")], in: Situation.walk())
        #expect(next == [.command(.next), .command(.back)])
    }

    @Test("the finished text changed the last word of what was acted on: still the same piece")
    func lateFinalWithTheLastWordGrown() {
        let question = intents([
            .partial(0, "Okay Spotter what is this connect"), .final(3.5, "Okay Spotter, what is this connector?"),
        ])
        #expect(question == [.wake, .question("what is this connect")])
        // A different last word is a new question, at once: the first one's finished text never came.
        let two = intents([.partial(0, "Okay Spotter what is this"), .final(4.0, "Okay Spotter, what is that?")])
        #expect(two == [.wake, .question("what is this"), .wake, .question("what is that?")])
    }

    @Test("the recogniser puts new speech into the piece that was acted on: the key word in it is heard")
    func keyWordInsideAnOldPiece() {
        // "Next" was taken after 2.5 seconds. The same piece of text then grows by the key word and "stop".
        let stop = intents(
            [.partial(0, "Next"), .partial(4.0, "Next okay spotter"), .partial(4.4, "Next okay spotter stop")], in: Situation.walk())
        #expect(stop == [.command(.next), .wake, .command(.stop)])
        // The same while the guide speaks: "stop" is acted on at once, from text that is not finished.
        var parser = IntentParser()
        parser.context = Situation.walk()
        _ = parser.heard(HeardText("Next", isFinal: false, time: t0), now: t0)
        #expect(parser.tick(now: t0 + 2.5) == [.command(.next)])
        parser.context = Situation.speaking("Step 3 of 5. Move to the plug.", walk: true)
        #expect(parser.heard(HeardText("Next okay spotter", isFinal: false, time: t0 + 4), now: t0 + 4) == [.wake])
        #expect(parser.heard(HeardText("Next okay spotter stop", isFinal: false, time: t0 + 4.4), now: t0 + 4.4) == [.command(.stop)])
    }

    @Test("okay, a long pause, and then the key word and a question in the same piece: a question, and no next")
    func okayThenTheKeyWordInTheSamePiece() {
        let got = intents(
            [.partial(0, "Okay"), .partial(3.0, "Okay Spotter what is this"), .final(3.6, "Okay Spotter what is this for")],
            in: Situation.walk())
        #expect(got == [.wake, .question("what is this for")])
        // And when the piece grows into other talk, it was the start of a sentence: nothing.
        let talk = intents([.partial(0, "Okay"), .partial(3.0, "Okay let me see here")], in: Situation.walk())
        #expect(talk == [])
        // "Okay" and nothing more is still "next".
        #expect(intents([.partial(0, "Okay"), .final(3.0, "Okay.")], in: Situation.walk()) == [.command(.next)])
    }

    @Test("the key word alone, then the question")
    func keyWordThenQuestion() {
        #expect(intents([.final(1.0, "Okay Spotter."), .final(4.0, "What is this for?")]) == [.wake, .question("What is this for?")])
        // And the key word alone, then nothing: given up after the wait.
        let alone = play([.final(1.0, "Okay Spotter.")])
        #expect(alone.map(\.intent) == [.wake, .discarded])
        #expect(abs((alone.last?.at ?? 0) - 7.0) < 0.11)
    }

    @Test("a command after the key word needs no more silence")
    func commandIsImmediate() {
        let got = play([.final(1.0, "Okay Spotter, look.")])
        #expect(got.map(\.at) == [1.0, 1.0])
    }

    @Test("stop is taken from unfinished text, once")
    func stopFromUnfinishedText() {
        let speaking = Situation.speaking("That is the charging connector. It has four pins.")
        let got = play([.partial(1.0, "Okay Spotter"), .partial(1.4, "Okay Spotter, stop"), .final(2.0, "Okay Spotter, stop.")], in: speaking)
        #expect(got.map(\.intent) == [.wake, .command(.stop)])
        #expect(got.last?.at == 1.4)
    }

    @Test("stop mixed into the guide's own words")
    func stopInsideTheEcho() {
        let speaking = Situation.speaking("That is the charging connector. It has four pins.")
        #expect(intents([.partial(1.0, "it has four pins okay spotter stop")], in: speaking) == [.wake, .command(.stop)])
    }

    @Test("empty results are ignored")
    func emptyResults() {
        #expect(intents([.final(0.5, ""), .final(1.0, "Okay Spotter, look."), .final(1.2, " ")]) == [.wake, .command(.look)])
    }

    @Test("a follow-up in two breaths is one question")
    func followUpInTwoPieces() {
        let got = intents([.final(0, "And the one next to it?"), .final(1.0, "The red one.")], in: Situation.afterAnswer(endedAgo: 4))
        #expect(got == [.wake, .followUp("And the one next to it? The red one.")])
    }

    @Test("what a screen says, read out in two breaths, is one reply")
    func readingInTwoPieces() {
        let got = intents([.final(0, "It says low."), .final(1.0, "Battery two.")], in: Situation.walk(expect: .reading))
        #expect(got == [.wake, .reply("It says low. Battery two.")])
    }
}

@Suite("Reply shapes")
struct ReplyShapes {
    @Test("yes or no", arguments: [
        ("yes", true), ("yeah", true), ("yep it did", true), ("um yes", true), ("it did", true), ("correct", true),
        ("no", false), ("nope", false), ("no it's still there", false), ("it didn't", false), ("not yet", false),
        // "Not" in a word of its own turns a yes into a no.
        ("it has not", false), ("it was not", false), ("they are not", false), ("they do not", false),
    ])
    func yesOrNo(_ text: String, _ yes: Bool) {
        #expect(ReplyGrammar.yesOrNo(Words.words(text)) == yes)
        #expect(ReplyGrammar.fits(Words.words(text), expect: .yesno, maxWords: 10))
    }

    /// How people answer "Do you hear the tone?".
    @Test("yes or no, said with I", arguments: [
        ("I do", true), ("I can", true), ("I did", true), ("I have", true), ("I hear it", true), ("I see it", true),
        ("I can hear it now", true), ("um, I do", true),
        ("I don't", false), ("I can't", false), ("I do not", false), ("I cannot", false), ("I didn't", false),
        ("I haven't", false), ("I don't hear it", false), ("I did not", false), ("I have not", false), ("I can not", false),
        ("well, I can't see it", false), ("I don\u{2019}t", false),
    ])
    func yesOrNoWithI(_ text: String, _ yes: Bool) {
        #expect(ReplyGrammar.yesOrNo(Words.words(text)) == yes)
        #expect(ReplyGrammar.fits(Words.words(text), expect: .yesno, maxWords: 10))
    }

    @Test("bench talk that merely starts with I is not a yes or a no", arguments: [
        "I need the other screwdriver", "I think this is the wrong board", "I'll get the meter", "I wonder where the probe went",
        "I", "I'm not sure",
    ])
    func talkThatStartsWithI(_ text: String) {
        #expect(ReplyGrammar.yesOrNo(Words.words(text)) == nil)
        #expect(!ReplyGrammar.fits(Words.words(text), expect: .yesno, maxWords: 10))
        #expect(!ReplyGrammar.fits(Words.words(text), expect: .choice, maxWords: 10))
    }

    @Test("not a yes or a no", arguments: ["next to it", "the red one", "three volts", "maybe", "what"])
    func neither(_ text: String) {
        #expect(ReplyGrammar.yesOrNo(Words.words(text)) == nil)
        #expect(!ReplyGrammar.fits(Words.words(text), expect: .yesno, maxWords: 10))
    }

    @Test("readings", arguments: [
        "three point three volts", "3.3 volts", "about twelve", "zero", "it says low battery", "the display reads E 4",
        "it's showing two bars", "nothing", "it's blank",
    ])
    func readings(_ text: String) {
        #expect(ReplyGrammar.fits(Words.words(text), expect: .reading, maxWords: 10))
    }

    @Test("not a reading", arguments: ["yes", "pass me the pliers", "next to the red wire"])
    func notReadings(_ text: String) {
        #expect(!ReplyGrammar.fits(Words.words(text), expect: .reading, maxWords: 10))
    }

    @Test("choices", arguments: ["the first one", "second", "number two", "both", "neither", "yes", "the measuring one"])
    func choices(_ text: String) {
        let offered = Set(Words.words("Do you want the measuring procedure or the tour by eye?"))
        #expect(ReplyGrammar.fits(Words.words(text), expect: .choice, offered: offered, maxWords: 10))
    }

    @Test("not a choice", arguments: ["pass me the pliers", "hang on a moment"])
    func notChoices(_ text: String) {
        let offered = Set(Words.words("Do you want the measuring procedure or the tour by eye?"))
        #expect(!ReplyGrammar.fits(Words.words(text), expect: .choice, offered: offered, maxWords: 10))
    }

    @Test("nothing is a reply when the guide asked nothing")
    func nothingExpected() {
        #expect(!ReplyGrammar.fits(["yes"], expect: .none, maxWords: 10))
    }

    @Test("too long is not a reply")
    func tooLong() {
        #expect(!ReplyGrammar.fits(Words.words("yes it went away when I pushed the plug in"), expect: .yesno, maxWords: 5))
        #expect(ReplyGrammar.fits(Words.words("I can hear it"), expect: .yesno, maxWords: 5))
        #expect(!ReplyGrammar.fits(Words.words("I can hear it when the plug is in"), expect: .yesno, maxWords: 5))
        #expect(!ReplyGrammar.fits(Words.words("I don't hear it with the plug in"), expect: .yesno, maxWords: 5))
    }
}
