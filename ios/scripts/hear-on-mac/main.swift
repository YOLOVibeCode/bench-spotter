import AVFAudio
import Foundation
import SpotterCore

// Runs the app's AnalyzerSpeechSource on the Mac, on sound files, and hands what it writes to SpotterCore's
// IntentParser, as the loop does. Built and started by ios/scripts/hear-on-mac.sh.
// Usage: hear <speech|dictation> <wav>...
//
// The parser is told what a session would tell it: nothing is a walkthrough word until a request to be
// guided was heard; after that the guide "asked for a reading".
setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
let engine: AnalyzerSpeechSource.Engine = arguments[1] == "dictation" ? .dictation : .speech
let files = Array(arguments.dropFirst(2))
let clock = SystemClock()
let audio = StreamAudio()
let feed = AudioFeed.glassesStream(audio)
var settings = SpotterSettings()
let source = AnalyzerSpeechSource(feed: feed, engine: engine, extraWords: ["power supply", "connector"], settings: settings, clock: clock)

final class Box: @unchecked Sendable {
    var parser: IntentParser
    var speechEndedAt: TimeInterval = 0
    var began: TimeInterval = 0
    var walk = false
    var expect = Expect.none
    let lock = NSLock()
    init(_ parser: IntentParser) { self.parser = parser }
}
let box = Box(IntentParser(settings: settings))
box.began = clock.now()
func stamp(_ time: TimeInterval) -> String { String(format: "%6.2f", time - box.began) }
func took(_ intents: [VoiceIntent], at now: TimeInterval) {
    for intent in intents {
        // "Wake" comes in the middle of the words. The others are timed from the end of the speech.
        let after = intent == .wake ? "" : String(format: "   (%.2f s after the speech ended)", now - box.speechEndedAt)
        print("  \(stamp(now)) INTENT \(intent)\(after)")
        // What the loop would do next, so that bare words are judged as in a walkthrough.
        switch intent {
        case .guide: box.walk = true; box.expect = .reading
        default: break
        }
    }
}

let texts: AsyncStream<HeardText>
do {
    texts = try await source.start(vocabulary: settings.recogniserVocabulary)
} catch {
    print("could not start: \(error)")
    exit(1)
}
print("engine \(engine.rawValue): \(await source.facts)")
let levels = await source.audioLevels()
Task { for await level in levels! { box.lock.withLock { box.parser.audio(level) } } }
Task {
    for await text in texts {
        let now = clock.now()
        print("  \(stamp(text.time)) \(text.isFinal ? "FINAL  " : "partial") \"\(text.text)\"\(text.confidence.map { String(format: "  confidence %.2f", $0) } ?? "")")
        let intents = box.lock.withLock { () -> [VoiceIntent] in
            var context = ParserContext()
            context.walkActive = box.walk
            context.expect = box.expect
            context.replyUntil = now + 120
            context.hasAnswer = true
            box.parser.context = context
            return box.parser.heard(text, now: now)
        }
        took(intents, at: now)
    }
    print("the text stream ended")
}
Task {
    while true {
        try? await Task.sleep(for: .milliseconds(100))
        let now = clock.now()
        let intents = box.lock.withLock { () -> [VoiceIntent] in
            var context = ParserContext()
            context.walkActive = box.walk
            context.expect = box.expect
            context.replyUntil = now + 120
            context.hasAnswer = true
            box.parser.context = context
            return box.parser.tick(now: now)
        }
        took(intents, at: now)
    }
}

func play(_ buffer: AVAudioPCMBuffer) {
    audio.loudness.send(AudioLevel(db: StreamAudio.level(of: buffer), time: clock.now()))
    audio.sound.send(StreamAudioBuffer(buffer: buffer, time: clock.now(), streamSeconds: nil))
}
func quiet(_ format: AVAudioFormat, seconds: Double) async {
    let frames = AVAudioFrameCount(format.sampleRate / 10)
    for _ in 0..<Int(seconds * 10) {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        // A quiet room, not digital silence.
        for index in 0..<Int(frames) { buffer.floatChannelData![0][index] = Float.random(in: -0.0015...0.0015) }
        play(buffer)
        try? await Task.sleep(for: .milliseconds(100))
    }
}
for path in files {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    let format = file.processingFormat
    let frames = AVAudioFrameCount(format.sampleRate / 10)
    print("\(stamp(clock.now())) SAY \(URL(fileURLWithPath: path).lastPathComponent) (\(String(format: "%.2f", Double(file.length) / format.sampleRate)) s, \(AudioBuffers.describe(format)))")
    while file.framePosition < file.length {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        try file.read(into: buffer, frameCount: frames)
        if buffer.frameLength == 0 { break }
        play(buffer)
        try? await Task.sleep(for: .milliseconds(100))
        box.lock.withLock { box.speechEndedAt = clock.now() }
    }
    await quiet(format, seconds: 4.5)
}
print("facts at the end: \(await source.facts)")
await source.stop()
try? await Task.sleep(for: .milliseconds(300))
exit(0)
