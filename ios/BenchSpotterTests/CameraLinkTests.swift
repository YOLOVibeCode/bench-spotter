import Foundation
import MWDATCamera
import MWDATCore
import SpotterCore
import Synchronization
import XCTest

@testable import BenchSpotter

/// A request to pair the camera link, made up for the tests: Meta's simulated glasses never ask, and the kit's
/// own handle cannot be made outside the kit. It writes down what the app did with it.
final class MadeUpPairingRequest: LinkPairingRequest {
    let code: String
    let device: String
    private let done = Mutex<[String]>([])

    init(code: String = "482913", device: String = "glasses-1") {
        self.code = code
        self.device = device
    }

    func confirm() async { done.withLock { $0.append("confirm") } }
    func cancel() async { done.withLock { $0.append("cancel") } }

    var answers: [String] { done.withLock { $0 } }
}

/// The rules for pairing the camera link over Wi-Fi Aware (Meta's kit 1.2.0), with no kit and no glasses.
final class CameraLinkRulesTests: XCTestCase {

    func testTheHotspotSettingTurnsEveryRequestDownAtOnce() {
        var rules = LinkPairingRules()
        XCTAssertEqual(rules.asked(code: "1", device: "g", link: .hotspot, inFront: true), .cancel)
        XCTAssertEqual(rules.state, .hotspot(.setting))
        XCTAssertFalse(rules.state.busy)
    }

    func testAPhoneThatIsPutAwayTurnsTheRequestDownRatherThanLeaveTheSessionWaiting() {
        var rules = LinkPairingRules()
        XCTAssertEqual(rules.asked(code: "1", device: "g", link: .wifiAware, inFront: false), .cancel)
        XCTAssertEqual(rules.state, .hotspot(.notInFront))
    }

    func testInTheOwnersHandTheCodeWaitsForPairAndThePairingEndsPaired() {
        var rules = LinkPairingRules()
        XCTAssertEqual(rules.asked(code: "482913", device: "g", link: .wifiAware, inFront: true), .nothing)
        XCTAssertEqual(rules.state, .waiting(code: "482913"))
        XCTAssertTrue(rules.state.busy)

        XCTAssertEqual(rules.ownerSaid(pair: true), .confirm)
        XCTAssertEqual(rules.state, .confirming)
        XCTAssertTrue(rules.state.busy, "the phone's own pairing window is still up")

        rules.finished(.succeeded, device: "g")
        XCTAssertEqual(rules.state, .paired)
        XCTAssertFalse(rules.state.busy)
    }

    func testTheOwnerCanChooseTheHotspotAndTheReasonStays() {
        var rules = LinkPairingRules()
        _ = rules.asked(code: "1", device: "g", link: .wifiAware, inFront: true)
        XCTAssertEqual(rules.ownerSaid(pair: false), .cancel)
        XCTAssertEqual(rules.state, .hotspot(.owner))
        // The kit then says the pairing was cancelled. That was this app's own doing.
        rules.finished(.cancelled, device: "g")
        XCTAssertEqual(rules.state, .hotspot(.owner))
    }

    func testNobodyAnsweringEndsOnTheHotspotAsTimedOut() {
        var rules = LinkPairingRules()
        _ = rules.asked(code: "1", device: "g", link: .wifiAware, inFront: true)
        rules.finished(.cancelled, device: "g")
        XCTAssertEqual(rules.state, .hotspot(.timedOut))
    }

    func testClosingThePhonesOwnPairingWindowCountsAsTheOwnersChoice() {
        var rules = LinkPairingRules()
        _ = rules.asked(code: "1", device: "g", link: .wifiAware, inFront: true)
        _ = rules.ownerSaid(pair: true)
        rules.finished(.cancelled, device: "g")
        XCTAssertEqual(rules.state, .hotspot(.owner))
    }

    func testAPairingThatFailedSaysSo() {
        var rules = LinkPairingRules()
        _ = rules.asked(code: "1", device: "g", link: .wifiAware, inFront: true)
        _ = rules.ownerSaid(pair: true)
        rules.finished(.failed, device: "g")
        XCTAssertEqual(rules.state, .failed)
        XCTAssertFalse(rules.state.busy)
    }

    func testWordAboutOtherGlassesChangesNothing() {
        var rules = LinkPairingRules()
        _ = rules.asked(code: "1", device: "mine", link: .wifiAware, inFront: true)
        rules.finished(.succeeded, device: "someone else's")
        XCTAssertEqual(rules.state, .waiting(code: "1"))
    }

    func testAnAnswerWithNoCodeOnTheScreenDoesNothing() {
        var rules = LinkPairingRules()
        XCTAssertEqual(rules.ownerSaid(pair: true), .nothing)
        XCTAssertEqual(rules.state, .notAsked)
        _ = rules.asked(code: "1", device: "g", link: .wifiAware, inFront: true)
        _ = rules.ownerSaid(pair: true)
        XCTAssertEqual(rules.ownerSaid(pair: false), .nothing, "a second answer to the same request is ignored")
        XCTAssertEqual(rules.state, .confirming)
    }

    func testTheCodeIsNeverInTheShortWordOrTheWordsForTheScreen() {
        let waiting = LinkPairingState.waiting(code: "482913")
        XCTAssertFalse(waiting.code.contains("482913"))
        XCTAssertFalse(waiting.words.contains("482913"))
    }

    func testAStreamThatIsStartingWaitsWhileThePairingIsOnTheScreen() {
        let began = ContinuousClock.now
        let usual = 15.0
        func over(after seconds: Int, busy: Bool, settledAfter: Int? = nil) -> Bool {
            GlassesLink.streamStartIsOver(
                now: began + .seconds(seconds), began: began, pairingBusy: busy,
                pairingSettled: settledAfter.map { began + .seconds($0) }, usualSeconds: usual)
        }
        XCTAssertFalse(over(after: 10, busy: false))
        XCTAssertTrue(over(after: 15, busy: false))
        XCTAssertFalse(over(after: 50, busy: true), "the owner is still reading the code")
        // Paired after 40 seconds: the stream has its usual 15 seconds again from there.
        XCTAssertFalse(over(after: 50, busy: false, settledAfter: 40))
        XCTAssertTrue(over(after: 55, busy: false, settledAfter: 40))
    }

    func testTheKitsTwoNewErrorsHaveTheirOwnWords() {
        XCTAssertEqual(GlassesProblem(DeviceSessionError.deviceNotWorn), .notWorn)
        XCTAssertEqual(GlassesProblem(StreamError.localNetworkPermissionDenied), .localNetworkNotAllowed)
        XCTAssertEqual(GlassesProblem.notWorn.say, "Put the glasses on, then start again.")
        XCTAssertTrue(GlassesProblem.localNetworkNotAllowed.say.contains("local network"))
        XCTAssertEqual(GlassesProblem.notWorn.code, "not_worn")
        XCTAssertEqual(GlassesProblem.localNetworkNotAllowed.code, "local_network_not_allowed")
    }
}

/// The link carries out the rules: the code goes on the screen, and the kit's request is answered. The kit is
/// started (the link needs it) but no glasses are paired.
@MainActor
final class CameraLinkTests: XCTestCase {
    private var link: GlassesLink?

    override func setUp() async throws {
        XCTAssertEqual(GlassesKit.configure(), .ready, "Meta's kit did not start in the test host")
    }

    override func tearDown() async throws {
        await link?.shutDown()
        link = nil
    }

    private func makeLink(_ cameraLink: CameraLink = .wifiAware, inFront: Bool) -> GlassesLink {
        var config = GlassesConfig()
        config.cameraLink = cameraLink
        let made = GlassesLink(config: config, inFront: { inFront })
        link = made
        return made
    }

    func testWithThePhoneInHandTheCodeIsShownAndPairConfirms() async {
        let link = makeLink(inFront: true)
        let request = MadeUpPairingRequest()
        await link.took(.asks(request))
        var now = await link.status.linkPairing
        XCTAssertEqual(now, .waiting(code: "482913"))
        XCTAssertEqual(request.answers, [], "nothing is answered before the owner has seen the code")

        await link.answerLinkPairing(pair: true)
        XCTAssertEqual(request.answers, ["confirm"])
        now = await link.status.linkPairing
        XCTAssertEqual(now, .confirming)

        await link.took(.finished(.succeeded, device: request.device))
        now = await link.status.linkPairing
        XCTAssertEqual(now, .paired)
    }

    func testUseTheHotspotCancelsTheRequest() async {
        let link = makeLink(inFront: true)
        let request = MadeUpPairingRequest()
        await link.took(.asks(request))
        await link.answerLinkPairing(pair: false)
        XCTAssertEqual(request.answers, ["cancel"])
        let now = await link.status.linkPairing
        XCTAssertEqual(now, .hotspot(.owner))
    }

    func testWithThePhonePutAwayTheRequestIsCancelledAtOnce() async {
        let link = makeLink(inFront: false)
        let request = MadeUpPairingRequest()
        await link.took(.asks(request))
        XCTAssertEqual(request.answers, ["cancel"])
        let now = await link.status.linkPairing
        XCTAssertEqual(now, .hotspot(.notInFront))
        // A late "Pair" from a screen that still showed the code does nothing.
        await link.answerLinkPairing(pair: true)
        XCTAssertEqual(request.answers, ["cancel"])
    }

    func testTheHotspotSettingCancelsEvenWithThePhoneInHand() async {
        let link = makeLink(.hotspot, inFront: true)
        let request = MadeUpPairingRequest()
        await link.took(.asks(request))
        XCTAssertEqual(request.answers, ["cancel"])
        let now = await link.status.linkPairing
        XCTAssertEqual(now, .hotspot(.setting))
    }

    func testTheScreenAsksOnceAndNotAgainWhileTheAnswerIsOnItsWay() async {
        let store = SettingsStore(defaults: UserDefaults(suiteName: "benchspotter.tests.\(UUID().uuidString)")!)
        let model = AppModel(pairing: PairingStore(service: "benchspotter.tests.\(UUID().uuidString)"), settings: store)
        await model.begin()
        let request = MadeUpPairingRequest()
        await model.link.took(.asks(request))
        // The status reaches the model through its stream.
        let shown = await waitUntil(seconds: 3) { @MainActor in model.linkPairingCode == "482913" }
        XCTAssertTrue(shown, "the code did not reach the screen")
        let question = RootView.linkPairingQuestion(code: "482913")
        XCTAssertTrue(question.contains("482913"))
        XCTAssertTrue(question.contains("Wi-Fi Aware"))

        model.answerLinkPairing(pair: true)
        XCTAssertNil(model.linkPairingCode, "the question went away at the tap")
        let answered = await waitUntil(seconds: 3) { request.answers == ["confirm"] }
        XCTAssertTrue(answered, "answers: \(request.answers)")
        await model.link.shutDown()
    }

    func testTheCameraLinkSettingIsKeptAndAnOlderBuildsSettingsLoad() throws {
        let suite = "benchspotter.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        XCTAssertEqual(SettingsStore(defaults: defaults).all.glasses.cameraLink, .wifiAware)

        let first = SettingsStore(defaults: defaults)
        first.all.glasses.cameraLink = .hotspot
        first.all.glasses.linkPairingSeconds = 45
        let second = SettingsStore(defaults: defaults)
        XCTAssertEqual(second.all.glasses.cameraLink, .hotspot)
        XCTAssertEqual(second.all.glasses.linkPairingSeconds, 45)

        // Settings saved before the camera link existed load with its first guess.
        defaults.set(Data(#"{"glasses":{"frameRate":2}}"#.utf8), forKey: "settings")
        let old = SettingsStore(defaults: defaults).all.glasses
        XCTAssertEqual(old.frameRate, 2)
        XCTAssertEqual(old.cameraLink, .wifiAware)
        XCTAssertEqual(old.linkPairingSeconds, 120)
    }
}

/// What the kit's version 1.2.0 changed, on simulated glasses.
final class KitOneTwoTests: GlassesTestCase {

    func testGlassesThatAreNotWornRefuseASessionInPlainWords() async throws {
        glasses.takeOff()
        let link = self.link!
        await waitUntil(seconds: 3) { await link.status.glasses?.worn == false }
        do {
            try await link.start()
            report("not worn: the simulated glasses started a session anyway")
            await link.stop()
            throw XCTSkip("The simulated glasses start a session while not worn; only real glasses can show this.")
        } catch let problem as GlassesProblem {
            report("not worn: \(problem)")
            XCTAssertEqual(problem, .notWorn)
        }
    }

    func testAPoorCameraLinkStillGivesAFreshFrame() async throws {
        try await link.start()
        try glasses.setLossyLink(dropping: 0.3, delayUpToMilliseconds: 150)
        defer { try? glasses.setLossyLink(dropping: 0, delayUpToMilliseconds: 0) }
        let pictures = GlassesPictures(link: link)
        // Let the losses begin, then ask as a question would.
        try await Task.sleep(for: .seconds(2))
        let found = Slot<Data>()
        await waitUntil(seconds: 10) {
            guard let jpeg = try? await pictures.latestPicture(PictureRequest(way: .frame, maxSide: 640)) else { return false }
            found.put(jpeg)
            return true
        }
        let facts = link.camera.facts
        report("lossy link: \(facts)")
        let jpeg = try XCTUnwrap(found.value, "no frame came through a link that drops three in ten")
        XCTAssertTrue(PictureTools.looksLikeJPEG(jpeg))
        XCTAssertLessThan(try XCTUnwrap(facts.frameAge), link.config.maxFrameAgeSeconds)
    }
}
