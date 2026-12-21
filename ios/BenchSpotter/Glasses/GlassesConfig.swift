import Foundation
import SpotterCore

/// The numbers and choices of the glasses layer. Like `SpotterSettings`, each one is a first guess that the
/// first run on glasses may change, so none of them is a constant in the code.
///
/// `GlassesLink` is made once, when the app is opened, and keeps the configuration it was given then
/// (`link.config`). So a change to the stream's size and rate, to the age a frame may have and to the taps
/// takes effect when the app is next opened, not at the next session. The numbers of the glasses' own
/// recogniser are handed over at each session start and take effect at the next session.
///
/// Nobody has tried any of these on real glasses.
struct GlassesConfig: Codable, Sendable, Equatable {

    // MARK: The camera stream

    enum Resolution: String, Codable, Sendable, CaseIterable {
        /// 360 x 640
        case low
        /// 504 x 896
        case medium
        /// 720 x 1280
        case high

        /// The size in pixels, as a screen or a written result shows it.
        var pixels: String {
            switch self {
            case .low: return "360 x 640"
            case .medium: return "504 x 896"
            case .high: return "720 x 1280"
            }
        }
    }

    /// The size asked of the glasses. They may send less when the link is poor.
    var resolution = Resolution.high
    /// Frames a second asked of the glasses: 2, 7, 15, 24 or 30. A low rate keeps the camera ready for little
    /// power. Any other number is moved to the nearest of the five.
    var frameRate = 7
    /// A frame older than this is not what the wearer is looking at: the picture is refused, and the question
    /// goes without one. At 2 frames a second a frame is up to half a second old when the next one comes, so
    /// two seconds allows three lost frames and no more.
    var maxFrameAgeSeconds = 2.0
    /// How good the JPEG made from a frame is, 0 to 1.
    var jpegQuality = 0.8
    /// The sample rate asked for when the microphones' sound rides on the stream: 16000, 44100 or 48000.
    var streamAudioSampleRate = 16000
    /// How the picture travels: over a direct Wi-Fi Aware link, paired once on the phone, or over the Wi-Fi
    /// network the glasses host. See `CameraLink`.
    var cameraLink = CameraLink.wifiAware
    /// While the phone asks the owner to pair the camera link, a stream that is starting waits up to this long
    /// on top of `streamStartSeconds`. The kit itself gives up on an unanswered request after a minute; the
    /// phone's own pairing window takes some more.
    var linkPairingSeconds = 120.0

    // MARK: Stills and photos

    enum PhotoSize: String, Codable, Sendable, CaseIterable {
        case small, medium, large
        /// 4032 x 3024
        case full
    }

    enum PhotoQuality: String, Codable, Sendable, CaseIterable {
        case low, medium, high
    }

    /// The size of the full photo ("read that"). It is made smaller on the phone before it is sent.
    var photoSize = PhotoSize.full
    var photoQuality = PhotoQuality.high
    /// How long to wait for a still from the running stream. The kit gives up after 10 seconds by itself.
    var stillWaitSeconds = 12.0
    /// The full photo: how long the stream may take to stop before it.
    var photoStreamStopSeconds = 2.0
    /// The full photo: how long the camera may take to get ready.
    var photoStartSeconds = 10.0
    /// The full photo: how long the photo itself may take. The kit gives up after 30 seconds of silence.
    var photoCaptureSeconds = 32.0

    // MARK: The session

    /// How long to wait for glasses to be in reach when a session is asked for.
    var findGlassesSeconds = 5.0
    /// How long a session may take to start. Glasses that are listed are not always usable at once.
    var sessionStartSeconds = 10.0
    /// How long the camera stream may take to start.
    var streamStartSeconds = 15.0
    /// After the glasses stop a session, how long to wait for the reason (folded, out of reach) to show.
    var stopReasonSeconds = 0.5
    /// After the glasses drop out of reach, the app waits this long for them to come back. Then the session ends.
    var reconnectGiveUpSeconds = 300.0
    /// While waiting, how often to try again.
    var reconnectEverySeconds = 2.0
    /// Take the double tap and the capture button from the glasses (beta in the kit).
    var useInputs = true
    /// A short press of the capture button is held back this long, in case it is the first half of a double press.
    var captureDoublePressSeconds = 0.45

    // MARK: The glasses' own speech recognition

    /// The recogniser is not restarted in the middle of a sentence. Text that has not changed for this long
    /// counts as "between sentences".
    var speechQuietSeconds = 1.5
    /// When the wearer keeps talking, the restart is put off by no more than this.
    var speechRestartGraceSeconds = 8.0
    /// How long the recogniser may take to start or to stop.
    var speechStartSeconds = 5.0
    /// When the recogniser could not be started in a running session, it is tried again this often.
    var speechRetrySeconds = 10.0

    init() {}

    static let frameRates = [2, 7, 15, 24, 30]

    /// `frameRate`, moved to the nearest rate the glasses offer.
    var nearestFrameRate: Int {
        Self.frameRates.min { abs($0 - frameRate) < abs($1 - frameRate) } ?? 7
    }

    /// `streamAudioSampleRate`, moved to the nearest rate the glasses offer.
    var nearestAudioSampleRate: Int {
        [16000, 44100, 48000].min { abs($0 - streamAudioSampleRate) < abs($1 - streamAudioSampleRate) } ?? 16000
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case resolution, frameRate, maxFrameAgeSeconds, jpegQuality, streamAudioSampleRate
        case cameraLink, linkPairingSeconds
        case photoSize, photoQuality
        case stillWaitSeconds, photoStreamStopSeconds, photoStartSeconds, photoCaptureSeconds
        case findGlassesSeconds, sessionStartSeconds, streamStartSeconds, stopReasonSeconds
        case reconnectGiveUpSeconds, reconnectEverySeconds, useInputs, captureDoublePressSeconds
        case speechQuietSeconds, speechRestartGraceSeconds, speechStartSeconds, speechRetrySeconds
    }

    /// Reads a saved configuration. What is missing keeps its default, so one saved by an older build still loads.
    init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, into value: inout T) throws {
            if let found = try box.decodeIfPresent(T.self, forKey: key) { value = found }
        }
        try read(.resolution, into: &resolution)
        try read(.frameRate, into: &frameRate)
        try read(.maxFrameAgeSeconds, into: &maxFrameAgeSeconds)
        try read(.jpegQuality, into: &jpegQuality)
        try read(.streamAudioSampleRate, into: &streamAudioSampleRate)
        try read(.cameraLink, into: &cameraLink)
        try read(.linkPairingSeconds, into: &linkPairingSeconds)
        try read(.photoSize, into: &photoSize)
        try read(.photoQuality, into: &photoQuality)
        try read(.stillWaitSeconds, into: &stillWaitSeconds)
        try read(.photoStreamStopSeconds, into: &photoStreamStopSeconds)
        try read(.photoStartSeconds, into: &photoStartSeconds)
        try read(.photoCaptureSeconds, into: &photoCaptureSeconds)
        try read(.findGlassesSeconds, into: &findGlassesSeconds)
        try read(.sessionStartSeconds, into: &sessionStartSeconds)
        try read(.streamStartSeconds, into: &streamStartSeconds)
        try read(.stopReasonSeconds, into: &stopReasonSeconds)
        try read(.reconnectGiveUpSeconds, into: &reconnectGiveUpSeconds)
        try read(.reconnectEverySeconds, into: &reconnectEverySeconds)
        try read(.useInputs, into: &useInputs)
        try read(.captureDoublePressSeconds, into: &captureDoublePressSeconds)
        try read(.speechQuietSeconds, into: &speechQuietSeconds)
        try read(.speechRestartGraceSeconds, into: &speechRestartGraceSeconds)
        try read(.speechStartSeconds, into: &speechStartSeconds)
        try read(.speechRetrySeconds, into: &speechRetrySeconds)
    }
}

/// What one session asks of the glasses. It follows from the settings.
struct GlassesSessionOptions: Sendable, Equatable {
    /// Decode the stream's frames and keep the newest one. The "frame" picture way needs it; the "still" way
    /// does not, and saves the work.
    var decodeFrames: Bool
    /// Ask for the microphones' sound on the stream. Only the "stream" hearing set-up needs it.
    var streamAudio: Bool

    init(decodeFrames: Bool = true, streamAudio: Bool = false) {
        self.decodeFrames = decodeFrames
        self.streamAudio = streamAudio
    }

    init(settings: SpotterSettings) {
        self.init(decodeFrames: settings.pictureWay == .frame, streamAudio: settings.hearing == .stream)
    }
}
