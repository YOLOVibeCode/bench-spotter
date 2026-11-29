import Foundation
import Testing
@testable import SpotterCore

/// One piece of text from a recogniser, at a time counted from the start of the case.
struct Heard: Sendable {
    var at: Double
    var text: String
    var final = true
    var confidence: Double?

    static func final(_ at: Double, _ text: String, confidence: Double? = nil) -> Heard {
        Heard(at: at, text: text, final: true, confidence: confidence)
    }

    static func partial(_ at: Double, _ text: String) -> Heard {
        Heard(at: at, text: text, final: false)
    }
}

/// The start of every parser case on the clock.
let t0 = 100.0

/// Parser contexts for the situations of the README table.
enum Situation {
    /// A session that has just started: no walkthrough, nothing said yet.
    static var fresh: ParserContext { ParserContext() }

    /// In a walkthrough, idle, the last step spoken `endedAgo` seconds ago.
    static func walk(expect: Expect = .none, endedAgo: Double = 30, said: String = "Step 2 of 5. Check the cable.", replyOpen: Bool = true) -> ParserContext {
        var context = ParserContext()
        context.walkActive = true
        context.expect = expect
        context.speechEndedAt = t0 - endedAgo
        context.spokenWords = Set(Words.words(said))
        context.spokenSequence = Words.words(said)
        context.hasAnswer = true
        if expect != .none, replyOpen { context.replyUntil = t0 - endedAgo + 120 }
        context.followUpUntil = t0 - endedAgo + 12
        return context
    }

    /// No walkthrough; an answer ended `endedAgo` seconds ago.
    static func afterAnswer(_ said: String = "That is the charging connector.", endedAgo: Double = 4, expect: Expect = .none) -> ParserContext {
        var context = ParserContext()
        context.speechEndedAt = t0 - endedAgo
        context.spokenWords = Set(Words.words(said))
        context.spokenSequence = Words.words(said)
        context.hasAnswer = true
        context.followUpUntil = t0 - endedAgo + 12
        context.expect = expect
        if expect != .none { context.replyUntil = t0 - endedAgo + 120 }
        return context
    }

    /// The guide is speaking this.
    static func speaking(_ said: String, walk: Bool = false) -> ParserContext {
        var context = ParserContext()
        context.activity = .speaking
        context.walkActive = walk
        context.spokenWords = Set(Words.words(said))
        context.spokenSequence = Words.words(said)
        context.hasAnswer = true
        return context
    }

    /// A question has gone to the brain; nothing is spoken yet.
    static func working(walk: Bool = true) -> ParserContext {
        var context = ParserContext()
        context.activity = .working
        context.walkActive = walk
        context.hasAnswer = true
        return context
    }
}

/// Plays pieces of text into a parser, ticking ten times a second, and collects what it makes of them.
///
/// - Parameter voice: for the set-ups with sound: the stretches, counted like `Heard.at`, in which the
///   microphone hears a voice. `nil` means there is no sound at all (the glasses' own recogniser).
func play(
    _ heard: [Heard], in context: ParserContext = Situation.fresh, settings: SpotterSettings = SpotterSettings(),
    voice: [ClosedRange<Double>]? = nil, tail: Double = 10
) -> [(at: Double, intent: VoiceIntent)] {
    var parser = IntentParser(settings: settings)
    parser.context = context
    var out: [(Double, VoiceIntent)] = []
    var pending = heard.sorted { $0.at < $1.at }[...]
    let end = (heard.map(\.at).max() ?? 0) + tail
    var step = 0
    while Double(step) * 0.1 <= end {
        let at = Double(step) * 0.1
        if let voice {
            let loud = voice.contains { $0.contains(at) }
            parser.audio(AudioLevel(db: loud ? -20 : -62, time: t0 + at))
        }
        while let next = pending.first, next.at <= at + 0.0001 {
            pending = pending.dropFirst()
            let text = HeardText(next.text, isFinal: next.final, confidence: next.confidence, time: t0 + next.at)
            for intent in parser.heard(text, now: t0 + next.at) { out.append((next.at, intent)) }
        }
        for intent in parser.tick(now: t0 + at) { out.append((at, intent)) }
        step += 1
    }
    return out
}

func intents(
    _ heard: [Heard], in context: ParserContext = Situation.fresh, settings: SpotterSettings = SpotterSettings(),
    voice: [ClosedRange<Double>]? = nil
) -> [VoiceIntent] {
    play(heard, in: context, settings: settings, voice: voice).map(\.intent)
}

func said(_ text: String, in context: ParserContext = Situation.fresh, settings: SpotterSettings = SpotterSettings()) -> [VoiceIntent] {
    intents([.final(0, text)], in: context, settings: settings)
}
