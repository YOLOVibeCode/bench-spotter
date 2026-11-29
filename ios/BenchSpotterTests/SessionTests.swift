import SpotterCore
import XCTest

@testable import BenchSpotter

/// The session with the glasses: start, pause, resume, stop, folded glasses, glasses out of reach.
final class SessionTests: GlassesTestCase {

    func testStartGivesARunningSessionWithTheCameraStream() async throws {
        let before = await status("the glasses are in reach") { $0.glasses?.ready == true }
        XCTAssertEqual(before.session, .off)
        XCTAssertEqual(before.kit, .ready)

        try await link.start()

        let now = await link.status
        XCTAssertEqual(now.session, .running)
        XCTAssertEqual(now.stream, .streaming)
        XCTAssertEqual(now.camera, .granted)
        XCTAssertNil(now.problem)
        await events.expect([.sessionStarted])
        await status("the taps and the button are on") { $0.inputsActive }

        // A second start changes nothing.
        try await link.start()
        await events.expect([.sessionStarted])
    }

    func testATapOnTheTemplePausesAndASecondTapResumes() async throws {
        try await link.start()
        glasses.tapTemple()
        let paused = await events.waitFor(.sessionPaused)
        XCTAssertTrue(paused, "events: \(events.all)")
        await status("paused") { $0.session == .paused }

        glasses.tapTemple()
        let resumed = await events.waitFor(.sessionResumed)
        XCTAssertTrue(resumed, "events: \(events.all)")
        await status("running again") { $0.session == .running && $0.stream == .streaming }
        await events.expect([.sessionStarted, .sessionPaused, .sessionResumed])
        await status("the taps and the button are back") { $0.inputsActive }
    }

    func testTheAppCanPauseAndResume() async throws {
        try await link.start()
        await link.pause()
        let paused = await events.waitFor(.sessionPaused)
        XCTAssertTrue(paused)
        await link.resume()
        let resumed = await events.waitFor(.sessionResumed)
        XCTAssertTrue(resumed)
        await events.expect([.sessionStarted, .sessionPaused, .sessionResumed])
    }

    func testStopEndsTheSession() async throws {
        try await link.start()
        await link.stop()
        let now = await link.status
        XCTAssertEqual(now.session, .off)
        XCTAssertEqual(now.stream, .off)
        XCTAssertFalse(now.inputsActive)
        await events.expect([.sessionStarted, .sessionStopped])
        XCTAssertThrowsError(try link.camera.frameJPEG(maxSide: 1280)) { XCTAssertEqual($0 as? PictureError, .cameraOff) }

        // And a new one can be started.
        try await link.start()
        let again = await link.status
        XCTAssertEqual(again.session, .running)
    }

    func testTapAndHoldEndsTheSession() async throws {
        try await link.start()
        glasses.tapAndHoldTemple()
        let stopped = await events.waitFor(.sessionStopped)
        XCTAssertTrue(stopped, "events: \(events.all)")
        let now = await status("off") { $0.session == .off }
        report("tap-and-hold: glasses \(String(describing: now.glasses)) problem \(String(describing: now.problem))")
        await events.expect([.sessionStarted, .sessionStopped])
    }

    func testFoldingEndsTheSessionAndUnfoldingDoesNotBringItBack() async throws {
        try await link.start()
        glasses.fold()
        let stopped = await events.waitFor(.sessionStopped)
        let now = await link.status
        report("fold: events \(events.all) glasses \(String(describing: now.glasses)) problem \(String(describing: now.problem))")
        XCTAssertTrue(stopped, "events: \(events.all)")
        await status("off") { $0.session == .off }
        await events.expect([.sessionStarted, .sessionStopped], "folding must end the session, not look like a lost connection")
        let after = await link.status
        XCTAssertEqual(after.problem, .folded)

        glasses.unfold()
        glasses.putOn()
        try await Task.sleep(for: .seconds(1))
        let later = await link.status
        XCTAssertEqual(later.session, .off, "unfolding must not start a session by itself")

        // A new session is the wearer's choice.
        await status("the glasses are usable again") { $0.glasses?.ready == true }
        try await link.start()
        await events.expect([.sessionStarted, .sessionStopped, .sessionStarted])
    }

    func testGlassesOutOfReachAreALostConnectionAndComeBackAsTheSameSession() async throws {
        try await link.start()
        glasses.switchOff()
        let lost = await events.waitFor(.connectionLost)
        let now = await link.status
        report("switched off: events \(events.all) session \(now.session) glasses \(String(describing: now.glasses))")
        XCTAssertTrue(lost, "events: \(events.all)")
        XCTAssertEqual(now.session, .lost)

        glasses.switchOn()
        let back = await events.wait(10) { $0 == [.sessionStarted, .connectionLost, .sessionStarted] }
        XCTAssertTrue(back, "events: \(events.all)")
        await status("running again") { $0.session == .running && $0.stream == .streaming }
        // The camera works in the new session.
        let jpeg = try await picture()
        XCTAssertTrue(PictureTools.looksLikeJPEG(jpeg))
    }

    func testGlassesThatStayAwayEndTheSession() async throws {
        var patient = config
        patient.reconnectGiveUpSeconds = 1.5
        let impatient = GlassesLink(config: patient)
        let log = EventLog(impatient.events())
        try await impatient.start()
        glasses.switchOff()
        let gaveUp = await log.wait(8) { $0 == [.sessionStarted, .connectionLost, .sessionStopped] }
        XCTAssertTrue(gaveUp, "events: \(log.all)")
        let now = await impatient.status
        XCTAssertEqual(now.session, .off)
        log.stop()
        await impatient.shutDown()
    }

    func testStopWhileTheGlassesAreAwayEndsTheSession() async throws {
        try await link.start()
        glasses.switchOff()
        let lost = await events.waitFor(.connectionLost)
        XCTAssertTrue(lost)
        await link.stop()
        await events.expect([.sessionStarted, .connectionLost, .sessionStopped])
        let now = await link.status
        XCTAssertEqual(now.session, .off)
    }

    func testTakingTheGlassesOffDoesNotEndTheSession() async throws {
        try await link.start()
        glasses.takeOff()
        await status("not worn") { $0.glasses?.worn == false }
        let now = await link.status
        XCTAssertEqual(now.session, .running)
        await events.expect([.sessionStarted])
    }

    func testHeatIsReportedAsAProblemInPlainWords() async throws {
        try await link.start()
        let problems = Log(link.problems())
        glasses.setHeat(.tooHot)
        let told = await problems.waitFor(.tooHot)
        XCTAssertTrue(told, "problems: \(problems.all)")
        let now = await status("the status says so") { $0.problem == .tooHot && $0.glasses?.heat == .tooHot }
        XCTAssertEqual(now.problem?.say, "The glasses are too hot. Give them a rest.")
        XCTAssertEqual(now.problem?.code, "too_hot")
        // The glasses decide whether to stop. Until they do, the session goes on.
        XCTAssertEqual(now.session, .running)
        problems.stop()
    }

    func testAProblemThatIsOverLeavesTheStatusAndANewerOneStays() async throws {
        let deaf = GlassesProblem.speechUnavailable("made up for the test")
        await link.report(deaf)
        var now = await link.status
        XCTAssertEqual(now.problem, deaf)
        // Over: the part that reported it says so.
        await link.resolve(deaf)
        now = await link.status
        XCTAssertNil(now.problem)

        // A newer problem has taken its place meanwhile. The older one being over does not take that away.
        await link.report(deaf)
        await link.report(.tooHot)
        await link.resolve(deaf)
        now = await link.status
        XCTAssertEqual(now.problem, .tooHot)
        await link.resolve(.tooHot)
        now = await link.status
        XCTAssertNil(now.problem)
    }

    func testBatteryAndGlassesAreShown() async throws {
        glasses.setBattery(42)
        let now = await status("battery") { $0.glasses?.battery == 42 }
        XCTAssertEqual(now.glasses?.worn, true)
        XCTAssertEqual(now.glasses?.folded, false)
        XCTAssertEqual(now.glasses?.id, glasses.id)
        XCTAssertFalse(now.glasses?.name.isEmpty ?? true)
    }

    private func picture() async throws -> Data {
        let link = self.link!
        let found = Slot<Data>()
        await waitUntil(seconds: 5) {
            guard let data = try? link.camera.frameJPEG(maxSide: 1280) else { return false }
            found.put(data)
            return true
        }
        return try XCTUnwrap(found.value, "no frame arrived")
    }
}
