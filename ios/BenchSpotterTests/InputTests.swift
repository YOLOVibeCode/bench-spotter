import SpotterCore
import XCTest

@testable import BenchSpotter

/// The double tap, the capture button, and "Hey Meta, start ...".
final class InputTests: GlassesTestCase {

    private func started() async throws {
        try await link.start()
        await status("the taps and the button are on") { $0.inputsActive }
        _ = events.take()
    }

    func testADoubleTapReachesTheLoop() async throws {
        try await started()
        glasses.doubleTap()
        let arrived = await events.waitFor(.doubleTap)
        XCTAssertTrue(arrived, "events: \(events.all)")
        await events.expect([.doubleTap])
    }

    func testAShortPressOfTheCaptureButtonArrivesAfterAMoment() async throws {
        try await started()
        let began = ContinuousClock.now
        glasses.pressCaptureButton(.short)
        let arrived = await events.waitFor(.captureButton(.short))
        let took = ContinuousClock.now - began
        XCTAssertTrue(arrived, "events: \(events.all)")
        // It was held back, in case a double press followed.
        XCTAssertGreaterThanOrEqual(took, .milliseconds(Int(config.captureDoublePressSeconds * 1000) - 50))
        await events.expect([.captureButton(.short)])
    }

    func testADoublePressIsOnePressNotTwo() async throws {
        try await started()
        // The glasses send a double press as two things: a short press, then the double press.
        glasses.pressCaptureButton(.short)
        glasses.pressCaptureButton(.double)
        let arrived = await events.waitFor(.captureButton(.double))
        XCTAssertTrue(arrived, "events: \(events.all)")
        try await Task.sleep(for: .milliseconds(Int(config.captureDoublePressSeconds * 1000) + 300))
        await events.expect([.captureButton(.double)], "the first half of a double press came through as a press of its own")
    }

    func testAHoldAndTwoSeparatePresses() async throws {
        try await started()
        glasses.pressCaptureButton(.hold)
        let held = await events.waitFor(.captureButton(.hold))
        XCTAssertTrue(held)
        glasses.pressCaptureButton(.short)
        try await Task.sleep(for: .milliseconds(Int(config.captureDoublePressSeconds * 1000) + 200))
        glasses.pressCaptureButton(.short)
        let both = await events.wait { $0 == [.captureButton(.hold), .captureButton(.short), .captureButton(.short)] }
        XCTAssertTrue(both, "events: \(events.all)")
    }

    func testTheTapsWorkAgainAfterAPause() async throws {
        try await started()
        glasses.tapTemple()
        let paused = await events.waitFor(.sessionPaused)
        XCTAssertTrue(paused)
        glasses.tapTemple()
        let resumed = await events.waitFor(.sessionResumed)
        XCTAssertTrue(resumed)
        await status("the taps and the button are back") { $0.inputsActive }
        _ = events.take()
        glasses.doubleTap()
        let arrived = await events.waitFor(.doubleTap)
        XCTAssertTrue(arrived, "events: \(events.all)")
    }

    func testTheTapsCanBeLeftToTheGlasses() async throws {
        var without = config
        without.useInputs = false
        let plain = GlassesLink(config: without)
        let log = EventLog(plain.events())
        try await plain.start()
        try await Task.sleep(for: .milliseconds(300))
        glasses.doubleTap()
        try await Task.sleep(for: .milliseconds(500))
        await log.expect([.sessionStarted])
        let now = await plain.status
        XCTAssertFalse(now.inputsActive)
        log.stop()
        await plain.shutDown()
    }

    func testHeyMetaStartIsAnsweredOnceAndReachesTheLoop() async throws {
        // No session is running: starting by voice has to work from nothing.
        let voice = VoiceStart(link: link)
        voice.open()
        let listening = await waitUntil(seconds: 5) { [glasses = glasses!] in glasses.hearsVoiceStart }
        XCTAssertTrue(listening, "the app is not listening for a start by voice: \(voice.lastError ?? "no error")")
        XCTAssertTrue(voice.isListening)

        XCTAssertTrue(glasses.sayHeyMetaStart())
        let started = await events.waitFor(.voiceStart)
        XCTAssertTrue(started, "events: \(events.all)")
        XCTAssertEqual(voice.requests, 1)
        XCTAssertEqual(voice.answered, 1)

        XCTAssertTrue(glasses.sayHeyMetaStart())
        let again = await events.wait { $0 == [.voiceStart, .voiceStart] }
        XCTAssertTrue(again, "events: \(events.all)")
        XCTAssertEqual(voice.requests, 2)
        XCTAssertEqual(voice.answered, 2, "every request is answered, each one once")
        voice.close()
    }
}
