import Foundation
import MWDATCore

/// How the camera picture travels from the glasses to the phone.
///
/// From version 1.2.0 Meta's kit can carry the stream over a direct Wi-Fi Aware link (experimental, iOS 26.5 or
/// later), so the phone stays on its own Wi-Fi network and can still reach the brain while the camera runs. The
/// first time, the kit asks to pair, with a code that the phone shows. Without a pairing the kit uses the Wi-Fi
/// network the glasses host, which the phone joins for each stream, as it did before. Nobody has tried either
/// on the owner's glasses (README, U2), so it is a setting.
enum CameraLink: String, Codable, Sendable, CaseIterable {
    /// Pair over Wi-Fi Aware when the kit asks and the phone is in the owner's hand.
    case wifiAware
    /// Turn every pairing request down at once: the glasses' own network every time.
    case hotspot

    var words: String {
        switch self {
        case .wifiAware: return "Wi-Fi Aware: the phone stays on your Wi-Fi"
        case .hotspot: return "The glasses' hotspot: the phone joins it"
        }
    }
}

/// One request from the kit to pair the camera link over Wi-Fi Aware. The kit's own handle cannot be made
/// outside the kit, so tests hand in their own.
protocol LinkPairingRequest: Sendable {
    /// The code to show on the phone.
    var code: String { get }
    /// The glasses it is for.
    var device: String { get }
    /// The owner said yes: the phone's own pairing window opens.
    func confirm() async
    /// No pairing: the kit falls back to the glasses' hotspot.
    func cancel() async
}

/// What the kit said about pairing, in the app's own words.
enum LinkPairingUpdate: Sendable {
    case asks(any LinkPairingRequest)
    case finished(LinkPairingOutcome, device: String)

    /// `nil` for something a later kit may say that this app does not know yet.
    init?(_ state: WiFiAwarePairingState) {
        switch state {
        case .awaitingConfirmation(let handle):
            self = .asks(KitLinkPairingRequest(handle: handle))
        case .finished(let result):
            switch result {
            case .succeeded(let device): self = .finished(.succeeded, device: device)
            case .failed(let device): self = .finished(.failed, device: device)
            case .cancelled(let device): self = .finished(.cancelled, device: device)
            @unknown default: return nil
            }
        @unknown default:
            return nil
        }
    }
}

enum LinkPairingOutcome: String, Sendable {
    case succeeded, failed, cancelled
}

/// The kit's handle behind the app's own face. Both of its actions must be called on the main thread.
private struct KitLinkPairingRequest: LinkPairingRequest {
    let handle: WiFiAwarePairingHandle

    var code: String { handle.pairingCode }
    var device: String { handle.deviceIdentifier }

    func confirm() async {
        await MainActor.run { handle.confirm() }
    }

    func cancel() async {
        await MainActor.run { handle.cancel() }
    }
}

/// Where the camera link stands, as the screens show it. It holds the code only while the phone shows it.
enum LinkPairingState: Sendable, Equatable {
    /// The kit has not asked in this run of the app: the glasses are paired from before, the phone is older
    /// than iOS 26.5, or no stream has started yet.
    case notAsked
    /// The kit asked. The phone shows the code and waits for "Pair" or "Use the hotspot".
    case waiting(code: String)
    /// The owner pressed "Pair". The phone's own pairing window is up.
    case confirming
    case paired
    /// The kit uses the glasses' hotspot for now, and why.
    case hotspot(HotspotReason)
    /// The pairing was tried and did not work. The kit falls back to the hotspot.
    case failed

    enum HotspotReason: String, Sendable {
        /// The setting says so.
        case setting
        /// The kit asked while the app was not in front (a locked phone in a pocket). Nobody could read the
        /// code, so the request was turned down at once rather than leave the session waiting for a minute.
        case notInFront = "not-in-front"
        /// The owner pressed "Use the hotspot", or closed the phone's pairing window.
        case owner
        /// Nobody answered, and the kit gave up after its minute.
        case timedOut = "timed-out"
    }

    /// The owner is being asked, or is pairing. A camera stream that is starting waits for this to end.
    var busy: Bool {
        switch self {
        case .waiting, .confirming: return true
        default: return false
        }
    }

    /// A short word for logs, the status file and the First run results. Never the code.
    var code: String {
        switch self {
        case .notAsked: return "not-asked"
        case .waiting: return "waiting"
        case .confirming: return "confirming"
        case .paired: return "paired"
        case .hotspot(let why): return "hotspot (\(why.rawValue))"
        case .failed: return "failed"
        }
    }

    /// For the screen.
    var words: String {
        switch self {
        case .notAsked: return "not asked yet"
        case .waiting: return "waiting for you to pair"
        case .confirming: return "pairing"
        case .paired: return "Wi-Fi Aware, paired"
        case .hotspot(.setting): return "the glasses' hotspot (setting)"
        case .hotspot(.notInFront): return "the glasses' hotspot (asked while the phone was put away)"
        case .hotspot(.owner): return "the glasses' hotspot (you chose it)"
        case .hotspot(.timedOut): return "the glasses' hotspot (nobody answered)"
        case .failed: return "pairing failed; the glasses' hotspot"
        }
    }
}

/// The rules for a pairing request, with no kit and no clock, so that they can be tested on their own.
/// `GlassesLink` holds one and carries out what it says.
struct LinkPairingRules: Sendable {
    enum Action: Equatable, Sendable {
        case nothing, confirm, cancel
    }

    private(set) var state = LinkPairingState.notAsked
    /// The glasses the request on the screen is for.
    private(set) var device: String?

    /// The kit asks to pair.
    mutating func asked(code: String, device: String, link: CameraLink, inFront: Bool) -> Action {
        self.device = device
        switch link {
        case .hotspot:
            state = .hotspot(.setting)
            return .cancel
        case .wifiAware:
            guard inFront else {
                state = .hotspot(.notInFront)
                return .cancel
            }
            state = .waiting(code: code)
            return .nothing
        }
    }

    /// The owner pressed "Pair" (`pair` true) or "Use the hotspot". Only a request on the screen is answered.
    mutating func ownerSaid(pair: Bool) -> Action {
        guard case .waiting = state else { return .nothing }
        if pair {
            state = .confirming
            return .confirm
        }
        state = .hotspot(.owner)
        return .cancel
    }

    /// The kit says how it ended.
    mutating func finished(_ outcome: LinkPairingOutcome, device: String) {
        // Word about other glasses, or about a request that was replaced, changes nothing here.
        guard device == self.device else { return }
        switch outcome {
        case .succeeded:
            state = .paired
        case .failed:
            state = .failed
        case .cancelled:
            switch state {
            case .waiting: state = .hotspot(.timedOut)
            case .confirming: state = .hotspot(.owner)
            default: break  // turned down by this app already; the reason stays
            }
        }
        self.device = nil
    }
}
