import Foundation

/// A piece of text from whatever is doing the listening.
///
/// A recogniser sends the same words several times while the wearer is still talking (`isFinal` false), each
/// version replacing the one before, and then once more with `isFinal` true.
public struct HeardText: Sendable, Equatable {
    public var text: String
    public var isFinal: Bool
    /// From 0 to 1. `nil` when the recogniser gives none.
    public var confidence: Double?
    /// When the text arrived, in seconds on the session's clock (`SpotterClock.now()`).
    public var time: TimeInterval

    public init(_ text: String, isFinal: Bool, confidence: Double? = nil, time: TimeInterval) {
        self.text = text
        self.isFinal = isFinal
        self.confidence = confidence
        self.time = time
    }
}

/// How loud one short stretch of microphone sound was. Only the hearing set-ups that carry sound have these.
public struct AudioLevel: Sendable, Equatable {
    /// Decibels relative to full scale: 0 is as loud as it gets, -60 is a quiet room.
    public var db: Double
    /// The end of the stretch, in seconds on the session's clock.
    public var time: TimeInterval

    public init(db: Double, time: TimeInterval) {
        self.db = db
        self.time = time
    }

    /// The level of a buffer of samples between -1 and 1.
    public static func db(of samples: some Sequence<Float>) -> Double {
        var sum = 0.0
        var count = 0
        for sample in samples {
            sum += Double(sample) * Double(sample)
            count += 1
        }
        guard count > 0 else { return -120 }
        return 10 * log10(max(sum / Double(count), 1e-12))
    }

    /// The level of a buffer of 16-bit samples.
    public static func db(of samples: some Sequence<Int16>) -> Double {
        db(of: samples.lazy.map { Float($0) / 32768 })
    }
}

/// The words the guide acts on without sending them as a question.
public enum VoiceCommand: String, Sendable, CaseIterable, Codable {
    /// "Next", "done", "okay": the next step.
    case next
    /// "Go back": the step before.
    case back
    /// "Where was I": the current step again.
    case whereWasI
    /// "Look": a fresh picture, and what the guide sees in it.
    case look
    /// "Say that again": the last answer, repeated from the phone.
    case again
    /// "Tell me more": the longer answer.
    case more
    /// "Leave this walk".
    case leave
    /// "Stop", after the key word: stop speaking.
    case stop
    /// "Goodbye", after the key word: end the session.
    case goodbye
}

/// What the parser made of what was heard.
public enum VoiceIntent: Sendable, Equatable {
    /// The key word was heard, or a follow-up or a longer reply has begun. More words are on their way.
    case wake
    /// What was being taken down came to nothing: the key word alone, or words the guide must not act on now.
    case discarded
    /// A question after the key word.
    case question(String)
    /// A question after the key word that asks to be guided ("guide me through ...").
    case guide(String)
    /// A question with no key word, in the seconds after an answer.
    case followUp(String)
    /// The answer to something the guide asked: yes, no, a reading, a choice.
    case reply(String)
    case command(VoiceCommand)
}

/// The six sounds of requirement R6.
public enum Tone: String, Sendable, CaseIterable, Codable {
    /// The guide is listening: the session has started, or has come back.
    case listening
    /// The words were taken: a question, a command or a reply.
    case heard
    /// The brain is looking something up.
    case working
    case error
    /// The glasses or the brain cannot be reached, or the glasses have stopped listening.
    case connectionLost
    case ended
}

/// What the guide is waiting to hear back.
public enum Expect: String, Sendable, CaseIterable, Codable {
    case none, yesno, reading, choice
}

/// Where the wearer is, as the brain last said it (the `meta` event).
public struct WalkState: Sendable, Equatable, Codable {
    /// The walkthrough in progress. `nil` when there is none (the brain sends "none").
    public var walk: String?
    public var step: Int
    public var total: Int
    public var expect: Expect
    /// The brain would like a fresh picture with the next reply. For the screen only: the picture rules do not
    /// depend on it.
    public var look: Bool

    public init(walk: String?, step: Int = 0, total: Int = 0, expect: Expect = .none, look: Bool = false) {
        self.walk = (walk == nil || walk == "none" || walk == "") ? nil : walk
        self.step = step
        self.total = total
        self.expect = expect
        self.look = look
    }

    public static let none = WalkState(walk: nil)

    /// True inside a walkthrough: "next", "go back", "where was I", "look" and "leave this walk" need no key word.
    public var isActive: Bool { walk != nil }

    private enum CodingKeys: String, CodingKey { case walk, step, total, expect, look }

    public init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            walk: try box.decodeIfPresent(String.self, forKey: .walk),
            step: try box.decodeIfPresent(Int.self, forKey: .step) ?? 0,
            total: try box.decodeIfPresent(Int.self, forKey: .total) ?? 0,
            expect: try box.decodeIfPresent(Expect.self, forKey: .expect) ?? .none,
            look: try box.decodeIfPresent(Bool.self, forKey: .look) ?? false)
    }

    public func encode(to encoder: any Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(walk ?? "none", forKey: .walk)
        try box.encode(step, forKey: .step)
        try box.encode(total, forKey: .total)
        try box.encode(expect, forKey: .expect)
        try box.encode(look, forKey: .look)
    }
}
