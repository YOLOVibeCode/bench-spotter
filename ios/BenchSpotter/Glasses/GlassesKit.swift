import Foundation
import MWDATCore
import Synchronization

/// Starts Meta's kit, once.
///
/// The kit must be started exactly once, at launch, before anything else touches it. When that fails, the
/// kit's own entry point stops the app the moment it is used. So everything in this folder asks here first
/// and never reaches for the kit when `state` is not `ready`.
enum GlassesKit {
    private static let held = Mutex<GlassesStatus.Kit>(.notConfigured)

    static var state: GlassesStatus.Kit {
        held.withLock { $0 }
    }

    /// Call at launch. Calling it again does nothing.
    @discardableResult
    static func configure() -> GlassesStatus.Kit {
        held.withLock { state in
            guard state == .notConfigured else { return state }
            do throws(WearablesError) {
                try Wearables.configure()
                state = .ready
            } catch {
                // Something else got there first: a test, or the simulated glasses. That is as good.
                state = error == .alreadyConfigured ? .ready : .failed(error.description)
            }
            return state
        }
    }

    /// The kit, or `nil` when it did not start.
    static var wearables: (any WearablesInterface)? {
        state == .ready ? Wearables.shared : nil
    }

    /// True for the links the Meta AI app sends back after registration or a permission request. Only these
    /// go to the kit; the app's other links (the pairing link) do not.
    static func isCallback(_ url: URL) -> Bool {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.contains { $0.name == "metaWearablesAction" } ?? false
    }
}

/// Why a part of the glasses layer is being set up on a session.
enum AttachReason: Sendable, Equatable {
    /// A new session has its camera stream running.
    case started
    /// The session was paused and runs again.
    case resumed
    /// A full photo was taken. It takes the other features down with it.
    case afterPhoto
}

/// A part that lives on a glasses session and has to be set up again whenever the session comes back: the
/// glasses' speech recognition, the double tap and the capture button.
///
/// These are beta in the kit and fragile. Added before the camera stream is running they fail for good, and
/// they do not come back by themselves after a pause or a full photo. `GlassesLink` therefore calls `attach`
/// only when the stream is streaming, and calls it again after every resume and every photo.
protocol GlassesFeature: AnyObject, Sendable {
    func attach(to session: DeviceSession, reason: AttachReason) async
    /// The session is over. Drop everything that belonged to it.
    func detach() async
}
