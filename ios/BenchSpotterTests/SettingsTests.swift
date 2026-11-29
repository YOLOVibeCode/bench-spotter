import SpotterCore
import XCTest

@testable import BenchSpotter

/// The settings: kept on the phone between runs of the app, readable by a newer build, and never holding
/// the brain's token. No glasses.
@MainActor
final class SettingsTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private var pairing: PairingStore!
    /// Made up for the tests. It is not a real token and there is no such brain.
    private let token = "test-token-\(UUID().uuidString)"

    override func setUp() async throws {
        suite = "benchspotter.tests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        pairing = PairingStore(service: suite)
    }

    override func tearDown() async throws {
        pairing.clear()
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    func testTheFirstGuessesAreTheOnesTheReadmeNames() {
        let all = SettingsStore(defaults: defaults).all
        XCTAssertEqual(all, AllSettings())
        XCTAssertEqual(all.spotter.keyWord, "Okay Spotter")
        XCTAssertEqual(all.spotter.hearing, .glasses)
        XCTAssertEqual(all.spotter.pictureWay, .frame)
        XCTAssertFalse(all.spotter.photoOnRequest, "\"read that\" is off until the first run shows it is needed")
        XCTAssertEqual(all.spotter.followUpSeconds, 12)
        XCTAssertEqual(all.spotter.replySeconds, 120)
        XCTAssertEqual(all.spotter.maxPictureSide, 1280)
        XCTAssertEqual(all.voice.recogniser, .automatic)
        XCTAssertFalse(all.voice.silenceKeepsAwake)
        XCTAssertTrue(all.voice.headsetNeedsBluetooth)
        XCTAssertTrue(all.voice.watchNetwork)
    }

    func testEverySettingIsKeptBetweenRunsOfTheApp() {
        let first = SettingsStore(defaults: defaults)
        first.all.spotter.keyWord = "Hello Bench"
        first.all.spotter.keyWordSpellings = ["hello bench", "hallo bench"]
        first.all.spotter.hearing = .headset
        first.all.spotter.pictureWay = .still
        first.all.spotter.photoOnRequest = true
        first.all.spotter.voice = "com.example.voice"
        first.all.spotter.followUpSeconds = 20
        first.all.spotter.replySeconds = 90
        first.all.glasses.frameRate = 2
        first.all.glasses.resolution = .low
        first.all.voice.recogniser = .dictation
        first.all.voice.extraWords = ["terminal block", "bulb holder"]
        first.all.voice.silenceKeepsAwake = true
        first.all.voice.networkLostSeconds = 7

        // A new store on the same preferences is the app opened again.
        let second = SettingsStore(defaults: defaults)
        XCTAssertEqual(second.all, first.all)
        XCTAssertEqual(second.all.spotter.hearing, .headset)
        XCTAssertEqual(second.all.spotter.pictureWay, .still)
        XCTAssertEqual(second.all.voice.extraWords, ["terminal block", "bulb holder"])
        XCTAssertEqual(second.all.glasses.frameRate, 2)

        second.reset()
        XCTAssertEqual(SettingsStore(defaults: defaults).all, AllSettings())
    }

    func testSettingsSavedByAnOlderBuildStillLoad() throws {
        // An older build knew fewer settings. What is missing keeps its first guess.
        let old = #"{"spotter":{"keyWord":"Okay Bench","hearing":"stream"},"voice":{"recogniser":"legacy"}}"#
        defaults.set(Data(old.utf8), forKey: "settings")
        let all = SettingsStore(defaults: defaults).all
        XCTAssertEqual(all.spotter.keyWord, "Okay Bench")
        XCTAssertEqual(all.spotter.hearing, .stream)
        XCTAssertEqual(all.spotter.followUpSeconds, 12)
        XCTAssertEqual(all.voice.recogniser, .legacy)
        XCTAssertEqual(all.voice.toneVolume, VoiceSettings().toneVolume)
        XCTAssertEqual(all.glasses, GlassesConfig())

        // Something that is not settings at all is ignored.
        defaults.set(Data("not json".utf8), forKey: "settings")
        XCTAssertEqual(SettingsStore(defaults: defaults).all, AllSettings())
    }

    func testAnAddressAndTokenTypedByHandGoIntoTheKeychainOnly() throws {
        let store = SettingsStore(defaults: defaults)
        let model = AppModel(pairing: pairing, settings: store)
        XCTAssertNil(model.brainAddress)

        try model.pair(address: " http://brain.example:8791 ", token: " \(token)\n")
        XCTAssertEqual(model.brainAddress, "http://brain.example:8791")
        XCTAssertEqual(pairing.load(), try PairingLink(url: URL(string: "http://brain.example:8791")!, token: token))

        // Not in the settings, whatever else is changed and saved, and not in what the screens show.
        store.all.spotter.keyWord = "Okay Bench"
        let saved = String(data: try XCTUnwrap(defaults.data(forKey: "settings")), encoding: .utf8) ?? ""
        XCTAssertFalse(saved.contains(token))
        XCTAssertFalse(saved.contains("brain.example"), "the brain's address is not a setting either")
        XCTAssertFalse(String(describing: defaults.dictionaryRepresentation()).contains(token))
        XCTAssertFalse(String(describing: UserDefaults.standard.dictionaryRepresentation()).contains(token))
        XCTAssertFalse((model.note ?? "").contains(token))
        XCTAssertFalse(model.firstRun.report.contains(token))
        XCTAssertFalse(model.firstRun.report.contains("brain.example"))

        // What is wrong with a hand-typed pairing is said in plain words.
        XCTAssertThrowsError(try model.pair(address: "brain.example", token: token)) {
            XCTAssertEqual(AppModel.explain($0), "The address has to start with http:// or https://")
        }
        XCTAssertThrowsError(try model.pair(address: "http://brain.example", token: "  ")) {
            XCTAssertEqual(AppModel.explain($0), "The token is missing.")
        }
        XCTAssertThrowsError(try model.pair(with: "https://example.com")) {
            XCTAssertTrue(AppModel.explain($0).hasPrefix("That is not a pairing link."))
        }
        XCTAssertEqual(model.brainAddress, "http://brain.example:8791", "a mistake changes nothing")

        model.forgetBrain()
        XCTAssertNil(pairing.load())
    }

    func testTheTryOutsOnTheSettingsScreenRunToTheirEnd() async throws {
        let store = SettingsStore(defaults: defaults)
        // The simulator plays through the Mac's speakers: no volume.
        store.all.voice.toneVolume = 0
        store.all.voice.speechVolume = 0
        let model = AppModel(pairing: pairing, settings: store)

        // A simulator with no sound cannot run the try-outs. That is not a fault of the app: skip, as the
        // test of the audio engine does.
        let probe = AudioIO()
        do {
            _ = try await probe.start(.playback, options: AudioOptions(store.all.voice))
            await probe.stop()
        } catch {
            await model.link.shutDown()
            throw XCTSkip("this simulator has no sound to start: \(error.detail ?? error.code)")
        }

        // The voice and the six tones, on the real audio engine and the real voice.
        let began = ContinuousClock.now
        await model.tryVoice()
        XCTAssertNil(model.soundNote, "the try-out did not finish cleanly: \(model.soundNote ?? "")")
        await model.playTones()
        XCTAssertNil(model.soundNote, "the tones did not finish cleanly: \(model.soundNote ?? "")")
        XCTAssertLessThan(began.duration(to: .now), .seconds(60), "nothing may hang")
        for tone in Tone.allCases { XCTAssertFalse(AppModel.name(of: tone).isEmpty) }

        // What this device's speech recognition can do, in plain lines.
        await model.prepareRecogniser()
        let note = try XCTUnwrap(model.recogniserNote)
        XCTAssertTrue(note.contains("New recogniser (speech):"), note)
        XCTAssertTrue(note.contains("Older recogniser, kept on the phone:"), note)
        await model.link.shutDown()
    }

    func testCheckingTheBrainSaysWhatIsWrongInOneLine() async throws {
        let model = AppModel(pairing: pairing, settings: SettingsStore(defaults: defaults))
        await model.checkBrain()
        XCTAssertEqual(model.brainCheck, "Not paired with a brain yet.")

        // Nothing listens there: the check says so, and does not show the token.
        var quick = SpotterSettings()
        quick.brainQuickSeconds = 2
        model.settings.all.spotter = quick
        try model.pair(address: "http://127.0.0.1:9", token: token)
        await model.checkBrain()
        let line = try XCTUnwrap(model.brainCheck)
        XCTAssertTrue(line.contains("I cannot reach the brain."), line)
        XCTAssertFalse(line.contains(token))
    }
}
