import SpotterCore
import XCTest

@testable import BenchSpotter

/// What a session is built from, for each of the three hearing set-ups and the two picture ways; and the
/// gate that turns every reason to wait into what the loop is told. No session is started here.
@MainActor
final class PlanTests: XCTestCase {

    private func settings(_ hearing: Hearing, _ way: PictureWay, _ edit: (inout AllSettings) -> Void = { _ in }) -> AllSettings {
        var all = AllSettings()
        all.spotter.hearing = hearing
        all.spotter.pictureWay = way
        edit(&all)
        return all
    }

    func testEachHearingSetUpAndPictureWayGetsItsOwnPieces() {
        for way in PictureWay.allCases {
            // "glasses": sound out only, the glasses' own recogniser, no sound asked of the stream.
            var plan = SessionPlan(settings(.glasses, way))
            XCTAssertEqual(plan.audioMode, .playback)
            XCTAssertEqual(plan.recognisers, [.glasses])
            XCTAssertNil(plan.feed)
            XCTAssertFalse(plan.glasses.streamAudio)
            XCTAssertFalse(plan.needsForeground)
            XCTAssertFalse(plan.needsBluetoothMicrophone)
            XCTAssertEqual(plan.steps, [.sound, .brainWarmUp, .glasses, .loop])

            // "stream": sound out only, the iPhone's recogniser, fed from the sound on the camera stream.
            plan = SessionPlan(settings(.stream, way))
            XCTAssertEqual(plan.audioMode, .playback)
            XCTAssertEqual(plan.recognisers, [.speech, .dictation, .legacy], "the new recogniser first, the older one last")
            XCTAssertEqual(plan.feed, .stream)
            XCTAssertTrue(plan.glasses.streamAudio)
            XCTAssertFalse(plan.needsForeground, "a session can start with the phone locked")
            XCTAssertEqual(plan.steps, [.sound, .brainWarmUp, .glasses, .loop])

            // "headset": the Bluetooth voice route, settled before the camera; the iPhone's recogniser, fed
            // from the microphone; only with the app on screen.
            plan = SessionPlan(settings(.headset, way))
            XCTAssertEqual(plan.audioMode, .headset)
            XCTAssertEqual(plan.recognisers, [.speech, .dictation, .legacy])
            XCTAssertEqual(plan.feed, .microphone)
            XCTAssertFalse(plan.glasses.streamAudio)
            XCTAssertTrue(plan.needsForeground)
            XCTAssertTrue(plan.needsBluetoothMicrophone)
            XCTAssertEqual(plan.steps, [.microphonePermission, .sound, .voiceRoute, .brainWarmUp, .glasses, .loop])

            // The picture way decides whether the stream's frames are decoded.
            for hearing in Hearing.allCases {
                let plan = SessionPlan(settings(hearing, way))
                XCTAssertEqual(plan.glasses.decodeFrames, way == .frame, "\(hearing) \(way)")
                XCTAssertEqual(plan.pictureWay, way)
                XCTAssertEqual(plan.hearing, hearing)
                XCTAssertEqual(plan.glasses, GlassesSessionOptions(settings: settings(hearing, way).spotter))
            }
        }
    }

    func testTheSettingsReachThePlan() {
        // A named recogniser is the only one tried.
        XCTAssertEqual(SessionPlan(settings(.stream, .frame) { $0.voice.recogniser = .dictation }).recognisers, [.dictation])
        XCTAssertEqual(SessionPlan(settings(.headset, .frame) { $0.voice.recogniser = .legacy }).recognisers, [.legacy])
        XCTAssertEqual(SessionPlan(settings(.headset, .frame) { $0.voice.recogniser = .speech }).recognisers, [.speech])
        // The glasses' own recogniser does not care which iPhone recogniser is chosen.
        XCTAssertEqual(SessionPlan(settings(.glasses, .frame) { $0.voice.recogniser = .legacy }).recognisers, [.glasses])

        // "Keep the app awake with silence" is for the set-ups with no open microphone.
        let awake: (inout AllSettings) -> Void = { $0.voice.silenceKeepsAwake = true }
        XCTAssertTrue(SessionPlan(settings(.glasses, .frame, awake)).audioOptions.silenceKeepsAwake)
        XCTAssertTrue(SessionPlan(settings(.stream, .frame, awake)).audioOptions.silenceKeepsAwake)
        XCTAssertFalse(SessionPlan(settings(.headset, .frame, awake)).audioOptions.silenceKeepsAwake, "the microphone does it there")

        // The phone's own microphone will do when the owner says so: no wait for a Bluetooth route.
        let plan = SessionPlan(settings(.headset, .frame) { $0.voice.headsetNeedsBluetooth = false })
        XCTAssertFalse(plan.needsBluetoothMicrophone)
        XCTAssertEqual(plan.steps, [.microphonePermission, .sound, .brainWarmUp, .glasses, .loop])

        let options = SessionPlan(settings(.glasses, .frame) {
            $0.voice.mixWithOtherSound = true
            $0.voice.soundOnlyOnGlasses = true
            $0.voice.toneVolume = 0.2
        }).audioOptions
        XCTAssertTrue(options.mixWithOtherSound)
        XCTAssertTrue(options.soundOnlyOnGlasses)
        XCTAssertEqual(options.toneVolume, 0.2)
    }

    func testThePlanBuildsTheRecognisersItNames() async {
        let link = GlassesLink()
        let microphone = AudioFeed(name: "microphone", buffers: { AsyncStream { $0.finish() } }, levels: { AsyncStream { $0.finish() } })
        for hearing in Hearing.allCases {
            let all = settings(hearing, .frame)
            let plan = SessionPlan(all)
            let source = plan.makeHearing(settings: all, link: link, microphone: microphone)
            let first = try? XCTUnwrap(source as? FirstThatStarts, "\(hearing)")
            XCTAssertEqual(first?.names, plan.recognisers.map(\.rawValue), "\(hearing)")
        }
        await link.shutDown()
    }

    // MARK: - The gate

    func testTheLoopHearsOneGoingAwayAndOneComingBack() async {
        let gate = SessionGate()
        let events = Log(gate.events())
        let reasons = Log(gate.reasonChanges())

        // A tap on the temple, and a second one.
        gate.take(.sessionPaused)
        gate.take(.sessionResumed)
        await events.expect([.sessionPaused, .sessionResumed])

        // The network goes while the glasses are paused: that is a lost connection now, said once.
        _ = events.take()
        gate.take(.sessionPaused)
        gate.set(.noNetwork, true)
        gate.take(.sessionResumed)
        XCTAssertEqual(gate.reasons, [.noNetwork])
        await events.expect([.sessionPaused, .connectionLost], "resuming the glasses is not enough while the network is gone")
        gate.set(.noNetwork, false)
        await events.expect([.sessionPaused, .connectionLost, .sessionResumed])

        // Two losses at once: one tone for going away, one for coming back, when both are over.
        _ = events.take()
        gate.take(.connectionLost)
        gate.set(.noNetwork, true)
        gate.set(.soundTaken, true)
        gate.take(.sessionStarted)
        gate.set(.soundTaken, false)
        XCTAssertEqual(gate.reasons, [.noNetwork])
        await events.expect([.connectionLost])
        gate.set(.noNetwork, false)
        await events.expect([.connectionLost, .sessionResumed])
        XCTAssertTrue(gate.reasons.isEmpty)

        // The same thing said twice changes nothing.
        _ = events.take()
        gate.set(.soundTaken, true)
        gate.set(.soundTaken, true)
        gate.set(.soundTaken, false)
        gate.set(.soundTaken, false)
        await events.expect([.sessionPaused, .sessionResumed])

        // Taps go straight through; a start by voice does not, since a session is running.
        _ = events.take()
        gate.take(.doubleTap)
        gate.take(.captureButton(.short))
        gate.take(.voiceStart)
        gate.take(.sessionStarted)
        await events.expect([.doubleTap, .captureButton(.short)])

        // The end goes through once, and ends the stream.
        _ = events.take()
        gate.take(.sessionStopped)
        gate.take(.sessionStopped)
        gate.take(.doubleTap)
        await events.expect([.sessionStopped])
        await reasons.wait { $0.last == [] }
        XCTAssertTrue(reasons.all.contains([.glassesLost, .noNetwork, .soundTaken]))
        events.stop()
        reasons.stop()
        gate.close()
    }

    func testAReaderThatComesLateIsToldWhatTheStateAlreadyIs() async {
        // The loop starts reading only when the brain is ready. What happened before must not be lost.
        let gate = SessionGate()
        gate.take(.connectionLost)
        let late = Log(gate.events())
        await late.expect([.connectionLost])
        gate.take(.sessionStarted)
        await late.expect([.connectionLost, .sessionResumed])
        late.stop()

        let paused = SessionGate()
        paused.set(.soundTaken, true)
        let reader = Log(paused.events())
        await reader.expect([.sessionPaused])
        reader.stop()

        let ended = SessionGate()
        ended.take(.sessionStopped)
        let last = Log(ended.events())
        await last.expect([.sessionStopped])
        last.stop()
    }

    func testTheReasonsHaveWordsForTheScreen() {
        for reason in SessionGate.Reason.allCases {
            XCTAssertFalse(reason.words.isEmpty)
        }
        XCTAssertTrue(SessionGate.Reason.glassesLost.isLoss)
        XCTAssertTrue(SessionGate.Reason.noNetwork.isLoss)
        XCTAssertTrue(SessionGate.Reason.headsetGone.isLoss)
        XCTAssertFalse(SessionGate.Reason.glassesPaused.isLoss)
        XCTAssertFalse(SessionGate.Reason.soundTaken.isLoss)
    }
}
