import Foundation
import MWDATCamera
import MWDATCore
import SpotterCore
import UIKit

/// The glasses: registration, permissions, which pair is in reach, and the session with its camera stream.
///
/// One `GlassesLink` lives for the whole run of the app, outside any view, so that a session goes on while
/// the phone is locked in a pocket. It is the app's `GlassesEvents`: give it to `VoiceLoop.run`.
///
/// What it tells the loop, and when:
///
/// | The glasses | The kit shows | The loop gets |
/// |---|---|---|
/// | A session is up and the camera stream is running | started, streaming | `sessionStarted` |
/// | One tap on the temple, or `pause()` | paused | `sessionPaused` |
/// | A second tap, or `resume()`; stream running again | started | `sessionResumed` |
/// | Tap and hold, or `stop()` | stopped, glasses still in reach | `sessionStopped` |
/// | Folded | stopped, hinge closed | `sessionStopped` |
/// | Out of reach, switched off | stopped, glasses not in reach | `connectionLost`, then `sessionStarted` when a new session is up |
/// | Out of reach for longer than `reconnectGiveUpSeconds` | | `sessionStopped` |
///
/// The kit does not say why a session stopped. The link looks at the glasses to tell: hinge closed means
/// folded; still connected means the wearer ended it; anything else is a lost connection, and the link starts
/// a new session by itself when the glasses are back. The loop and the brain's conversation carry on.
///
/// Registration and permission requests open the Meta AI app. They are for setup on the phone, and the link
/// refuses them while a session runs. Starting a session only ever checks, silently.
///
/// The camera link: when the kit asks to pair over Wi-Fi Aware, the link follows `LinkPairingRules`. With the
/// phone in the owner's hand the code goes on the screen (`status.linkPairing`) and the owner answers with
/// `answerLinkPairing`; a stream that is starting waits for that. With the phone put away the request is turned
/// down at once, and the kit uses the glasses' hotspot.
actor GlassesLink: GlassesEvents {

    /// The camera: the newest frame and stills. `GlassesPictures` reads from it.
    nonisolated let camera: GlassesCamera
    /// The microphones' sound on the camera stream, for the "stream" hearing set-up.
    nonisolated let audio: StreamAudio
    nonisolated let config: GlassesConfig

    private enum Signal: Sendable {
        case registration(RegistrationState)
        case devices([DeviceIdentifier])
        case deviceChanged(DeviceIdentifier)
        case session(Int, DeviceSessionState)
        case sessionError(Int, DeviceSessionError)
        case stream(Int, StreamState)
        case streamError(Int, StreamError)
        case linkPairing(LinkPairingUpdate)
    }

    private nonisolated let eventHub = Broadcast<GlassesEvent>()
    private nonisolated let problemHub = Broadcast<GlassesProblem>()
    private nonisolated let inbox: AsyncStream<Signal>
    private nonisolated let post: AsyncStream<Signal>.Continuation

    private var current = GlassesStatus()
    private var published: GlassesStatus?
    private var statusWatchers: [UUID: AsyncStream<GlassesStatus>.Continuation] = [:]

    private var wearables: (any WearablesInterface)?
    private var watching = false
    private var watchers: [Task<Void, Never>] = []
    private var deviceTokens: [DeviceIdentifier: [any AnyListenerToken]] = [:]

    // The session
    private var generation = 0
    private var session: DeviceSession?
    private var kitCamera: Camera?
    private var sessionTokens: ListenerTokenBag?
    private var deviceID: DeviceIdentifier?
    private var options = GlassesSessionOptions()
    private var stopAsked = false
    private var sawHingesClosed = false
    private var openFailure: GlassesProblem?
    private var photoBusy = false
    private var recovering = false
    private var lostSince: ContinuousClock.Instant?
    private var reconnecting: Task<Void, Never>?

    private var features: [any GlassesFeature] = []
    private var inputs: GlassesInputs?

    // The camera link
    private var pairingRules = LinkPairingRules()
    /// The request whose code is on the screen.
    private var pairingRequest: (any LinkPairingRequest)?
    /// When a pairing last stopped holding up the camera. A stream that is starting gets its usual time again
    /// from here, since the kit only then goes on with Wi-Fi Aware or the hotspot.
    private var pairingSettled: ContinuousClock.Instant?
    private nonisolated let inFront: @Sendable () async -> Bool

    /// `inFront` says whether the owner can see the screen. Tests hand in their own.
    init(
        config: GlassesConfig = GlassesConfig(), clock: any SpotterClock = SystemClock(),
        inFront: @escaping @Sendable () async -> Bool = { await GlassesLink.appIsInFront() }
    ) {
        self.config = config
        self.inFront = inFront
        camera = GlassesCamera(config: config)
        audio = StreamAudio(clock: clock)
        (inbox, post) = AsyncStream.makeStream(of: Signal.self)
        Task { await self.watch() }
    }

    deinit {
        for watcher in watchers { watcher.cancel() }
        reconnecting?.cancel()
        post.finish()
    }

    // MARK: - What the app reads

    /// What the glasses did. Each call gives a new stream of what happens from then on.
    nonisolated func events() -> AsyncStream<GlassesEvent> {
        eventHub.stream()
    }

    /// What went wrong, as it happens: heat, a denied permission, a camera that stopped. The session runner
    /// plays the error tone and may speak `say`.
    nonisolated func problems() -> AsyncStream<GlassesProblem> {
        problemHub.stream()
    }

    /// Sends an event to everyone listening. `VoiceStart` uses it for "Hey Meta, start ...".
    nonisolated func emit(_ event: GlassesEvent) {
        eventHub.send(event)
    }

    /// A part that lives on the session says that something went wrong with it: the glasses' recogniser
    /// could not be started again, for one. It goes the way of every other problem: into the status, and
    /// to whoever reads `problems()`.
    func report(_ problem: GlassesProblem) {
        note(problem)
    }

    /// The part that reported a problem says that it is over: the glasses' recogniser listens again, for one.
    /// The problem leaves the status, and with it the line on the Session screen. A newer problem that has
    /// taken its place there stays.
    func resolve(_ problem: GlassesProblem) {
        guard current.problem == problem else { return }
        current.problem = nil
        publish()
    }

    var status: GlassesStatus {
        watch()
        return current
    }

    /// The status now, and again on every change.
    func statuses() -> AsyncStream<GlassesStatus> {
        watch()
        let (stream, continuation) = AsyncStream.makeStream(of: GlassesStatus.self, bufferingPolicy: .bufferingNewest(32))
        continuation.yield(current)
        let id = UUID()
        statusWatchers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.forget(id) }
        }
        return stream
    }

    private func forget(_ id: UUID) {
        statusWatchers[id] = nil
    }

    // MARK: - Setup on the phone (these open the Meta AI app)

    /// Registers the app with the Meta AI app. The Meta AI app opens; its answer comes back as a link, which
    /// the app hands to `handleCallback`.
    func register() async throws(GlassesProblem) {
        let wearables = try kit()
        guard current.session == .off else { throw .setupOnly }
        do throws(RegistrationError) {
            try await wearables.startRegistration()
        } catch {
            if error == .alreadyRegistered { return }
            throw note(.registrationFailed(error.description))
        }
    }

    func unregister() async throws(GlassesProblem) {
        let wearables = try kit()
        guard current.session == .off else { throw .setupOnly }
        do throws(UnregistrationError) {
            try await wearables.startUnregistration()
        } catch {
            if error == .alreadyUnregistered { return }
            throw note(.registrationFailed(error.description))
        }
    }

    /// Hands the Meta AI app's answer to the kit. Returns true when the kit took it.
    @discardableResult
    func handleCallback(_ url: URL) async -> Bool {
        guard GlassesKit.isCallback(url), let wearables = try? kit() else { return false }
        var taken = false
        do throws(WearablesHandleURLError) {
            taken = try await wearables.handleUrl(url)
        } catch {
            note(.registrationFailed(error.description))
        }
        await refreshPermissions()
        return taken
    }

    enum Grantable: Sendable {
        case camera, microphone
    }

    /// Asks the glasses, without opening anything, what the wearer has allowed. With no glasses in reach the
    /// answer is "unknown".
    func refreshPermissions() async {
        guard let wearables = try? kit() else { return }
        current.camera = await Self.check(.camera, on: wearables)
        current.microphone = await Self.check(.microphone, on: wearables)
        publish()
    }

    /// Asks the wearer to allow the camera or the microphone. This opens the Meta AI app.
    func requestPermission(_ what: Grantable) async throws(GlassesProblem) -> GlassesStatus.Grant {
        let wearables = try kit()
        guard current.session == .off else { throw .setupOnly }
        let answer: PermissionStatus
        do throws(PermissionError) {
            answer = try await wearables.requestPermission(what == .camera ? .camera : .microphone)
        } catch {
            throw note(GlassesProblem(error))
        }
        let grant: GlassesStatus.Grant = answer == .granted ? .granted : .denied
        if what == .camera { current.camera = grant } else { current.microphone = grant }
        publish()
        return grant
    }

    private static func check(_ permission: Permission, on wearables: any WearablesInterface) async -> GlassesStatus.Grant {
        do throws(PermissionError) {
            return try await wearables.checkPermissionStatus(permission) == .granted ? .granted : .denied
        } catch {
            return .unknown
        }
    }

    // MARK: - The camera link (Wi-Fi Aware)

    /// True when the app is in front and the phone unlocked: the owner can read a code on the screen.
    static func appIsInFront() async -> Bool {
        await MainActor.run { UIApplication.shared.applicationState == .active }
    }

    /// What the kit says about pairing the camera link. The kit's own updates come here; tests call it with
    /// requests of their own, since the simulated glasses never ask.
    func took(_ update: LinkPairingUpdate) async {
        switch update {
        case .asks(let request):
            let action = pairingRules.asked(
                code: request.code, device: request.device, link: config.cameraLink, inFront: await inFront())
            if action == .cancel {
                pairingRequest = nil
                await request.cancel()
            } else {
                pairingRequest = request
            }
        case .finished(let outcome, let device):
            pairingRules.finished(outcome, device: device)
            if !pairingRules.state.busy { pairingRequest = nil }
        }
        pairingChanged()
    }

    /// The owner pressed "Pair" (`pair` true) or "Use the glasses' hotspot" for the code on the screen.
    func answerLinkPairing(pair: Bool) async {
        let action = pairingRules.ownerSaid(pair: pair)
        guard let request = pairingRequest else {
            pairingChanged()
            return
        }
        switch action {
        case .confirm:
            pairingChanged()
            await request.confirm()
        case .cancel:
            pairingRequest = nil
            pairingChanged()
            await request.cancel()
        case .nothing:
            break
        }
    }

    private func pairingChanged() {
        let now = pairingRules.state
        // Answered, turned down, paired or failed: from here the kit goes on, one way or the other.
        if !now.busy, now != current.linkPairing { pairingSettled = .now }
        current.linkPairing = now
        publish()
    }

    /// Whether a stream that began starting at `began` has had its time. It has not while a pairing of the
    /// camera link is on the screen or under way; a pairing that ended gives it its usual time again, counted
    /// from the end.
    static func streamStartIsOver(
        now: ContinuousClock.Instant, began: ContinuousClock.Instant, pairingBusy: Bool,
        pairingSettled: ContinuousClock.Instant?, usualSeconds: Double
    ) -> Bool {
        if pairingBusy { return false }
        var from = began
        if let pairingSettled, pairingSettled > began { from = pairingSettled }
        return from.duration(to: now) >= .milliseconds(Int(max(0, usualSeconds) * 1000))
    }

    private func streamStartIsOver(since began: ContinuousClock.Instant) -> Bool {
        Self.streamStartIsOver(
            now: .now, began: began, pairingBusy: current.linkPairing.busy, pairingSettled: pairingSettled,
            usualSeconds: config.streamStartSeconds)
    }

    // MARK: - The session

    /// Starts a session with the glasses and the camera stream. Returns when the stream is running.
    ///
    /// It opens nothing on the phone. When the app is not registered, no glasses are in reach or the camera
    /// was not allowed, it throws and leaves everything as it was.
    func start(_ options: GlassesSessionOptions = GlassesSessionOptions()) async throws(GlassesProblem) {
        let wearables = try kit()
        switch current.session {
        case .running, .paused: return
        case .starting, .stopping: throw .sessionFailed("a session is already starting or stopping")
        case .off, .lost: break
        }
        guard wearables.registrationState == .registered else { throw note(.notRegistered) }

        _ = await waitUntil(seconds: config.findGlassesSeconds) { await self.reachableGlasses() != nil }
        guard let id = reachableGlasses() else { throw note(.noGlasses) }

        await refreshPermissions()
        if current.camera == .denied { throw note(.cameraNotAllowed) }
        if options.streamAudio, current.microphone == .denied { throw note(.microphoneNotAllowed) }

        stopWaitingForGlasses()
        self.options = options
        stopAsked = false
        current.problem = nil
        do throws(GlassesProblem) {
            try await open(id)
        } catch {
            setSession(.off)
            throw note(error)
        }
    }

    /// Pauses the session, as one tap on the temple does. The glasses stay connected; nothing arrives.
    func pause() {
        guard current.session == .running else { return }
        session?.pause()
    }

    func resume() {
        guard current.session == .paused else { return }
        session?.resume()
    }

    /// Ends the session.
    func stop() async {
        switch current.session {
        case .off, .stopping:
            return
        case .lost:
            stopWaitingForGlasses()
            setSession(.off)
            eventHub.send(.sessionStopped)
            return
        case .starting:
            // `open` is on its way. It looks at this flag and gives up.
            stopAsked = true
            return
        case .running, .paused:
            break
        }
        stopAsked = true
        setSession(.stopping)
        let ending = session
        ending?.stop()
        if let ending { await waitUntil(seconds: 5) { ending.state == .stopped } }
        generation += 1  // what the old session still says no longer counts
        await tearDown()
        setSession(.off)
        eventHub.send(.sessionStopped)
    }

    /// Adds a part that lives on the session. When a session is running it is set up at once.
    func add(_ feature: any GlassesFeature) async {
        guard !features.contains(where: { $0 === feature }) else { return }
        features.append(feature)
        if current.session == .running, let session, kitCamera?.stream.state == .streaming {
            await feature.attach(to: session, reason: .started)
        }
    }

    func remove(_ feature: any GlassesFeature) async {
        features.removeAll { $0 === feature }
        await feature.detach()
    }

    /// Ends the session and stops watching the kit. For tests, which make a new link each time.
    func shutDown() async {
        await stop()
        stopWaitingForGlasses()
        if current.session != .off {
            stopAsked = true
            generation += 1
            session?.stop()
            await tearDown()
            setSession(.off)
        }
        for watcher in watchers { watcher.cancel() }
        watchers = []
        pairingRequest = nil
        for tokens in deviceTokens.values { for token in tokens { await token.cancel() } }
        deviceTokens = [:]
        post.finish()
        eventHub.finish()
        problemHub.finish()
        for watcher in statusWatchers.values { watcher.finish() }
        statusWatchers = [:]
    }

    // MARK: - The full photo

    /// A full-size photo, for small print. The camera stream has to stop for it, and the other features have
    /// to be set up again afterwards, so the guide hears and sees nothing for a few seconds.
    ///
    /// It always brings the stream back, also when the photo failed.
    func fullPhoto(maxSide: Int) async throws(PictureError) -> Data {
        guard current.session == .running, let kitCamera else { throw .cameraOff }
        guard !photoBusy else { throw .failed("another photo is being taken") }
        photoBusy = true
        let mine = generation
        let result = await takePhoto(with: kitCamera, in: mine)
        await bringStreamBack(after: kitCamera, in: mine)
        photoBusy = false
        let file = try result.get()
        camera.noteArrival(of: file, photo: true)
        guard let data = PictureTools.jpeg(from: file, maxSide: maxSide, quality: config.jpegQuality), !data.isEmpty
        else { throw .failed("the photo is not a picture") }
        return data
    }

    private func takePhoto(with kitCamera: Camera, in mine: Int) async -> Result<Data, PictureError> {
        // The stream and the photo share the sensor. The stream has to be fully stopped first.
        let stream = kitCamera.stream
        stream.stop()
        guard await waitUntil(seconds: config.photoStreamStopSeconds, { stream.state == .stopped }) else {
            return .failure(.failed("the camera stream did not stop for the photo"))
        }
        let tokens = ListenerTokenBag()
        let photo = Slot<Data>()
        let failure = Slot<String>()
        let ready = Slot<Bool>()
        // Listen first: the kit does not repeat what it already announced.
        kitCamera.photo.statePublisher.listen { if $0 == .started { ready.put(true) } }.store(in: tokens)
        kitCamera.photo.photoDataPublisher.listen { photo.put($0.imageData) }.store(in: tokens)
        kitCamera.photo.errorPublisher.listen { failure.put($0.description) }.store(in: tokens)

        kitCamera.photo.start()
        await waitUntil(seconds: config.photoStartSeconds) { ready.value == true || failure.value != nil }
        var result: Result<Data, PictureError>
        if let why = failure.value {
            result = .failure(.failed(why))
        } else if ready.value != true {
            result = .failure(.timedOut)
        } else {
            let size: PhotoResolution =
                switch config.photoSize {
                case .small: .small
                case .medium: .medium
                case .large: .large
                case .full: .full
                }
            let quality: PhotoQuality =
                switch config.photoQuality {
                case .low: .low
                case .medium: .medium
                case .high: .high
                }
            kitCamera.photo.capturePhoto(resolution: size, quality: quality)
            await waitUntil(seconds: config.photoCaptureSeconds) { photo.value != nil || failure.value != nil }
            if let data = photo.value, !data.isEmpty {
                result = .success(data)
            } else if let why = failure.value {
                result = .failure(.failed(why))
            } else {
                result = .failure(.timedOut)
            }
        }
        kitCamera.photo.stop()
        await tokens.cancelAll()
        if mine != generation { result = .failure(.cameraOff) }
        return result
    }

    private func bringStreamBack(after kitCamera: Camera, in mine: Int) async {
        guard mine == generation, let session, session.state == .started else { return }
        if await restartStream(kitCamera, in: mine) {
            await attachFeatures(to: session, reason: .afterPhoto)
        } else if mine == generation {
            note(.cameraFailed("the camera stream did not come back after the photo"))
        }
    }

    // MARK: - Opening a session

    private func kit() throws(GlassesProblem) -> any WearablesInterface {
        watch()
        if let wearables { return wearables }
        switch GlassesKit.state {
        case .failed(let why): throw .kitFailed(why)
        default: throw .kitFailed("the kit was not started")
        }
    }

    /// Creates a session on these glasses, starts it, starts the camera stream and sets up the features.
    /// Throws when any of it fails, with the session taken down again.
    private func open(_ id: DeviceIdentifier) async throws(GlassesProblem) {
        guard let wearables else { throw .kitFailed("the kit was not started") }
        generation += 1
        let mine = generation
        setSession(.starting)
        sawHingesClosed = false
        openFailure = nil
        deviceID = id
        refreshGlasses()

        // 1. The session. Glasses that are listed and connected are not always usable at once: the kit then
        //    says "no eligible device". That is "not yet", so try again for a while.
        let deadline = ContinuousClock.now + .milliseconds(Int(config.sessionStartSeconds * 1000))
        var opened: DeviceSession?
        while opened == nil {
            var refusal: DeviceSessionError?
            do throws(DeviceSessionError) {
                let made = try wearables.createSession(deviceSelector: SpecificDeviceSelector(device: id))
                let tokens = ListenerTokenBag()
                // Listen before starting: the kit does not repeat what it already announced.
                made.statePublisher.listen { [post] in post.yield(.session(mine, $0)) }.store(in: tokens)
                made.errorPublisher.listen { [post] in post.yield(.sessionError(mine, $0)) }.store(in: tokens)
                do throws(DeviceSessionError) {
                    try made.start()
                    session = made
                    sessionTokens = tokens
                    opened = made
                } catch {
                    made.stop()
                    await tokens.cancelAll()
                    refusal = error
                }
            } catch {
                refusal = error
            }
            if let refusal {
                guard refusal == .noEligibleDevice, ContinuousClock.now < deadline, mine == generation, !stopAsked else {
                    throw await giveUp(mine, GlassesProblem(refusal))
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        guard let session = opened else { throw await giveUp(mine, .sessionFailed("no session")) }

        await waitUntil(seconds: config.sessionStartSeconds) {
            session.state == .started || session.state == .stopped
        }
        guard session.state == .started, mine == generation, !stopAsked else {
            throw await giveUp(mine, openFailure ?? .sessionFailed("the glasses did not start the session"))
        }

        // 2. The camera stream. It is the one part that waits for the glasses to be really there.
        try await openCamera(on: session, in: mine)

        // 3. Only now the beta features. Added earlier, they fail and stay failed.
        guard mine == generation, !stopAsked, session.state == .started else {
            throw await giveUp(mine, openFailure ?? .sessionFailed("the session ended while it was starting"))
        }
        await attachFeatures(to: session, reason: .started)
        guard mine == generation, !stopAsked, session.state == .started || session.state == .paused else {
            throw await giveUp(mine, openFailure ?? .sessionFailed("the session ended while it was starting"))
        }
        lostSince = nil
        setSession(.running)
        eventHub.send(.sessionStarted)
        if session.state == .paused { post.yield(.session(mine, .paused)) }
    }

    private func openCamera(on session: DeviceSession, in mine: Int) async throws(GlassesProblem) {
        var wantSound = options.streamAudio
        if wantSound, glassesAreSimulated {
            // Simulated glasses have no sound to send, and a stream that asks them for it never starts.
            wantSound = false
            note(.streamAudioUnavailable("simulated glasses cannot send sound"))
        }
        let resolution: StreamingResolution =
            switch config.resolution {
            case .low: .low
            case .medium: .medium
            case .high: .high
            }
        let rate: AudioSampleRate =
            switch config.nearestAudioSampleRate {
            case 44100: .rate44100
            case 48000: .rate48000
            default: .rate16000
            }
        // Compressed video (HEVC) is the only kind the kit keeps sending while the app is in the background.
        let stream = StreamConfiguration(
            videoCodec: .hvc1, audioCodec: wantSound ? .pcm(sampleRate: rate, numberOfChannels: 1) : nil,
            resolution: resolution, frameRate: UInt(config.nearestFrameRate))

        let made: Camera?
        do throws(DeviceSessionError) {
            made = try session.addCamera(config: stream)
        } catch {
            throw await giveUp(mine, .cameraFailed(error.description))
        }
        guard let made else { throw await giveUp(mine, .cameraFailed("the session gave no camera")) }
        kitCamera = made
        // Listen before starting.
        camera.attach(made, decode: options.decodeFrames)
        if wantSound { audio.attach(made.stream) }
        if let tokens = sessionTokens {
            made.stream.statePublisher.listen { [post] in post.yield(.stream(mine, $0)) }.store(in: tokens)
            made.stream.errorPublisher.listen { [post] in post.yield(.streamError(mine, $0)) }.store(in: tokens)
        }
        current.streamAudio = wantSound
        made.stream.start()
        // The first stream with a pair of glasses may bring a request to pair the camera link. While the owner
        // answers it on the phone, the stream waits.
        let began = ContinuousClock.now
        await waitUntil(seconds: config.streamStartSeconds + max(0, config.linkPairingSeconds)) {
            if made.stream.state == .streaming || session.state == .stopped { return true }
            if await self.openFailure != nil { return true }
            return await self.streamStartIsOver(since: began)
        }
        guard made.stream.state == .streaming, mine == generation else {
            throw await giveUp(mine, openFailure ?? .cameraFailed("the camera stream did not start"))
        }
        current.stream = .streaming
        publish()
    }

    /// Takes down what `open` had built so far, and hands back the reason to throw.
    private func giveUp(_ mine: Int, _ problem: GlassesProblem) async -> GlassesProblem {
        guard mine == generation else { return problem }
        generation += 1
        session?.stop()
        await tearDown()
        return problem
    }

    private func attachFeatures(to session: DeviceSession, reason: AttachReason) async {
        if config.useInputs {
            if inputs == nil {
                inputs = GlassesInputs(
                    config: config, emit: { [eventHub] in eventHub.send($0) },
                    onActive: { [weak self] active in Task { await self?.inputsBecame(active: active) } })
            }
            await inputs?.attach(to: session, reason: reason)
        }
        for feature in features { await feature.attach(to: session, reason: reason) }
    }

    private func inputsBecame(active: Bool) {
        // Word of this arrives a moment late. "On" for a session that is gone by now means nothing.
        guard current.inputsActive != active, !active || session != nil else { return }
        current.inputsActive = active
        publish()
    }

    private func tearDown() async {
        for feature in features { await feature.detach() }
        await inputs?.detach()
        await camera.detach()
        await audio.detach()
        kitCamera = nil
        await sessionTokens?.cancelAll()
        sessionTokens = nil
        session = nil
        current.stream = .off
        current.inputsActive = false
        current.streamAudio = false
        publish()
    }

    // MARK: - What the kit reports

    /// Starts watching the kit: registration, the glasses in reach, and everything a session announces.
    /// Everything arrives through one queue, so that it is handled in the order it happened.
    private func watch() {
        guard !watching else { return }
        switch GlassesKit.state {
        case .notConfigured:
            current.kit = .notConfigured
            return  // look again at the next call
        case .failed(let why):
            current.kit = .failed(why)
            watching = true
            publish()
            return
        case .ready:
            break
        }
        guard let wearables = GlassesKit.wearables else { return }
        watching = true
        self.wearables = wearables
        current.kit = .ready
        current.registration = GlassesStatus.Registration(wearables.registrationState)
        watchers.append(
            Task { [post] in
                for await state in wearables.registrationStateStream() { post.yield(.registration(state)) }
            })
        watchers.append(
            Task { [post] in
                for await list in wearables.devicesStream() { post.yield(.devices(list)) }
            })
        watchers.append(
            Task { [post] in
                for await state in wearables.wiFiAwarePairingUpdates {
                    if let update = LinkPairingUpdate(state) { post.yield(.linkPairing(update)) }
                }
            })
        watchers.append(
            Task { [weak self, inbox] in
                for await signal in inbox { await self?.handle(signal) }
            })
        devicesChanged(wearables.devices)
        publish()
    }

    private func handle(_ signal: Signal) async {
        switch signal {
        case .registration(let state):
            current.registration = GlassesStatus.Registration(state)
            publish()
        case .devices(let list):
            devicesChanged(list)
        case .deviceChanged:
            refreshGlasses()
        case .session(let from, let state):
            guard from == generation else { return }
            switch state {
            case .paused:
                guard current.session == .running else { return }
                setSession(.paused)
                eventHub.send(.sessionPaused)
            case .started:
                guard current.session == .paused else { return }
                await resumed(in: from)
            case .stopped:
                await ended(in: from)
            case .idle, .starting, .stopping:
                break
            }
        case .sessionError(let from, let error):
            guard from == generation else { return }
            let problem = GlassesProblem(error)
            if current.session == .starting { openFailure = problem }
            if case .unexpectedError = error {
                // The glasses say this with every session they end. It is a problem only when the session
                // goes on afterwards.
                Task { [weak self, wait = config.stopReasonSeconds] in
                    try? await Task.sleep(for: .milliseconds(Int(wait * 1000) + 200))
                    await self?.noteIfStillUp(problem, in: from)
                }
            } else {
                note(problem)
            }
        case .stream(let from, let state):
            guard from == generation else { return }
            current.stream = GlassesStatus.Camera(state)
            publish()
            if state == .stopped { await streamStopped(in: from) }
        case .linkPairing(let update):
            await took(update)
        case .streamError(let from, let error):
            guard from == generation else { return }
            if error == .hingesClosed { sawHingesClosed = true }
            if error == .photoCaptureFailed { return }  // a still failed; the camera tells the one who asked
            let problem = GlassesProblem(error)
            if current.session == .starting { openFailure = problem }
            note(problem)
        }
    }

    private func noteIfStillUp(_ problem: GlassesProblem, in mine: Int) {
        guard mine == generation, current.session == .running || current.session == .paused else { return }
        note(problem)
    }

    private func resumed(in mine: Int) async {
        guard let session, let kitCamera else { return }
        // The stream comes back by itself, or has to be started again.
        var streaming = await waitUntil(seconds: 3) { kitCamera.stream.state == .streaming || session.state != .started }
        streaming = streaming && kitCamera.stream.state == .streaming
        if !streaming, mine == generation, session.state == .started {
            streaming = await restartStream(kitCamera, in: mine)
        }
        guard mine == generation, current.session == .paused, session.state == .started else { return }
        // The beta features do not come back after a pause. Set them up again.
        if streaming {
            await attachFeatures(to: session, reason: .resumed)
        } else {
            note(.cameraFailed("the camera stream did not come back after the pause"))
        }
        guard mine == generation, current.session == .paused else { return }
        setSession(.running)
        eventHub.send(.sessionResumed)
    }

    /// The glasses ended the session, and do not say why.
    private func ended(in mine: Int) async {
        guard mine == generation else { return }
        switch current.session {
        case .running, .paused: break
        case .off, .lost, .starting, .stopping: return  // `open` and `stop` see it for themselves
        }
        generation += 1
        let id = deviceID
        await tearDown()
        // Give the glasses a moment to say that they were folded or went out of reach.
        await waitUntil(seconds: config.stopReasonSeconds) { await self.looksGone(id) }
        guard current.session == .running || current.session == .paused else { return }
        let state = id.flatMap { wearables?.deviceForIdentifier($0) }
        if sawHingesClosed || state?.hingeState == .closed {
            setSession(.off)
            note(.folded)
            eventHub.send(.sessionStopped)
        } else if state?.linkState == .connected {
            // Still in reach: the wearer ended it with tap and hold, or another app took the glasses.
            setSession(.off)
            eventHub.send(.sessionStopped)
        } else {
            lostSince = ContinuousClock.now
            setSession(.lost)
            eventHub.send(.connectionLost)
            waitForGlasses()
        }
    }

    private func looksGone(_ id: DeviceIdentifier?) -> Bool {
        guard let id, let device = wearables?.deviceForIdentifier(id) else { return true }
        return sawHingesClosed || device.hingeState == .closed || device.linkState != .connected
    }

    /// The stream stopped while the session goes on. Start it again.
    private func streamStopped(in mine: Int) async {
        guard current.session == .running, !photoBusy, !recovering, !stopAsked, let session, let kitCamera,
            session.state == .started, kitCamera.stream.state == .stopped
        else { return }
        recovering = true
        // A session that is about to end stops its stream first. Wait and see.
        try? await Task.sleep(for: .milliseconds(300))
        if mine == generation, current.session == .running, !photoBusy, session.state == .started,
            kitCamera.stream.state == .stopped
        {
            if await restartStream(kitCamera, in: mine) {
                await attachFeatures(to: session, reason: .resumed)
            } else if mine == generation {
                note(.cameraFailed("the camera stream stopped and did not start again"))
            }
        }
        recovering = false
    }

    /// Starts the stream again: on the same camera when it is still good, on a new one when it is not.
    private func restartStream(_ old: Camera, in mine: Int) async -> Bool {
        var kitCamera = old
        for attempt in 0..<3 {
            guard mine == generation, let session, session.state == .started else { return false }
            if kitCamera.state != .started || attempt == 2 {
                // A stopped camera cannot be used again.
                await camera.detach()
                await audio.detach()
                kitCamera.stop()
                guard let fresh = try? session.addCamera(config: kitCamera.stream.streamConfiguration) else { continue }
                self.kitCamera = fresh
                kitCamera = fresh
                camera.attach(fresh, decode: options.decodeFrames)
                if current.streamAudio { audio.attach(fresh.stream) }
                if let tokens = sessionTokens {
                    fresh.stream.statePublisher.listen { [post] in post.yield(.stream(mine, $0)) }.store(in: tokens)
                    fresh.stream.errorPublisher.listen { [post] in post.yield(.streamError(mine, $0)) }.store(in: tokens)
                }
            }
            let stream = kitCamera.stream
            if stream.state != .streaming { stream.start() }
            await waitUntil(seconds: 5) { stream.state == .streaming || session.state != .started }
            if stream.state == .streaming { return true }
        }
        return false
    }

    // MARK: - Waiting for glasses that dropped out of reach

    private func waitForGlasses() {
        reconnecting?.cancel()
        reconnecting = Task { [weak self, every = config.reconnectEverySeconds] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(Int(every * 1000)))
                guard !Task.isCancelled, let self, await self.tryToComeBack() else { return }
            }
        }
    }

    private func stopWaitingForGlasses() {
        reconnecting?.cancel()
        reconnecting = nil
        lostSince = nil
    }

    /// One try. Returns false when there is nothing more to try.
    private func tryToComeBack() async -> Bool {
        guard current.session == .lost else { return false }
        if let lostSince, lostSince.duration(to: .now) > .milliseconds(Int(config.reconnectGiveUpSeconds * 1000)) {
            self.lostSince = nil
            setSession(.off)
            eventHub.send(.sessionStopped)
            return false
        }
        guard let id = usableGlasses() else { return true }
        let since = lostSince
        do throws(GlassesProblem) {
            try await open(id)
            return false
        } catch {
            guard !stopAsked else {
                setSession(.off)
                eventHub.send(.sessionStopped)
                return false
            }
            lostSince = since
            setSession(.lost)
            return true
        }
    }

    // MARK: - The glasses in reach

    private func devicesChanged(_ list: [DeviceIdentifier]) {
        guard let wearables else { return }
        for (id, tokens) in deviceTokens where !list.contains(id) {
            deviceTokens[id] = nil
            Task { for token in tokens { await token.cancel() } }
        }
        for id in list where deviceTokens[id] == nil {
            guard let device = wearables.deviceForIdentifier(id) else { continue }
            deviceTokens[id] = [
                device.addDeviceStateListener { [post] _ in post.yield(.deviceChanged(id)) },
                device.addLinkStateListener { [post] _ in post.yield(.deviceChanged(id)) },
                device.addCompatibilityListener { [post] _ in post.yield(.deviceChanged(id)) },
            ]
        }
        refreshGlasses()
    }

    /// The glasses the app would use: the ones in a session, else the best of those listed.
    private func preferred() -> Device? {
        guard let wearables else { return nil }
        if current.session != .off, let deviceID, let device = wearables.deviceForIdentifier(deviceID) { return device }
        func rank(_ device: Device) -> Int {
            guard device.linkState == .connected else { return 0 }
            return device.compatibility() == .compatible ? 2 : 1
        }
        return wearables.devices.compactMap { wearables.deviceForIdentifier($0) }.max { rank($0) < rank($1) }
    }

    /// Glasses that are connected, whether or not they are known to be usable yet.
    private func reachableGlasses() -> DeviceIdentifier? {
        guard let device = preferred(), device.linkState == .connected else { return nil }
        return device.identifier
    }

    /// Glasses that are connected and known to work with this version of the kit.
    private func usableGlasses() -> DeviceIdentifier? {
        guard let device = preferred(), device.linkState == .connected, device.compatibility() == .compatible
        else { return nil }
        return device.identifier
    }

    private func refreshGlasses() {
        if let device = preferred() {
            let compatibility = device.compatibility()
            let connected = device.linkState == .connected
            current.glasses = GlassesStatus.Glasses(
                id: device.identifier, name: device.nameOrId(), connected: connected,
                ready: connected && compatibility == .compatible,
                needsUpdate: compatibility == .deviceUpdateRequired,
                worn: device.donState == .unknown ? nil : device.donState == .donned,
                folded: device.hingeState == .unknown ? nil : device.hingeState == .closed,
                battery: device.batteryLevel, heat: GlassesStatus.Heat(device.thermalLevel))
        } else {
            current.glasses = nil
        }
        publish()
    }

    private var glassesAreSimulated: Bool {
        #if DEBUG
            return SimulatedGlasses.isOn
        #else
            return false
        #endif
    }

    // MARK: - Small things

    private func setSession(_ state: GlassesStatus.Session) {
        current.session = state
        publish()
    }

    @discardableResult
    private func note(_ problem: GlassesProblem) -> GlassesProblem {
        current.problem = problem
        publish()
        problemHub.send(problem)
        return problem
    }

    private func publish() {
        guard current != published else { return }
        published = current
        for watcher in statusWatchers.values { watcher.yield(current) }
    }
}
