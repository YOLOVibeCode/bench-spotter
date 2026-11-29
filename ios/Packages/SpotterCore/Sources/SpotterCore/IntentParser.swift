import Foundation

/// What the parser has to know about the session to decide what may be acted on. The loop fills it in before
/// every call; the parser keeps none of it.
public struct ParserContext: Sendable, Equatable {
    public enum Activity: String, Sendable {
        /// Nothing is being fetched or spoken.
        case idle
        /// A question has gone to the brain and nothing has been spoken yet.
        case working
        /// The guide is speaking.
        case speaking
    }

    public var activity = Activity.idle
    /// A walkthrough is in progress: its words need no key word.
    public var walkActive = false
    /// What the guide asked for with its last answer.
    public var expect = Expect.none
    /// Until when a reply is taken without the key word.
    public var replyUntil: TimeInterval?
    /// Until when a follow-up is taken without the key word.
    public var followUpUntil: TimeInterval?
    /// When the guide last stopped speaking.
    public var speechEndedAt: TimeInterval?
    /// The words of what the guide just said.
    public var spokenWords: Set<String> = []
    /// The same words in the order they were spoken. The guide's own voice is told from the wearer's by it:
    /// an echo repeats a run of these words, a reply only uses some of them.
    public var spokenSequence: [String] = []
    /// There is an answer to repeat or to enlarge on.
    public var hasAnswer = false

    public init() {}
}

/// Turns what was heard into what the guide should do: every row of the README table "What you can say".
///
/// The rules, in the order they are applied:
/// 1. **The key word** starts a question. The words after it are taken down until the wearer has gone quiet,
///    over as many pieces of text as that takes. "Guide me through ..." is a question that asks for a walkthrough.
/// 2. **The guide's own voice.** While it speaks only the key word followed by "stop" (or "goodbye") is acted
///    on, also when the two come as two pieces of text. For a short time after, nothing without the key word
///    is. For a little longer, text that repeats a run of what it just said, word for word, is dropped. A reply
///    or a follow-up that only uses some of the guide's words is the wearer's.
/// 3. **Without the key word**, and only while the guide is idle:
///    - the walkthrough words, in a walkthrough: "next" ("done", "okay"), "go back", "where was I", "look",
///      "leave this walk";
///    - "say that again" and "tell me more", in a walkthrough or just after an answer;
///    - a reply of the shape the guide asked for, while the reply window is open;
///    - a follow-up of two or more words, while the follow-up window is open.
/// 4. Everything else is dropped. "Stop" and "goodbye" always need the key word.
///
/// The parser is a value with no clock of its own: time is passed in, so tests are exact.
public struct IntentParser: Sendable {
    public let settings: SpotterSettings
    /// The state of the session. Set it before `heard` and `tick`.
    public var context = ParserContext()
    /// When the last words of the newest intent arrived. For timing an answer from the end of the question.
    public private(set) var wordsEndedAt: TimeInterval?

    private let matcher: KeyWordMatcher
    private var vad: EnergyVAD

    private enum Capture: Sendable { case none, keyWord, followUp, reply }

    /// One piece of text that is still changing.
    private struct Segment: Sendable {
        var text: String
        var words: [String]
        /// The index of the first word after the key word, when this piece has, or had, the key word in it.
        var keyWordEnd: Int?
        /// The wearer's own words in this piece.
        var payload: String
        var payloadWords: [String]
    }

    private var capture = Capture.none
    private var parts: [String] = []
    private var partWords: [String] = []
    private var open: Segment?
    private var startedAt: TimeInterval = 0
    private var changedAt: TimeInterval = 0
    /// What was heard has already been acted on while its piece of text was still changing. These are that
    /// piece's words: later versions of the same piece are skipped.
    private var swallowed: [String]?
    /// A lone "okay", waiting to see whether the key word follows.
    private var held: (command: VoiceCommand, at: TimeInterval)?

    public init(settings: SpotterSettings = SpotterSettings()) {
        self.settings = settings
        self.matcher = KeyWordMatcher(settings: settings)
        self.vad = EnergyVAD(settings: settings)
    }

    /// How long the finished version of a piece of text is waited for, after the piece was acted on early.
    private var swallowSeconds: TimeInterval { 2 * settings.endSilenceAfterPartial }

    /// True while a question, a follow-up or a longer reply is being taken down.
    public var isCapturing: Bool { capture != .none }

    // MARK: Input

    /// Every piece of text from the recogniser.
    public mutating func heard(_ heard: HeardText, now: TimeInterval) -> [VoiceIntent] {
        let tokens = Words.tokens(heard.text)
        let words = tokens.map(\.word)
        guard !words.isEmpty else { return [] }  // recognisers send empty results now and then

        if let acted = swallowed {
            // A later version of the piece that was acted on begins with the same words. The last of them may
            // have been cut short when it was acted on ("connect", then "connector"). Anything else is new
            // speech, and so is the key word when it comes after what was acted on: the recogniser has put
            // new speech into the old piece.
            let shorter = min(words.count, acted.count)
            let agree = Words.commonPrefix(words, acted)
            var same = agree == shorter
            if !same, agree == shorter - 1 {
                same = words[agree].hasPrefix(acted[agree]) || acted[agree].hasPrefix(words[agree])
            }
            let keyWordIsNew = (matcher.match(words)?.upperBound ?? 0) > acted.count
            if same, !keyWordIsNew, now - changedAt < swallowSeconds {
                changedAt = now
                if heard.isFinal { swallowed = nil }
                // More words after a lone "okay" that is being held: it was the start of a sentence, not "next".
                if words.count > acted.count { held = nil }
                return []
            }
            swallowed = nil
        }

        // The key word: in this text, or in an earlier version of the same piece.
        var segment = Segment(text: heard.text, words: words, keyWordEnd: nil, payload: "", payloadWords: [])
        if let end = matcher.match(words)?.upperBound {
            segment.keyWordEnd = end
            segment.payloadWords = Array(words[end...])
            segment.payload = Words.text(heard.text, from: end, in: tokens)
        } else if let previous = open, let end = previous.keyWordEnd {
            // A later version lost the key word (seen with a real recogniser). Either it was re-spelled where it
            // stood, or it was dropped. Take the reading that agrees with what there was.
            let cut = min(end, words.count)
            let samePlace = Array(words[cut...])
            let whole = Words.commonPrefix(words, previous.payloadWords) > Words.commonPrefix(samePlace, previous.payloadWords)
            let revised = whole ? words : samePlace
            if revised.count >= previous.payloadWords.count {
                segment.keyWordEnd = whole ? 0 : end
                segment.payloadWords = revised
                segment.payload = Words.text(heard.text, from: whole ? 0 : cut, in: tokens)
            } else {
                segment.keyWordEnd = end
                segment.payloadWords = previous.payloadWords
                segment.payload = previous.payload
            }
        }
        let hasKeyWord = segment.keyWordEnd != nil

        // Text with no key word may be the guide's own voice coming back through the microphones.
        if !hasKeyWord {
            // The key word came in an earlier piece and its words are still being taken down.
            let afterKeyWord = capture == .keyWord
            var own = isOwnVoice(words, now: now, afterKeyWord: afterKeyWord)
            if own, afterKeyWord, context.activity == .speaking {
                // "Okay Spotter." and then "Stop." in a piece of its own must stop the guide too.
                let command = Phrases.command(partWords + words)
                if command == .stop || command == .goodbye { own = false }
            }
            if own {
                if heard.isFinal { open = nil }
                return []
            }
        }
        changedAt = now
        // More speech after a lone "okay": it was the start of the key word, or of a sentence. Not "next".
        held = nil

        var out: [VoiceIntent] = []
        if hasKeyWord, capture != .keyWord {
            capture = .keyWord
            parts = []
            partWords = []
            startedAt = now
            out.append(.wake)
        }

        guard capture != .none else {
            // Speech with no key word. Wait for the finished text, so that "next" is not cut out of
            // "next to it is a red wire".
            guard heard.isFinal else {
                open = segment
                return out
            }
            open = nil
            return out + bare(text: heard.text, words: words, confidence: heard.confidence, now: now)
        }

        // A piece of what is being taken down.
        if !hasKeyWord {
            segment.payload = heard.text.trimmingCharacters(in: .whitespacesAndNewlines)
            segment.payloadWords = words
        }
        open = segment
        let all = partWords + segment.payloadWords
        let command = capture == .keyWord ? Phrases.command(all) : nil

        // "Stop" is acted on at once while the guide speaks, without waiting for the text to be finished.
        if command == .stop, context.activity == .speaking {
            reset()
            swallowed = heard.isFinal ? nil : words
            wordsEndedAt = now
            return out + [.command(.stop)]
        }
        if heard.isFinal {
            if !segment.payloadWords.isEmpty {
                parts.append(segment.payload)
                partWords += segment.payloadWords
            }
            open = nil
            // A command after the key word needs no further silence.
            if command != nil { return out + finish(now: now) }
        }
        return out
    }

    /// A level from the microphone, for the hearing set-ups that have sound.
    public mutating func audio(_ level: AudioLevel) {
        vad.push(level)
    }

    /// Call a few times a second. This is what notices that the wearer has gone quiet.
    public mutating func tick(now: TimeInterval) -> [VoiceIntent] {
        var out: [VoiceIntent] = []
        if swallowed != nil, now - changedAt >= swallowSeconds { swallowed = nil }
        if let waiting = held, now - waiting.at >= settings.keyWordHoldSeconds {
            held = nil
            if context.activity == .idle, bareAllowed(waiting.command, now: now) {
                wordsEndedAt = waiting.at
                out.append(.command(waiting.command))
            }
        }
        if capture == .none {
            // Text that was never finished by the recogniser: after a while, take it as it stands.
            if let segment = open, now - changedAt >= settings.endSilenceAfterPartial {
                open = nil
                out += bare(text: segment.text, words: segment.words, confidence: nil, now: now)
                swallowed = segment.words  // should its finished text still come, it is not acted on twice
                changedAt = now
            }
            return out
        }
        if utteranceEnded(now: now) { out += finish(now: now) }
        return out
    }

    /// Forgets whatever was being taken down. The loop calls it when the session pauses or a tap takes over.
    public mutating func reset() {
        capture = .none
        parts = []
        partWords = []
        open = nil
        swallowed = nil
        held = nil
    }

    // MARK: Speech with no key word

    private mutating func bare(text: String, words: [String], confidence: Double?, now: TimeInterval) -> [VoiceIntent] {
        guard context.activity == .idle else { return [] }
        if let confidence, confidence < settings.bareWordMinimumConfidence { return [] }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if let command = Phrases.command(words) {
            guard bareAllowed(command, now: now) else { return [] }
            if matcher.isStartOfKeyWord(words) {
                held = (command, now)
                return []
            }
            wordsEndedAt = now
            return [.command(command)]
        }
        if context.expect != .none, let until = context.replyUntil, now < until,
            ReplyGrammar.fits(words, expect: context.expect, offered: context.spokenWords, maxWords: settings.replyMaxWords)
        {
            if context.expect == .yesno {
                wordsEndedAt = now
                return [.reply(text)]
            }
            // A reading or a choice may come in more than one breath: wait for the quiet.
            begin(.reply, text: text, words: words, now: now)
            return [.wake]
        }
        if let until = context.followUpUntil, now < until, Phrases.strip(words).count >= settings.followUpMinimumWords {
            begin(.followUp, text: text, words: words, now: now)
            return [.wake]
        }
        return []
    }

    private func bareAllowed(_ command: VoiceCommand, now: TimeInterval) -> Bool {
        switch command {
        case .next, .back, .whereWasI, .look, .leave:
            return context.walkActive
        case .again, .more:
            let afterAnswer = context.followUpUntil.map { now < $0 } ?? false
            return context.hasAnswer && (context.walkActive || afterAnswer)
        case .stop, .goodbye:
            return false
        }
    }

    private mutating func begin(_ kind: Capture, text: String, words: [String], now: TimeInterval) {
        capture = kind
        parts = [text]
        partWords = words
        open = nil
        startedAt = now
        changedAt = now
    }

    // MARK: The guide's own voice

    /// - Parameter afterKeyWord: the key word was heard and its words are being taken down. The wearer is
    ///   then known to be speaking, so the short time in which everything is dropped does not apply; text
    ///   that repeats the guide word for word is still dropped.
    private func isOwnVoice(_ words: [String], now: TimeInterval, afterKeyWord: Bool) -> Bool {
        if context.activity == .speaking { return true }
        guard let ended = context.speechEndedAt else { return false }
        let since = now - ended
        if since < settings.ownVoiceTailSeconds, !afterKeyWord { return true }
        guard since < max(settings.ownVoiceTailSeconds, settings.ownVoiceMatchSeconds) else { return false }
        return repeatsTheGuide(words)
    }

    /// True when the words are a run of what the guide just said: they begin with one of its words and go on
    /// as it did, word for word. In a text of five words or more, one word in five may differ, as a
    /// recogniser mishears now and then (`ownVoiceOverlap`).
    ///
    /// A reply or a follow-up shares words with the question by nature ("Yes, it is." after "Is it screwed in
    /// firmly?", "And the one next to it?"). It does not repeat a run of it from its first word on, so it is
    /// not taken for the guide. What cannot be told apart: a reply that is exactly the guide's own last words.
    private func repeatsTheGuide(_ words: [String]) -> Bool {
        let spoken = context.spokenSequence
        let count = words.count
        guard count >= settings.ownVoiceMinimumWords, count <= spoken.count else { return false }
        let needed = Int((Double(count) * settings.ownVoiceOverlap - 1e-9).rounded(.up))
        let allowed = max(0, count - needed)
        for start in 0...(spoken.count - count) where spoken[start] == words[0] {
            var different = 0
            for offset in 1..<count where spoken[start + offset] != words[offset] {
                different += 1
                if different > allowed { break }
            }
            if different <= allowed { return true }
        }
        return false
    }

    // MARK: The end of what is being taken down

    private func utteranceEnded(now: TimeInterval) -> Bool {
        let words = partWords + (open?.payloadWords ?? [])
        let sinceText = now - changedAt
        // The key word alone: give the wearer time to start the question.
        if words.isEmpty { return sinceText >= settings.keyWordWaitSeconds }
        if now - startedAt >= settings.maxQuestionSeconds { return true }
        let unfinished = Phrases.endsUnfinished(words)

        if let levelAt = vad.lastLevelAt, now - levelAt < 1.0, vad.isVoice || (vad.lastLoudAt ?? -.infinity) >= startedAt - 5 {
            // There is sound. While the microphone hears a voice the question goes on, unless no new word has
            // come for a long time: then the sound is not the wearer.
            if vad.isVoice { return sinceText >= settings.endSilenceNoise }
            let quiet = now - (vad.lastLoudAt ?? changedAt)
            guard quiet >= (unfinished ? settings.endSilenceUnfinished : settings.endSilenceAudio) else { return false }
            // Quiet for long enough. Take the words once the recogniser has finished them, or after a longer wait.
            if open == nil { return true }
            return quiet >= settings.endSilenceAfterPartial && sinceText >= settings.endSilenceAudio
        }

        // Text only.
        if open == nil {
            return sinceText >= (unfinished ? settings.endSilenceUnfinished : settings.endSilenceAfterFinal)
        }
        return sinceText >= max(settings.endSilenceAfterPartial, unfinished ? settings.endSilenceUnfinished : 0)
    }

    private mutating func finish(now: TimeInterval) -> [VoiceIntent] {
        var pieces = parts
        if let open, !open.payload.isEmpty { pieces.append(open.payload) }
        let text = pieces.joined(separator: " ")
        let words = Words.words(text)
        let kind = capture
        let unfinished = open?.words
        wordsEndedAt = changedAt
        reset()
        if let unfinished {
            // Taken while its last piece of text was still changing: what follows of that piece is skipped.
            swallowed = unfinished
            changedAt = now
        }

        switch kind {
        case .none:
            return []
        case .reply:
            return [.reply(text)]
        case .followUp:
            return [.followUp(text)]
        case .keyWord:
            guard !words.isEmpty else { return [.discarded] }
            let speaking = context.activity == .speaking
            if let command = Phrases.command(words) {
                // While the guide speaks, only "stop" and "goodbye" get through.
                if speaking, command != .stop, command != .goodbye { return [.discarded] }
                return [.command(command)]
            }
            if speaking { return [.discarded] }
            if context.expect != .none,
                ReplyGrammar.fits(words, expect: context.expect, offered: context.spokenWords, maxWords: .max)
            {
                return [.reply(text)]
            }
            return Phrases.asksForGuide(words) ? [.guide(text)] : [.question(text)]
        }
    }
}
