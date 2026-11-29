import Foundation
import Observation
import SpotterCore

/// The choices of the app's own adapters: sound, the iPhone's speech recognition, the network watch.
///
/// SpotterCore's `SpotterSettings` holds what the logic needs and `GlassesConfig` what the glasses layer needs.
/// These are the rest. Like the others, each one is a first guess that the first run on glasses may change,
/// so none of them is a constant in the code. A change takes effect at the next session.
struct VoiceSettings: Codable, Sendable, Equatable {

    // MARK: The iPhone's speech recognition (the "stream" and "headset" hearing set-ups)

    enum Recogniser: String, Codable, Sendable, CaseIterable {
        /// The first one that starts: Apple's new recogniser, then its dictation one, then the older one.
        case automatic
        /// `SpeechTranscriber`: the most exact on test voices. It takes no word hints.
        case speech
        /// `DictationTranscriber`: writes word by word and takes the extra words as hints.
        case dictation
        /// `SFSpeechRecognizer`, kept on the phone. The second choice.
        case legacy

        /// What the choice is called in a written result.
        var words: String {
            switch self {
            case .automatic: return "the first that starts"
            case .speech: return "the new one (speech)"
            case .dictation: return "the new one (dictation)"
            case .legacy: return "the older one"
            }
        }
    }

    var recogniser = Recogniser.automatic
    /// The language the iPhone listens for, such as "en-US".
    var language = "en-US"
    /// Part names and other words worth expecting. Given to the recognisers that take hints.
    var extraWords: [String] = []

    // MARK: Sound

    /// The "glasses" and "stream" set-ups have no microphone open on the phone. When the phone turns out to
    /// put the app to sleep in a pocket, this plays a sound too quiet to hear for the whole session, which
    /// keeps the app awake.
    var silenceKeepsAwake = false
    /// How loud that sound is, in decibels relative to full scale. -80 cannot be heard.
    var silenceLevelDb = -80.0
    /// Let other apps' sound go on beside the guide's. Off: the guide takes the phone's sound for the session.
    var mixWithOtherSound = false
    /// Speak and play tones only when the phone's sound goes to a Bluetooth device. Off: the phone's own
    /// speaker is used when no glasses are connected, which is what a try-out with no glasses needs.
    var soundOnlyOnGlasses = false
    /// How loud the tones are, 0 to 1.
    var toneVolume = 0.35
    /// How loud the voice is, 0 to 1.
    var speechVolume = 1.0
    /// When the voice gives no sign of life for this long, the answer counts as stopped.
    var speechStallSeconds = 6.0
    /// After a call or another app took the phone's sound, and the phone never said that it was over: how
    /// often the app tries to get the sound back.
    var soundRetrySeconds = 10.0

    // MARK: The "headset" set-up

    /// Start only when the microphone in use is a Bluetooth one. Off: the phone's own microphone will do,
    /// for trying the app with no glasses.
    var headsetNeedsBluetooth = true
    /// How long the Bluetooth voice route may take to settle before the camera is started.
    var headsetRouteWaitSeconds = 2.0

    // MARK: The network

    /// Watch the phone's network: when it is gone, the guide says "connection lost" at once and waits.
    var watchNetwork = true
    /// The network has to be gone for this long before the guide says so.
    var networkLostSeconds = 3.0

    init() {}

    private enum CodingKeys: String, CodingKey {
        case recogniser, language, extraWords
        case silenceKeepsAwake, silenceLevelDb, mixWithOtherSound, soundOnlyOnGlasses, toneVolume, speechVolume
        case speechStallSeconds, soundRetrySeconds, headsetNeedsBluetooth, headsetRouteWaitSeconds, watchNetwork
        case networkLostSeconds
    }

    /// Reads saved settings. What is missing keeps its default, so settings saved by an older build still load.
    init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, into value: inout T) throws {
            if let found = try box.decodeIfPresent(T.self, forKey: key) { value = found }
        }
        try read(.recogniser, into: &recogniser)
        try read(.language, into: &language)
        try read(.extraWords, into: &extraWords)
        try read(.silenceKeepsAwake, into: &silenceKeepsAwake)
        try read(.silenceLevelDb, into: &silenceLevelDb)
        try read(.mixWithOtherSound, into: &mixWithOtherSound)
        try read(.soundOnlyOnGlasses, into: &soundOnlyOnGlasses)
        try read(.toneVolume, into: &toneVolume)
        try read(.speechVolume, into: &speechVolume)
        try read(.speechStallSeconds, into: &speechStallSeconds)
        try read(.soundRetrySeconds, into: &soundRetrySeconds)
        try read(.headsetNeedsBluetooth, into: &headsetNeedsBluetooth)
        try read(.headsetRouteWaitSeconds, into: &headsetRouteWaitSeconds)
        try read(.watchNetwork, into: &watchNetwork)
        try read(.networkLostSeconds, into: &networkLostSeconds)
    }
}

/// Every setting of the app, in its three parts. The brain's address and token are not here: they are in the
/// Keychain (`PairingStore`).
struct AllSettings: Codable, Sendable, Equatable {
    /// The logic: key word, windows, hearing set-up, picture way, voice.
    var spotter = SpotterSettings()
    /// The glasses layer: the camera stream, stills, waits.
    var glasses = GlassesConfig()
    /// The app's adapters: sound, the iPhone's recogniser, the network.
    var voice = VoiceSettings()

    init() {}

    private enum CodingKeys: String, CodingKey { case spotter, glasses, voice }

    init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        spotter = try box.decodeIfPresent(SpotterSettings.self, forKey: .spotter) ?? SpotterSettings()
        glasses = try box.decodeIfPresent(GlassesConfig.self, forKey: .glasses) ?? GlassesConfig()
        voice = try box.decodeIfPresent(VoiceSettings.self, forKey: .voice) ?? VoiceSettings()
    }
}

/// Keeps the settings on the phone, in the app's own preferences, as one piece of JSON.
///
/// Nothing from a session is kept here, and no token: only the choices on the Settings screen.
@MainActor
@Observable
final class SettingsStore {
    /// The settings. Changing them saves them.
    var all: AllSettings {
        didSet {
            guard all != oldValue else { return }
            save()
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String

    init(defaults: UserDefaults = .standard, key: String = "settings") {
        self.defaults = defaults
        self.key = key
        all = Self.load(from: defaults, key: key) ?? AllSettings()
    }

    /// Back to the first guesses.
    func reset() {
        all = AllSettings()
    }

    /// True once: at the first start after the app was put on the phone, when its preferences are still
    /// empty. From then on a mark in the preferences says that the app has run.
    ///
    /// Deleting the app deletes its preferences and not its Keychain entry: iOS keeps that. So the first
    /// start is when a pairing left over from an earlier install is removed (`AppModel`).
    func takeFirstStart() -> Bool {
        guard !defaults.bool(forKey: Self.hasRunKey) else { return false }
        defaults.set(true, forKey: Self.hasRunKey)
        return true
    }

    private static let hasRunKey = "hasRun"

    private func save() {
        guard let data = try? JSONEncoder().encode(all) else { return }
        defaults.set(data, forKey: key)
    }

    private static func load(from defaults: UserDefaults, key: String) -> AllSettings? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(AllSettings.self, from: data)
    }
}
