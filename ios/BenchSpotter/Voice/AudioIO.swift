import AVFAudio
import Foundation
import SpotterCore
import Synchronization
import UIKit

/// The two ways the phone's sound is set up for a session (README, "Hearing the wearer").
enum AudioMode: String, Sendable, Equatable {
    /// Sound out only, in full quality. For the "glasses" and "stream" hearing set-ups, where the wearer's
    /// words reach the phone through Meta's kit and no microphone is opened on the phone.
    case playback
    /// The glasses as a Bluetooth headset: their microphone in, voice quality out. For the "headset" set-up.
    case headset
}

/// Where the phone's sound goes and comes from, right now. No names of devices: only their kind.
struct AudioRoute: Sendable, Equatable {
    /// The kind of input, such as "BluetoothHFP" or "MicrophoneBuiltIn". `nil` when nothing is recorded.
    var input: String?
    /// The kind of output, such as "BluetoothA2DPOutput" or "Speaker".
    var output: String?
    var sampleRate = 0.0
    var inputIsBluetooth = false
    var outputIsBluetooth = false
    /// The microphone says it takes the device's own speaker out of what it hears.
    var hardwareVoiceProcessing = false
    /// Other apps' sound goes on beside this app's.
    var mixable = false

    /// One line for the screen, in words: "to a Bluetooth device, full quality; microphone: a Bluetooth
    /// device, call quality; 16000 Hz". It reads on after "Sound goes".
    var summary: String {
        var parts = ["to \(output.map(Self.words) ?? "nothing")"]
        if let input { parts.append("microphone: \(Self.words(input))") }
        if sampleRate > 0 { parts.append("\(Int(sampleRate)) Hz") }
        return parts.joined(separator: "; ")
    }

    /// The system's name for a kind of input or output, in plain words. The glasses are a Bluetooth device
    /// to the phone: "full quality" is the way music is played to them, "call quality" the two-way voice
    /// link that also carries their microphones. A kind that is not in the list keeps the system's name.
    static func words(_ port: String) -> String {
        switch port {
        case "BluetoothA2DPOutput": return "a Bluetooth device, full quality"
        case "BluetoothHFP": return "a Bluetooth device, call quality"
        case "BluetoothLE": return "a Bluetooth device, low energy"
        case "Speaker": return "the phone's own speaker"
        case "Receiver": return "the phone's earpiece"
        case "Headphones": return "wired headphones"
        case "MicrophoneBuiltIn": return "the phone's own microphone"
        case "MicrophoneWired": return "the microphone of a wired headset"
        case "AirPlay": return "AirPlay"
        case "CarAudio": return "a car"
        case "USBAudio": return "a USB device"
        default: return port
        }
    }
}

/// What happened to the phone's sound during a session.
enum AudioEvent: Sendable, Equatable {
    /// Another device became the input or the output.
    case routeChanged(AudioRoute)
    /// A call, Siri or another app took the sound. Nothing can be played or heard.
    case interrupted
    /// The sound is back after that.
    case resumed(AudioRoute)
    /// The route's format changed and the engine was started again.
    case restarted(AudioRoute)
    /// The system's sound service was restarted. Everything was made again; the voice has to be, too.
    case rebuilt(AudioRoute)
    case failed(String)
}

/// Why the sound could not be set up.
enum AudioProblem: Error, Sendable, Equatable {
    /// The owner has not allowed the microphone for this app.
    case microphoneNotAllowed
    /// There is no microphone to record from.
    case noInput
    /// The phone refused the audio session. From a locked phone the microphone cannot be opened.
    case session(String)
    case engine(String)

    var code: String {
        switch self {
        case .microphoneNotAllowed: return "phone_microphone_not_allowed"
        case .noInput: return "no_microphone"
        case .session: return "audio_session"
        case .engine: return "audio_engine"
        }
    }

    /// One sentence for the ear, and for the screen.
    var say: String {
        switch self {
        case .microphoneNotAllowed: return "The microphone is not allowed for this app. Allow it in the phone's settings."
        case .noInput: return "The phone has no microphone to listen with right now."
        case .session: return "The phone did not let the app use its sound."
        case .engine: return "The phone's sound did not start."
        }
    }

    var detail: String? {
        switch self {
        case .session(let why), .engine(let why): return why
        default: return nil
        }
    }
}

/// What a session asks of the sound. It follows from the settings.
struct AudioOptions: Sendable, Equatable {
    var silenceKeepsAwake = false
    var silenceLevelDb = -80.0
    var mixWithOtherSound = false
    var soundOnlyOnGlasses = false
    var toneVolume = 0.35
    /// While the sound is interrupted, the app tries this often to get it back. An "it is over" from the
    /// phone is acted on at once; this is for the times the phone never says so.
    var retrySeconds = 10.0

    init() {}

    init(_ settings: VoiceSettings) {
        retrySeconds = settings.soundRetrySeconds
        silenceKeepsAwake = settings.silenceKeepsAwake
        silenceLevelDb = settings.silenceLevelDb
        mixWithOtherSound = settings.mixWithOtherSound
        soundOnlyOnGlasses = settings.soundOnlyOnGlasses
        toneVolume = settings.toneVolume
    }
}

/// Numbers about the sound, for the Session and First run screens. No sound and no words.
struct AudioFacts: Sendable, Equatable {
    var mode: AudioMode?
    var running = false
    var interrupted = false
    var route = AudioRoute()
    var tonesPlayed = 0
    /// Pieces of sound taken from the microphone ("headset" only).
    var microphoneBuffers = 0
    /// How often the engine was started again after a change.
    var restarts = 0
    var interruptions = 0
    var silencePlaying = false
}

/// The phone's sound for one session, as the session runner sees it. The real one is `AudioIO`; tests use
/// one that plays nothing.
protocol SessionAudio: Sendable {
    /// Sets the phone's sound up and starts it. The "headset" mode opens the microphone, which the phone
    /// allows only while the app is on screen.
    func start(_ mode: AudioMode, options: AudioOptions) async throws(AudioProblem) -> AudioRoute
    func stop() async
    func events() -> AsyncStream<AudioEvent>
    func play(_ tone: Tone) async
    var facts: AudioFacts { get }
    /// The microphone's sound, in the "headset" mode.
    var microphone: AudioFeed { get }
}

/// The phone's audio session and ONE audio engine, running for the whole session.
///
/// - It plays the six tones on a player of that engine. Nothing else is opened to play a tone, so a tone can
///   never disturb the listening or the voice.
/// - In the "headset" mode it also takes the microphone's sound from the same engine and hands it on.
/// - It turns route changes, interruptions and a restart of the system's sound service into `AudioEvent`s,
///   and brings the sound back by itself when it can.
/// - It is what keeps the app running with the phone locked, as far as iOS allows that: the app has the
///   "audio" background mode, and an app whose sound is running is not put to sleep. In the "headset" mode
///   the open microphone does it. In the other two modes nothing is recorded; when the first run shows that
///   the phone puts the app to sleep, `silenceKeepsAwake` plays a sound too quiet to hear for the whole
///   session. Nobody has tried any of this on a phone in a pocket.
///
/// Every call into the audio system is made on one private queue: setting the session up can block for a
/// second while the Bluetooth route is rebuilt, and must never do that on the main thread.
final class AudioIO: SessionAudio, @unchecked Sendable {
    private let queue = DispatchQueue(label: "benchspotter.audio", qos: .userInitiated)
    private let clock: any SpotterClock
    private let eventHub = Broadcast<AudioEvent>()
    private let sound = Broadcast<StreamAudioBuffer>()
    private let loudness = Broadcast<AudioLevel>()
    private let shared = FactsBox()

    /// The tones are made once in this format. The engine's mixer brings them to whatever the route runs at.
    private let toneFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)

    // Everything below is touched on `queue` only.
    private var engine: AVAudioEngine?
    private var tonePlayer: AVAudioPlayerNode?
    private var quietPlayer: AVAudioPlayerNode?
    private var tones: [Tone: AVAudioPCMBuffer] = [:]
    private var quiet: AVAudioPCMBuffer?
    private var mode = AudioMode.playback
    private var options = AudioOptions()
    private var mixable = false
    private var running = false
    private var interrupted = false
    private var observers: [any NSObjectProtocol] = []
    private var retry: DispatchSourceTimer?

    init(clock: any SpotterClock = SystemClock()) {
        self.clock = clock
    }

    /// Asks the owner to allow the microphone for the app. Only the "headset" set-up needs it.
    static func requestMicrophone() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    static var microphoneAllowed: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

    // MARK: - SessionAudio

    var facts: AudioFacts {
        shared.withLock { $0 }
    }

    var microphone: AudioFeed {
        let sound = self.sound
        let loudness = self.loudness
        return AudioFeed(
            name: "microphone", buffers: { sound.stream(keeping: .bufferingNewest(64)) },
            levels: { loudness.stream(keeping: .bufferingNewest(64)) })
    }

    func events() -> AsyncStream<AudioEvent> {
        eventHub.stream()
    }

    func start(_ mode: AudioMode, options: AudioOptions) async throws(AudioProblem) -> AudioRoute {
        let result: Result<AudioRoute, AudioProblem> = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.begin(mode, options)) }
        }
        return try result.get()
    }

    func stop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.end()
                continuation.resume()
            }
        }
        eventHub.finish()
        sound.finish()
        loudness.finish()
    }

    /// Plays one tone on the engine. "Error", "connection lost" and "ended" have been heard when this
    /// returns; the short ones return at once. It never waits for a sign from the audio system.
    func play(_ tone: Tone) async {
        let scheduled: Bool = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.schedule(tone)) }
        }
        guard scheduled, ToneShapes.isWaitedFor(tone) else { return }
        try? await Task.sleep(for: .milliseconds(Int((ToneShapes.seconds(of: tone) + 0.05) * 1000)))
    }

    // MARK: - On the queue

    private func begin(_ mode: AudioMode, _ options: AudioOptions) -> Result<AudioRoute, AudioProblem> {
        self.mode = mode
        self.options = options
        mixable = options.mixWithOtherSound
        do {
            try configureSession()
            try buildEngine()
            try startEngine()
        } catch {
            dropEngine()
            return .failure(error)
        }
        observe()
        running = true
        interrupted = false
        let route = Self.readRoute(mixable: mixable, recording: mode == .headset)
        shared.withLock { facts in
            facts = AudioFacts()
            facts.mode = mode
            facts.running = true
            facts.route = route
            facts.silencePlaying = options.silenceKeepsAwake
        }
        return .success(route)
    }

    private func end() {
        running = false
        retry?.cancel()
        retry = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        dropEngine()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        shared.withLock { facts in
            facts.running = false
            facts.silencePlaying = false
        }
    }

    private func configureSession() throws(AudioProblem) {
        let session = AVAudioSession.sharedInstance()
        do {
            switch mode {
            case .playback:
                // Sound out only. The glasses stay in their full-quality mode.
                try session.setCategory(.playback, mode: .spokenAudio, options: mixable ? [.mixWithOthers] : [])
            case .headset:
                guard Self.microphoneAllowed else { throw AudioProblem.microphoneNotAllowed }
                // The Bluetooth voice route: the glasses become microphone and speaker. Not "default to
                // speaker": when the glasses drop out, the answer must not come from the phone's loudspeaker.
                var options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP]
                if mixable { options.insert(.mixWithOthers) }
                try session.setCategory(.playAndRecord, mode: .default, options: options)
                // A call that only shows a banner does not take the sound away unless it is answered.
                try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
            }
            do {
                try session.setActive(true)
            } catch {
                // An app in the background may not take the sound from other apps. It may play beside them.
                guard !mixable else { throw error }
                mixable = true
                try configureSessionBesideOthers(session)
            }
            if mode == .headset, let headset = session.availableInputs?.first(where: { $0.portType == .bluetoothHFP }) {
                try? session.setPreferredInput(headset)
            }
        } catch let problem as AudioProblem {
            throw problem
        } catch {
            throw .session(error.localizedDescription)
        }
    }

    private func configureSessionBesideOthers(_ session: AVAudioSession) throws {
        switch mode {
        case .playback:
            try session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers])
        case .headset:
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .mixWithOthers])
        }
        try session.setActive(true)
    }

    private func buildEngine() throws(AudioProblem) {
        guard engine == nil else { return }
        guard let toneFormat else { throw .engine("no format for the tones") }
        let engine = AVAudioEngine()
        let tonePlayer = AVAudioPlayerNode()
        let quietPlayer = AVAudioPlayerNode()
        engine.attach(tonePlayer)
        engine.attach(quietPlayer)
        engine.connect(tonePlayer, to: engine.mainMixerNode, format: toneFormat)
        engine.connect(quietPlayer, to: engine.mainMixerNode, format: toneFormat)
        tones = [:]
        for tone in Tone.allCases {
            tones[tone] = ToneFactory.buffer(for: tone, format: toneFormat, volume: options.toneVolume)
        }
        quiet = options.silenceKeepsAwake ? ToneFactory.quiet(format: toneFormat, levelDb: options.silenceLevelDb) : nil
        self.engine = engine
        self.tonePlayer = tonePlayer
        self.quietPlayer = quietPlayer
    }

    private func startEngine() throws(AudioProblem) {
        guard let engine, let tonePlayer, let quietPlayer else { throw .engine("the engine was not made") }
        if mode == .headset {
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            // Read the format only now, with the session active: 16 or 8 kHz on the Bluetooth voice route,
            // 48 kHz on the phone's own microphone. A format of zero means there is no input, and a tap on
            // it would stop the app.
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw .noInput }
            let clock = self.clock
            let sound = self.sound
            let loudness = self.loudness
            let shared = self.shared
            // About a tenth of a second per piece. This runs on a thread of the audio system: hand on, do no work.
            input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 10), format: format) { buffer, _ in
                guard buffer.frameLength > 0, let copy = AudioBuffers.copy(buffer) else { return }
                let now = clock.now()
                shared.withLock { $0.microphoneBuffers += 1 }
                loudness.send(AudioLevel(db: StreamAudio.level(of: copy), time: now))
                sound.send(StreamAudioBuffer(buffer: copy, time: now, streamSeconds: nil))
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            throw .engine(error.localizedDescription)
        }
        tonePlayer.play()
        if let quiet {
            // Stopped first: after a restart the old loop may still be in its queue.
            quietPlayer.stop()
            quietPlayer.scheduleBuffer(quiet, at: nil, options: [.loops], completionHandler: nil)
            quietPlayer.play()
        }
    }

    private func dropEngine() {
        tonePlayer?.stop()
        quietPlayer?.stop()
        if mode == .headset, let engine { engine.inputNode.removeTap(onBus: 0) }
        engine?.stop()
        engine = nil
        tonePlayer = nil
        quietPlayer = nil
        tones = [:]
        quiet = nil
    }

    private func schedule(_ tone: Tone) -> Bool {
        guard running, !interrupted, let engine, engine.isRunning, let tonePlayer, let buffer = tones[tone] else { return false }
        if options.soundOnlyOnGlasses, !Self.readRoute(mixable: mixable, recording: mode == .headset).outputIsBluetooth {
            return false
        }
        // A new tone takes the place of one that is still sounding.
        tonePlayer.scheduleBuffer(buffer, at: nil, options: [.interrupts], completionHandler: nil)
        if !tonePlayer.isPlaying { tonePlayer.play() }
        shared.withLock { $0.tonesPlayed += 1 }
        return true
    }

    // MARK: - What the system reports

    private func observe() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        let queue = self.queue

        observers.append(
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: nil) { [weak self] _ in
                guard let self else { return }
                queue.async { self.routeChanged() }
            })

        // An interruption: a call, Siri, another app. The engine has been stopped by then.
        observers.append(
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil) { [weak self] note in
                guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                    let type = AVAudioSession.InterruptionType(rawValue: raw)
                else { return }
                let began = type == .began
                guard let self else { return }
                queue.async {
                    if began { self.interruptionBegan() } else { self.recover(as: .interruption) }
                }
            })
        if #available(iOS 27.0, *) {
            // iOS 27 says the same with two newer notices. Both kinds are listened to, and acting on one
            // twice does no harm.
            observers.append(
                center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: session, queue: nil) {
                    [weak self] note in
                    guard
                        let context = note.userInfo?[AVAudioSession.deactivationContextKey]
                            as? AVAudioSession.DeactivationContext,
                        context.source == .system
                    else { return }  // the app switched its own sound off
                    guard let self else { return }
                    queue.async { self.interruptionBegan() }
                })
            observers.append(
                center.addObserver(
                    forName: AVAudioSession.resumptionRecommendationNotification, object: session, queue: nil
                ) { [weak self] _ in
                    guard let self else { return }
                    queue.async { self.recover(as: .interruption) }
                })
        }

        // The route's format changed (glasses connected or gone, another voice quality): the engine stopped itself.
        observers.append(
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                queue.async { self.recover(as: .formatChange) }
            })

        observers.append(
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: nil) {
                [weak self] _ in
                guard let self else { return }
                queue.async { self.recover(as: .reset) }
            })

        // The owner opened the app: a good moment to get the sound back if it is still gone.
        observers.append(
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                queue.async {
                    guard self.interrupted else { return }
                    self.recover(as: .interruption)
                }
            })
    }

    private func routeChanged() {
        guard running else { return }
        let route = Self.readRoute(mixable: mixable, recording: mode == .headset)
        let changed = shared.withLock { facts in
            let changed = facts.route != route
            facts.route = route
            return changed
        }
        if changed { eventHub.send(.routeChanged(route)) }
    }

    private func interruptionBegan() {
        guard running, !interrupted else { return }
        interrupted = true
        shared.withLock { facts in
            facts.interrupted = true
            facts.interruptions += 1
        }
        eventHub.send(.interrupted)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let every = max(1, options.retrySeconds)
        timer.schedule(deadline: .now() + every, repeating: every)
        timer.setEventHandler { [weak self] in self?.recover(as: .interruption) }
        retry?.cancel()
        retry = timer
        timer.resume()
    }

    private enum Cause { case interruption, formatChange, reset }

    /// Sets the session up again, reads the format again, puts the tap back and starts the engine. It can be
    /// called as often as it likes.
    private func recover(as cause: Cause) {
        guard running else { return }
        if cause == .interruption, !interrupted { return }
        if cause == .formatChange, interrupted || engine?.isRunning == true { return }
        if cause == .reset {
            // Everything that belonged to the old sound service is dead.
            dropEngine()
        }
        do {
            try configureSession()
            try buildEngine()
            if engine?.isRunning != true { try startEngine() }
        } catch {
            // During a call the phone refuses. The next notice, or the next try, gets there.
            eventHub.send(.failed(error.detail ?? error.code))
            if cause != .interruption { interruptionBegan() }
            return
        }
        retry?.cancel()
        retry = nil
        let wasInterrupted = interrupted
        interrupted = false
        let route = Self.readRoute(mixable: mixable, recording: mode == .headset)
        shared.withLock { facts in
            facts.interrupted = false
            facts.route = route
            facts.restarts += 1
        }
        switch cause {
        case .reset: eventHub.send(.rebuilt(route))
        case .interruption: eventHub.send(.resumed(route))
        case .formatChange: eventHub.send(wasInterrupted ? .resumed(route) : .restarted(route))
        }
    }

    /// The route as the phone reports it. Kinds of device only: a device's name can be a person's name.
    static func readRoute(mixable: Bool = false, recording: Bool = true) -> AudioRoute {
        let session = AVAudioSession.sharedInstance()
        let bluetooth: Set<AVAudioSession.Port> = [.bluetoothHFP, .bluetoothA2DP, .bluetoothLE]
        let input = recording ? session.currentRoute.inputs.first : nil
        let output = session.currentRoute.outputs.first
        return AudioRoute(
            input: input?.portType.rawValue, output: output?.portType.rawValue, sampleRate: session.sampleRate,
            inputIsBluetooth: input.map { bluetooth.contains($0.portType) } ?? false,
            outputIsBluetooth: output.map { bluetooth.contains($0.portType) } ?? false,
            hardwareVoiceProcessing: input?.hasHardwareVoiceCallProcessing ?? false, mixable: mixable)
    }
}

/// The numbers about the sound, where both the audio queue and the microphone's own thread can reach them.
private final class FactsBox: Sendable {
    private let held = Mutex(AudioFacts())

    func withLock<Result: Sendable>(_ body: (inout AudioFacts) -> Result) -> Result {
        held.withLock { body(&$0) }
    }
}

/// The tones of a session, played on the session's audio engine.
struct EngineTones: TonePlaying {
    let audio: any SessionAudio

    func play(_ tone: Tone) async {
        await audio.play(tone)
    }
}
