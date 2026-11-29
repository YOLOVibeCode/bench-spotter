import Foundation
import SpotterCore
import Synchronization

/// Writes down, in order, what the fakes were asked to do: "tone:heard", "say:Step 1 of 3.", "ask:...".
/// A test reads the list to check a whole session.
public final class EventRecorder: Sendable {
    private let lines = Mutex<[String]>([])

    public init() {}

    public func add(_ line: String) {
        lines.withLock { $0.append(line) }
    }

    /// Everything so far.
    public var events: [String] {
        lines.withLock { $0 }
    }

    /// Everything since the last `take()`.
    public func take() -> [String] {
        lines.withLock { lines in
            let all = lines
            lines = []
            return all
        }
    }
}

/// Plays no sound. Records "tone:<name>".
public final class FakeTones: TonePlaying {
    private let recorder: EventRecorder

    public init(recorder: EventRecorder = EventRecorder()) {
        self.recorder = recorder
    }

    public func play(_ tone: Tone) async {
        recorder.add("tone:\(tone.rawValue)")
    }
}

/// Speaks nothing. Records "say:<sentence>".
///
/// In `instant` mode a sentence is over as soon as it is given. In `manual` mode the voice "keeps speaking"
/// until the test calls `finish()`, so a test can interrupt it.
public actor FakeSpeech: SpeechOutput {
    public enum Mode: Sendable { case instant, manual }

    private let recorder: EventRecorder
    private var mode: Mode
    private var busy = false
    private var waiters: [CheckedContinuation<Bool, Never>] = []
    /// Every sentence given, in order.
    public private(set) var spoken: [String] = []

    public init(recorder: EventRecorder = EventRecorder(), mode: Mode = .instant) {
        self.recorder = recorder
        self.mode = mode
    }

    public func setMode(_ mode: Mode) {
        self.mode = mode
    }

    public var isSpeaking: Bool { busy }

    public func speak(_ sentence: String) async {
        recorder.add("say:\(sentence)")
        spoken.append(sentence)
        if mode == .manual { busy = true }
    }

    public func stopSpeaking() async {
        if busy { recorder.add("speech:stopped") }
        busy = false
        release(false)
    }

    public func waitUntilIdle() async -> Bool {
        guard busy else { return true }
        return await withCheckedContinuation { waiters.append($0) }
    }

    /// The voice has reached the end of what it was given.
    public func finish() {
        busy = false
        release(true)
    }

    private func release(_ completed: Bool) {
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume(returning: completed) }
    }
}

/// A camera with no glasses. Records "picture" for each one handed out, and "picture:none" when it had none.
public final class FakePictures: PictureSource {
    public enum Mode: Sendable {
        /// Hands out this JPEG data.
        case jpeg(Data)
        case fails(PictureError)
        /// Never answers, like a camera that hangs.
        case hangs
    }

    /// The first bytes of a JPEG file, enough for a brain that checks them.
    public static let tinyJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0xFF, 0xD9])

    private let recorder: EventRecorder
    private let state: Mutex<(mode: Mode, requests: [PictureRequest])>

    public init(recorder: EventRecorder = EventRecorder(), mode: Mode = .jpeg(FakePictures.tinyJPEG)) {
        self.recorder = recorder
        self.state = Mutex((mode, []))
    }

    public func set(_ mode: Mode) {
        state.withLock { $0.mode = mode }
    }

    /// Every request made, in order.
    public var requests: [PictureRequest] {
        state.withLock { $0.requests }
    }

    public func latestPicture(_ request: PictureRequest) async throws -> Data {
        let mode = state.withLock { state in
            state.requests.append(request)
            return state.mode
        }
        switch mode {
        case .jpeg(let data):
            recorder.add(request.fullPhoto ? "picture:photo" : "picture")
            return data
        case .fails(let error):
            recorder.add("picture:none")
            throw error
        case .hangs:
            recorder.add("picture:hangs")
            try await Task.sleep(for: .seconds(3600))
            throw PictureError.timedOut
        }
    }
}

/// Glasses that report what a test tells them to.
public final class FakeGlasses: GlassesEvents {
    private let pair = AsyncStream.makeStream(of: GlassesEvent.self)

    public init() {}

    public func events() -> AsyncStream<GlassesEvent> { pair.stream }

    public func send(_ event: GlassesEvent) {
        pair.continuation.yield(event)
    }

    public func finish() {
        pair.continuation.finish()
    }
}

/// A recogniser that "hears" what a test tells it to. Records "hearing:start" and "hearing:stop".
public final class FakeTranscriptSource: TranscriptSource {
    private let recorder: EventRecorder
    private let hasAudio: Bool
    private struct State {
        var text: AsyncStream<HeardText>.Continuation?
        var levels: AsyncStream<AudioLevel>.Continuation?
        var vocabulary: [String] = []
    }

    private let state = Mutex(State())

    /// - Parameter hasAudio: true for the set-ups that give the phone sound.
    public init(recorder: EventRecorder = EventRecorder(), hasAudio: Bool = false) {
        self.recorder = recorder
        self.hasAudio = hasAudio
    }

    /// The hints the last `start` was given.
    public var vocabulary: [String] {
        state.withLock { $0.vocabulary }
    }

    public func start(vocabulary: [String]) async throws -> AsyncStream<HeardText> {
        let (stream, continuation) = AsyncStream.makeStream(of: HeardText.self)
        state.withLock { state in
            state.text?.finish()
            state.text = continuation
            state.vocabulary = vocabulary
        }
        // Written down last: a test that waits for this line may `hear` at once, and must find the stream there.
        recorder.add("hearing:start")
        return stream
    }

    public func audioLevels() async -> AsyncStream<AudioLevel>? {
        guard hasAudio else { return nil }
        let (stream, continuation) = AsyncStream.makeStream(of: AudioLevel.self)
        state.withLock { state in
            state.levels?.finish()
            state.levels = continuation
        }
        return stream
    }

    public func stop() async {
        recorder.add("hearing:stop")
        state.withLock { state in
            state.text?.finish()
            state.levels?.finish()
            state.text = nil
            state.levels = nil
        }
    }

    /// The recogniser writes this.
    public func hear(_ text: HeardText) {
        _ = state.withLock { $0.text?.yield(text) }
    }

    /// The microphone is this loud.
    public func level(_ level: AudioLevel) {
        _ = state.withLock { $0.levels?.yield(level) }
    }
}
