import Foundation

// The interfaces between the logic and the hardware. The app has one thin adapter for each; SpotterCoreTesting
// has a fake for each.

/// Whatever turns the wearer's speech into text: the glasses' own recogniser, or the iPhone's.
public protocol TranscriptSource: Sendable {
    /// Starts listening. Text arrives on the stream until `stop()` is called or the source gives up; the stream
    /// then ends. `vocabulary` is a list of words worth expecting, for recognisers that take hints.
    func start(vocabulary: [String]) async throws -> AsyncStream<HeardText>

    /// How loud the microphone is, for the set-ups that give the phone sound (`stream`, `headset`).
    /// `nil` for the glasses' recogniser, which sends text only.
    func audioLevels() async -> AsyncStream<AudioLevel>?

    func stop() async
}

extension TranscriptSource {
    public func audioLevels() async -> AsyncStream<AudioLevel>? { nil }
}

/// The voice that speaks the answer.
public protocol SpeechOutput: Sendable {
    /// Adds one sentence to what is being spoken. Returns at once.
    func speak(_ sentence: String) async
    /// Silence now. What was waiting to be spoken is dropped.
    func stopSpeaking() async
    /// Waits until nothing is being spoken. `true` when everything was spoken, `false` when it was stopped.
    func waitUntilIdle() async -> Bool
}

/// The six tones.
public protocol TonePlaying: Sendable {
    func play(_ tone: Tone) async
}

/// What kind of picture is wanted.
public struct PictureRequest: Sendable, Equatable {
    public var way: PictureWay
    /// A full-size photo for small print ("read that"). The camera stream has to stop for it.
    public var fullPhoto: Bool
    /// The picture must be no larger than this on its long side, in pixels.
    public var maxSide: Int

    public init(way: PictureWay = .frame, fullPhoto: Bool = false, maxSide: Int = 1280) {
        self.way = way
        self.fullPhoto = fullPhoto
        self.maxSide = maxSide
    }
}

/// Why there is no picture.
public enum PictureError: Error, Sendable, Equatable {
    /// The camera has given no picture yet.
    case notReady
    /// The newest picture is too old to be what the wearer is looking at.
    case stale(seconds: TimeInterval)
    case cameraOff
    case timedOut
    case failed(String)
}

/// The glasses' camera.
public protocol PictureSource: Sendable {
    /// The picture of what the wearer is looking at now, as JPEG data.
    ///
    /// It is honest: when there is no fresh picture it throws. It never hands back an old picture, or an empty
    /// one, as if it were new. The question is then sent without a picture and the guide says so.
    func latestPicture(_ request: PictureRequest) async throws -> Data
}

/// Time, so that tests can control it.
///
/// (Swift has its own protocol named `Clock`; this one is smaller and counts in plain seconds.)
public protocol SpotterClock: Sendable {
    /// Seconds that only go forward. Every time in a session comes from here.
    func now() -> TimeInterval
    func sleep(seconds: TimeInterval) async throws
}

/// The real clock. Every `SystemClock` counts from the same moment, so their times can be compared.
public struct SystemClock: SpotterClock {
    private static let origin = ContinuousClock.now

    public init() {}

    public func now() -> TimeInterval {
        let passed = Self.origin.duration(to: .now).components
        return Double(passed.seconds) + Double(passed.attoseconds) / 1e18
    }

    public func sleep(seconds: TimeInterval) async throws {
        try await Task.sleep(for: .seconds(max(0, seconds)))
    }
}

/// How the capture button on the glasses was pressed.
public enum CapturePress: String, Sendable, Codable {
    case short, hold, double
}

/// What the glasses tell the app, apart from speech.
public enum GlassesEvent: Sendable, Equatable {
    /// A glasses session is running: the first one, or a new one after the connection came back.
    case sessionStarted
    /// The wearer tapped the temple once, or something else paused the session.
    case sessionPaused
    case sessionResumed
    /// The session is over for good: tap and hold, or the glasses were folded.
    case sessionStopped
    /// The glasses dropped out of reach. The app will try to get them back.
    case connectionLost
    /// A double tap on the temple.
    case doubleTap
    case captureButton(CapturePress)
    /// "Hey Meta, start ...".
    case voiceStart
}

/// The glasses, as a stream of events.
public protocol GlassesEvents: Sendable {
    func events() -> AsyncStream<GlassesEvent>
}
