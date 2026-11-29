import AVFAudio
import Foundation
import SpotterCore

/// One of the iPhone's voices, for the Settings screen.
struct VoiceChoice: Sendable, Equatable, Identifiable {
    var id: String
    var name: String
    var language: String
    /// 1 is the plain voice every phone has, 2 "enhanced", 3 "premium". The better ones are downloaded by the
    /// owner in the phone's settings (Accessibility, Read & Speak, Voices); an app cannot fetch them.
    var quality: Int

    var label: String {
        let grade = quality >= 3 ? "premium" : (quality == 2 ? "enhanced" : "plain")
        return "\(name) (\(grade))"
    }
}

/// The voice that speaks the answer: SpotterCore's `SpeechOutput` on the iPhone's built-in voices.
///
/// - A sentence at a time. The loop hands sentences over as the answer arrives; they are spoken in order.
/// - It speaks inside the app's own audio session, so the voice goes wherever the session's sound goes: to
///   the glasses.
/// - `stopSpeaking` is instant and waits for nothing. The phone's voice does not always say that a sentence
///   it was told to drop has ended, so this class keeps its own count and ignores what arrives late.
/// - `waitUntilIdle` always returns. When the voice gives no sign of life for longer than a sentence can
///   take, the answer counts as stopped.
@MainActor
final class Speaker: NSObject, SpeechOutput, AVSpeechSynthesizerDelegate {

    /// Numbers for the screens. No words.
    struct Facts: Sendable, Equatable {
        var sentences = 0
        var stops = 0
        /// Times the voice went silent without saying so.
        var stalls = 0
        var voice: String?
    }

    private var synthesizer = AVSpeechSynthesizer()
    private let voice: AVSpeechSynthesisVoice?
    private let rate: Float
    private let volume: Float
    private let stallSeconds: TimeInterval
    private let onlyOnGlasses: Bool

    /// Sentences given and not yet spoken to the end.
    private var waiting: [ObjectIdentifier: (round: Int, length: Int, utterance: AVSpeechUtterance)] = [:]
    /// Sentences that were dropped. They are held on to, so that a late word about one of them cannot be
    /// taken for a newer sentence that happens to sit at the same place in memory.
    private var retired: [AVSpeechUtterance] = []
    /// Goes up with every stop. What an older round still reports is ignored.
    private var round = 0
    private var stopped = false
    private var lastSign = ContinuousClock.now
    private var idleWaiters: [CheckedContinuation<Bool, Never>] = []
    private var watchdog: Task<Void, Never>?
    private(set) var facts = Facts()

    /// - Parameters:
    ///   - voice: the identifier of an installed voice. `nil` picks the best one installed for `language`.
    ///   - rate: 0 to 1; 0.5 is the phone's normal rate.
    init(
        voice identifier: String? = nil, language: String = "en-US", rate: Double = 0.5, volume: Double = 1,
        stallSeconds: TimeInterval = 6, onlyOnGlasses: Bool = false
    ) {
        voice = identifier.flatMap { AVSpeechSynthesisVoice(identifier: $0) } ?? Self.bestVoice(language: language)
        self.rate = Float(min(max(rate, 0), 1))
        self.volume = Float(min(max(volume, 0), 1))
        self.stallSeconds = stallSeconds
        self.onlyOnGlasses = onlyOnGlasses
        super.init()
        facts.voice = voice?.identifier
        prepare()
    }

    convenience init(settings: AllSettings) {
        self.init(
            voice: settings.spotter.voice, language: settings.voice.language, rate: settings.spotter.speechRate,
            volume: settings.voice.speechVolume, stallSeconds: settings.voice.speechStallSeconds,
            onlyOnGlasses: settings.voice.soundOnlyOnGlasses)
    }

    private func prepare() {
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = true
    }

    /// After the system's sound service was restarted the old voice is dead. This makes a new one.
    func rebuild() {
        drop()
        synthesizer.delegate = nil
        synthesizer = AVSpeechSynthesizer()
        prepare()
    }

    var isSpeaking: Bool { !waiting.isEmpty }

    // MARK: - Voices

    /// The installed voices for a language, best first. Novelty voices are left out.
    ///
    /// Among voices of the same quality the phone's own choice for the language comes first, and the old
    /// robot-like voices come last.
    static func voices(language: String) -> [VoiceChoice] {
        let wanted = language.replacingOccurrences(of: "_", with: "-").lowercased()
        let usual = AVSpeechSynthesisVoice(language: language)?.identifier
        func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
            let old = voice.identifier.contains("speech.synthesis.voice") || voice.identifier.contains("eloquence")
            return voice.quality.rawValue * 100 + (voice.identifier == usual ? 10 : 0) + (old ? 0 : 1)
        }
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased() == wanted && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { (rank($0), $1.name) > (rank($1), $0.name) }
            .map { VoiceChoice(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality.rawValue) }
    }

    /// The best installed voice for a language: premium before enhanced before plain. Nothing is downloaded.
    static func bestVoice(language: String) -> AVSpeechSynthesisVoice? {
        if let best = voices(language: language).first, let voice = AVSpeechSynthesisVoice(identifier: best.id) {
            return voice
        }
        return AVSpeechSynthesisVoice(language: language)
    }

    // MARK: - SpeechOutput

    func speak(_ sentence: String) async {
        let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if onlyOnGlasses, !AudioIO.readRoute().outputIsBluetooth {
            // The sound would come from the phone itself. Stay silent, and say that it was not spoken.
            if waiting.isEmpty { stopped = true }
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = rate
        utterance.volume = volume
        utterance.preUtteranceDelay = 0
        utterance.postUtteranceDelay = 0
        if waiting.isEmpty { stopped = false }
        waiting[ObjectIdentifier(utterance)] = (round, text.count, utterance)
        lastSign = .now
        facts.sentences += 1
        synthesizer.speak(utterance)
        watch()
    }

    func stopSpeaking() async {
        guard !waiting.isEmpty else { return }
        facts.stops += 1
        drop()
    }

    func waitUntilIdle() async -> Bool {
        guard !waiting.isEmpty else { return !stopped }
        return await withCheckedContinuation { idleWaiters.append($0) }
    }

    // MARK: - Keeping count

    /// Silence now. Nothing is waited for: whatever the phone's voice still reports about these sentences
    /// belongs to an old round.
    private func drop() {
        round += 1
        stopped = true
        retired += waiting.values.map(\.utterance)
        waiting = [:]
        synthesizer.stopSpeaking(at: .immediate)
        release()
    }

    private func release() {
        watchdog?.cancel()
        watchdog = nil
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume(returning: !stopped) }
    }

    private func ended(_ id: ObjectIdentifier) {
        guard let entry = waiting[id], entry.round == round else { return }
        waiting[id] = nil
        lastSign = .now
        if waiting.isEmpty {
            // A whole answer was spoken to its end: whatever was dropped before it is long over.
            retired = []
            release()
        }
    }

    private func sign(_ id: ObjectIdentifier) {
        guard let entry = waiting[id], entry.round == round else { return }
        lastSign = .now
    }

    /// Looks, a few times a second, whether the voice is still alive. A sentence may take its length in time
    /// and `stallSeconds` more; after that it is given up.
    private func watch() {
        guard watchdog == nil else { return }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                if self.hasStalled() {
                    self.facts.stalls += 1
                    self.drop()
                    return
                }
            }
        }
    }

    private func hasStalled() -> Bool {
        guard let longest = waiting.values.map(\.length).max() else { return false }
        // About 14 letters a second at the normal rate. Allow twice the time, and more for a slow voice.
        let perLetter = 0.14 * Double(0.5 / max(rate, 0.1))
        let allowed = stallSeconds + Double(longest) * perLetter
        return lastSign.duration(to: .now) > .milliseconds(Int(allowed * 1000))
    }

    // MARK: - AVSpeechSynthesizerDelegate

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.sign(id) }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance
    ) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.sign(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.ended(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.ended(id) }
    }
}
