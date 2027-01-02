import Foundation
import Observation
import SpotterCore
import UIKit

/// What lives for the whole run of the app: the link to the glasses, starting by voice, the settings, the
/// pairing with the brain, and the session runner. It belongs to the app, not to a screen, so a session goes
/// on when no screen is showing.
@MainActor
@Observable
final class AppModel {
    @ObservationIgnored let link: GlassesLink
    @ObservationIgnored let voiceStart: VoiceStart
    @ObservationIgnored let pairing: PairingStore
    @ObservationIgnored let settings: SettingsStore
    @ObservationIgnored let runner: SessionRunner
    @ObservationIgnored let firstRun: FirstRunModel

    private(set) var glasses = GlassesStatus()
    /// The brain's address, for the screen. The token is never shown.
    private(set) var brainAddress: String?
    /// One line about the last thing the owner did on a setup screen.
    private(set) var note: String?
    /// What the brain said when it was last checked.
    private(set) var brainCheck: String?
    /// Whether the brain answered when it was last checked, with Claude Code signed in. Nil before a check, during
    /// one, and when there is no pairing. Not kept: each run of the app checks again.
    private(set) var brainReady: Bool?
    /// Whether the brain said it keeps a bench log on the Mac, when it was last asked. `nil`: not known.
    private(set) var brainLogs: Bool?
    /// A pairing link that opened the app, waiting for the owner's yes. Nothing is saved before that. The
    /// token is in it and is never shown.
    private(set) var proposedPairing: PairingLink?
    /// What happened to a link that opened the app, when that has to be said where the owner is looking.
    private(set) var linkNotice: String?
    /// The code of the camera-link pairing the owner has answered, so that the question is not asked again
    /// while the answer is on its way to the link.
    private var answeredPairingCode: String?

    /// What holds for this run of the app only, and is never saved.
    @MainActor
    final class RunFlags {
        /// Tones and voice at no volume.
        var quiet = false
    }

    @ObservationIgnored private let flags: RunFlags
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var begun = false

    init(
        pairing: PairingStore = PairingStore(), settings: SettingsStore? = nil, parts: SessionParts = SessionParts()
    ) {
        // The kit is started here, once, before anything else touches it.
        GlassesKit.configure()
        let settings = settings ?? SettingsStore()
        self.settings = settings
        // The glasses layer reads its numbers once. A change to them takes effect when the app has been
        // closed fully and opened again. What is in use is `link.config`.
        link = GlassesLink(config: settings.all.glasses)
        voiceStart = VoiceStart(link: link)
        self.pairing = pairing
        // iOS keeps an app's Keychain entry when the app is deleted. A pairing left over from an earlier
        // install must not come back by itself: at the first start after an install it is removed.
        if settings.takeFirstStart() { pairing.clear() }
        brainAddress = pairing.load()?.url.absoluteString
        let flags = RunFlags()
        self.flags = flags
        runner = SessionRunner(
            link: link, pairing: pairing,
            settings: {
                var all = settings.all
                if flags.quiet {
                    all.voice.toneVolume = 0
                    all.voice.speechVolume = 0
                }
                return all
            }, parts: parts)
        firstRun = FirstRunModel(runner: runner, link: link, pairing: pairing, settings: settings, voiceStart: voiceStart)
    }

    /// True when the app was started to run its tests. It then leaves the glasses to the tests.
    static var isTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// Call once, when the first screen appears.
    func begin() async {
        guard !begun else { return }
        begun = true
        following = Task { [weak self, link] in
            for await status in await link.statuses() { self?.took(status) }
        }
        guard !Self.isTestHost else { return }
        voiceStart.open()
        runner.listenForVoiceStart()
        #if DEBUG
            await beginDebugRun()
        #endif
    }

    private func took(_ status: GlassesStatus) {
        let hadGlasses = glasses.glasses?.connected == true
        glasses = status
        // Glasses came into reach: ask them, silently, what is allowed.
        if !hadGlasses, status.glasses?.connected == true, status.session == .off {
            Task { await link.refreshPermissions() }
        }
        #if DEBUG
            writeStatusFile()
        #endif
    }

    // MARK: Links that open the app

    /// Two kinds of link open the app, both with the app's own scheme: the Meta AI app's answer after
    /// registration or a permission request, and the pairing link from the brain.
    ///
    /// A pairing link from outside the app is only a proposal. Anybody can make such a link, and a tap on it
    /// would send every question and picture to the address in it. So nothing is saved here: the screen
    /// names the address and asks (`acceptProposedPairing`), and while a session runs the link is refused.
    func open(_ url: URL) async {
        if GlassesKit.isCallback(url) {
            let taken = await link.handleCallback(url)
            note = taken ? "The Meta AI app answered." : "The Meta AI app's answer was not understood."
            return
        }
        guard let proposed = try? PairingLink(url.absoluteString) else {
            note = "That link is not a pairing link."
            return
        }
        guard runner.phase == .off else {
            proposedPairing = nil
            note = "A pairing link was not taken: a session is running."
            linkNotice = "A pairing link opened the app while a session is running. Nothing was changed. Stop the session, then open the link again."
            return
        }
        proposedPairing = proposed
    }

    /// The question the screen asks about a link that opened the app: which address, what it replaces, and
    /// what there is to know about that address. The token is not in it.
    var proposedPairingQuestion: String? {
        guard let proposed = proposedPairing else { return nil }
        var lines = ["A link wants to pair this phone with the brain at \(proposed.url.absoluteString)."]
        if let old = brainAddress {
            lines.append(old == proposed.url.absoluteString ? "That is the address it is paired with now; the token would be replaced." : "It replaces \(old).")
        }
        lines.append("From then on your questions and the pictures from the glasses go there.")
        lines += BrainAddress.warnings(for: proposed.url)
        return lines.joined(separator: " ")
    }

    /// The owner said yes to the link that opened the app.
    func acceptProposedPairing() {
        guard let proposed = proposedPairing else { return }
        proposedPairing = nil
        guard runner.phase == .off else {
            linkNotice = "A session has started meanwhile. Nothing was changed. Stop the session, then open the link again."
            return
        }
        do {
            try keep(proposed)
        } catch {
            linkNotice = Self.explain(error)
        }
    }

    /// The owner said no. Everything stays as it was.
    func declineProposedPairing() {
        guard proposedPairing != nil else { return }
        proposedPairing = nil
        note = "The pairing link was not taken."
    }

    func dismissLinkNotice() {
        linkNotice = nil
    }

    /// What there is to know about the address the phone is paired with. Empty when there is nothing.
    var brainAddressWarnings: [String] {
        guard let brainAddress, let url = URL(string: brainAddress) else { return [] }
        return BrainAddress.warnings(for: url)
    }

    // MARK: The brain

    /// Keeps a pairing link that the owner pasted on the Settings screen. `text` is what the brain put on
    /// the clipboard.
    func pair(with text: String) throws {
        try keep(try PairingLink(text))
    }

    /// Keeps an address and a token typed by hand. They are kept exactly as a pairing link is: in the Keychain.
    func pair(address: String, token: String) throws {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text) else { throw PairingLink.Problem.addressNotHTTP }
        try keep(try PairingLink(url: url, token: token))
    }

    private func keep(_ pairingLink: PairingLink) throws {
        try pairing.save(pairingLink)
        brainAddress = pairingLink.url.absoluteString
        brainCheck = nil
        brainReady = nil
        brainLogs = nil
        proposedPairing = nil
        note = "Paired with the brain."
    }

    func forgetBrain() {
        pairing.clear()
        brainAddress = nil
        brainCheck = nil
        brainReady = nil
        brainLogs = nil
        proposedPairing = nil
        note = "The pairing was removed."
    }

    /// Asks the brain how it is (`GET /health`) and writes its answer in `brainCheck`. Nothing else is sent.
    func checkBrain() async {
        guard let pairingLink = pairing.load() else {
            brainCheck = "Not paired with a brain yet."
            brainReady = nil
            brainLogs = nil
            return
        }
        brainCheck = "Asking ..."
        brainReady = nil
        brainLogs = nil
        let client = HTTPBrainClient(pairing: pairingLink, timeouts: settings.all.spotter.brainTimeouts)
        let began = ContinuousClock.now
        do {
            let health = try await client.health()
            let passed = began.duration(to: .now).components
            let milliseconds = Int(passed.seconds) * 1000 + Int(passed.attoseconds / 1_000_000_000_000_000)
            var parts = ["The brain answered in \(milliseconds) ms."]
            if let brain = health.brain { parts.append("Brain: \(brain).") }
            if let model = health.model { parts.append("Model: \(model).") }
            if let version = health.version { parts.append("Version \(version).") }
            if let signedIn = health.signedIn {
                parts.append(signedIn ? "Claude Code is signed in." : "Claude Code is NOT signed in on the Mac.")
            }
            if health.benchLog == true { parts.append("The bench log is on: the Mac keeps what is said and seen.") }
            brainCheck = parts.joined(separator: " ")
            brainReady = health.signedIn != false
            brainLogs = health.benchLog
        } catch {
            let problem = BrainProblem.classify(error)
            brainCheck = "\(problem?.say ?? "The check was stopped.") (\(problem?.code ?? "cancelled"))"
            brainReady = problem == nil ? nil : false
        }
    }

    // MARK: Trying the sound and the recogniser, from the Settings screen

    /// One line about the last try of the tones or the voice.
    private(set) var soundNote: String?
    /// What the iPhone's speech recognition said when it was last prepared.
    private(set) var recogniserNote: String?
    @ObservationIgnored private var sounding = false

    /// Says the name of each of the six tones and plays it, so the owner can learn them. It uses the sound
    /// as a session would set it up, and only when no session is running.
    func playTones() async {
        await sound { audio, voice in
            for tone in Tone.allCases {
                await voice.speak(Self.name(of: tone))
                _ = await voice.waitUntilIdle()
                try? await Task.sleep(for: .milliseconds(250))
                await audio.play(tone)
                try? await Task.sleep(for: .milliseconds(Int((ToneShapes.seconds(of: tone) + 0.6) * 1000)))
            }
        }
    }

    /// Speaks two sentences in the voice the settings name.
    func tryVoice() async {
        await sound { _, voice in
            await voice.speak("This is the voice of the guide.")
            await voice.speak("Step 3 of 12. Check that the connector is seated, then say next.")
            _ = await voice.waitUntilIdle()
        }
    }

    private func sound(_ work: (any SessionAudio, Speaker) async -> Void) async {
        guard runner.phase == .off else {
            soundNote = "Stop the session first."
            return
        }
        guard !sounding else { return }
        sounding = true
        defer { sounding = false }
        let all = settings.all
        let audio = AudioIO()
        do throws(AudioProblem) {
            let route = try await audio.start(.playback, options: AudioOptions(all.voice))
            soundNote = "Playing. Sound goes \(route.summary)."
        } catch {
            soundNote = error.say
            return
        }
        await work(audio, Speaker(settings: all))
        await audio.stop()
        soundNote = nil
    }

    static func name(of tone: Tone) -> String {
        switch tone {
        case .listening: return "Listening."
        case .heard: return "Heard."
        case .working: return "Working."
        case .error: return "Error."
        case .connectionLost: return "Connection lost."
        case .ended: return "Ended."
        }
    }

    /// Fetches the iPhone's language model for the chosen recogniser, when it is not on the phone yet, and
    /// says what this phone can do. Best done once on Wi-Fi, before the first session.
    func prepareRecogniser() async {
        let voice = settings.all.voice
        let locale = Locale(identifier: voice.language)
        recogniserNote = "Looking ..."
        let can = await AnalyzerSpeechSource.availability(locale: locale)
        var lines = [
            "New recogniser (speech): \(can.speech ? "on this phone" : "not on this phone").",
            "New recogniser (dictation): \(can.dictation ? "on this phone" : "not on this phone").",
            "Older recogniser, kept on the phone: \(LegacySpeechSource.worksOnDevice(locale: locale) ? "works" : "does not work here").",
        ]
        let engine: AnalyzerSpeechSource.Engine = voice.recogniser == .dictation ? .dictation : .speech
        if (engine == .speech && can.speech) || (engine == .dictation && can.dictation) {
            recogniserNote = (lines + ["Fetching the language model ..."]).joined(separator: "\n")
            lines.append("Language model: \(await AnalyzerSpeechSource.prepare(engine: engine, locale: locale))")
        }
        recogniserNote = lines.joined(separator: "\n")
    }

    /// What a pairing mistake is called on the screen.
    static func explain(_ error: any Error) -> String {
        switch error {
        case PairingLink.Problem.notAPairingLink: return "That is not a pairing link. It starts with benchspotter://pair"
        case PairingLink.Problem.missingAddress: return "The link has no address in it."
        case PairingLink.Problem.addressNotHTTP: return "The address has to start with http:// or https://"
        case PairingLink.Problem.addressHasNoHost: return "The address names no computer."
        case PairingLink.Problem.missingToken: return "The token is missing."
        case is PairingStore.Problem: return "The phone's Keychain refused to keep it."
        default: return "That did not work."
        }
    }

    // MARK: The camera link (Wi-Fi Aware)

    /// The code to show while the glasses ask to pair the camera link, until the owner has answered.
    var linkPairingCode: String? {
        guard case .waiting(let code) = glasses.linkPairing, code != answeredPairingCode else { return nil }
        return code
    }

    /// "Pair" (`pair` true) or "Use the glasses' hotspot".
    func answerLinkPairing(pair: Bool) {
        guard let code = linkPairingCode else { return }
        answeredPairingCode = code
        Task { await link.answerLinkPairing(pair: pair) }
    }

    // MARK: Setup (each of these opens the Meta AI app)

    func register() async {
        await report { try await self.link.register() }
    }

    func unregister() async {
        await report { try await self.link.unregister() }
    }

    func allowCamera() async {
        await report { _ = try await self.link.requestPermission(.camera) }
    }

    func allowMicrophone() async {
        await report { _ = try await self.link.requestPermission(.microphone) }
    }

    private func report(_ work: () async throws -> Void) async {
        do {
            try await work()
            note = nil
        } catch let problem as GlassesProblem {
            note = problem.say
        } catch {
            note = "That did not work."
        }
    }

    // MARK: Debug builds

    #if DEBUG
        private(set) var simulated: SimulatedGlasses?
        /// The newest frame of the simulated glasses. Only debug builds show a picture.
        private(set) var preview: UIImage?
        @ObservationIgnored private var previewing: Task<Void, Never>?

        var hasSimulatedGlasses: Bool { simulated != nil }

        /// The screen a debug run opens on: the word after `--screen`.
        static var screenArgument: String? {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "--screen"), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }

        /// Launch arguments, for trying the app with no glasses and for taking pictures of its screens:
        ///
        /// | Argument | What it does |
        /// |---|---|
        /// | `--simulated-glasses` | Pairs simulated glasses and feeds them the bundled video. |
        /// | `--start` | Starts a session. With `--stand-in-brain` it uses the stand-in guide on the phone. |
        /// | `--ask <words>` | Once the session listens, types these words as a question. |
        /// | `--quiet` | Tones and voice at no volume, for this run only. |
        /// | `--screen <name>` | Opens on `session`, `settings`, `glasses`, `advanced`, `first-run` or `simulated`. |
        /// | `--mock-test-server` | Lets a script outside the app drive the simulated glasses. |
        /// | `--status-file` | Writes the glasses' state (no pictures, no words) to `tmp/bench-spotter-status.txt`. |
        private func beginDebugRun() async {
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("--quiet") { flags.quiet = true }
            if arguments.contains("--mock-test-server") {
                do {
                    let port = try await SimulatedGlasses.startTestServer()
                    note = "Test server on port \(port)."
                } catch {
                    note = "The test server did not start."
                }
            }
            if arguments.contains("--simulated-glasses") {
                await useSimulatedGlasses()
            }
            if arguments.contains("--start") {
                await runner.start(brain: arguments.contains("--stand-in-brain") ? .standIn : .paired)
                if let index = arguments.firstIndex(of: "--ask"), index + 1 < arguments.count {
                    let runner = self.runner
                    await waitUntil(seconds: 10) { await runner.snapshot?.state == .idle }
                    await waitUntil(seconds: 5) { [link] in (try? link.camera.frameJPEG(maxSide: 64)) != nil }
                    await runner.say(arguments[index + 1], withKeyWord: true)
                }
            }
        }

        /// Pairs simulated glasses that show the bundled test pictures.
        func useSimulatedGlasses() async {
            guard simulated == nil else { return }
            do {
                let made = try await SimulatedGlasses.pair()
                made.useBundledPictures()
                simulated = made
                note = "Simulated glasses are in use."
                previewing = Task { [weak self, link] in
                    while !Task.isCancelled {
                        let jpeg = try? link.camera.frameJPEG(maxSide: 640)
                        self?.preview = jpeg.flatMap { UIImage(data: $0) }
                        self?.writeStatusFile()
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
            } catch {
                note = error.say
            }
        }

        /// Takes the simulated glasses away again. Real glasses are seen again after that.
        func removeSimulatedGlasses() async {
            guard simulated != nil else { return }
            await runner.stop()
            previewing?.cancel()
            previewing = nil
            preview = nil
            simulated = nil
            await SimulatedGlasses.turnOff()
            note = "Simulated glasses were removed."
        }

        private func writeStatusFile() {
            guard ProcessInfo.processInfo.arguments.contains("--status-file") else { return }
            let facts = link.camera.facts
            let lines = [
                "kit=\(glasses.kit)",
                "registration=\(glasses.registration.rawValue)",
                "camera=\(glasses.camera.rawValue)",
                "microphone=\(glasses.microphone.rawValue)",
                "glasses=\(glasses.glasses.map { $0.ready ? "ready" : ($0.connected ? "connected" : "listed") } ?? "none")",
                "session=\(glasses.session.rawValue)",
                "stream=\(glasses.stream.rawValue)",
                "inputs=\(glasses.inputsActive)",
                "link=\(glasses.linkPairing.code)",
                "frames=\(facts.frames)",
                "decoded=\(facts.decoded)",
                "size=\(facts.width)x\(facts.height)",
                "problem=\(glasses.problem?.code ?? "none")",
                "runner=\(runner.phase.rawValue)",
                "loop=\(runner.snapshot?.state.rawValue ?? "none")",
                "turns=\(runner.snapshot?.turns ?? 0)",
            ]
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("bench-spotter-status.txt")
            try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
    #endif
}
