import Foundation

/// One of the four things a session needs, for the card at the top of the Session screen. Worked out from what
/// the app already knows: nothing is asked of the glasses or the brain to fill it in.
struct SetupStep: Identifiable, Equatable {
    enum Kind: String, CaseIterable {
        case brain, glasses, camera, microphone
    }

    enum State: Equatable {
        case done
        /// Still to do, on the phone.
        case toDo
        /// Not known yet: the glasses say what is allowed only while they are in reach.
        case unknown
    }

    /// Where the owner goes to do it.
    enum Place: Equatable {
        /// The Brain part of Settings.
        case brain
        /// The Glasses page of Settings.
        case glassesPage
    }

    let kind: Kind
    let state: State
    let words: String
    var id: Kind { kind }

    var title: String {
        switch kind {
        case .brain: return "Brain"
        case .glasses: return "Glasses registered"
        case .camera: return "Camera allowed"
        case .microphone: return "Microphone allowed"
        }
    }

    var place: Place { kind == .brain ? .brain : .glassesPage }

    /// The steps, in the order they are done.
    static func steps(brainAddress: String?, brainReady: Bool?, glasses: GlassesStatus) -> [SetupStep] {
        [brain(address: brainAddress, ready: brainReady), registration(glasses.registration),
         grant(.camera, glasses.camera), grant(.microphone, glasses.microphone)]
    }

    /// The card is shown while something is still to do. Steps that are only not known yet do not keep it up:
    /// with the glasses out of reach it would never go.
    static func cardShows(_ steps: [SetupStep]) -> Bool {
        steps.contains { $0.state == .toDo }
    }

    private static func brain(address: String?, ready: Bool?) -> SetupStep {
        guard address != nil else {
            return SetupStep(kind: .brain, state: .toDo, words: "Not paired. Paste the pairing link in Settings.")
        }
        switch ready {
        case true?: return SetupStep(kind: .brain, state: .done, words: "Paired, and it answers.")
        case false?: return SetupStep(kind: .brain, state: .toDo, words: "Paired, but it did not answer. Check it in Settings.")
        case nil: return SetupStep(kind: .brain, state: .unknown, words: "Paired. Not checked yet.")
        }
    }

    private static func registration(_ registration: GlassesStatus.Registration) -> SetupStep {
        switch registration {
        case .registered: return SetupStep(kind: .glasses, state: .done, words: "Registered with the Meta AI app.")
        case .registering: return SetupStep(kind: .glasses, state: .toDo, words: "Registering: finish it in the Meta AI app.")
        case .unknown: return SetupStep(kind: .glasses, state: .unknown, words: "Not known yet.")
        case .unavailable, .available: return SetupStep(kind: .glasses, state: .toDo, words: "Not registered yet. One press, on the Glasses page.")
        }
    }

    private static func grant(_ kind: Kind, _ grant: GlassesStatus.Grant) -> SetupStep {
        switch grant {
        case .granted: return SetupStep(kind: kind, state: .done, words: "Allowed in the Meta AI app.")
        case .denied: return SetupStep(kind: kind, state: .toDo, words: "Not allowed yet. One press, on the Glasses page.")
        case .unknown: return SetupStep(kind: kind, state: .unknown, words: "Not known until the glasses are in reach.")
        }
    }
}
