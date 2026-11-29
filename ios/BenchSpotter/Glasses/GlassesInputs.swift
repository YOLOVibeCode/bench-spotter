import Foundation
import MWDATCore
import MWDATInputs
import SpotterCore

/// The double tap on the temple and the capture button (beta in the kit), turned into `GlassesEvent`s.
///
/// What the wearer can and cannot do with a hand:
/// - A double tap arrives here. So does the capture button: short press, hold, double press.
/// - A single tap pauses the session and tap-and-hold stops it. Neither arrives here; `GlassesLink` sees
///   only that the session paused or stopped.
///
/// A double press of the capture button arrives as two things: first a short press, then the double press.
/// So a short press is held back for a moment, and dropped when the double press follows.
actor GlassesInputs: GlassesFeature {
    private let config: GlassesConfig
    private let emit: @Sendable (GlassesEvent) -> Void
    private let onActive: @Sendable (Bool) -> Void

    private var inputs: Inputs?
    private var reader: Task<Void, Never>?
    private var tokens: ListenerTokenBag?
    private var heldShortPress: Task<Void, Never>?
    private var heldPress = 0
    private var lastError: String?

    /// - Parameters:
    ///   - emit: where the events go.
    ///   - onActive: told whenever the glasses start or stop sending taps and presses.
    init(
        config: GlassesConfig, emit: @escaping @Sendable (GlassesEvent) -> Void,
        onActive: @escaping @Sendable (Bool) -> Void = { _ in }
    ) {
        self.config = config
        self.emit = emit
        self.onActive = onActive
    }

    /// What the kit said when the taps and presses could not be had. `nil` when all is well.
    var problem: String? { lastError }

    var isActive: Bool { inputs?.state == .active }

    func attach(to session: DeviceSession, reason: AttachReason) async {
        await drop()
        // One that is still attached has to go first: adding a second one is refused.
        try? session.removeInputs()
        let made: Inputs?
        do throws(DeviceSessionError) {
            // The taps, the capture button and the action button. Asking for a narrower set is known to give
            // nothing at all. `consumeBack` keeps a "back" swipe from ending the session.
            made = try session.addInputs(
                configuration: InputsConfiguration(sources: [.captouch, .captureButton, .actionButton], consumeBack: true))
        } catch {
            lastError = error.description
            onActive(false)
            return
        }
        guard let made else {
            lastError = "the session gave no inputs"
            onActive(false)
            return
        }
        lastError = nil
        inputs = made
        let tokens = ListenerTokenBag()
        self.tokens = tokens
        let onActive = self.onActive
        made.statePublisher.listen { onActive($0 == .active) }.store(in: tokens)
        made.errorPublisher.listen { [weak self] error in
            Task { await self?.failed(error.description) }
        }.store(in: tokens)
        reader = Task { [weak self] in
            for await event in made.events { await self?.handle(event) }
        }
        // The publisher tells of changes only. It may be active already.
        onActive(made.state == .active)
    }

    func detach() async {
        await drop()
        onActive(false)
    }

    private func drop() async {
        reader?.cancel()
        reader = nil
        heldShortPress?.cancel()
        heldShortPress = nil
        inputs = nil
        await tokens?.cancelAll()
        tokens = nil
    }

    private func failed(_ why: String) {
        lastError = why
    }

    private func handle(_ event: InputEvent) {
        switch event {
        case .select:
            emit(.doubleTap)
        case .capture(let press, _, _):
            switch press {
            case .shortPress:
                // An earlier short press that is still held back was a press of its own.
                releaseShortPress()
                heldPress += 1
                heldShortPress = Task { [weak self, press = heldPress, wait = config.captureDoublePressSeconds] in
                    try? await Task.sleep(for: .milliseconds(Int(wait * 1000)))
                    guard !Task.isCancelled else { return }
                    await self?.releaseShortPress(only: press)
                }
            case .doublePress:
                heldShortPress?.cancel()
                heldShortPress = nil
                emit(.captureButton(.double))
            case .hold:
                emit(.captureButton(.hold))
            @unknown default:
                break
            }
        case .nav, .back, .button, .drag:
            break
        @unknown default:
            break
        }
    }

    /// Lets the held short press through. With `only`, just when it is still that one.
    private func releaseShortPress(only press: Int? = nil) {
        guard heldShortPress != nil, press == nil || press == heldPress else { return }
        heldShortPress?.cancel()
        heldShortPress = nil
        emit(.captureButton(.short))
    }
}
