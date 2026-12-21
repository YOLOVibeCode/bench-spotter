import Foundation
import MWDATCamera
import MWDATCore
import MWDATSpeech

/// What went wrong with the glasses, in words the app can show and speak. The kit's own errors are turned
/// into one of these, so nothing above this layer has to know the kit.
enum GlassesProblem: Error, Sendable, Equatable {
    /// The kit did not start. Nothing with glasses works in this run of the app.
    case kitFailed(String)
    /// The app is not registered with the Meta AI app yet. That is a setup step on the phone.
    case notRegistered
    /// No glasses in reach.
    case noGlasses
    /// The glasses are listed but cannot be used yet.
    case glassesNotReady
    /// The camera has not been allowed in the Meta AI app.
    case cameraNotAllowed
    /// The microphone has not been allowed in the Meta AI app.
    case microphoneNotAllowed
    case tooHot
    case batteryLow
    /// The glasses, or the kit's part on them, need an update.
    case glassesNeedUpdate
    case folded
    /// The glasses are not being worn, so they will not start a session.
    case notWorn
    /// The phone does not let the app use the local network, so the camera stream cannot reach it over Wi-Fi.
    case localNetworkNotAllowed
    /// Registration and permission requests open the Meta AI app. They are refused while a session runs.
    case setupOnly
    case sessionFailed(String)
    case cameraFailed(String)
    /// The glasses' own speech recognition cannot be used.
    case speechUnavailable(String)
    /// The microphones' sound cannot ride on the camera stream here.
    case streamAudioUnavailable(String)
    case registrationFailed(String)

    /// A short name for logs and tests.
    var code: String {
        switch self {
        case .kitFailed: return "kit_failed"
        case .notRegistered: return "not_registered"
        case .noGlasses: return "no_glasses"
        case .glassesNotReady: return "glasses_not_ready"
        case .cameraNotAllowed: return "camera_not_allowed"
        case .microphoneNotAllowed: return "microphone_not_allowed"
        case .tooHot: return "too_hot"
        case .batteryLow: return "battery_low"
        case .glassesNeedUpdate: return "glasses_need_update"
        case .folded: return "folded"
        case .notWorn: return "not_worn"
        case .localNetworkNotAllowed: return "local_network_not_allowed"
        case .setupOnly: return "setup_only"
        case .sessionFailed: return "session_failed"
        case .cameraFailed: return "camera_failed"
        case .speechUnavailable: return "speech_unavailable"
        case .streamAudioUnavailable: return "stream_audio_unavailable"
        case .registrationFailed: return "registration_failed"
        }
    }

    /// One sentence for the ear.
    var say: String {
        switch self {
        case .kitFailed: return "The glasses part of the app did not start. Close the app and open it again."
        case .notRegistered: return "The app is not registered with your glasses yet. Do that on the phone first."
        case .noGlasses: return "I cannot find your glasses. Check that they are on and unfolded."
        case .glassesNotReady: return "Your glasses are not ready yet. Try again in a moment."
        case .cameraNotAllowed: return "The camera is not allowed yet. Allow it on the phone first."
        case .microphoneNotAllowed: return "The microphone is not allowed yet. Allow it on the phone first."
        case .tooHot: return "The glasses are too hot. Give them a rest."
        case .batteryLow: return "The battery of the glasses is too low."
        case .glassesNeedUpdate: return "The glasses need an update. Open the Meta AI app."
        case .folded: return "The glasses were folded."
        case .notWorn: return "Put the glasses on, then start again."
        case .localNetworkNotAllowed:
            return "The phone does not let Bench Spotter use the local network. Allow it in the phone's Settings, under Bench Spotter."
        case .setupOnly: return "That can only be done before a session starts."
        case .sessionFailed: return "The session with the glasses did not start."
        case .cameraFailed: return "The camera of the glasses stopped."
        case .speechUnavailable: return "The glasses cannot listen for words here. Choose another hearing set-up."
        case .streamAudioUnavailable: return "The glasses cannot send their microphones' sound here. Choose another hearing set-up."
        case .registrationFailed: return "Registering with the Meta AI app did not work."
        }
    }

    /// What the kit said, when it said something. For the screen, never for the ear.
    var detail: String? {
        switch self {
        case .kitFailed(let why), .sessionFailed(let why), .cameraFailed(let why), .speechUnavailable(let why),
            .streamAudioUnavailable(let why), .registrationFailed(let why):
            return why
        default:
            return nil
        }
    }
}

extension GlassesProblem: LocalizedError, CustomStringConvertible {
    /// For logs and failed tests: the short name, and what the kit said.
    var description: String {
        detail.map { "\(code) (\($0))" } ?? code
    }

    var errorDescription: String? { description }
}

extension GlassesProblem {
    init(_ error: DeviceSessionError) {
        switch error {
        case .noEligibleDevice: self = .glassesNotReady
        case .thermalCritical, .thermalEmergency: self = .tooHot
        case .batteryCritical, .peakPowerShutdown: self = .batteryLow
        case .datAppOnTheGlassesUpdateRequired, .insufficientSDKVersion: self = .glassesNeedUpdate
        case .notRegistered: self = .notRegistered
        case .deviceNotWorn: self = .notWorn
        default: self = .sessionFailed(error.description)
        }
    }

    init(_ error: StreamError) {
        switch error {
        case .permissionDenied: self = .cameraNotAllowed
        case .hingesClosed: self = .folded
        case .thermalHot: self = .tooHot
        case .batteryLow, .peakPowerLimit: self = .batteryLow
        case .audioStreamingError: self = .streamAudioUnavailable(error.description)
        case .localNetworkPermissionDenied: self = .localNetworkNotAllowed
        default: self = .cameraFailed(error.description)
        }
    }

    init(_ error: PermissionError) {
        switch error {
        case .noDevice, .noDeviceWithConnection: self = .noGlasses
        default: self = .sessionFailed(error.description)
        }
    }

    init(_ error: SpeechError) {
        self = .speechUnavailable(error.description)
    }
}

/// Everything the phone's screen shows about the glasses. It holds no picture, no words and nothing else
/// from a session.
struct GlassesStatus: Sendable, Equatable {
    enum Kit: Sendable, Equatable {
        case notConfigured
        case ready
        case failed(String)
    }

    /// Whether the Meta AI app knows this app.
    enum Registration: String, Sendable {
        case unknown, unavailable, available, registering, registered

        init(_ state: RegistrationState) {
            switch state {
            case .unavailable: self = .unavailable
            case .available: self = .available
            case .registering: self = .registering
            case .registered: self = .registered
            @unknown default: self = .unknown
            }
        }
    }

    /// One of the two things the wearer allows in the Meta AI app. The kit has no value for "never asked":
    /// that reads as denied.
    enum Grant: String, Sendable {
        case unknown, granted, denied
    }

    /// The session with the glasses, as this app sees it.
    enum Session: String, Sendable {
        /// None.
        case off
        case starting
        /// Running, with the camera stream up.
        case running
        /// The wearer tapped the temple once, or the app asked for a pause.
        case paused
        /// The glasses dropped out of reach. The app is waiting for them and will start a new session.
        case lost
        case stopping
    }

    /// The camera stream.
    enum Camera: String, Sendable {
        case off, waiting, starting, streaming, paused, stopping, stopped

        init(_ state: StreamState) {
            switch state {
            case .waitingForDevice: self = .waiting
            case .starting: self = .starting
            case .streaming: self = .streaming
            case .paused: self = .paused
            case .stopping: self = .stopping
            case .stopped: self = .stopped
            }
        }
    }

    enum Heat: String, Sendable {
        case unknown, fine, warm, hot, tooHot

        init(_ level: ThermalLevel) {
            switch level {
            case .unknown: self = .unknown
            case .none: self = .fine
            case .light, .moderate: self = .warm
            case .severe: self = .hot
            case .critical, .emergency, .shutdown: self = .tooHot
            }
        }
    }

    /// The pair of glasses the app would use.
    struct Glasses: Sendable, Equatable {
        var id: String
        var name: String
        /// In reach over Bluetooth.
        var connected = false
        /// Connected, and known to work with this version of the kit.
        var ready = false
        /// Needs an update before it can be used.
        var needsUpdate = false
        /// `nil` when the glasses do not say.
        var worn: Bool?
        var folded: Bool?
        /// Per cent. `nil` when the glasses do not say.
        var battery: Int?
        var heat = Heat.unknown
    }

    var kit = Kit.notConfigured
    var registration = Registration.unknown
    var camera = Grant.unknown
    var microphone = Grant.unknown
    var glasses: Glasses?
    var session = Session.off
    var stream = Camera.off
    /// The double tap and the capture button reach the app.
    var inputsActive = false
    /// The microphones' sound rides on the camera stream.
    var streamAudio = false
    /// The camera link: Wi-Fi Aware or the glasses' hotspot, and a pairing on the phone's screen.
    var linkPairing = LinkPairingState.notAsked
    /// The last thing that went wrong. Cleared when a session starts, and when the part that reported it says
    /// that it is over (`GlassesLink.resolve`).
    var problem: GlassesProblem?
}
