import Foundation
import SpotterCore
import Synchronization

/// Puts everything that can make a session wait into one stream of events for SpotterCore's loop.
///
/// The loop knows two ways of waiting, "paused" and "connection lost", and one event that ends each. But a
/// session can wait for more than one reason at a time: the glasses were tapped, the glasses are out of
/// reach, the phone's network is gone, a call has taken the sound. The gate keeps the list of reasons and
/// tells the loop only what it needs to hear:
///
/// | The list of reasons goes from | The loop is told |
/// |---|---|
/// | empty to a "paused" kind (a tap on the temple, a call) | `sessionPaused` |
/// | empty, or paused, to a "lost" kind (glasses out of reach, no network, no headset) | `connectionLost` |
/// | anything to empty | `sessionResumed` |
///
/// So the "listening" tone comes back only when every reason is gone. The double tap, the capture button and
/// the end of the session go straight through. "Hey Meta, start ..." is not passed on: a session is running.
///
/// One gate is made for one session. Whoever starts reading `events()` late is first told what the state
/// already is, so nothing that happened while the brain was starting is missed.
final class SessionGate: GlassesEvents, Sendable {

    /// Why a session waits.
    enum Reason: String, Sendable, CaseIterable, Comparable {
        /// One tap on the temple, or the app paused the glasses session.
        case glassesPaused
        /// A call, Siri or another app has the phone's sound.
        case soundTaken
        /// The glasses are out of reach or switched off.
        case glassesLost
        /// The phone has no network at all.
        case noNetwork
        /// The "headset" set-up, and the microphone in use is no longer a Bluetooth one.
        case headsetGone

        /// True for the reasons that sound like "connection lost".
        var isLoss: Bool {
            self == .glassesLost || self == .noNetwork || self == .headsetGone
        }

        /// A few words for the screen.
        var words: String {
            switch self {
            case .glassesPaused: return "the glasses are paused"
            case .soundTaken: return "something else has the phone's sound"
            case .glassesLost: return "the glasses are out of reach"
            case .noNetwork: return "the phone has no network"
            case .headsetGone: return "the glasses are not the microphone"
            }
        }

        static func < (left: Reason, right: Reason) -> Bool {
            left.rawValue < right.rawValue
        }
    }

    private enum Told: Sendable { case nothing, paused, lost }

    private struct State: Sendable {
        var reasons: Set<Reason> = []
        var told = Told.nothing
        var stopped = false
        var readers: [UUID: AsyncStream<GlassesEvent>.Continuation] = [:]
        var watchers: [UUID: AsyncStream<Set<Reason>>.Continuation] = [:]
    }

    private let state = Mutex(State())

    /// The reasons the session is waiting for, now.
    var reasons: Set<Reason> {
        state.withLock { $0.reasons }
    }

    // MARK: - What the loop reads

    func events() -> AsyncStream<GlassesEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: GlassesEvent.self)
        let id = UUID()
        state.withLock { state in
            // First what the state already is.
            switch state.told {
            case .nothing: break
            case .paused: continuation.yield(.sessionPaused)
            case .lost: continuation.yield(.connectionLost)
            }
            if state.stopped {
                continuation.yield(.sessionStopped)
                continuation.finish()
            } else {
                state.readers[id] = continuation
            }
        }
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { $0.readers[id] = nil }
        }
        return stream
    }

    /// The list of reasons, now and on every change. For the screen.
    func reasonChanges() -> AsyncStream<Set<Reason>> {
        let (stream, continuation) = AsyncStream.makeStream(of: Set<Reason>.self, bufferingPolicy: .bufferingNewest(16))
        let id = UUID()
        state.withLock { state in
            continuation.yield(state.reasons)
            state.watchers[id] = continuation
        }
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { $0.watchers[id] = nil }
        }
        return stream
    }

    // MARK: - What the session runner puts in

    /// An event from the glasses.
    func take(_ event: GlassesEvent) {
        switch event {
        case .sessionPaused:
            change { $0.insert(.glassesPaused) }
        case .sessionResumed, .sessionStarted:
            // A session that runs is neither paused nor lost.
            change {
                $0.remove(.glassesPaused)
                $0.remove(.glassesLost)
            }
        case .connectionLost:
            change {
                $0.remove(.glassesPaused)
                $0.insert(.glassesLost)
            }
        case .sessionStopped:
            let readers = state.withLock { state -> [AsyncStream<GlassesEvent>.Continuation] in
                guard !state.stopped else { return [] }
                state.stopped = true
                let readers = Array(state.readers.values)
                state.readers = [:]
                return readers
            }
            for reader in readers {
                reader.yield(.sessionStopped)
                reader.finish()
            }
        case .doubleTap, .captureButton:
            send(event)
        case .voiceStart:
            break
        }
    }

    /// A reason from somewhere else: the network, the phone's sound.
    func set(_ reason: Reason, _ on: Bool) {
        change { reasons in
            if on { reasons.insert(reason) } else { reasons.remove(reason) }
        }
    }

    /// Ends every stream. The session is over.
    func close() {
        let (readers, watchers) = state.withLock { state in
            let all = (Array(state.readers.values), Array(state.watchers.values))
            state.readers = [:]
            state.watchers = [:]
            state.stopped = true
            return all
        }
        for reader in readers { reader.finish() }
        for watcher in watchers { watcher.finish() }
    }

    // MARK: - The rule

    private func change(_ edit: (inout Set<Reason>) -> Void) {
        state.withLock { state in
            let before = state.reasons
            edit(&state.reasons)
            guard state.reasons != before else { return }
            for watcher in state.watchers.values { watcher.yield(state.reasons) }

            let event: GlassesEvent?
            if state.reasons.isEmpty {
                event = state.told == .nothing ? nil : .sessionResumed
                state.told = .nothing
            } else if state.reasons.contains(where: \.isLoss) {
                event = state.told == .lost ? nil : .connectionLost
                state.told = .lost
            } else {
                // Only "paused" kinds are left. When the loop was told "lost" it stays that way until
                // everything is clear: one tone for going away, one for coming back.
                event = state.told == .nothing ? .sessionPaused : nil
                if state.told == .nothing { state.told = .paused }
            }
            if let event, !state.stopped {
                for reader in state.readers.values { reader.yield(event) }
            }
        }
    }

    private func send(_ event: GlassesEvent) {
        state.withLock { state in
            guard !state.stopped else { return }
            for reader in state.readers.values { reader.yield(event) }
        }
    }
}
