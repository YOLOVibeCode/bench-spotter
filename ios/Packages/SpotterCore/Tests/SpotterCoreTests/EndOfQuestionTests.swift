import Foundation
import Testing
@testable import SpotterCore

/// When does a question end? The three hearing set-ups give different signs.
@Suite("The end of a question")
struct EndOfQuestionTests {

    // MARK: glasses: text only, the recogniser finishes each piece by itself

    @Test("glasses: the question ends 1.5 seconds after the finished text")
    func afterFinal() {
        let got = play([.final(2.0, "Okay Spotter, what is this connector for?")])
        #expect(got.map(\.intent) == [.wake, .question("what is this connector for?")])
        #expect(abs(got[1].at - 3.5) < 0.11)
    }

    @Test("glasses: a long, rambling question with pauses is one question")
    func rambling() {
        // Pauses of 2.5 s after "and" and 1.2 s between sentences: neither ends the question.
        let got = play([
            .final(3.0, "Okay Spotter, I'm looking at this board here and"),
            .partial(5.5, "I want to"), .partial(6.5, "I want to figure out how"),
            .partial(7.6, "I want to figure out how the signal goes"),
            .partial(8.7, "I want to figure out how the signal goes from the gun to"),
            .final(9.0, "I want to figure out how the signal goes from the gun to the front."),
            .final(10.2, "Guide me through it."),
        ])
        #expect(got.map(\.intent) == [
            .wake,
            .guide("I'm looking at this board here and I want to figure out how the signal goes from the gun to the front. Guide me through it."),
        ])
        #expect(abs(got[1].at - 11.7) < 0.11)
    }

    @Test("glasses: a pause longer than the setting does cut, and the setting can be raised")
    func silenceIsASetting() {
        let heard: [Heard] = [.final(1.0, "Okay Spotter, what is this connector for?"), .final(3.0, "The white one.")]
        // 2.0 s between the pieces: more than the 1.5 s default, so the second piece comes too late.
        #expect(intents(heard) == [.wake, .question("what is this connector for?")])
        var patient = SpotterSettings()
        patient.endSilenceAfterFinal = 2.5
        #expect(intents(heard, settings: patient) == [.wake, .question("what is this connector for? The white one.")])
    }

    @Test("glasses: words that stop on 'and' wait longer")
    func unfinishedEnding() {
        let got = play([.final(1.0, "Okay Spotter, check the plug and")])
        #expect(abs(got[1].at - 4.0) < 0.11)  // 3 seconds, not 1.5
    }

    @Test("glasses: text that is never finished ends after 2.5 seconds unchanged")
    func neverFinished() {
        let got = play([.partial(1.0, "Okay Spotter, what"), .partial(2.0, "Okay Spotter, what is this")])
        #expect(got.map(\.intent) == [.wake, .question("what is this")])
        #expect(abs(got[1].at - 4.5) < 0.11)
    }

    @Test("a question cannot run for ever")
    func longestQuestion() {
        var settings = SpotterSettings()
        settings.maxQuestionSeconds = 5
        let heard = (0..<12).map { Heard.partial(1.0 + Double($0), "Okay Spotter, " + String(repeating: "and ", count: $0 + 1)) }
        let got = play(heard, settings: settings)
        #expect(got.count == 2)
        #expect(abs(got[1].at - 6.0) < 0.11)
    }

    // MARK: stream and headset: sound as well as text

    @Test("with sound: the question ends one second after the voice, once the text is finished")
    func withSound() {
        // The wearer speaks from 0.5 to 3.0. The recogniser finishes the text at 3.4.
        let got = play([.partial(1.5, "Okay Spotter, what"), .final(3.4, "Okay Spotter, what is this connector for?")], voice: [0.5...3.0])
        #expect(got.map(\.intent) == [.wake, .question("what is this connector for?")])
        #expect(abs(got[1].at - 4.0) < 0.11)  // 1.0 s of quiet, not 1.5 s after the text
    }

    @Test("with sound: a slow recogniser is waited for")
    func slowRecogniser() {
        // The voice stops at 3.0; the finished text only comes at 5.0. The question ends then, at once.
        let got = play([.partial(1.5, "Okay Spotter, what is this"), .final(5.0, "Okay Spotter, what is this connector for?")], voice: [0.5...3.0])
        #expect(got.map(\.intent) == [.wake, .question("what is this connector for?")])
        #expect(abs(got[1].at - 5.0) < 0.11)
    }

    @Test("with sound: while the wearer is still talking, finished text does not end the question")
    func stillTalking() {
        // The recogniser cuts the text at 3.0 and then writes nothing for three seconds, but the microphone
        // hears the wearer all the way to 6.5.
        let got = play([
            .final(3.0, "Okay Spotter, I'm looking at the base of the lamp."),
            .final(6.8, "How does the power get to the bulb?"),
        ], voice: [0.5...6.5])
        #expect(got.map(\.intent) == [.wake, .question("I'm looking at the base of the lamp. How does the power get to the bulb?")])
        #expect(abs(got[1].at - 7.5) < 0.11)  // one second after the voice stopped at 6.5
    }

    @Test("with sound: a pause to think, with the microphone quiet, is allowed after 'and'")
    func thinkingPause() {
        let got = play([
            .final(2.6, "Okay Spotter, check the plug and"),
            .final(6.6, "the switch on the cord."),
        ], voice: [0.5...2.4, 4.9...6.2])
        #expect(got.map(\.intent) == [.wake, .question("check the plug and the switch on the cord.")])
    }

    @Test("with sound: noise that is not the wearer cannot hold a question open for ever")
    func noise() {
        // A fan starts at 2.0 and never stops. No new words come.
        let got = play([.final(2.5, "Okay Spotter, what is this?")], voice: [0.5...60], tail: 8)
        #expect(got.map(\.intent) == [.wake, .question("what is this?")])
        #expect(abs(got[1].at - 6.5) < 0.11)  // 4 seconds without a new word
    }

    @Test("with sound that the detector never heard, the text rule is used")
    func quietSpeaker() {
        // Levels arrive, but the wearer is too quiet to stand out. Fall back to 1.5 s after the text.
        let got = play([.final(2.0, "Okay Spotter, what is this?")], voice: [])
        #expect(abs(got[1].at - 3.5) < 0.11)
    }
}

@Suite("Voice or quiet, from the level of the microphone")
struct EnergyVADTests {
    private func run(_ levels: [(Double, Double)], vad: inout EnergyVAD) -> [EnergyVAD.Event] {
        levels.compactMap { vad.push(AudioLevel(db: $0.1, time: $0.0)) }
    }

    @Test("a stretch of voice starts and ends")
    func startsAndEnds() {
        var vad = EnergyVAD()
        var levels: [(Double, Double)] = []
        for step in 0..<50 {
            let time = Double(step) * 0.1
            levels.append((time, (1.0...2.5).contains(time) ? -22 : -60))
        }
        let events = run(levels, vad: &vad)
        #expect(events.count == 2)
        guard events.count == 2 else { return }
        if case .voiceStarted(let at) = events[0] { #expect(abs(at - 1.0) < 0.001) } else { Issue.record("no start") }
        // The end is the last loud moment, reported after the hangover.
        if case .voiceEnded(let at) = events[1] { #expect(abs(at - 2.5) < 0.001) } else { Issue.record("no end") }
        #expect(!vad.isVoice)
        #expect(vad.lastLoudAt.map { abs($0 - 2.5) < 0.001 } == true)
    }

    @Test("a short gap between words does not end the stretch")
    func shortGap() {
        var vad = EnergyVAD(hangover: 0.3)
        let events = run([(0, -60), (0.1, -20), (0.2, -20), (0.3, -60), (0.4, -60), (0.5, -20), (0.6, -60)], vad: &vad)
        #expect(events == [.voiceStarted(at: 0.1)])
        #expect(vad.isVoice)
    }

    @Test("it follows the room: a steady hum stops counting as voice")
    func followsTheRoom() {
        var vad = EnergyVAD()
        // A room that hums at -45 dB. At first that is well above the -60 it starts from.
        for step in 0..<600 { vad.push(AudioLevel(db: -45, time: Double(step) * 0.1)) }
        #expect(!vad.isVoice)
        #expect(vad.roomDb > -50)
        // Speech at -25 dB still stands out.
        #expect(vad.push(AudioLevel(db: -25, time: 60.1)) == .voiceStarted(at: 60.1))
    }

    @Test("nothing below the floor is voice")
    func floor() {
        var vad = EnergyVAD(floorDb: -40)
        vad.push(AudioLevel(db: -80, time: 0))
        #expect(vad.push(AudioLevel(db: -45, time: 0.1)) == nil)
    }

    @Test("the level of a buffer")
    func levels() {
        #expect(AudioLevel.db(of: [Float](repeating: 1, count: 100)) == 0)
        #expect(abs(AudioLevel.db(of: [Float](repeating: 0.1, count: 100)) - -20) < 0.01)
        #expect(AudioLevel.db(of: [Float]()) == -120)
        #expect(abs(AudioLevel.db(of: [Int16](repeating: 3277, count: 100)) - -20) < 0.05)
    }
}
