import SpotterCore
import SpotterCoreTesting
import XCTest

@testable import BenchSpotter

/// The app and the brain together: a scripted walkthrough from the simulated glasses through the session
/// runner and the real `HTTPBrainClient` to the repository's fake brain (Node), and back.
///
/// It is skipped unless the brain's address and a test token are given. Start the fake brain, then run this
/// one test with the two values handed to the test (xcodebuild passes on what starts with `TEST_RUNNER_`):
///
///     cd brain && npm run fake -- --port 8791 --token <test token>
///     TEST_RUNNER_BENCH_SPOTTER_BRAIN_URL=http://127.0.0.1:8791 TEST_RUNNER_BENCH_SPOTTER_BRAIN_TOKEN=<test token> \
///         ios/scripts/test.sh -only-testing:BenchSpotterTests/BrainCrossTests
///
/// The fake brain needs no Claude and uses none of the owner's plan.
final class BrainCrossTests: GlassesTestCase {
    private var rig: RunnerRig!

    override func tearDown() async throws {
        await rig?.cleanUp()
        rig = nil
        try await super.tearDown()
    }

    func testAWalkthroughThroughTheRealClientAgainstTheFakeBrain() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["BENCH_SPOTTER_BRAIN_URL"], let url = URL(string: address),
            let token = environment["BENCH_SPOTTER_BRAIN_TOKEN"], !token.isEmpty
        else {
            throw XCTSkip("no brain was named: set TEST_RUNNER_BENCH_SPOTTER_BRAIN_URL and TEST_RUNNER_BENCH_SPOTTER_BRAIN_TOKEN")
        }
        // Asked first, and nothing else is sent unless the answer is "fake": a brain that is not the fake one
        // would start Claude Code on the owner's notes, on the owner's plan.
        let named = try PairingLink(url: url, token: token)
        let health = try await HTTPBrainClient(pairing: named, timeouts: BrainTimeouts(quick: 5)).health()
        guard health.brain == "fake" else {
            throw XCTSkip(
                "the brain at this address says it is \"\(health.brain ?? "nothing")\", not \"fake\": nothing was started and nothing was asked")
        }
        rig = try RunnerRig(link: link, realBrain: named)
        let runner = rig.runner!
        let link = self.link!

        await runner.start()
        XCTAssertEqual(runner.phase, .running, runner.problem?.say ?? "")
        try await rig.reach(timeout: 15, "The session should be listening.") { $0.state == .idle }
        XCTAssertEqual(runner.snapshot?.brain?.brain, "fake", "the brain that answered /start is not the fake one")
        XCTAssertNil(runner.snapshot?.lastError)
        await glassesListen()
        await waitUntil(seconds: 5) { (try? link.camera.frameJPEG(maxSide: 64)) != nil }

        func say(_ words: String, turn: Int, file: StaticString = #filePath, line: UInt = #line) async throws -> LoopSnapshot {
            try await rig.breath()
            glasses.say(words, final: true)
            try await rig.reach(timeout: 15, "After \"\(words)\".", file: file, line: line) { $0.turns == turn && $0.state == .idle }
            return try XCTUnwrap(runner.snapshot)
        }

        // The fake brain's walkthrough is about checking a desk lamp.
        var now = try await say("Okay Spotter guide me through checking the lamp", turn: 1)
        XCTAssertEqual(now.walk, WalkState(walk: "lamp-check", step: 1, total: 5))
        XCTAssertTrue(now.lastAnswer?.hasPrefix("Step 1 of 5.") ?? false, now.lastAnswer ?? "no answer")
        XCTAssertNotNil(now.timings.brainTotalMs, "the brain's own figures came with the answer")
        if case .attached = now.picture {} else { XCTFail("the picture did not go with the question: \(now.picture)") }

        now = try await say("next", turn: 2)
        XCTAssertEqual(now.walk, WalkState(walk: "lamp-check", step: 2, total: 5, expect: .yesno))

        // A yes-or-no check, answered with no key word: "yes" skips step 3.
        now = try await say("yes", turn: 3)
        XCTAssertEqual(now.walk.step, 4)
        XCTAssertTrue(now.lastAnswer?.contains("step 3 is skipped") ?? false, now.lastAnswer ?? "no answer")

        // "Look" carries a picture from the glasses over real HTTP, and the brain sees that one came.
        now = try await say("look", turn: 4)
        XCTAssertTrue(now.lastAnswer?.contains("came through") ?? false, now.lastAnswer ?? "no answer")

        // A side question: the walkthrough stays where it was.
        now = try await say("Okay Spotter what is this screw for", turn: 5)
        XCTAssertTrue(now.lastAnswer?.contains("A picture of") ?? false, now.lastAnswer ?? "no answer")
        XCTAssertEqual(now.walk.step, 4)

        // "Say that again" is answered from the phone: the brain is not asked.
        let before = now.lastAnswer
        now = try await say("say that again", turn: 6)
        XCTAssertEqual(now.lastAnswer, before)

        now = try await say("where was I", turn: 7)
        XCTAssertTrue(now.lastAnswer?.hasPrefix("You are on step 4 of 5") ?? false, now.lastAnswer ?? "no answer")

        // A pause, and the glasses out of reach and back: the same conversation goes on.
        glasses.tapTemple()
        try await rig.reach { $0.state == .paused }
        glasses.tapTemple()
        try await rig.reach { $0.state == .idle }
        await glassesListen()
        glasses.switchOff()
        try await rig.reach { $0.state == .connectionLost }
        glasses.switchOn()
        try await rig.reach(timeout: 10) { $0.state == .idle }
        await glassesListen()
        await waitUntil(seconds: 5) { (try? link.camera.frameJPEG(maxSide: 64)) != nil }
        now = try await say("go back", turn: 8)
        XCTAssertEqual(now.walk.step, 2, "the walkthrough lost its place")

        // An error from the brain: the error tone and the brain's own sentence.
        _ = rig.recorder.take()
        now = try await say("Okay Spotter fake error busy", turn: 9)
        let events = rig.recorder.take()
        XCTAssertTrue(events.contains("tone:error"), "\(events)")
        XCTAssertTrue(events.contains("say:This is the fake error busy."), "\(events)")
        XCTAssertEqual(now.walk.step, 2)

        // Folding the glasses ends the session, and the brain is told.
        glasses.fold()
        let over = await waitUntil(seconds: 10) { await runner.phase == .off }
        XCTAssertTrue(over)
        XCTAssertEqual(runner.snapshot?.state, .ended)
        report("cross-part: 9 answers over real HTTP against the fake brain; the session ended cleanly")
    }
}
