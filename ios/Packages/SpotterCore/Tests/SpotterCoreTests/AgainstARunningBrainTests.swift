import Foundation
import SpotterCoreTesting
import Testing
@testable import SpotterCore

/// A whole session over real HTTP against the repository's fake brain, started with
/// `cd brain && npm run fake -- --port 8791 --token <test token>`.
///
/// It runs only when the brain's address and token are given:
///
///     BENCH_SPOTTER_BRAIN_URL=http://127.0.0.1:8791 BENCH_SPOTTER_BRAIN_TOKEN=<test token> swift test
///
/// Without them `swift test` skips it, and needs nothing but this package.
@Suite("Against a running fake brain", .enabled(if: ProcessInfo.processInfo.environment["BENCH_SPOTTER_BRAIN_URL"] != nil))
struct AgainstARunningBrain {
    private func rig() throws -> LoopRig {
        let environment = ProcessInfo.processInfo.environment
        let url = try #require(URL(string: environment["BENCH_SPOTTER_BRAIN_URL"] ?? ""))
        let token = environment["BENCH_SPOTTER_BRAIN_TOKEN"] ?? ""
        let brain = HTTPBrainClient(baseURL: url, token: token, timeouts: BrainTimeouts(start: 10, silence: 10, answer: 30, quick: 5))
        return LoopRig(brain: brain, sessionID: "spottercore-\(UUID().uuidString.prefix(8).lowercased())")
    }

    @Test("health, and a wrong token")
    func health() async throws {
        let rig = try rig()
        let health = try await rig.brain.health()
        #expect(health.brain == "fake")
        #expect(health.signedIn == true)

        let url = try #require(URL(string: ProcessInfo.processInfo.environment["BENCH_SPOTTER_BRAIN_URL"] ?? ""))
        var failure: (any Error)?
        do { _ = try await HTTPBrainClient(baseURL: url, token: "wrong").health() } catch { failure = error }
        let caught = try #require(failure)
        let problem = try #require(BrainProblem.classify(caught))
        #expect(problem.kind == .refused)
        #expect(!problem.say.isEmpty)
    }

    @Test("the fake brain's lamp walkthrough, start to goodbye")
    func lampWalk() async throws {
        let rig = try rig()
        try await requireFakeBrain(rig.brain)
        await rig.loop.start()
        #expect(await rig.loop.snapshot.brain?.brain == "fake")
        #expect(rig.recorder.take() == ["tone:listening"])

        await rig.say("Okay Spotter, guide me through checking the lamp.")
        var now = await rig.loop.snapshot
        #expect(now.walk == WalkState(walk: "lamp-check", step: 1, total: 5))
        #expect(now.lastAnswer?.hasPrefix("Step 1 of 5. Unplug the lamp") == true)
        #expect(now.lastError == nil)
        #expect(now.timings.brainTotalMs != nil)

        await rig.say("Next.")
        now = await rig.loop.snapshot
        #expect(now.walk == WalkState(walk: "lamp-check", step: 2, total: 5, expect: .yesno))

        // A yes-or-no check: "yes" skips step 3.
        await rig.say("Yes.", after: 5)
        now = await rig.loop.snapshot
        #expect(now.walk.step == 4)
        #expect(now.lastAnswer?.contains("step 3 is skipped") == true)

        // "Look" carries a picture, and the brain sees that one came.
        await rig.say("Look.")
        #expect(await rig.loop.snapshot.lastAnswer?.contains("came through") == true)

        await rig.say("Where was I?")
        #expect(await rig.loop.snapshot.lastAnswer?.hasPrefix("You are on step 4 of 5") == true)

        // A side question: the walkthrough stays where it was.
        await rig.say("Okay Spotter, what is this screw for?")
        now = await rig.loop.snapshot
        #expect(now.lastAnswer?.contains("A picture of") == true)
        #expect(now.walk.step == 4)

        await rig.say("Tell me more.")
        #expect(await rig.loop.snapshot.lastAnswer?.contains("This is the end of the long answer.") == true)

        await rig.say("Go back.")
        #expect(await rig.loop.snapshot.walk.step == 2)

        await rig.say("Leave this walk.")
        #expect(await rig.loop.snapshot.walk == .none)
        await rig.say("Okay Spotter, take me back to the lamp check.")
        #expect(await rig.loop.snapshot.walk.step == 2)

        // An error from the brain: the error tone and its sentence.
        _ = rig.recorder.take()
        await rig.say("Okay Spotter, fake error busy.")
        let events = rig.recorder.take()
        #expect(events.contains("tone:error"))
        #expect(events.last == "say:This is the fake error busy.")
        #expect(await rig.loop.snapshot.walk.step == 2)

        await rig.say("Okay Spotter, goodbye.")
        #expect(await rig.loop.snapshot.state == .ended)
        #expect(rig.recorder.events.contains("tone:ended"))
    }
}

/// The brain a test was pointed at is not the repository's fake one.
struct NotTheFakeBrain: Error, CustomStringConvertible {
    var found: String?
    var description: String {
        "The brain at this address says it is \"\(found ?? "nothing")\", not \"fake\". Nothing was started and nothing was asked."
    }
}

/// Stops a test unless the brain at the other end is the repository's fake one. Only `/health` is asked: a
/// brain that is not the fake one would start Claude Code on the owner's notes, on the owner's plan.
func requireFakeBrain(_ brain: any BrainClient) async throws {
    let health = try await brain.health()
    guard health.brain == "fake" else { throw NotTheFakeBrain(found: health.brain) }
}

@Suite("The guard of the tests that run against a named brain")
struct FakeBrainGuard {
    @Test("a brain that is not the fake one is asked how it is, and nothing else")
    func notTheFakeBrain() async throws {
        let server = try await MiniServer { _, peer in
            await peer.respond(status: 200, json: #"{"version":"0.1.0","brain":"claude-code","model":"fast","signedIn":true}"#)
        }
        defer { server.stop() }
        let brain = HTTPBrainClient(baseURL: server.baseURL, token: "test-token")
        await #expect(throws: NotTheFakeBrain.self) { try await requireFakeBrain(brain) }
        #expect(server.requests.map(\.path) == ["/health"])
    }

    @Test("the fake brain passes")
    func theFakeBrain() async throws {
        try await requireFakeBrain(FakeBrain())
    }
}
