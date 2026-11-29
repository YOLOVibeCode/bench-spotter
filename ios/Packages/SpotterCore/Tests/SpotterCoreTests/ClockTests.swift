import Foundation
import SpotterCoreTesting
import Testing
@testable import SpotterCore

@Suite("Clocks")
struct ClockTests {
    @Test("the hand-moved clock only moves when it is moved")
    func manualNow() {
        let clock = ManualClock(now: 50)
        #expect(clock.now() == 50)
        clock.advance(by: 2.5)
        #expect(clock.now() == 52.5)
        clock.advance(by: -1)  // never backwards
        #expect(clock.now() == 52.5)
    }

    @Test("a sleeper on the hand-moved clock wakes when its time has come, not before")
    func manualSleep() async throws {
        let clock = ManualClock()
        let woke = EventRecorder()
        let sleeper = Task {
            try await clock.sleep(seconds: 3)
            woke.add("woke at \(clock.now() - 1000)")
        }
        while clock.sleepers == 0 { await Task.yield() }
        clock.advance(by: 2)
        for _ in 0..<50 { await Task.yield() }
        #expect(woke.events == [])
        clock.advance(by: 1.5)
        try await sleeper.value
        #expect(woke.events == ["woke at 3.5"])
        #expect(clock.sleepers == 0)
    }

    @Test("a cancelled sleeper stops sleeping")
    func manualCancel() async {
        let clock = ManualClock()
        let sleeper = Task { try await clock.sleep(seconds: 3) }
        while clock.sleepers == 0 { await Task.yield() }
        sleeper.cancel()
        let result = await sleeper.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(clock.sleepers == 0)
        // Cancelled before it began: it never falls asleep.
        let early = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await clock.sleep(seconds: 3)
        }
        let earlyResult = await early.result
        #expect(throws: CancellationError.self) { try earlyResult.get() }
        #expect(clock.sleepers == 0)
    }

    @Test("a sleep of no length returns at once")
    func manualZero() async throws {
        try await ManualClock().sleep(seconds: 0)
    }

    @Test("the real clock goes forward, and every copy of it tells the same time")
    func system() async throws {
        let one = SystemClock(), other = SystemClock()
        let before = one.now()
        try await one.sleep(seconds: 0.02)
        let after = other.now()
        #expect(after - before >= 0.02)
        #expect(after - before < 2)
        #expect(abs(one.now() - other.now()) < 0.01)
    }

    @Test("work that takes too long gives way to the fallback")
    func firstResultTimesOut() async throws {
        let clock = ManualClock()
        async let slow = firstResult(within: 2, on: clock, otherwise: "too late") {
            try? await Task.sleep(for: .seconds(60))
            return "done"
        }
        while clock.sleepers == 0 { await Task.yield() }
        clock.advance(by: 2)
        #expect(await slow == "too late")

        let quick = await firstResult(within: 2, on: clock, otherwise: "too late") { "done" }
        #expect(quick == "done")
        #expect(clock.sleepers == 0)
    }
}
