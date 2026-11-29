import Foundation

/// Which of the three hearing set-ups a session uses (README, "Hearing the wearer").
public enum Hearing: String, Sendable, CaseIterable, Codable {
    /// The speech recognition on the glasses. Text only: no sound reaches the phone.
    case glasses
    /// The microphones' sound on the camera stream, recognised on the iPhone.
    case stream
    /// The glasses as a Bluetooth headset, recognised on the iPhone.
    case headset

    /// True when the set-up gives the phone sound, so the end of a question can also be heard as silence.
    public var hasAudio: Bool { self != .glasses }
}

/// Which of the two ways the picture for a question is taken.
public enum PictureWay: String, Sendable, CaseIterable, Codable {
    /// The newest frame of the running camera stream.
    case frame
    /// A still taken from the running stream when the question ends.
    case still
}

/// Every choice the first run on glasses has to settle, with the first guess as its default.
///
/// The brain's address and token are not here: they come from the pairing link and live in the Keychain.
/// A change takes effect at the next session.
public struct SpotterSettings: Codable, Sendable, Equatable {

    // MARK: The key word

    /// The word that starts a question.
    public var keyWord = "Okay Spotter"
    /// Other ways a recogniser may write the key word. A spelling of two or more words is accepted anywhere in
    /// what was heard; a spelling of one word only at the start.
    public var keyWordSpellings = SpotterSettings.defaultSpellings
    /// Also accept a word one letter away from the key word's last word ("Okay Sputter").
    public var keyWordFuzzy = true
    /// After the key word alone, how long to wait for the question before giving up.
    public var keyWordWaitSeconds = 6.0
    /// "Okay" means "next" in a walkthrough, and it is also how the key word begins. A lone "okay" is held this
    /// long, in case the rest of the key word follows.
    public var keyWordHoldSeconds = 1.2

    // MARK: What can be said without the key word (README, "What you can say")

    /// A follow-up with no key word is taken for this long after an answer.
    public var followUpSeconds = 12.0
    /// A follow-up needs at least this many words.
    public var followUpMinimumWords = 2
    /// "Yes", "no" or a reading is taken for this long after the guide asked for it.
    public var replySeconds = 120.0
    /// A reply longer than this needs the key word.
    public var replyMaxWords = 10
    /// A word with no key word is dropped when the recogniser's confidence is below this. 0 switches the check off.
    public var bareWordMinimumConfidence = 0.0

    // MARK: The guide's own voice

    /// After the guide stops speaking, nothing without the key word is acted on for this long.
    public var ownVoiceTailSeconds = 2.0
    /// For this long after the guide stops speaking, text that repeats a run of what it just said is dropped.
    public var ownVoiceMatchSeconds = 8.0
    /// The share of the heard words that must be the same as a run of the answer's words, in the same order,
    /// for the text to count as the guide's own voice. 0.8 lets one word in five differ.
    public var ownVoiceOverlap = 0.8
    /// Text shorter than this is not judged by its words: only by the time since the guide spoke.
    public var ownVoiceMinimumWords = 3

    // MARK: The end of a question

    /// With text only: silence after a finished piece of text that ends the question.
    public var endSilenceAfterFinal = 1.5
    /// When the recogniser never finishes a piece of text: how long unchanged text has to sit.
    public var endSilenceAfterPartial = 2.5
    /// With sound: quiet on the microphone that ends the question.
    public var endSilenceAudio = 1.0
    /// When the words so far stop on "and", "the", "um" and the like: the longer silence that is allowed.
    public var endSilenceUnfinished = 3.0
    /// With sound: when the microphone stays loud but no new words come for this long, the sound is not the wearer.
    public var endSilenceNoise = 4.0
    /// The longest one question may run.
    public var maxQuestionSeconds = 60.0
    /// A stretch of sound counts as voice when it is this far above the room's own level, in decibels.
    public var voiceMarginDb = 12.0
    /// Nothing quieter than this counts as voice, in decibels relative to full scale.
    public var voiceFloorDb = -50.0
    /// Quiet this long ends a stretch of voice.
    public var voiceHangoverSeconds = 0.3

    // MARK: Hearing and the picture

    public var hearing = Hearing.glasses
    /// The glasses' recogniser is reported to go quiet about a minute after it starts: restart it this often.
    public var hearingRestartSeconds = 50.0
    public var pictureWay = PictureWay.frame
    /// "Read that": take a full-size photo for small print. Off until the first run shows it is needed.
    public var photoOnRequest = false
    /// Pictures are sent no larger than this on their long side, in pixels.
    public var maxPictureSide = 1280
    /// A question is sent without its picture when the picture takes longer than this.
    public var pictureWaitSeconds = 3.0
    /// The same, for a full-size photo.
    public var photoWaitSeconds = 15.0

    // MARK: Speaking

    /// The identifier of the iPhone voice. `nil` picks the best one installed.
    public var voice: String?
    /// The iPhone's speech rate, 0 to 1. 0.5 is its normal rate.
    public var speechRate = 0.5

    // MARK: The brain

    /// How long `/start` may take: the brain reads the notes then.
    public var brainStartSeconds = 60.0
    /// The longest silence on the link while an answer arrives. The brain sends a line every 5 seconds.
    public var brainSilenceSeconds = 15.0
    /// The longest one whole answer may take.
    public var brainAnswerSeconds = 180.0
    /// How long `/health` and `/end` may take.
    public var brainQuickSeconds = 5.0

    public init() {}

    public static let defaultSpellings = [
        "ok spotter", "hey spotter", "spotter", "okay sputter", "hey sputter", "okay spot her", "okay spencer",
    ]

    /// The time limits for the brain client.
    public var brainTimeouts: BrainTimeouts {
        BrainTimeouts(
            start: brainStartSeconds, silence: brainSilenceSeconds, answer: brainAnswerSeconds,
            quick: brainQuickSeconds)
    }

    /// Words worth giving to a recogniser that takes hints: the key word and the short commands.
    public var recogniserVocabulary: [String] {
        var seen = Set<String>()
        return ([keyWord] + keyWord.split(separator: " ").map(String.init) + Phrases.vocabulary)
            .filter { seen.insert($0.lowercased()).inserted }
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case keyWord, keyWordSpellings, keyWordFuzzy, keyWordWaitSeconds, keyWordHoldSeconds
        case followUpSeconds, followUpMinimumWords, replySeconds, replyMaxWords, bareWordMinimumConfidence
        case ownVoiceTailSeconds, ownVoiceMatchSeconds, ownVoiceOverlap, ownVoiceMinimumWords
        case endSilenceAfterFinal, endSilenceAfterPartial, endSilenceAudio, endSilenceUnfinished, endSilenceNoise
        case maxQuestionSeconds, voiceMarginDb, voiceFloorDb, voiceHangoverSeconds
        case hearing, hearingRestartSeconds, pictureWay, photoOnRequest, maxPictureSide, pictureWaitSeconds
        case photoWaitSeconds, voice, speechRate
        case brainStartSeconds, brainSilenceSeconds, brainAnswerSeconds, brainQuickSeconds
    }

    /// Reads saved settings. A setting that is missing keeps its default, so settings saved by an older build
    /// still load.
    public init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, into value: inout T) throws {
            if let found = try box.decodeIfPresent(T.self, forKey: key) { value = found }
        }
        try read(.keyWord, into: &keyWord)
        try read(.keyWordSpellings, into: &keyWordSpellings)
        try read(.keyWordFuzzy, into: &keyWordFuzzy)
        try read(.keyWordWaitSeconds, into: &keyWordWaitSeconds)
        try read(.keyWordHoldSeconds, into: &keyWordHoldSeconds)
        try read(.followUpSeconds, into: &followUpSeconds)
        try read(.followUpMinimumWords, into: &followUpMinimumWords)
        try read(.replySeconds, into: &replySeconds)
        try read(.replyMaxWords, into: &replyMaxWords)
        try read(.bareWordMinimumConfidence, into: &bareWordMinimumConfidence)
        try read(.ownVoiceTailSeconds, into: &ownVoiceTailSeconds)
        try read(.ownVoiceMatchSeconds, into: &ownVoiceMatchSeconds)
        try read(.ownVoiceOverlap, into: &ownVoiceOverlap)
        try read(.ownVoiceMinimumWords, into: &ownVoiceMinimumWords)
        try read(.endSilenceAfterFinal, into: &endSilenceAfterFinal)
        try read(.endSilenceAfterPartial, into: &endSilenceAfterPartial)
        try read(.endSilenceAudio, into: &endSilenceAudio)
        try read(.endSilenceUnfinished, into: &endSilenceUnfinished)
        try read(.endSilenceNoise, into: &endSilenceNoise)
        try read(.maxQuestionSeconds, into: &maxQuestionSeconds)
        try read(.voiceMarginDb, into: &voiceMarginDb)
        try read(.voiceFloorDb, into: &voiceFloorDb)
        try read(.voiceHangoverSeconds, into: &voiceHangoverSeconds)
        try read(.hearing, into: &hearing)
        try read(.hearingRestartSeconds, into: &hearingRestartSeconds)
        try read(.pictureWay, into: &pictureWay)
        try read(.photoOnRequest, into: &photoOnRequest)
        try read(.maxPictureSide, into: &maxPictureSide)
        try read(.pictureWaitSeconds, into: &pictureWaitSeconds)
        try read(.photoWaitSeconds, into: &photoWaitSeconds)
        voice = try box.decodeIfPresent(String.self, forKey: .voice)
        try read(.speechRate, into: &speechRate)
        try read(.brainStartSeconds, into: &brainStartSeconds)
        try read(.brainSilenceSeconds, into: &brainSilenceSeconds)
        try read(.brainAnswerSeconds, into: &brainAnswerSeconds)
        try read(.brainQuickSeconds, into: &brainQuickSeconds)
    }
}

/// The time limits of the calls to the brain, in seconds.
public struct BrainTimeouts: Sendable, Equatable {
    public var start: TimeInterval
    public var silence: TimeInterval
    public var answer: TimeInterval
    public var quick: TimeInterval

    public init(start: TimeInterval = 60, silence: TimeInterval = 15, answer: TimeInterval = 180, quick: TimeInterval = 5) {
        self.start = start
        self.silence = silence
        self.answer = answer
        self.quick = quick
    }
}
