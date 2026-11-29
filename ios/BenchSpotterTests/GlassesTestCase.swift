import Foundation
import SpotterCore
import Synchronization
import XCTest

@testable import BenchSpotter

/// The start of every test that needs glasses: simulated glasses that are switched on, unfolded, worn and
/// showing the test pictures, and a fresh `GlassesLink`. Nothing here needs real glasses, a brain or Claude.
///
/// These tests run inside the app on a simulator. Meta's kit will not start anywhere else.
@MainActor
class GlassesTestCase: XCTestCase {
    private(set) var glasses: SimulatedGlasses!
    private(set) var link: GlassesLink!
    private(set) var events: EventLog!

    /// The link's numbers, with the waits cut short so a test does not sit still for long.
    var config: GlassesConfig {
        var config = GlassesConfig()
        config.captureDoublePressSeconds = 0.3
        config.reconnectEverySeconds = 0.3
        config.speechQuietSeconds = 0.6
        return config
    }

    /// False for the tests that want to start with the app not registered or nothing allowed.
    var startsRegistered: Bool { true }

    override func setUp() async throws {
        XCTAssertEqual(GlassesKit.configure(), .ready, "Meta's kit did not start in the test host")
        SimulatedGlasses.turnOn(registered: startsRegistered)
        glasses = try await SimulatedGlasses.pair(waitingUntilUsable: startsRegistered)
        XCTAssertTrue(glasses.useBundledPictures(), "the test pictures are not in the app: run ios/scripts/make-fixtures.swift")
        link = GlassesLink(config: config)
        events = EventLog(link.events())
    }

    override func tearDown() async throws {
        events?.stop()
        await link?.shutDown()
        await SimulatedGlasses.turnOff()
        link = nil
        glasses = nil
        events = nil
    }

    /// Writes a line into the test log, at once. These lines are the numbers a run measured.
    nonisolated func report(_ line: String) {
        FileHandle.standardError.write(Data("SPOTTER \(line)\n".utf8))
    }

    /// Waits until the glasses' recogniser is listening (or, with false, has stopped).
    @discardableResult
    func glassesListen(_ on: Bool = true, within seconds: TimeInterval = 5) async -> Bool {
        let glasses = self.glasses!
        return await waitUntil(seconds: seconds) { glasses.isListening == on }
    }

    /// Waits until the link's status fits. Fails the test when it does not get there.
    @discardableResult
    func status(
        within seconds: TimeInterval = 5, _ what: String, file: StaticString = #filePath, line: UInt = #line,
        _ fits: @escaping @Sendable (GlassesStatus) -> Bool
    ) async -> GlassesStatus {
        let link = self.link!
        let reached = await waitUntil(seconds: seconds) { fits(await link.status) }
        let now = await link.status
        XCTAssertTrue(reached, "\(what). The status was: \(now)", file: file, line: line)
        return now
    }
}

/// Writes down what a stream sends, so a test can wait for it and read it back.
final class Log<Value: Sendable>: Sendable {
    private let seen = Mutex<[Value]>([])
    private let reading: Mutex<Task<Void, Never>?>

    init(_ stream: AsyncStream<Value>) {
        reading = Mutex(nil)
        let task = Task { [weak self] in
            for await value in stream { self?.seen.withLock { $0.append(value) } }
        }
        reading.withLock { $0 = task }
    }

    var all: [Value] {
        seen.withLock { $0 }
    }

    func stop() {
        reading.withLock { $0?.cancel() }
    }

    /// Everything so far, and forgets it.
    func take() -> [Value] {
        seen.withLock { seen in
            let all = seen
            seen = []
            return all
        }
    }

    /// Waits until what was written down fits.
    @discardableResult
    func wait(_ seconds: TimeInterval = 5, until fits: @escaping @Sendable ([Value]) -> Bool) async -> Bool {
        await waitUntil(seconds: seconds) { fits(self.all) }
    }
}

typealias EventLog = Log<GlassesEvent>

extension Log where Value: Equatable {
    /// Checks that exactly these values were seen, in this order. What a stream sends arrives a moment after
    /// it was sent, so this waits a little for the list to fit before it compares.
    func expect(
        _ expected: [Value], _ message: String = "", within seconds: TimeInterval = 2, file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        await wait(seconds) { $0 == expected }
        XCTAssertEqual(all, expected, message, file: file, line: line)
    }

    /// Waits until this value has been seen.
    func waitFor(_ value: Value, within seconds: TimeInterval = 5) async -> Bool {
        await wait(seconds) { $0.contains(value) }
    }
}
