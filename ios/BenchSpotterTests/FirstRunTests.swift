import SpotterCore
import SpotterCoreTesting
import SwiftUI
import XCTest

@testable import BenchSpotter

/// The checks of the First run screen, run against simulated glasses with the timed ones cut short, and the
/// screens themselves.
///
/// The numbers the checks write here are about simulated glasses. The test is that each check runs to its
/// end, writes a result with numbers in it, and keeps words and pictures out of what can be copied.
final class FirstRunTests: GlassesTestCase {
    private var rig: RunnerRig!
    private var checks: FirstRunModel!
    private var voice: VoiceStart!

    override func setUp() async throws {
        try await super.setUp()
        rig = try RunnerRig(link: link)
        voice = VoiceStart(link: link)
        checks = FirstRunModel(runner: rig.runner, link: link, pairing: rig.pairing, settings: rig.store, voiceStart: voice)
        checks.lockSeconds = 3
        checks.wordsSeconds = 3
        checks.touchSeconds = 3
        checks.batterySeconds = 3
        checks.batteryEverySeconds = 1
        checks.brainSeconds = 2
        checks.brainEverySeconds = 1
    }

    override func tearDown() async throws {
        voice?.close()
        await rig?.cleanUp()
        rig = nil
        checks = nil
        try await super.tearDown()
    }

    /// Waits until a timed check has begun to count: its first line of progress is there. What the test
    /// "says" before that moment may not be counted.
    private func counting(_ check: FirstRunModel.Check, file: StaticString = #filePath, line: UInt = #line) async {
        let checks = self.checks!
        let begun = await waitUntil(seconds: 15) { await checks.entry(check).progress.contains(" of ") }
        XCTAssertTrue(begun, "\(check.title) did not begin to count: \(checks.entry(check))", file: file, line: line)
    }

    private func finish(_ check: FirstRunModel.Check, file: StaticString = #filePath, line: UInt = #line) async -> String {
        await checks.wait(for: check)
        let entry = checks.entry(check)
        XCTAssertEqual(entry.state, .done, "\(check.title): \(entry.result)", file: file, line: line)
        report("first run \(check.question): \(entry.result)")
        return entry.result
    }

    func testEveryCheckAnswersOneOfTheOpenQuestions() {
        XCTAssertEqual(FirstRunModel.Check.allCases.map(\.question), ["U1", "U2", "U3", "U4", "U5", "U6", "U9"])
        for check in FirstRunModel.Check.allCases {
            XCTAssertFalse(check.title.isEmpty)
            XCTAssertFalse(check.how.isEmpty)
            XCTAssertEqual(checks.entry(check).state, .idle)
        }
        XCTAssertTrue(checks.report.contains("U1 Lock test: not run"))
    }

    func testSmallPrintTakesAFrameAndAStillAndShowsBoth() async throws {
        checks.run(.smallPrint)
        let result = await finish(.smallPrint)
        // The check started a session by itself, with the stand-in guide: no brain was asked.
        XCTAssertEqual(rig.runner.phase, .running)
        XCTAssertEqual(rig.runner.brainChoice, .standIn)
        XCTAssertEqual(rig.brain.starts, 0)
        XCTAssertTrue(result.contains("Frame: 720 x 1280"), result)
        // The still as it came from the glasses (README question U3 asks how large it is), and as it is sent.
        XCTAssertTrue(result.contains("Still: 1600 x 1200, "), result)
        XCTAssertTrue(result.contains("KB from the glasses after"), result)
        XCTAssertTrue(result.contains("; sent as 1280 x 960, "), result)
        XCTAssertTrue(result.contains("Full photo: not taken"), result)
        XCTAssertEqual(checks.pictures.map(\.id), ["frame", "still"])

        // With "read that" switched on, the full photo is taken too, and the stream comes back after it.
        rig.store.all.spotter.photoOnRequest = true
        checks.run(.smallPrint)
        let second = await finish(.smallPrint)
        XCTAssertTrue(second.contains("Full photo: 4032 x 3024, "), second)
        let photo = second[try XCTUnwrap(second.range(of: "Full photo:")).lowerBound...]
        XCTAssertTrue(photo.contains("; sent as 1280 x 960, "), second)
        XCTAssertEqual(checks.pictures.map(\.id), ["frame", "still", "photo"])
        await status("the stream is back after the photo") { $0.stream == .streaming }

        // The pictures belong to the session. When it ends they are gone.
        await rig.runner.stop()
        XCTAssertTrue(checks.pictures.isEmpty, "a picture outlived its session")
    }

    func testTheLockTestCountsWhatKeepsArriving() async throws {
        checks.lockSeconds = 4
        checks.run(.lock)
        try await rig.reach { $0.state == .idle }
        await glassesListen()
        await counting(.lock)
        glasses.say("this is said while the phone is in a pocket", final: true)
        let result = await finish(.lock)
        XCTAssertTrue(result.contains("Watched for 4 s"), result)
        let frames = try XCTUnwrap(result.firstMatch(of: /Camera frames: (\d+) in all/)).1
        XCTAssertGreaterThan(Int(frames) ?? 0, 3, result)
        XCTAssertTrue(result.contains("Pieces of text heard: 1 in all"), result)
        XCTAssertTrue(result.contains("(10 words in finished text)"), result)
        XCTAssertTrue(result.contains("At the end: glasses session running, camera stream streaming, guide idle."), result)
        // The two rising notes say that the check is over.
        XCTAssertEqual(rig.recorder.events.filter { $0 == "tone:listening" }.count, 2)
        // The words themselves are nowhere in what can be copied.
        XCTAssertFalse(checks.report.contains("pocket"))
    }

    func testTapsAndButtonsAreCounted() async throws {
        voice.open()
        // Long enough for every press to be counted before the check ends, on a slow day too: the test
        // waits for each count and then ends the check itself.
        checks.touchSeconds = 60
        checks.run(.touch)
        try await rig.reach { $0.state == .idle }
        await status("the taps and the button are on") { $0.inputsActive }
        let runner = rig.runner!
        glasses.doubleTap()
        var counted = await waitUntil(seconds: 5) { await runner.touches.doubleTaps == 1 }
        XCTAssertTrue(counted, "the double tap was not counted")
        glasses.pressCaptureButton(.hold)
        counted = await waitUntil(seconds: 5) { await runner.touches.holds == 1 }
        XCTAssertTrue(counted, "the held press was not counted")
        glasses.pressCaptureButton(.short)
        counted = await waitUntil(seconds: 5) { await runner.touches.shortPresses == 1 }
        XCTAssertTrue(counted, "the short press was not counted")
        checks.stop(.touch)
        let result = await finish(.touch)
        XCTAssertTrue(result.contains("are switched on"), result)
        XCTAssertTrue(result.contains("1 double taps, 1 short presses, 1 long presses, 0 double presses"), result)
        XCTAssertTrue(result.contains("\"Hey Meta, start\": 0 requests"), result)
    }

    func testHowTheRecogniserWritesIsShownAndOnlyCountedInTheResult() async throws {
        checks.wordsSeconds = 4
        checks.run(.words)
        try await rig.reach { $0.state == .idle }
        await glassesListen()
        await counting(.words)
        glasses.say("Okay Spotter what is the terminal block for", final: true)
        try await Task.sleep(for: .milliseconds(300))
        glasses.say("okay sputter what is this", final: true)
        try await Task.sleep(for: .milliseconds(300))
        glasses.say("spanner what is this", final: true)
        let result = await finish(.words)
        XCTAssertTrue(result.contains("Recogniser: the glasses' own."), result)
        XCTAssertTrue(result.contains("The key word was found in 2 of the last 3 finished pieces."), result)
        // On the screen: the text as it was written, and whether the key word was found in it.
        XCTAssertEqual(checks.linesFrom, .words)
        XCTAssertEqual(checks.lines.map(\.text).last, "spanner what is this")
        XCTAssertTrue(checks.hasKeyWord("okay sputter what is this"))
        XCTAssertFalse(checks.hasKeyWord("spanner what is this"))
        // In what can be copied: numbers, no words.
        XCTAssertFalse(checks.report.contains("terminal"))
        XCTAssertFalse(checks.report.contains("spanner"))
    }

    func testTheOwnVoiceCheckReadsALongPassageAndNoticesAStop() async throws {
        // A voice that keeps "speaking" until told otherwise, so that the test can talk over it.
        await rig.speech.setMode(.manual)
        checks.run(.ownVoice)
        let runner = rig.runner!
        let speaking = await waitUntil(seconds: 15) { await runner.snapshot?.state == .speaking }
        XCTAssertTrue(speaking, "the guide did not start to read: \(checks.entry(.ownVoice))")
        XCTAssertEqual(rig.brain.asks.count, 0, "the passage comes from the stand-in guide, not from the brain")

        // What the microphones catch of the guide's own voice is not acted on.
        glasses.say("a soldering iron needs a clean tip to carry heat", final: true)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(runner.snapshot?.state, .speaking)
        // The key word and "stop" get through.
        glasses.say("Okay Spotter stop", final: true)
        let result = await finish(.ownVoice)
        XCTAssertTrue(result.contains("The guide spoke for"), result)
        XCTAssertTrue(result.contains("a \"stop\" got through"), result)
        XCTAssertTrue(result.contains("The guide acted on nothing it heard meanwhile."), result)
        XCTAssertTrue(result.contains("2 finished pieces of text"), result)
        XCTAssertFalse(checks.report.contains("soldering"))
    }

    func testBatteryAndHeatAreReadAtTheStartAndTheEnd() async throws {
        glasses.setBattery(64)
        glasses.setHeat(.warm)
        await status("the glasses say how they are") { $0.glasses?.battery == 64 && $0.glasses?.heat == .warm }
        // Long enough for the test to see a reading taken while the glasses are hot; it then ends the check.
        checks.batterySeconds = 120
        checks.run(.battery)
        try await rig.reach { $0.state == .idle }
        // They get hot for a while, and cool down again before the end.
        glasses.setHeat(.hot)
        await status("the glasses are hot") { $0.glasses?.heat == .hot }
        let checks = self.checks!
        let read = await waitUntil(seconds: 10) { await checks.entry(.battery).progress.contains("heat hot") }
        XCTAssertTrue(read, "no reading was taken while the glasses were hot: \(checks.entry(.battery).progress)")
        glasses.setHeat(.warm)
        glasses.setBattery(61)
        await status("the glasses have cooled down") { $0.glasses?.heat == .warm && $0.glasses?.battery == 61 }
        checks.stop(.battery)
        let result = await finish(.battery)
        XCTAssertTrue(result.contains("At the start: glasses 64 %, heat warm"), result)
        XCTAssertTrue(result.contains("min: glasses 61 %, heat warm"), result)
        XCTAssertTrue(result.contains("Warmest seen: hot."), result)
        XCTAssertTrue(result.contains("Camera frames in that time:"), result)
        // The size and rate the stream really runs at, in pixels.
        XCTAssertTrue(result.contains("Camera stream asked for: 720 x 1280, 7 frames a second."), result)
    }

    func testAResultNamesTheSizeAndRateTheStreamReallyRunsAt() async throws {
        // The owner lowers the frame rate on the Glasses page and does not close the app. The link was made
        // when the app was opened and still runs the stream at 7.
        rig.store.all.glasses.frameRate = 2
        rig.store.all.glasses.resolution = .low
        XCTAssertEqual(link.config.nearestFrameRate, 7)
        checks.batterySeconds = 1
        checks.run(.battery)
        let result = await finish(.battery)
        XCTAssertTrue(result.contains("Camera stream asked for: 720 x 1280, 7 frames a second."), result)
        XCTAssertTrue(result.contains("The saved setting is 360 x 640, 2 frames a second: it is not in use yet."), result)
        XCTAssertTrue(checks.report.contains("Camera stream asked for: 720 x 1280, 7 frames a second. The saved setting is 360 x 640, 2 frames a second"), checks.report)
        XCTAssertFalse(result.contains("Camera stream asked for: 360"), result)
    }

    func testAHearingCheckSaysWhyWhenNoRecogniserStarted() async throws {
        // The glasses' own recogniser cannot be used: here because the microphone is not allowed, on real
        // glasses perhaps because plain developer mode does not open it.
        SimulatedGlasses.allow(.microphone, false)
        checks.run(.words)
        await checks.wait(for: .words)
        let entry = checks.entry(.words)
        XCTAssertEqual(entry.state, .failed, entry.result)
        XCTAssertTrue(entry.result.contains("No recogniser started"), entry.result)
        XCTAssertTrue(entry.result.contains("microphone_not_allowed"), entry.result)
        XCTAssertTrue(entry.result.contains("Choose another hearing set-up"), entry.result)
        // The session did start, and the wearer was told what the loop tells in that case.
        XCTAssertEqual(rig.runner.phase, .running)
        XCTAssertEqual(rig.runner.recogniserRefusals.count, 1)
        let told = await waitUntil(seconds: 5) { [recorder = rig.recorder] in
            recorder.events.contains("say:I cannot hear you. Check the hearing set-up in the app.")
        }
        XCTAssertTrue(told, "\(rig.recorder.events)")
        XCTAssertFalse(rig.recorder.events.contains("tone:listening"), "nothing listens, so nothing says so")
        // The other two checks that need hearing stop the same way.
        checks.lockSeconds = 1
        checks.run(.lock)
        await checks.wait(for: .lock)
        XCTAssertEqual(checks.entry(.lock).state, .failed)
        XCTAssertTrue(checks.report.contains("U5 How the recogniser writes: did not work: No recogniser started"), checks.report)
    }

    func testReachingTheBrainSaysSoWhenNothingAnswers() async throws {
        // Paired with an address on this device where nothing listens. The check has to say so, in numbers.
        try rig.pairing.save(PairingLink(url: URL(string: "http://127.0.0.1:9")!, token: "test-token-\(UUID().uuidString)"))
        rig.store.all.spotter.brainQuickSeconds = 1
        checks.run(.brain)
        let result = await finish(.brain)
        XCTAssertTrue(result.contains("Without the camera: 0 of 3 answered"), result)
        XCTAssertTrue(result.contains("With the camera running"), result)
        XCTAssertTrue(result.contains("failures:"), result)
        XCTAssertFalse(result.contains("127.0.0.1"), "the brain's address is not in a result")

        // With no pairing at all it does not start.
        rig.pairing.clear()
        checks.run(.brain)
        await checks.wait(for: .brain)
        XCTAssertEqual(checks.entry(.brain).state, .failed)
    }

    func testTheCopiedReportHasNoWordsNoPicturesAndNoAddresses() async throws {
        checks.run(.smallPrint)
        _ = await finish(.smallPrint)
        let report = checks.report
        XCTAssertTrue(report.hasPrefix("Bench Spotter, first run on glasses"))
        XCTAssertTrue(report.contains("Hearing set-up: glasses. Picture way: frame."))
        XCTAssertTrue(report.contains("U3 Small print: Frame: 720 x 1280"))
        XCTAssertTrue(report.contains("U9 Taps and buttons: not run"))
        let token = try XCTUnwrap(rig.pairing.load()).token
        XCTAssertFalse(report.contains(token))
        XCTAssertFalse(report.contains("brain.example"))
        XCTAssertFalse(report.contains("http"))
    }
}

/// Every screen is drawn once, in the state the app starts in.
@MainActor
final class ScreenTests: XCTestCase {

    /// Draws a view the size of a phone and says how many different colours came out. One colour means
    /// that nothing was drawn.
    private func colours(in view: some View, named name: String) throws -> Int {
        var seen = Set<Int>()
        for colour in try samples(in: view, named: name) {
            seen.insert((colour.red / 16) << 8 | (colour.green / 16) << 4 | colour.blue / 16)
        }
        return seen.count
    }

    /// Draws a view the size of a phone and reads its colour at a grid of points.
    private func samples(in view: some View, named name: String) throws -> [(red: Int, green: Int, blue: Int)] {
        // With BENCH_SPOTTER_SCREENS_DIR set, each screen is drawn at its whole length and written there as a
        // picture, to be looked at. The screens hold nothing from a session here.
        let folder = ProcessInfo.processInfo.environment["BENCH_SPOTTER_SCREENS_DIR"]
        let host = UIHostingController(rootView: view)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "the test host has no window")
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: folder == nil ? 874 : 4400)
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(folder == nil ? 0.3 : 1.0))
        let image: UIImage
        if folder == nil {
            image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
        } else {
            // Longer than the screen: drawn from the layers, at one pixel a point.
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            image = UIGraphicsImageRenderer(bounds: host.view.bounds, format: format).image { context in
                host.view.layer.render(in: context.cgContext)
            }
        }
        window.isHidden = true
        if let folder, let png = image.pngData() {
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("whole-\(name).png"))
        }
        guard let data = image.pngData(), let check = PictureCheck(data) else { return [] }
        var out: [(red: Int, green: Int, blue: Int)] = []
        for row in stride(from: 0.02, to: 1.0, by: 0.02) {
            for column in stride(from: 0.05, to: 1.0, by: 0.05) {
                let colour = check.colour(x: column, y: row)
                out.append((colour.red, colour.green, colour.blue))
            }
        }
        return out
    }

    func testEveryScreenDraws() async throws {
        let suite = "benchspotter.tests.\(UUID().uuidString)"
        let pairing = PairingStore(service: suite)
        let model = AppModel(pairing: pairing, settings: SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
        defer {
            pairing.clear()
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        XCTAssertGreaterThan(try colours(in: SessionView(model: model), named: "session"), 2, "the Session screen is empty")
        XCTAssertGreaterThan(try colours(in: SettingsView(model: model, path: .constant([])), named: "settings"), 2, "the Settings screen is empty")
        XCTAssertGreaterThan(
            try colours(in: NavigationStack { AdvancedSettingsView(model: model) }, named: "advanced"), 2, "the Advanced page is empty")
        XCTAssertGreaterThan(
            try colours(in: NavigationStack { GlassesSetupView(model: model) }, named: "glasses"), 2, "the Glasses page is empty")
        XCTAssertGreaterThan(try colours(in: FirstRunView(model: model), named: "first-run"), 2, "the First run screen is empty")
        XCTAssertGreaterThan(
            try colours(in: SimulatedGlassesView(model: model), named: "simulated"), 2, "the Simulated glasses screen is empty")
        // The tabs, as they are with the app in front.
        XCTAssertGreaterThan(
            try colours(in: RootView(model: model).environment(\.scenePhase, .active), named: "tabs"), 2, "the tabs are empty")
        for state in LoopState.allCases { XCTAssertFalse(state.words.isEmpty) }
        await model.link.shutDown()
    }

    func testTheScreensAreCoveredWhileTheAppIsNotInFront() async throws {
        // The phone takes a picture of the screen when the app leaves the front, and shows it in the app
        // switcher until the app is in front again, also after the session ended. So what a session said
        // must not be on the screen then.
        XCTAssertFalse(RootView.coversContent(in: .active))
        XCTAssertTrue(RootView.coversContent(in: .inactive))
        XCTAssertTrue(RootView.coversContent(in: .background))

        // Drawn: with the app in front the Session screen is there, and its Start button is a large patch of
        // blue. Behind the cover there is no such patch: only a grey mark on a plain ground.
        let suite = "benchspotter.tests.\(UUID().uuidString)"
        let pairing = PairingStore(service: suite)
        let model = AppModel(pairing: pairing, settings: SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
        defer {
            pairing.clear()
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        func blue(_ colours: [(red: Int, green: Int, blue: Int)]) -> Int {
            colours.filter { $0.blue - $0.red > 80 }.count
        }
        let front = try samples(in: RootView(model: model).environment(\.scenePhase, .active), named: "front")
        let covered = try samples(in: RootView(model: model).environment(\.scenePhase, .background), named: "covered")
        XCTAssertGreaterThan(blue(front), 10, "the Session screen with its Start button was not drawn")
        XCTAssertFalse(covered.isEmpty)
        XCTAssertEqual(blue(covered), 0, "the screens show through the cover")
        await model.link.shutDown()
    }
}
