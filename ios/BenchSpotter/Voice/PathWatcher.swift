import Foundation
import Network
import SpotterCore
import Synchronization

/// What the phone's network looks like at one moment. No addresses and no network names: only kinds.
struct PathSnapshot: Sendable, Equatable {
    /// The phone has a way out at all.
    var usable = false
    var wifi = false
    var mobile = false
    /// A tunnel, such as a private network app sets up.
    var tunnel = false
    var wired = false
    /// The phone counts this way out as costly (the mobile network, a hotspot).
    var expensive = false

    /// A few words for the screen: "Wi-Fi + tunnel".
    var summary: String {
        guard usable else { return "no network" }
        var parts: [String] = []
        if wifi { parts.append("Wi-Fi") }
        if mobile { parts.append("mobile") }
        if wired { parts.append("cable") }
        if tunnel { parts.append("tunnel") }
        return parts.isEmpty ? "a network" : parts.joined(separator: " + ")
    }
}

/// Watches the phone's network and says when it is gone and when it is back.
///
/// The session runner turns "gone" into the "connection lost" tone and a waiting session, and "back" into
/// the "listening" tone. It is also the measuring tool for README question U2: which networks the phone
/// uses while the glasses' camera runs.
///
/// It only knows whether the phone has a way out. Whether the brain answers is a different question, and
/// the brain client answers that one.
final class PathWatcher: Sendable {
    private let monitor = NWPathMonitor()
    private let hub = Broadcast<PathSnapshot>()
    private let held = Mutex<(snapshot: PathSnapshot?, changes: Int, started: Bool)>((nil, 0, false))

    /// The newest snapshot. `nil` until the system has reported once.
    var snapshot: PathSnapshot? {
        held.withLock { $0.snapshot }
    }

    /// How often the network has changed since `start`.
    var changes: Int {
        held.withLock { $0.changes }
    }

    /// Every change from now on.
    func changesStream() -> AsyncStream<PathSnapshot> {
        hub.stream(keeping: .bufferingNewest(32))
    }

    func start() {
        let first = held.withLock { state in
            let first = !state.started
            state.started = true
            return first
        }
        guard first else { return }
        monitor.pathUpdateHandler = { [weak self] path in
            let now = PathSnapshot(
                usable: path.status == .satisfied, wifi: path.usesInterfaceType(.wifi),
                mobile: path.usesInterfaceType(.cellular), tunnel: path.usesInterfaceType(.other),
                wired: path.usesInterfaceType(.wiredEthernet), expensive: path.isExpensive)
            guard let self else { return }
            let changed = self.held.withLock { state in
                guard state.snapshot != now else { return false }
                if state.snapshot != nil { state.changes += 1 }
                state.snapshot = now
                return true
            }
            if changed { self.hub.send(now) }
        }
        monitor.start(queue: DispatchQueue(label: "benchspotter.network"))
    }

    func stop() {
        monitor.cancel()
        hub.finish()
    }

    /// "Gone" and "back", with short gaps left out: the network has to be gone for `lostSeconds` before it
    /// counts. `true` means the network is there. Nothing is sent until it has been gone once.
    func reachability(lostSeconds: TimeInterval, clock: any SpotterClock = SystemClock()) -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let task = Task { [weak self] in
                var filter = LossFilter(lostSeconds: lostSeconds)
                while !Task.isCancelled {
                    // `nil` here means the watcher itself is gone.
                    guard let seen = self.map({ $0.snapshot }) else { break }
                    if let seen, let change = filter.take(usable: seen.usable, now: clock.now()) {
                        continuation.yield(change)
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Decides when a network that went away counts as gone. Time is passed in, so a test is exact.
struct LossFilter: Sendable {
    let lostSeconds: TimeInterval
    /// What was last said: true for "there".
    private(set) var reported = true
    private var goneSince: TimeInterval?

    init(lostSeconds: TimeInterval) {
        self.lostSeconds = lostSeconds
    }

    /// Give it what the network looks like now. It answers with what to say, or `nil` for "nothing new".
    mutating func take(usable: Bool, now: TimeInterval) -> Bool? {
        if usable {
            goneSince = nil
            guard !reported else { return nil }
            reported = true
            return true
        }
        let since = goneSince ?? now
        goneSince = since
        guard reported, now - since >= lostSeconds else { return nil }
        reported = false
        return false
    }
}
