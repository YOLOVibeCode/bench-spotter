import Foundation
import SpotterCore

/// What a session is built from, worked out from the settings before anything is started. It is a plain
/// value: the Session screen shows it, and a test can check it without glasses.
///
/// The three hearing set-ups (README, "Hearing the wearer") differ in which pieces they need and in the
/// order those have to start:
///
/// | Set-up | Phone's sound | Glasses stream | Recogniser | Start order |
/// |---|---|---|---|---|
/// | `glasses` | out only | picture only | the glasses' own | sound, brain told, glasses, loop |
/// | `stream` | out only | picture and sound | the iPhone's, fed from the stream | sound, brain told, glasses, loop |
/// | `headset` | Bluetooth voice route | picture only | the iPhone's, fed from the microphone | microphone permission, sound, voice route settled, brain told, glasses, loop |
///
/// The "headset" order matters: the voice route has to be settled before the camera stream starts, or the
/// route can fail without a word. And the phone lets an app open the microphone only while it is on screen.
struct SessionPlan: Sendable, Equatable {

    /// One thing to do at the start of a session.
    enum Step: String, Sendable, Equatable {
        /// Ask the owner to allow the phone's microphone ("headset" only).
        case microphonePermission
        /// Set the phone's sound up and start the audio engine.
        case sound
        /// Wait until the Bluetooth voice route is the one in use ("headset" only).
        case voiceRoute
        /// Tell the brain to get ready. It runs while the glasses start.
        case brainWarmUp
        /// Start the glasses session and the camera stream.
        case glasses
        /// SpotterCore's loop: starts the listening while it waits for the brain, and plays the "listening"
        /// tone when both are ready.
        case loop
    }

    /// Which recogniser turns speech into text.
    enum Recogniser: String, Sendable, Equatable {
        /// The one on the glasses.
        case glasses
        /// Apple's `SpeechTranscriber`.
        case speech
        /// Apple's `DictationTranscriber`.
        case dictation
        /// `SFSpeechRecognizer`, on the phone.
        case legacy

        /// What it is called on a screen and in a written result.
        var words: String {
            switch self {
            case .glasses: return "the glasses' own"
            case .speech: return "the iPhone's new one (speech)"
            case .dictation: return "the iPhone's new one (dictation)"
            case .legacy: return "the iPhone's older one"
            }
        }
    }

    /// Where the iPhone's recogniser gets its sound.
    enum Feed: String, Sendable, Equatable {
        case stream, microphone
    }

    var hearing: Hearing
    var pictureWay: PictureWay
    var audioMode: AudioMode
    var audioOptions: AudioOptions
    /// What the glasses session is asked for: decoded frames for the "frame" picture way, sound on the stream
    /// for the "stream" hearing set-up.
    var glasses: GlassesSessionOptions
    /// The recognisers to try, in order. The first one that starts does the listening.
    var recognisers: [Recogniser]
    /// `nil` for the glasses' own recogniser, which sends text and no sound.
    var feed: Feed?
    /// The phone's microphone is opened, so the session can only start with the app on screen.
    var needsForeground: Bool
    /// The Bluetooth voice route must be the one in use before the camera starts.
    var needsBluetoothMicrophone: Bool
    var steps: [Step]

    init(_ settings: AllSettings) {
        let spotter = settings.spotter
        hearing = spotter.hearing
        pictureWay = spotter.pictureWay
        audioOptions = AudioOptions(settings.voice)
        glasses = GlassesSessionOptions(settings: spotter)

        switch spotter.hearing {
        case .glasses:
            audioMode = .playback
            recognisers = [.glasses]
            feed = nil
        case .stream:
            audioMode = .playback
            recognisers = Self.phoneRecognisers(settings.voice.recogniser)
            feed = .stream
        case .headset:
            audioMode = .headset
            recognisers = Self.phoneRecognisers(settings.voice.recogniser)
            feed = .microphone
            // The open microphone keeps the app awake. No extra sound is needed for that.
            audioOptions.silenceKeepsAwake = false
        }
        needsForeground = spotter.hearing == .headset
        needsBluetoothMicrophone = spotter.hearing == .headset && settings.voice.headsetNeedsBluetooth

        var steps: [Step] = []
        if spotter.hearing == .headset { steps.append(.microphonePermission) }
        steps.append(.sound)
        if needsBluetoothMicrophone { steps.append(.voiceRoute) }
        steps += [.brainWarmUp, .glasses, .loop]
        self.steps = steps
    }

    private static func phoneRecognisers(_ choice: VoiceSettings.Recogniser) -> [Recogniser] {
        switch choice {
        case .automatic: return [.speech, .dictation, .legacy]
        case .speech: return [.speech]
        case .dictation: return [.dictation]
        case .legacy: return [.legacy]
        }
    }

    /// The recogniser for this plan, built and not started.
    ///
    /// - Parameters:
    ///   - microphone: the phone's microphone, from the session's sound. Used by the "headset" set-up.
    ///   - stopped: called when the iPhone's recogniser stops in the middle of a session, with what the
    ///     system said. The glasses' own recogniser reports through the link instead (`GlassesLink.report`).
    func makeHearing(
        settings: AllSettings, link: GlassesLink, microphone: AudioFeed, stopped: (@Sendable (String) -> Void)? = nil
    ) -> any TranscriptSource {
        let spotter = settings.spotter
        let locale = Locale(identifier: settings.voice.language)
        let words = settings.voice.extraWords
        let sound = feed == .microphone ? microphone : AudioFeed.glassesStream(link.audio)
        let choices: [FirstThatStarts.Choice] = recognisers.map { recogniser in
            switch recogniser {
            case .glasses:
                return .init(
                    name: recogniser.rawValue,
                    source: GlassesSpeechSource(link: link, restartSeconds: spotter.hearingRestartSeconds, config: settings.glasses))
            case .speech:
                return .init(
                    name: recogniser.rawValue,
                    source: AnalyzerSpeechSource(
                        feed: sound, engine: .speech, locale: locale, extraWords: words, settings: spotter, stopped: stopped))
            case .dictation:
                return .init(
                    name: recogniser.rawValue,
                    source: AnalyzerSpeechSource(
                        feed: sound, engine: .dictation, locale: locale, extraWords: words, settings: spotter, stopped: stopped))
            case .legacy:
                return .init(
                    name: recogniser.rawValue,
                    source: LegacySpeechSource(feed: sound, locale: locale, extraWords: words, settings: spotter, stopped: stopped))
            }
        }
        return FirstThatStarts(choices)
    }
}
