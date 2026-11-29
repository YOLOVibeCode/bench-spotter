import Foundation
import MWDATCore
import SpotterCore

/// "Hey Meta, start Bench Spotter" (beta in the kit).
///
/// The Meta AI app opens this app and then sends a launch request. Every request has to be answered exactly
/// once, or the Meta AI app is left waiting. So each one is answered at once, and only then is the app told:
/// `GlassesLink.events()` gets `voiceStart`, which starts a session loop that was not running.
///
/// This lives at app scope, not inside a session: a request can arrive when nothing else is running. It needs
/// no session and no permission, but it does need the app to be registered, and a project in Meta's
/// Wearables Developer Center (README, "Setup only the owner can do").
@MainActor
final class VoiceStart {
    private let link: GlassesLink
    private var kitStream: VoiceInvocationsStream?
    private var tokens: ListenerTokenBag?
    private var following: Task<Void, Never>?
    private var answering: Task<Void, Never>?
    private var retrying: Task<Void, Never>?
    private var listeningOn: String?
    private var wait = 0.5

    /// Launch requests that arrived.
    private(set) var requests = 0
    /// How many of them the Meta AI app took an answer for. Each request is answered once.
    private(set) var answered = 0
    /// What the kit said when listening for requests failed. `nil` when all is well.
    private(set) var lastError: String?

    init(link: GlassesLink) {
        self.link = link
    }

    /// True while the kit is listening for launch requests from a pair of glasses.
    var isListening: Bool { listeningOn != nil }

    /// Starts following the glasses. Listening begins as soon as the app is registered and glasses are in
    /// reach, and begins again whenever the glasses change or the kit drops it.
    func open() {
        guard following == nil else { return }
        following = Task { [weak self, link] in
            for await status in await link.statuses() { self?.follow(status) }
        }
    }

    func close() {
        following?.cancel()
        following = nil
        retrying?.cancel()
        retrying = nil
        shut()
    }

    private func follow(_ status: GlassesStatus) {
        // Listening before the app is registered is known to fail and stay failed.
        guard status.kit == .ready, status.registration == .registered else {
            shut()
            return
        }
        guard let glasses = status.glasses, glasses.connected else {
            listeningOn = nil
            return
        }
        if listeningOn != glasses.id { listen(on: glasses.id) }
    }

    private func listen(on id: String) {
        guard let wearables = GlassesKit.wearables else { return }
        do {
            let stream: VoiceInvocationsStream
            if let kitStream {
                stream = kitStream
                stream.stop()
            } else {
                stream = try VoiceInvocationsStream(wearables: wearables)
                let tokens = ListenerTokenBag()
                let (launches, launchesIn) = AsyncStream.makeStream(of: LaunchApp.self)
                stream.invocationsPublisher.listen { invocation in
                    // The only kind of request there is today.
                    if let launch = invocation as? LaunchApp { launchesIn.yield(launch) }
                }.store(in: tokens)
                stream.errorPublisher.listen { [weak self] error in
                    Task { @MainActor in self?.dropped(error.description) }
                }.store(in: tokens)
                answering = Task { [weak self] in
                    for await launch in launches { await self?.answer(launch) }
                }
                kitStream = stream
                self.tokens = tokens
            }
            try stream.start(deviceIdentifier: id)
            listeningOn = id
            lastError = nil
            wait = 0.5
        } catch {
            dropped(String(describing: error))
        }
    }

    /// Answer first, once, and act second.
    private func answer(_ launch: LaunchApp) async {
        requests += 1
        if await launch.responseHandle.sendSuccess(actionOutput: nil) { answered += 1 }
        link.emit(.voiceStart)
    }

    /// The kit stopped listening. It says so only here. Try again, a little later each time.
    private func dropped(_ why: String) {
        lastError = why
        listeningOn = nil
        guard following != nil, retrying == nil else { return }
        let seconds = wait
        wait = min(30, wait * 2)
        retrying = Task { [weak self, link] in
            try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
            guard !Task.isCancelled else { return }
            let status = await link.status
            self?.retrying = nil
            self?.follow(status)
        }
    }

    private func shut() {
        kitStream?.stop()
        listeningOn = nil
    }
}
