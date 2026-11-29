import SpotterCore
import XCTest

@testable import BenchSpotter

/// Registration and the two permissions. On real glasses each of these opens the Meta AI app; the simulated
/// glasses answer at once.
final class RegistrationTests: GlassesTestCase {

    func testARegisteredAppWithEverythingAllowed() async throws {
        await link.refreshPermissions()
        let now = await status("registered") { $0.registration == .registered }
        XCTAssertEqual(now.kit, .ready)
        XCTAssertEqual(now.camera, .granted)
        XCTAssertEqual(now.microphone, .granted)
        XCTAssertEqual(now.glasses?.ready, true)
    }

    func testADeniedCameraStopsTheStartWithACleanError() async throws {
        SimulatedGlasses.allow(.camera, false)
        do {
            try await link.start()
            XCTFail("the session started although the camera is not allowed")
        } catch {
            XCTAssertEqual(error, .cameraNotAllowed)
            XCTAssertEqual(error.say, "The camera is not allowed yet. Allow it on the phone first.")
        }
        let now = await link.status
        XCTAssertEqual(now.camera, .denied)
        XCTAssertEqual(now.session, .off, "nothing may be left half started")
        XCTAssertEqual(now.stream, .off)
        XCTAssertEqual(now.problem, .cameraNotAllowed)
        await events.expect([], "a session that never started sends nothing to the loop")
    }

    func testAskingForAPermissionIsSetupAndWorksOnlyOutsideASession() async throws {
        SimulatedGlasses.allow(.camera, false)
        SimulatedGlasses.answerRequests(for: .camera, allowing: true)
        let answer = try await link.requestPermission(.camera)
        XCTAssertEqual(answer, .granted)
        let now = await link.status
        XCTAssertEqual(now.camera, .granted)

        try await link.start()
        do {
            _ = try await link.requestPermission(.microphone)
            XCTFail("a permission request went out during a session")
        } catch {
            XCTAssertEqual(error, .setupOnly)
        }
        do {
            try await link.register()
            XCTFail("registration went out during a session")
        } catch {
            XCTAssertEqual(error, .setupOnly)
        }
    }

    func testARefusedRequestReadsAsDenied() async throws {
        SimulatedGlasses.allow(.microphone, false)
        SimulatedGlasses.answerRequests(for: .microphone, allowing: false)
        let answer = try await link.requestPermission(.microphone)
        XCTAssertEqual(answer, .denied)
        let now = await link.status
        XCTAssertEqual(now.microphone, .denied)
    }

    func testTheStreamHearingSetUpNeedsTheMicrophone() async throws {
        SimulatedGlasses.allow(.microphone, false)
        do {
            try await link.start(GlassesSessionOptions(streamAudio: true))
            XCTFail("the session started although the microphone is not allowed")
        } catch {
            XCTAssertEqual(error, .microphoneNotAllowed)
        }
        // Without sound on the stream the microphone is not needed for the session itself.
        try await link.start(GlassesSessionOptions(streamAudio: false))
        let now = await link.status
        XCTAssertEqual(now.session, .running)
    }

    func testNoGlassesInReachIsACleanError() async throws {
        await glasses.remove()
        var quick = config
        quick.findGlassesSeconds = 0.5
        let alone = GlassesLink(config: quick)
        do {
            try await alone.start()
            XCTFail("a session started with no glasses")
        } catch {
            XCTAssertEqual(error, .noGlasses)
        }
        let now = await alone.status
        XCTAssertNil(now.glasses)
        XCTAssertEqual(now.session, .off)
        await alone.shutDown()
    }

    func testOnlyTheMetaAIAppsAnswerGoesToTheKit() async throws {
        XCTAssertTrue(GlassesKit.isCallback(URL(string: "benchspotter://?metaWearablesAction=register&x=1")!))
        XCTAssertFalse(GlassesKit.isCallback(URL(string: "benchspotter://pair?url=http%3A%2F%2Fbrain.example%3A8787&token=abc")!))
        let taken = await link.handleCallback(URL(string: "benchspotter://pair?url=http%3A%2F%2Fbrain.example%3A8787&token=abc")!)
        XCTAssertFalse(taken)
    }
}

/// The same, starting with an app the Meta AI app does not know yet.
final class NotRegisteredTests: GlassesTestCase {
    override var startsRegistered: Bool { false }

    func testAnUnregisteredAppCannotStartAndRegistersInSetup() async throws {
        // An app the Meta AI app does not know is not shown any glasses.
        let before = await link.status
        report("unregistered: \(before.registration), glasses \(String(describing: before.glasses))")
        XCTAssertNotEqual(before.registration, .registered)
        XCTAssertNil(before.glasses)
        do {
            try await link.start()
            XCTFail("a session started although the app is not registered")
        } catch {
            XCTAssertEqual(error, .notRegistered)
            XCTAssertEqual(error.say, "The app is not registered with your glasses yet. Do that on the phone first.")
        }
        await events.expect([])

        // Setup, step one: register.
        try await link.register()
        await status("registered") { $0.registration == .registered }
        await status("the glasses show up once the app is registered") { $0.glasses?.ready == true }

        // Nothing has been allowed yet. The kit has no word for "never asked": it reads as denied.
        await link.refreshPermissions()
        let fresh = await link.status
        report("just registered: camera \(fresh.camera.rawValue), microphone \(fresh.microphone.rawValue)")
        XCTAssertEqual(fresh.camera, .denied)
        do {
            try await link.start()
            XCTFail("a session started although the camera was never allowed")
        } catch {
            XCTAssertEqual(error, .cameraNotAllowed)
        }

        // Setup, step two: allow the camera.
        SimulatedGlasses.answerRequests(for: .camera, allowing: true)
        let answer = try await link.requestPermission(.camera)
        XCTAssertEqual(answer, .granted)
        try await link.start()
        let now = await link.status
        XCTAssertEqual(now.session, .running)
        await events.expect([.sessionStarted])

        // Taking the registration away is setup too, and ends with an app that is not registered.
        await link.stop()
        try await link.unregister()
        await status("no longer registered") { $0.registration != .registered }
    }
}
