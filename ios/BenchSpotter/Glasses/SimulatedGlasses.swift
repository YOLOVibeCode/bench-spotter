#if DEBUG
    import Foundation
    import MWDATCore
    import MWDATMockDevice
    import SpotterCore

    /// Simulated glasses, for debug builds: Meta's Mock Device Kit behind names that say what the wearer does.
    ///
    /// With these the whole app runs with no glasses: in the simulator from a video file, or on a real phone
    /// from the phone's own camera. The tests drive them too.
    ///
    ///     SimulatedGlasses.turnOn()
    ///     let glasses = try await SimulatedGlasses.pair()
    ///     glasses.useBundledPictures()
    ///     try await link.start()
    ///     glasses.say("Okay Spotter, what is this connector for?")
    ///
    /// What they do not show: the size and rate of the real stream, picture quality, sound, heat, the battery,
    /// a locked phone. They keep speech and taps alive across a pause, where real glasses are known not to.
    /// A green run here says that the wiring is right, and nothing about the experience.
    final class SimulatedGlasses: Sendable {

        /// Where the simulated camera stream gets its picture.
        enum Feed: Sendable {
            /// An HEVC video file. It is played in a loop at its own size and rate.
            case video(URL)
            /// This phone's own camera. Not in the simulator, which has none.
            case phoneCamera(front: Bool)
        }

        /// The pictures made by `ios/scripts/make-fixtures.swift`. They are in debug builds of the app only.
        enum Bundled {
            static var feed: URL? { Bundle.main.url(forResource: "bench-feed", withExtension: "mov") }
            static var still: URL? { Bundle.main.url(forResource: "bench-still", withExtension: "jpg") }
            static var photo: URL? { Bundle.main.url(forResource: "bench-photo", withExtension: "jpg") }
        }

        // MARK: The kit of simulated glasses

        static var isOn: Bool { MockDeviceKit.shared.isEnabled }

        /// Switches the simulated glasses on. From then on the kit sees them and no real ones.
        ///
        /// - Parameters:
        ///   - registered: false leaves the app unregistered, to try the setup screens.
        ///   - allowed: false starts with the camera and the microphone not allowed.
        static func turnOn(registered: Bool = true, allowed: Bool = true) {
            // The kit has to be started first, and exactly once.
            guard GlassesKit.configure() == .ready else { return }
            MockDeviceKit.shared.enable(config: MockDeviceKitConfig(initiallyRegistered: registered, initialPermissionsGranted: allowed))
        }

        /// Switches them off and removes every pair.
        static func turnOff() async {
            await MockDeviceKit.shared.disable()
        }

        /// What the glasses say when asked whether the camera or the microphone is allowed.
        static func allow(_ what: GlassesLink.Grantable, _ allowed: Bool) {
            MockDeviceKit.shared.permissions.set(what == .camera ? .camera : .microphone, allowed ? .granted : .denied)
        }

        /// What the wearer will answer when the app asks to allow the camera or the microphone.
        static func answerRequests(for what: GlassesLink.Grantable, allowing allowed: Bool) {
            MockDeviceKit.shared.permissions.setRequestResult(
                what == .camera ? .camera : .microphone, result: allowed ? .granted : .denied)
        }

        /// A local web server through which a script outside the app can drive the simulated glasses. Returns
        /// its port, which is also written to `tmp/mwdat_test_server_port.txt` in the app's own folder.
        static func startTestServer() async throws -> UInt16 {
            if !isOn { turnOn() }
            return try await MockDeviceKit.shared.startTestServer(portFilePath: nil)
        }

        /// A new pair: switched on, unfolded and worn. Returns when the kit can use it.
        ///
        /// - Parameter usable: false returns at once, without waiting. An app that is not registered yet
        ///   is not shown any glasses, so there is nothing to wait for.
        static func pair(waitingUntilUsable usable: Bool = true) async throws(GlassesProblem) -> SimulatedGlasses {
            if !isOn { turnOn() }
            guard isOn, let wearables = GlassesKit.wearables else { throw .kitFailed("the simulated glasses could not be switched on") }
            for _ in 0..<3 {
                let made: any MockGlasses
                do throws(MockDeviceKitError) {
                    made = try MockDeviceKit.shared.pairGlasses(model: .rayBanMeta)
                } catch {
                    throw .kitFailed(error.description)
                }
                made.powerOn()
                made.unfold()
                made.don()
                guard usable else { return SimulatedGlasses(made) }
                let id = made.deviceIdentifier
                let usable = await waitUntil(seconds: 3) {
                    guard let device = wearables.deviceForIdentifier(id) else { return false }
                    return device.linkState == .connected && device.compatibility() == .compatible
                }
                if usable { return SimulatedGlasses(made) }
                // Seen now and then: the pair is listed and connected and never becomes usable. Pairing
                // again cures it.
                await MockDeviceKit.shared.unpairDevice(made)
            }
            throw .glassesNotReady
        }

        // MARK: One pair

        private let glasses: any MockGlasses

        private init(_ glasses: any MockGlasses) {
            self.glasses = glasses
        }

        var id: String { glasses.deviceIdentifier }

        func remove() async {
            await MockDeviceKit.shared.unpairDevice(glasses)
        }

        // MARK: The camera

        func setFeed(_ feed: Feed) {
            switch feed {
            case .video(let file): glasses.services.camera.setCameraFeed(fileURL: file)
            case .phoneCamera(let front): glasses.services.camera.setCameraFeed(cameraFacing: front ? .front : .back)
            }
        }

        /// The picture a still from the running stream gives. JPEG or PNG.
        func setStill(_ file: URL) {
            glasses.services.camera.setCapturedImage(fileURL: file)
        }

        /// The picture the full photo gives. JPEG or HEIC.
        func setPhoto(_ file: URL) {
            glasses.services.cameraCapture.setCapturedPhoto(fileURL: file)
        }

        /// The next full photo fails.
        func failNextPhoto() {
            glasses.services.cameraCapture.simulateCaptureFailure()
        }

        /// A poor camera link: each frame is dropped with this chance (0 to 1) and held back by up to this many
        /// milliseconds. Zero for both is a perfect link again.
        func setLossyLink(dropping chance: Double, delayUpToMilliseconds delay: Int) throws {
            try glasses.services.camera.setFrameDropProbability(chance)
            try glasses.services.camera.setFrameJitter(maxDelayMs: delay)
        }

        /// Uses the pictures that come with a debug build. Returns false when they are not in the app.
        @discardableResult
        func useBundledPictures() -> Bool {
            guard let feed = Bundled.feed, let still = Bundled.still, let photo = Bundled.photo else { return false }
            setFeed(.video(feed))
            setStill(still)
            setPhoto(photo)
            return true
        }

        // MARK: Speech

        /// The glasses' recogniser "hears" this. It arrives only while the app is listening.
        /// A confidence of -1 means "not given", as on real glasses.
        func say(_ text: String, final: Bool = true, confidence: Float = -1) {
            glasses.services.speech.simulateTranscription(text: text, isFinal: final, confidence: confidence)
        }

        /// True while the app has the recogniser listening.
        var isListening: Bool { glasses.services.speech.isListening }

        /// The recogniser goes quiet without saying so: the app still believes it is listening, and nothing
        /// that is said arrives. This is the nearest the simulated glasses come to the real ones' habit of
        /// going quiet after about a minute.
        func recogniserGoesQuiet() {
            glasses.services.speech.simulateCompletion()
        }

        /// Words come from this device's own microphone and recogniser (true), or from `say` (false).
        /// Set it only while the app is not listening. It needs the microphone and speech permissions.
        func hearThroughThisDevice(_ on: Bool) {
            glasses.services.speech.setTranscriptionSource(on ? .liveDeviceAsr : .injected)
        }

        // MARK: Hands

        /// A double tap on the temple.
        func doubleTap() {
            glasses.services.input.select()
        }

        func pressCaptureButton(_ press: CapturePress) {
            switch press {
            case .short: glasses.services.input.capture(pressType: .shortPress)
            case .hold: glasses.services.input.capture(pressType: .hold)
            case .double: glasses.services.input.capture(pressType: .doublePress)
            }
        }

        /// One tap on the temple: pauses a running session, resumes a paused one.
        func tapTemple() {
            glasses.services.captouch.tap()
        }

        /// Tap and hold: ends the session.
        func tapAndHoldTemple() {
            glasses.services.captouch.tapAndHold()
        }

        // MARK: The glasses themselves

        /// Folding ends the session. Unfolding does not bring it back.
        func fold() { glasses.fold() }
        func unfold() { glasses.unfold() }
        func takeOff() { glasses.doff() }
        func putOn() { glasses.don() }
        func switchOff() { glasses.powerOff() }

        /// Switches them on again, unfolded and worn.
        func switchOn() {
            glasses.powerOn()
            glasses.unfold()
            glasses.don()
        }

        func setHeat(_ heat: GlassesStatus.Heat) {
            switch heat {
            case .unknown: glasses.setThermalLevel(.unknown)
            case .fine: glasses.setThermalLevel(.none)
            case .warm: glasses.setThermalLevel(.moderate)
            case .hot: glasses.setThermalLevel(.severe)
            case .tooHot: glasses.setThermalLevel(.critical)
            }
        }

        /// Per cent, or `nil` for "the glasses do not say".
        func setBattery(_ level: Int?) {
            glasses.setBatteryLevel(level)
        }

        // MARK: Starting by voice

        /// True when the app is listening for "Hey Meta, start ...".
        var hearsVoiceStart: Bool { glasses.services.voiceInvocation.hasConnectedApps }

        /// "Hey Meta, start Bench Spotter." Returns false when the app was not listening for it.
        @discardableResult
        func sayHeyMetaStart() -> Bool {
            glasses.services.voiceInvocation.simulateLaunchAppAction() != nil
        }
    }
#endif
