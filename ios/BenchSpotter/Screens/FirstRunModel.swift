import Foundation
import Observation
import SpotterCore
import UIKit

/// The checks of the First run screen: one for each question in the README's "Not known yet" that the first
/// run on glasses has to answer (U1 to U6 and U9).
///
/// Each check has one button and one written result. The result holds numbers only: no words that were
/// heard, no picture, no name of a device or a network. So the results can be copied and written into the
/// README as they are. What a check shows beside its result (the pictures, the text the recogniser wrote)
/// stays on the screen and is dropped with the session.
///
/// A check that needs a session starts one when none is running, with the stand-in guide on the phone: the
/// checks need neither the Mac nor Claude, and use none of the owner's plan. Only "reach the brain" calls the
/// real brain, and only its `/health`.
@MainActor
@Observable
final class FirstRunModel {

    enum Check: String, CaseIterable, Identifiable, Sendable {
        case lock, brain, smallPrint, battery, words, ownVoice, touch

        var id: String { rawValue }

        /// The README question it answers.
        var question: String {
            switch self {
            case .lock: return "U1"
            case .brain: return "U2"
            case .smallPrint: return "U3"
            case .battery: return "U4"
            case .words: return "U5"
            case .ownVoice: return "U6"
            case .touch: return "U9"
            }
        }

        var title: String {
            switch self {
            case .lock: return "Lock test"
            case .brain: return "Reach the brain while the camera runs"
            case .smallPrint: return "Small print"
            case .battery: return "Battery and heat"
            case .words: return "How the recogniser writes"
            case .ownVoice: return "Own voice"
            case .touch: return "Taps and buttons"
            }
        }

        /// What the owner does.
        var how: String {
            switch self {
            case .lock:
                return "Press Start, lock the phone and put it in a pocket. Keep talking now and then. Unlock when you hear the two rising notes."
            case .brain:
                return "Pair with the brain first. Press Start and wait a minute. If the phone asks to pair the camera link, press Pair. The phone asks the brain how it is, before and while the camera runs."
            case .smallPrint:
                return "Look at small print at bench distance and press Start. A frame and a still are taken and shown here."
            case .battery:
                return "Press Start and leave the session running for an hour. Press Stop when you have seen enough."
            case .words:
                return "Press Start. Say the key word and a question ten times, with part names and numbers in them."
            case .ownVoice:
                return "Press Start. The guide reads a long passage. Listen, then say the key word and \"stop\" while it reads."
            case .touch:
                return "Press Start. Double tap the temple, press the capture button short, long and twice, tap the temple once and once more."
            }
        }
    }

    enum State: String, Sendable {
        case idle, running, done, failed
    }

    struct Entry: Sendable, Equatable {
        var state = State.idle
        /// The written result. Numbers only.
        var result = ""
        /// A line that changes while the check runs.
        var progress = ""
    }

    /// A picture a check took, shown on the screen only.
    struct Shown: Identifiable {
        var id: String
        var title: String
        var image: UIImage
        var facts: String
    }

    private(set) var entries: [Check: Entry] = [:]
    /// The pictures of the "small print" check. Never stored.
    private(set) var pictures: [Shown] = []
    /// The text the recogniser wrote during "how the recogniser writes" and "own voice". Never stored.
    private(set) var lines: [HearingMeter.Line] = []
    /// The check that text belongs to.
    private(set) var linesFrom: Check?

    // How long the timed checks run, in seconds.
    @ObservationIgnored var lockSeconds = 120.0
    @ObservationIgnored var brainSeconds = 60.0
    @ObservationIgnored var brainEverySeconds = 5.0
    @ObservationIgnored var batterySeconds = 3600.0
    @ObservationIgnored var batteryEverySeconds = 60.0
    @ObservationIgnored var wordsSeconds = 60.0
    @ObservationIgnored var touchSeconds = 60.0

    @ObservationIgnored private let runner: SessionRunner
    @ObservationIgnored private let link: GlassesLink
    @ObservationIgnored private let pairing: PairingStore
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let voiceStart: VoiceStart
    @ObservationIgnored private var tasks: [Check: Task<Void, Never>] = [:]

    init(runner: SessionRunner, link: GlassesLink, pairing: PairingStore, settings: SettingsStore, voiceStart: VoiceStart) {
        self.runner = runner
        self.link = link
        self.pairing = pairing
        self.settings = settings
        self.voiceStart = voiceStart
        // What the checks showed belongs to the session. When that ends, it goes (R9).
        runner.whenEnded = { [weak self] in self?.clearShown() }
    }

    func entry(_ check: Check) -> Entry {
        entries[check] ?? Entry()
    }

    // MARK: - Running a check

    func run(_ check: Check) {
        guard tasks[check] == nil else { return }
        entries[check] = Entry(state: .running, progress: "Starting ...")
        tasks[check] = Task { [weak self] in
            guard let self else { return }
            let outcome: Outcome
            switch check {
            case .lock: outcome = await self.lockTest()
            case .brain: outcome = await self.brainTest()
            case .smallPrint: outcome = await self.smallPrintTest()
            case .battery: outcome = await self.batteryTest()
            case .words: outcome = await self.wordsTest()
            case .ownVoice: outcome = await self.ownVoiceTest()
            case .touch: outcome = await self.touchTest()
            }
            self.entries[check] = Entry(state: outcome.ok ? .done : .failed, result: outcome.text)
            self.tasks[check] = nil
        }
    }

    /// Ends a timed check early. It still writes its result, for the time it ran.
    func stop(_ check: Check) {
        tasks[check]?.cancel()
    }

    /// Waits for a check to finish. For tests.
    func wait(for check: Check) async {
        await tasks[check]?.value
    }

    /// Drops what the checks showed: the pictures and the text.
    func clearShown() {
        pictures = []
        lines = []
        linesFrom = nil
    }

    /// Every result, as text to copy. It holds what the checks measured and how the app was set, and
    /// nothing else: no words, no pictures, no names, no addresses.
    var report: String {
        let all = settings.all
        var out = [
            "Bench Spotter, first run on glasses",
            "App \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"), iOS \(UIDevice.current.systemVersion)",
            "Hearing set-up: \(all.spotter.hearing.rawValue). Picture way: \(all.spotter.pictureWay.rawValue). iPhone recogniser: \(all.voice.recogniser.words).",
            streamLine(),
            "",
        ]
        for check in Check.allCases {
            let entry = entry(check)
            let text: String
            switch entry.state {
            case .idle: text = "not run"
            case .running: text = "still running"
            case .done: text = entry.result
            case .failed: text = "did not work: \(entry.result)"
            }
            out.append("\(check.question) \(check.title): \(text)")
        }
        return out.joined(separator: "\n")
    }

    // MARK: - Tools

    private struct Outcome {
        var ok: Bool
        var text: String

        static func failed(_ text: String) -> Outcome { Outcome(ok: false, text: text) }
        static func done(_ text: String) -> Outcome { Outcome(ok: true, text: text) }
    }

    private func progress(_ check: Check, _ line: String) {
        guard entries[check]?.state == .running else { return }
        entries[check]?.progress = line
    }

    /// A session to check with: the one that runs, or a new one with the stand-in guide.
    private func session() async -> String? {
        if runner.phase == .off { await runner.start(brain: .standIn) }
        await waitUntil(seconds: 5) { await self.runner.phase != .starting }
        guard runner.isRunning else {
            return runner.problem?.say ?? "The session did not start."
        }
        return nil
    }

    private static func seconds(_ from: ContinuousClock.Instant) -> Double {
        let passed = from.duration(to: .now).components
        return Double(passed.seconds) + Double(passed.attoseconds) / 1e18
    }

    private static func short(_ seconds: Double) -> String {
        seconds < 10 ? String(format: "%.1f", seconds) : String(Int(seconds.rounded()))
    }

    private func settingsLine() -> String {
        let all = settings.all
        return "Set-up: \(all.spotter.hearing.rawValue), picture: \(all.spotter.pictureWay.rawValue)."
    }

    /// What the camera stream is asked for. The link reads its numbers once, when the app is opened, so this
    /// is what the link was made with, not what the Settings screen shows now. When the two differ it says so:
    /// a result must name the size and rate the stream really ran at.
    private func streamLine() -> String {
        let inUse = link.config
        let saved = settings.all.glasses
        var line = "Camera stream asked for: \(inUse.resolution.pixels), \(inUse.nearestFrameRate) frames a second."
        if saved.resolution != inUse.resolution || saved.nearestFrameRate != inUse.nearestFrameRate {
            line += " The saved setting is \(saved.resolution.pixels), \(saved.nearestFrameRate) frames a second: it is not in use yet. Close the app fully and open it again."
        }
        return line
    }

    private func recogniserLine() -> String {
        guard let name = runner.recogniser else { return "Recogniser: none started." }
        return "Recogniser: \(SessionPlan.Recogniser(rawValue: name)?.words ?? name)."
    }

    /// Why the session cannot hear, when every recogniser refused to start. `nil` when one is listening, or
    /// is still starting.
    private func deaf() async -> String? {
        // The listening starts inside the loop. Wait until it has, or until every recogniser has refused.
        await waitUntil(seconds: 6) {
            await MainActor.run {
                self.runner.recogniser != nil || !self.runner.recogniserRefusals.isEmpty || !self.runner.isRunning
            }
        }
        guard runner.recogniser == nil, !runner.recogniserRefusals.isEmpty else { return nil }
        return "No recogniser started, so the session hears nothing: \(runner.recogniserRefusals.joined(separator: "; ")). "
            + "Choose another hearing set-up under Settings, Advanced, press \"Stop the session\" and run this check again."
    }

    private func endState() async -> String {
        let status = await link.status
        return "At the end: glasses session \(status.session.rawValue), camera stream \(status.stream.rawValue), guide \(runner.snapshot?.state.rawValue ?? "off")."
    }

    // MARK: - U1: the lock test

    /// Counts what keeps arriving while the phone is locked: camera frames, pieces of text, pieces of sound,
    /// and the app's own clock.
    private func lockTest() async -> Outcome {
        if let problem = await session() { return .failed(problem) }
        if let why = await deaf() { return .failed(why) }
        let began = ContinuousClock.now
        var last = began
        var longestGap = 0.0
        var background = 0.0
        var locked = 0.0
        var before = (frames: link.camera.facts.frames, pieces: runner.meter.facts.pieces, sound: soundPieces())
        var inBackground = (frames: 0, pieces: 0, sound: 0)
        let start = before
        let startWords = runner.meter.facts.words

        while Self.seconds(began) < lockSeconds, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            let gap = Self.seconds(last)
            last = .now
            longestGap = max(longestGap, gap)
            let now = (frames: link.camera.facts.frames, pieces: runner.meter.facts.pieces, sound: soundPieces())
            let away = UIApplication.shared.applicationState != .active
            if away {
                background += gap
                inBackground.frames += max(0, now.frames - before.frames)
                inBackground.pieces += max(0, now.pieces - before.pieces)
                inBackground.sound += max(0, now.sound - before.sound)
            }
            if !UIApplication.shared.isProtectedDataAvailable { locked += gap }
            before = now
            progress(.lock, "\(Int(Self.seconds(began))) of \(Int(lockSeconds)) s. Frames \(now.frames - start.frames), text \(now.pieces - start.pieces).")
        }
        // The two rising notes: time to take the phone out.
        await runner.signal(.listening)
        let end = (frames: link.camera.facts.frames, pieces: runner.meter.facts.pieces, sound: soundPieces())
        let words = runner.meter.facts.words - startWords
        var text = [
            settingsLine(),
            "Watched for \(Int(Self.seconds(began))) s: \(Int(background)) s with the app off screen, \(Int(locked)) s with the phone locked.",
            "Camera frames: \(end.frames - start.frames) in all, \(inBackground.frames) off screen.",
            "Pieces of text heard: \(end.pieces - start.pieces) in all, \(inBackground.pieces) off screen (\(words) words in finished text).",
            "Pieces of sound: \(end.sound - start.sound) in all, \(inBackground.sound) off screen.",
            "Longest stop of the app's own clock: \(Self.short(longestGap)) s.",
        ]
        if longestGap > 5 { text.append("The app was put to sleep for a while.") }
        if background < 5 { text.append("The app was hardly off screen: lock the phone and run the check again.") }
        text.append(await endState())
        return .done(text.joined(separator: " "))
    }

    /// Pieces of sound that reached the phone: on the camera stream, or from the microphone.
    private func soundPieces() -> Int {
        link.audio.facts.buffers + (runner.audioFacts?.microphoneBuffers ?? 0)
    }

    // MARK: - U2: the brain while the camera runs

    private func brainTest() async -> Outcome {
        guard let pairingLink = pairing.load() else {
            return .failed("The phone is not paired with a brain. Paste the pairing link in Settings first.")
        }
        let client = HTTPBrainClient(pairing: pairingLink, timeouts: settings.all.spotter.brainTimeouts)
        let watcher = PathWatcher()
        watcher.start()
        defer { watcher.stop() }
        await waitUntil(seconds: 2) { watcher.snapshot != nil }

        func ask() async -> (milliseconds: Int?, code: String?) {
            let began = ContinuousClock.now
            do {
                _ = try await client.health()
                return (Int(Self.seconds(began) * 1000), nil)
            } catch {
                return (nil, BrainProblem.classify(error)?.code ?? "cancelled")
            }
        }
        func line(_ answers: [(milliseconds: Int?, code: String?)]) -> String {
            let times = answers.compactMap(\.milliseconds)
            var text = "\(times.count) of \(answers.count) answered"
            if let low = times.min(), let high = times.max() { text += ", \(low) to \(high) ms" }
            let failures = Set(answers.compactMap(\.code)).sorted()
            if !failures.isEmpty { text += "; failures: \(failures.joined(separator: ", "))" }
            return text
        }

        var out: [String] = []
        // Without the camera, when no session runs yet.
        if runner.phase == .off {
            var answers: [(milliseconds: Int?, code: String?)] = []
            for _ in 0..<3 where !Task.isCancelled {
                answers.append(await ask())
                progress(.brain, "Without the camera: \(line(answers)).")
            }
            out.append("Without the camera: \(line(answers)), network \(watcher.snapshot?.summary ?? "unknown").")
        } else {
            out.append("A session was running already, so there is no figure without the camera.")
        }
        if let problem = await session() { return .failed(problem) }
        await waitUntil(seconds: 10) { await self.link.status.stream == .streaming }

        let began = ContinuousClock.now
        var answers: [(milliseconds: Int?, code: String?)] = []
        var firstAnswerAfter: Double?
        var networks: [String] = []
        while Self.seconds(began) < brainSeconds, !Task.isCancelled {
            let answer = await ask()
            answers.append(answer)
            if answer.milliseconds != nil, firstAnswerAfter == nil { firstAnswerAfter = Self.seconds(began) }
            if let summary = watcher.snapshot?.summary, networks.last != summary { networks.append(summary) }
            progress(.brain, "With the camera: \(line(answers)).")
            try? await Task.sleep(for: .milliseconds(Int(brainEverySeconds * 1000)))
        }
        var with = "With the camera running for \(Int(Self.seconds(began))) s: \(line(answers))"
        if let firstAnswerAfter { with += "; the first answer came \(Self.short(firstAnswerAfter)) s after the check began" }
        with += "; network \(networks.isEmpty ? "unknown" : networks.joined(separator: ", then ")); the network changed \(watcher.changes) times."
        out.append(with)
        // Which way the picture came: the setting the link was made with, and what became of a pairing.
        out.append("Camera link: \(link.config.cameraLink.rawValue) set, \(await link.status.linkPairing.code).")
        return .done(out.joined(separator: " "))
    }

    // MARK: - U3: small print

    private func smallPrintTest() async -> Outcome {
        if let problem = await session() { return .failed(problem) }
        pictures = []
        let side = settings.all.spotter.maxPictureSide
        var out: [String] = []
        let link = self.link

        // The newest frame of the stream.
        progress(.smallPrint, "Taking a frame ...")
        await waitUntil(seconds: 5) { (try? link.camera.frameJPEG(maxSide: 64)) != nil }
        var began = ContinuousClock.now
        do throws(PictureError) {
            let data = try link.camera.frameJPEG(maxSide: side)
            let took = Self.seconds(began)
            let facts = link.camera.facts
            let line = Self.describe(data, after: took) + (facts.frameAge.map { ", \(Self.short($0)) s old" } ?? "")
            out.append("Frame: \(line). The stream sends \(facts.width) x \(facts.height).")
            show("frame", "Frame", data, line)
        } catch {
            out.append("Frame: none (\(Self.describe(error))).")
        }

        // A still from the running stream. Its size as it came from the glasses is what README question U3
        // asks for; what is sent is that picture made smaller.
        progress(.smallPrint, "Taking a still ...")
        began = .now
        do throws(PictureError) {
            let data = try await link.camera.still(maxSide: side)
            let took = Self.seconds(began)
            let facts = link.camera.facts
            let line = Self.describe(
                data, after: took, fromGlasses: (facts.stillWidth, facts.stillHeight, facts.stillBytes))
            out.append("Still: \(line).")
            show("still", "Still", data, line)
        } catch {
            out.append("Still: none after \(Self.short(Self.seconds(began))) s (\(Self.describe(error))).")
        }

        // The full photo, when "read that" is switched on. The stream stops for it.
        if settings.all.spotter.photoOnRequest {
            progress(.smallPrint, "Taking a full photo ...")
            began = .now
            do throws(PictureError) {
                let data = try await link.fullPhoto(maxSide: side)
                let took = Self.seconds(began)
                let facts = link.camera.facts
                let line = Self.describe(
                    data, after: took, fromGlasses: (facts.photoWidth, facts.photoHeight, facts.photoBytes))
                out.append("Full photo: \(line).")
                show("photo", "Full photo", data, line)
            } catch {
                out.append("Full photo: none after \(Self.short(Self.seconds(began))) s (\(Self.describe(error))).")
            }
        } else {
            out.append("Full photo: not taken (\"read that\" is off).")
        }
        out.append("Pictures are sent no larger than \(side) pixels on the long side.")
        return .done(out.joined(separator: " "))
    }

    private func show(_ id: String, _ title: String, _ data: Data, _ facts: String) {
        guard let image = UIImage(data: data) else { return }
        pictures.append(Shown(id: id, title: title, image: image, facts: facts))
    }

    private static func describe(_ data: Data, after seconds: Double) -> String {
        let size = UIImage(data: data).map { "\(Int($0.size.width * $0.scale)) x \(Int($0.size.height * $0.scale))" } ?? "not a picture"
        return "\(size), \(max(1, data.count / 1024)) KB, after \(String(format: "%.2f", seconds)) s"
    }

    /// A still or a photo: first as it came from the glasses, then as it is sent.
    private static func describe(_ data: Data, after seconds: Double, fromGlasses file: (width: Int, height: Int, bytes: Int)) -> String {
        let sent = UIImage(data: data).map { "\(Int($0.size.width * $0.scale)) x \(Int($0.size.height * $0.scale))" } ?? "not a picture"
        return "\(file.width) x \(file.height), \(max(1, file.bytes / 1024)) KB from the glasses after \(String(format: "%.2f", seconds)) s; "
            + "sent as \(sent), \(max(1, data.count / 1024)) KB"
    }

    private static func describe(_ error: PictureError) -> String {
        switch error {
        case .notReady: return "the camera has given no frame; with the \"still\" picture way frames are not decoded"
        case .stale(let seconds): return "the newest frame is \(Int(seconds.rounded())) s old"
        case .cameraOff: return "the camera is off"
        case .timedOut: return "it took too long"
        case .failed(let why): return why
        }
    }

    // MARK: - U4: battery and heat

    private func batteryTest() async -> Outcome {
        if let problem = await session() { return .failed(problem) }
        UIDevice.current.isBatteryMonitoringEnabled = true
        defer { UIDevice.current.isBatteryMonitoringEnabled = false }
        let order: [GlassesStatus.Heat] = [.unknown, .fine, .warm, .hot, .tooHot]
        func reading() async -> (glasses: String, heat: GlassesStatus.Heat, phone: String, frames: Int) {
            let glasses = await link.status.glasses
            let battery = glasses?.battery.map { "\($0) %" } ?? "battery not given"
            let heat = glasses?.heat ?? .unknown
            let level = UIDevice.current.batteryLevel
            let phone = level < 0 ? "not given" : "\(Int((level * 100).rounded())) %"
            return ("\(battery), heat \(heat.rawValue)", heat, phone, link.camera.facts.frames)
        }
        let began = ContinuousClock.now
        let first = await reading()
        var warmest = first.heat
        var last = first
        var nextSample = batteryEverySeconds
        while Self.seconds(began) < batterySeconds, !Task.isCancelled, runner.isRunning {
            try? await Task.sleep(for: .seconds(1))
            guard Self.seconds(began) >= nextSample else { continue }
            nextSample += batteryEverySeconds
            last = await reading()
            if (order.firstIndex(of: last.heat) ?? 0) > (order.firstIndex(of: warmest) ?? 0) { warmest = last.heat }
            progress(.battery, "\(Int(Self.seconds(began) / 60)) min: glasses \(last.glasses); phone \(last.phone).")
        }
        last = await reading()
        if (order.firstIndex(of: last.heat) ?? 0) > (order.firstIndex(of: warmest) ?? 0) { warmest = last.heat }
        let minutes = Self.seconds(began) / 60
        var out = [
            settingsLine(),
            streamLine(),
            "At the start: glasses \(first.glasses); phone \(first.phone).",
            "After \(String(format: "%.0f", minutes)) min: glasses \(last.glasses); phone \(last.phone).",
            "Warmest seen: \(warmest.rawValue).",
            "Camera frames in that time: \(last.frames - first.frames).",
        ]
        if !runner.isRunning { out.append("The session ended before the check did.") }
        return .done(out.joined(separator: " "))
    }

    // MARK: - U5: how the recogniser writes

    private func wordsTest() async -> Outcome {
        if let problem = await session() { return .failed(problem) }
        if let why = await deaf() { return .failed(why) }
        lines = []
        linesFrom = .words
        let matcher = KeyWordMatcher(settings: settings.all.spotter)
        let before = runner.meter.facts
        let firstLine = runner.meter.lines.last?.id ?? 0
        let began = ContinuousClock.now
        while Self.seconds(began) < wordsSeconds, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            lines = runner.meter.lines.filter { $0.id > firstLine }
            let finals = lines.filter(\.isFinal)
            progress(.words, "\(Int(Self.seconds(began))) of \(Int(wordsSeconds)) s. \(finals.count) finished pieces of text.")
        }
        lines = runner.meter.lines.filter { $0.id > firstLine }
        let finals = lines.filter(\.isFinal)
        let withKeyWord = finals.filter { matcher.match(in: $0.text) != nil }.count
        let lags = finals.compactMap(\.secondsAfterLastChange)
        let now = runner.meter.facts
        var out = [
            settingsLine(),
            recogniserLine(),
            "In \(Int(Self.seconds(began))) s: \(now.pieces - before.pieces) pieces of text, \(now.finals - before.finals) of them finished.",
            "The key word was found in \(withKeyWord) of the last \(finals.count) finished pieces.",
        ]
        if let low = lags.min(), let high = lags.max() {
            out.append("Finished text came \(Self.short(low)) to \(Self.short(high)) s after its last changing version.")
        } else {
            out.append("No finished text followed a changing one, so there is no figure for the delay.")
        }
        if !runner.recogniserRefusals.isEmpty { out.append("Recognisers that did not start: \(runner.recogniserRefusals.count).") }
        return .done(out.joined(separator: " "))
    }

    /// True when the key word is in this text, as the settings spell it. For the screen.
    func hasKeyWord(_ text: String) -> Bool {
        KeyWordMatcher(settings: settings.all.spotter).match(in: text) != nil
    }

    // MARK: - U6: the guide's own voice

    private func ownVoiceTest() async -> Outcome {
        if runner.isRunning, runner.brainChoice != .standIn {
            return .failed("Stop the session first. This check uses the stand-in guide, not the brain.")
        }
        if let problem = await session() { return .failed(problem) }
        if let why = await deaf() { return .failed(why) }
        lines = []
        linesFrom = .ownVoice
        await waitUntil(seconds: 10) { await self.runner.snapshot?.state == .idle }
        let firstLine = runner.meter.lines.last?.id ?? 0
        let turnsBefore = runner.snapshot?.turns ?? 0
        let stopsBefore = runner.speechCounts.stops
        let passageWords = Set(StandInBrain.passage.joined(separator: " ").lowercased().split { !$0.isLetter }.map(String.init))

        progress(.ownVoice, "The guide is about to read.")
        await runner.say(StandInBrain.passageRequest, withKeyWord: true)
        guard await waitUntil(seconds: 15, { await self.runner.snapshot?.state == .speaking }) else {
            return .failed("The guide did not start to speak.")
        }
        let began = ContinuousClock.now
        progress(.ownVoice, "The guide is reading. Say the key word and \"stop\" when you like.")
        await waitUntil(seconds: 120) { await self.runner.snapshot?.state != .speaking }
        let spokeFor = Self.seconds(began)
        // What the microphones caught of the last sentence arrives a little late.
        try? await Task.sleep(for: .seconds(3))

        lines = runner.meter.lines.filter { $0.id > firstLine }
        let finals = lines.filter(\.isFinal)
        let words = finals.flatMap { $0.text.lowercased().split { !$0.isLetter }.map(String.init) }
        let own = words.filter(passageWords.contains).count
        let stops = runner.speechCounts.stops - stopsBefore
        let turns = (runner.snapshot?.turns ?? 0) - turnsBefore
        var out = [
            settingsLine(),
            recogniserLine(),
            "The guide spoke for \(Self.short(spokeFor)) s.",
            "Meanwhile the recogniser wrote \(finals.count) finished pieces of text with \(words.count) words; \(own) of the words are in the passage that was read.",
        ]
        out.append(stops > 0 ? "The voice was stopped before the end: a \"stop\" got through." : "The voice read to the end: no \"stop\" got through, or none was said.")
        out.append(turns > 1 ? "The guide took \(turns - 1) of the things it heard for something said to it." : "The guide acted on nothing it heard meanwhile.")
        if let route = runner.route { out.append("Sound goes \(route.summary).") }
        return .done(out.joined(separator: " "))
    }

    // MARK: - U9: taps and buttons

    private func touchTest() async -> Outcome {
        if let problem = await session() { return .failed(problem) }
        let before = runner.touches
        let requestsBefore = voiceStart.requests
        let began = ContinuousClock.now
        func counts() -> String {
            let now = runner.touches
            return "\(now.doubleTaps - before.doubleTaps) double taps, \(now.shortPresses - before.shortPresses) short presses, "
                + "\(now.holds - before.holds) long presses, \(now.doublePresses - before.doublePresses) double presses, "
                + "\(now.pauses - before.pauses) pauses by a single tap"
        }
        while Self.seconds(began) < touchSeconds, !Task.isCancelled, runner.phase != .off {
            try? await Task.sleep(for: .milliseconds(500))
            progress(.touch, "\(Int(Self.seconds(began))) of \(Int(touchSeconds)) s: \(counts()).")
        }
        let status = await link.status
        var out = [
            "The double tap and the capture button are \(status.inputsActive ? "switched on" : "NOT switched on") for this session.",
            "In \(Int(Self.seconds(began))) s: \(counts()).",
            "\"Hey Meta, start\": \(voiceStart.requests - requestsBefore) requests, listening \(voiceStart.isListening ? "on" : "off").",
            recogniserLine(),
        ]
        if let problem = status.problem { out.append("The glasses reported: \(problem.code).") }
        if runner.phase == .off { out.append("The session ended during the check.") }
        return .done(out.joined(separator: " "))
    }
}
