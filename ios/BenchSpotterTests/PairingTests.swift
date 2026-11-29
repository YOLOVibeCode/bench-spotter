import SpotterCore
import SpotterCoreTesting
import XCTest

@testable import BenchSpotter

/// The pairing with the brain: one link, kept in the Keychain and nowhere else. No glasses.
@MainActor
final class PairingTests: XCTestCase {
    /// Made up for the tests. It is not a real token and there is no such brain.
    private let token = "test-token-\(UUID().uuidString)"
    private var store: PairingStore!

    override func setUp() async throws {
        store = PairingStore(service: "benchspotter.tests.\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        store.clear()
    }

    func testTheLinkIsKeptAndReadBack() throws {
        XCTAssertNil(store.load())
        let link = try PairingLink(url: URL(string: "http://brain.example:8787")!, token: token)
        try store.save(link)
        XCTAssertEqual(store.load(), link)

        // A new link takes the place of the old one.
        let other = try PairingLink(url: URL(string: "https://other.example")!, token: token + "-2")
        try store.save(other)
        XCTAssertEqual(store.load(), other)

        store.clear()
        XCTAssertNil(store.load())
    }

    func testAPairingLinkThatOpensTheAppChangesNothingUntilTheOwnerSaysYes() async throws {
        let model = AppModel(pairing: store)
        XCTAssertNil(model.brainAddress)
        let link = try PairingLink(url: URL(string: "http://brain.example:8787")!, token: token)

        // Anybody can make such a link. Opening it saves nothing: it is a question to the owner.
        await model.open(try XCTUnwrap(URL(string: link.link)))
        XCTAssertNil(model.brainAddress)
        XCTAssertNil(store.load(), "a link from outside the app was saved without a question")
        XCTAssertEqual(model.proposedPairing, link)
        let question = try XCTUnwrap(model.proposedPairingQuestion)
        XCTAssertTrue(question.contains("http://brain.example:8787"), question)
        XCTAssertFalse(question.contains(token), "the token is never shown")

        // Yes: now it is kept, in the Keychain only.
        model.acceptProposedPairing()
        XCTAssertNil(model.proposedPairing)
        XCTAssertEqual(model.brainAddress, "http://brain.example:8787")
        XCTAssertEqual(store.load(), link)
        // Not in the app's settings, and not in what the model shows.
        let settings = String(describing: UserDefaults.standard.dictionaryRepresentation())
        XCTAssertFalse(settings.contains(token))
        XCTAssertFalse((model.note ?? "").contains(token))
        XCTAssertFalse(String(describing: link).contains(token))

        model.forgetBrain()
        XCTAssertNil(model.brainAddress)
        XCTAssertNil(store.load())
    }

    func testAPairingLinkFromOutsideCannotReplaceThePairingByItself() async throws {
        let mine = try PairingLink(url: URL(string: "http://100.64.0.7:8791")!, token: token)
        try store.save(mine)
        // An app that has run before: its preferences are not empty.
        let suite = "benchspotter.tests.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertTrue(settings.takeFirstStart())
        let model = AppModel(pairing: store, settings: settings)
        XCTAssertEqual(model.brainAddress, "http://100.64.0.7:8791")

        // A link in a message or on a web page, with somebody else's address in it.
        let theirs = try PairingLink(url: URL(string: "https://someone-else.example")!, token: "made-up-\(UUID().uuidString)")
        await model.open(try XCTUnwrap(URL(string: theirs.link)))
        XCTAssertEqual(store.load(), mine, "the owner's pairing was replaced by a link that opened the app")
        XCTAssertEqual(model.brainAddress, "http://100.64.0.7:8791")
        // The question names both addresses, and says that the new one is not on a private network.
        let question = try XCTUnwrap(model.proposedPairingQuestion)
        XCTAssertTrue(question.contains("https://someone-else.example"), question)
        XCTAssertTrue(question.contains("It replaces http://100.64.0.7:8791."), question)
        XCTAssertTrue(question.contains("not on a private network"), question)
        XCTAssertFalse(question.contains(theirs.token))

        // No: everything stays as it was.
        model.declineProposedPairing()
        XCTAssertNil(model.proposedPairing)
        XCTAssertEqual(store.load(), mine)
        XCTAssertEqual(model.brainAddress, "http://100.64.0.7:8791")

        // Pasting on the Settings screen is the owner's own act, and is kept at once.
        try model.pair(with: theirs.link)
        XCTAssertEqual(store.load(), theirs)
        store.clear()
        await model.link.shutDown()
    }

    func testAPairingLinkThatArrivesWhileASessionRunsIsRefused() async throws {
        let mine = try PairingLink(url: URL(string: "http://100.64.0.7:8791")!, token: token)
        try store.save(mine)
        let suite = "benchspotter.tests.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertTrue(settings.takeFirstStart())
        // A session that is starting and gets nowhere for a while: the sound takes its time to come up.
        var parts = SessionParts()
        let recorder = EventRecorder()
        let hold = Slot<CheckedContinuation<Void, Never>>()
        parts.audio = { _ in
            SilentAudio(recorder: recorder) {
                await withCheckedContinuation { hold.put($0) }
            }
        }
        let model = AppModel(pairing: store, settings: settings, parts: parts)
        let starting = Task { await model.runner.start() }
        let begun = await waitUntil(seconds: 5) { hold.value != nil }
        XCTAssertTrue(begun)
        XCTAssertEqual(model.runner.phase, .starting)

        let theirs = try PairingLink(url: URL(string: "https://someone-else.example")!, token: "made-up-\(UUID().uuidString)")
        await model.open(try XCTUnwrap(URL(string: theirs.link)))
        XCTAssertNil(model.proposedPairing, "a link is not even proposed while a session runs")
        XCTAssertEqual(store.load(), mine)
        XCTAssertTrue(model.linkNotice?.contains("Nothing was changed") ?? false, model.linkNotice ?? "no notice")
        model.dismissLinkNotice()
        XCTAssertNil(model.linkNotice)

        // A link that was proposed before a session began is refused when the yes comes after.
        await model.runner.stop()
        hold.take()?.resume()
        await starting.value
        XCTAssertEqual(model.runner.phase, .off)
        await model.open(try XCTUnwrap(URL(string: theirs.link)))
        XCTAssertEqual(model.proposedPairing, theirs)
        let again = Task { await model.runner.start() }
        await waitUntil(seconds: 5) { hold.value != nil }
        model.acceptProposedPairing()
        XCTAssertEqual(store.load(), mine, "the pairing was replaced in the middle of a session")
        XCTAssertNotNil(model.linkNotice)
        await model.runner.stop()
        hold.take()?.resume()
        await again.value
        await model.link.shutDown()
    }

    func testTheKeychainEntryOfAnEarlierInstallIsRemovedAtTheFirstStart() async throws {
        // iOS keeps an app's Keychain entry when the app is deleted. The app's preferences go: an app that
        // starts with none has just been put on the phone.
        let suite = "benchspotter.tests.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let left = try PairingLink(url: URL(string: "http://brain.example:8787")!, token: token)
        try store.save(left)

        let first = AppModel(pairing: store, settings: SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
        XCTAssertNil(store.load(), "a pairing from before the app was deleted came back")
        XCTAssertNil(first.brainAddress)

        // From then on a pairing stays, from one start of the app to the next.
        try first.pair(with: left.link)
        let second = AppModel(pairing: store, settings: SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
        XCTAssertEqual(store.load(), left)
        XCTAssertEqual(second.brainAddress, "http://brain.example:8787")
        await first.link.shutDown()
        await second.link.shutDown()
    }

    func testWhatIsSaidAboutABrainsAddress() throws {
        func url(_ text: String) throws -> URL { try XCTUnwrap(URL(string: text)) }
        // On the phone itself, on a home network, or on a private network between the owner's own devices.
        for address in [
            "http://127.0.0.1:8791", "http://localhost:8791", "http://192.168.1.20:8791", "http://10.0.0.5:8791",
            "http://172.16.4.1:8791", "http://172.31.255.1:8791", "http://169.254.10.10:8791", "http://100.64.0.7:8791",
            "http://100.127.255.254:8791", "http://bench-mac.local:8791", "http://bench-mac:8791", "http://bench-mac.example.ts.net:8791",
            "http://[fd7a:115c:a1e0::1]:8791", "http://[fe80::1]:8791", "http://[::1]:8791",
        ] {
            XCTAssertTrue(BrainAddress.isPrivate(try url(address)), address)
        }
        for address in [
            "https://brain.example.org", "http://203.0.113.7:8791", "http://172.32.0.1:8791", "http://100.128.0.1:8791",
            "http://100.63.255.255:8791", "http://192.169.1.1:8791", "https://nots.net", "http://[2001:db8::1]:8791",
        ] {
            XCTAssertFalse(BrainAddress.isPrivate(try url(address)), address)
        }
        // A private address over plain http: one sentence, about the link not being encrypted.
        let home = BrainAddress.warnings(for: try url("http://192.168.1.20:8791"))
        XCTAssertEqual(home.count, 1)
        XCTAssertTrue(home[0].contains("not encrypted"), home[0])
        // An address out on the internet over https: one sentence, about that.
        let far = BrainAddress.warnings(for: try url("https://brain.example.org"))
        XCTAssertEqual(far.count, 1)
        XCTAssertTrue(far[0].contains("not on a private network"), far[0])
        XCTAssertTrue(BrainAddress.warnings(for: try url("https://bench-mac.example.ts.net")).isEmpty)
    }

    func testALinkThatIsNotAPairingLinkChangesNothing() async throws {
        let model = AppModel(pairing: store)
        await model.open(URL(string: "benchspotter://something-else")!)
        XCTAssertNil(model.brainAddress)
        XCTAssertNil(store.load())
        XCTAssertEqual(model.note, "That link is not a pairing link.")
        XCTAssertThrowsError(try model.pair(with: "benchspotter://pair?url=ftp%3A%2F%2Fbrain.example&token=abc"))
        XCTAssertNil(store.load())
    }

    func testTheAppsOwnLinksAndPermissionsAreInItsInfoFile() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        let types = try XCTUnwrap(info["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        XCTAssertEqual(schemes, [PairingLink.scheme])

        // What Meta's kit reads. Usage reports to Meta are switched off.
        let kit = try XCTUnwrap(info["MWDAT"] as? [String: Any])
        XCTAssertEqual(kit["AppLinkURLScheme"] as? String, "\(PairingLink.scheme)://")
        XCTAssertEqual(kit["MetaAppID"] as? String, "0")
        XCTAssertEqual((kit["Analytics"] as? [String: Any])?["OptOut"] as? Bool, true)

        let background = try XCTUnwrap(info["UIBackgroundModes"] as? [String])
        XCTAssertEqual(Set(background), ["bluetooth-central", "bluetooth-peripheral", "audio"])
        for key in [
            "NSBluetoothAlwaysUsageDescription", "NSLocalNetworkUsageDescription", "NSMicrophoneUsageDescription",
            "NSSpeechRecognitionUsageDescription",
        ] {
            XCTAssertFalse((info[key] as? String ?? "").isEmpty, key)
        }
        XCTAssertEqual(info["NSBonjourServices"] as? [String], ["_bonjour._tcp"])

        // Plain http is allowed to a private network only, never to everything.
        let transport = try XCTUnwrap(info["NSAppTransportSecurity"] as? [String: Any])
        XCTAssertNil(transport["NSAllowsArbitraryLoads"])
        let exceptions = try XCTUnwrap(transport["NSExceptionDomains"] as? [String: Any])
        XCTAssertEqual(Set(exceptions.keys), ["100.64.0.0/10", "ts.net"])
    }
}
