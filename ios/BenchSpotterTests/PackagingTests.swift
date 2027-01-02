import Network
import SpotterCore
import SwiftUI
import UIKit
import XCTest

@testable import BenchSpotter

/// The card on the Session screen that says what is still to set up: worked out from what the app knows, with
/// nothing asked of the glasses or the brain.
final class SetupStepTests: XCTestCase {
    private func glasses(
        _ registration: GlassesStatus.Registration = .registered, camera: GlassesStatus.Grant = .granted,
        microphone: GlassesStatus.Grant = .granted
    ) -> GlassesStatus {
        var status = GlassesStatus()
        status.registration = registration
        status.camera = camera
        status.microphone = microphone
        return status
    }

    private func states(_ steps: [SetupStep]) -> [SetupStep.State] { steps.map(\.state) }

    func testAPhoneThatWasNeverSetUpShowsEverythingStillToDo() {
        let steps = SetupStep.steps(brainAddress: nil, brainReady: nil, glasses: glasses(.available, camera: .denied, microphone: .denied))
        XCTAssertEqual(steps.map(\.kind), [.brain, .glasses, .camera, .microphone], "in the order they are done")
        XCTAssertEqual(states(steps), [.toDo, .toDo, .toDo, .toDo])
        XCTAssertTrue(SetupStep.cardShows(steps))
        XCTAssertTrue(steps[0].words.contains("Paste the pairing link"), steps[0].words)
    }

    func testTheCardGoesWhenEverythingIsSetUp() {
        let steps = SetupStep.steps(brainAddress: "http://100.64.0.1:8791", brainReady: true, glasses: glasses())
        XCTAssertEqual(states(steps), [.done, .done, .done, .done])
        XCTAssertFalse(SetupStep.cardShows(steps))
    }

    func testWhatIsOnlyNotKnownYetDoesNotKeepTheCardUp() {
        // With the glasses out of reach the kit does not say what is allowed, and a pairing from an earlier run
        // is not checked until the Session screen asks. Neither is something to do.
        let steps = SetupStep.steps(brainAddress: "http://100.64.0.1:8791", brainReady: nil, glasses: glasses(camera: .unknown, microphone: .unknown))
        XCTAssertEqual(states(steps), [.unknown, .done, .unknown, .unknown])
        XCTAssertFalse(SetupStep.cardShows(steps))
        XCTAssertTrue(steps[2].words.contains("in reach"), steps[2].words)
    }

    func testABrainThatDidNotAnswerIsStillToDo() {
        let steps = SetupStep.steps(brainAddress: "http://100.64.0.1:8791", brainReady: false, glasses: glasses())
        XCTAssertEqual(steps[0].state, .toDo)
        XCTAssertTrue(steps[0].words.contains("did not answer"), steps[0].words)
        XCTAssertTrue(SetupStep.cardShows(steps))
    }

    func testARegistrationThatWasStartedIsFinishedInTheMetaAIApp() {
        let step = SetupStep.steps(brainAddress: nil, brainReady: nil, glasses: glasses(.registering))[1]
        XCTAssertEqual(step.state, .toDo)
        XCTAssertTrue(step.words.contains("Meta AI app"), step.words)
    }

    func testEachStepGoesWhereItIsDone() {
        let steps = SetupStep.steps(brainAddress: nil, brainReady: nil, glasses: glasses())
        XCTAssertEqual(steps.map(\.place), [.brain, .glassesPage, .glassesPage, .glassesPage])
        for step in steps { XCTAssertFalse(step.title.isEmpty) }
    }
}

/// The icon, the app's colour, the launch screen and the version, as they are in the built app; and whether the
/// brain answered, which the card and the Settings screen show.
@MainActor
final class PackagingTests: XCTestCase {
    func testTheAppHasItsIconColourAndLaunchScreen() throws {
        let info = Bundle.main.infoDictionary ?? [:]
        let icons = try XCTUnwrap(info["CFBundleIcons"] as? [String: Any], "the build has no icon")
        let primary = try XCTUnwrap(icons["CFBundlePrimaryIcon"] as? [String: Any])
        XCTAssertEqual(primary["CFBundleIconName"] as? String, "AppIcon")
        XCTAssertNotNil(UIColor(named: "AccentColor"))
        XCTAssertNotNil(UIColor(named: "LaunchBackground"))
        XCTAssertNotNil(UIImage(named: "LaunchMark"))
        let launch = try XCTUnwrap(info["UILaunchScreen"] as? [String: Any])
        XCTAssertEqual(launch["UIColorName"] as? String, "LaunchBackground")
        XCTAssertEqual(launch["UIImageName"] as? String, "LaunchMark")
    }

    /// White on the app's colour, as on the Start button: at least 4.5 to 1 in light mode, 3 to 1 (large bold
    /// text) in dark mode.
    func testWhiteTextReadsOnTheAppsColour() throws {
        let accent = try XCTUnwrap(UIColor(named: "AccentColor"))
        func contrast(_ style: UIUserInterfaceStyle) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            accent.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&r, green: &g, blue: &b, alpha: &a)
            func linear(_ c: CGFloat) -> Double {
                let c = Double(c)
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
            return 1.05 / (luminance + 0.05)
        }
        XCTAssertGreaterThanOrEqual(contrast(.light), 4.5)
        XCTAssertGreaterThanOrEqual(contrast(.dark), 3.0)
    }

    func testTheVersionOnTheSettingsScreen() {
        XCTAssertEqual(SettingsView.versionLine(["CFBundleShortVersionString": "0.2.0", "CFBundleVersion": "2"]), "0.2.0 (build 2)")
        XCTAssertEqual(SettingsView.versionLine(["CFBundleShortVersionString": "0.2.0"]), "0.2.0")
        XCTAssertEqual(SettingsView.versionLine([:]), "unknown")
        let built = SettingsView.versionLine(Bundle.main.infoDictionary ?? [:])
        XCTAssertNotNil(built.range(of: #"^\d+\.\d+\.\d+ \(build \d+\)$"#, options: .regularExpression), built)
    }

    func testCheckingTheBrainSaysWhetherItAnswers() async throws {
        let suite = "benchspotter.tests.\(UUID().uuidString)"
        let pairing = PairingStore(service: suite)
        let model = AppModel(pairing: pairing, settings: SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
        defer {
            pairing.clear()
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        var quick = SpotterSettings()
        quick.brainQuickSeconds = 2
        model.settings.all.spotter = quick
        let token = "test-token-\(UUID().uuidString)"

        await model.checkBrain()
        XCTAssertNil(model.brainReady, "no pairing: nothing to say")

        // Nothing listens there.
        try model.pair(address: "http://127.0.0.1:9", token: token)
        XCTAssertNil(model.brainReady, "a new pairing is not checked yet")
        await model.checkBrain()
        XCTAssertEqual(model.brainReady, false)

        XCTAssertNil(model.brainLogs, "no answer: whether it keeps a log is not known")

        // A brain that answers, with Claude Code signed in, and then one where it is not; then brains that say
        // whether they keep a bench log.
        let cases: [(signedIn: Bool, ready: Bool, logs: Bool?)] = [(true, true, nil), (false, false, nil), (true, true, true), (true, true, false)]
        for (signedIn, ready, logs) in cases {
            let log = logs.map { #","benchLog":\#($0)"# } ?? ""
            let server = try HealthServer(json: #"{"version":"0.1.0","brain":"claude-code","model":"made-up","signedIn":\#(signedIn)\#(log)}"#)
            try model.pair(address: "http://127.0.0.1:\(try await server.port())", token: token)
            XCTAssertNil(model.brainLogs, "a new pairing: not known yet")
            await model.checkBrain()
            XCTAssertEqual(model.brainReady, ready, model.brainCheck ?? "")
            XCTAssertEqual(model.brainLogs, logs, model.brainCheck ?? "")
            XCTAssertEqual(model.brainCheck?.contains("The bench log is on") ?? false, logs == true, model.brainCheck ?? "")
            if logs == true {
                try draw(SessionView(model: model), named: "session-bench-log")
                try draw(SettingsView(model: model, path: .constant([])), named: "settings-bench-log")
            }
            server.stop()
        }

        model.forgetBrain()
        XCTAssertNil(model.brainReady)
        XCTAssertNil(model.brainLogs)
        await model.link.shutDown()
    }
}

/// With BENCH_SPOTTER_SCREENS_DIR set (TEST_RUNNER_BENCH_SPOTTER_SCREENS_DIR for xcodebuild), draws a screen there
/// as a picture, to be looked at. Otherwise it does nothing.
@MainActor
private func draw(_ view: some View, named name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["BENCH_SPOTTER_SCREENS_DIR"] else { return }
    let host = UIHostingController(rootView: view)
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "the test host has no window")
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    window.rootViewController = host
    window.isHidden = false
    host.view.frame = window.bounds
    host.view.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(1.0))
    let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
        host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
    }
    try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    window.isHidden = true
}

/// Answers every request on this phone's own address with one JSON body, as the brain's `GET /health` does.
private final class HealthServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "health-server")

    init(json: String) throws {
        listener = try NWListener(using: .tcp, on: .any)
        let body = Data(json.utf8)
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            HealthServer.answer(connection, body: body, seen: Data())
        }
        listener.start(queue: queue)
    }

    private static func answer(_ connection: NWConnection, body: Data, seen: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
            let all = seen + (data ?? Data())
            if all.range(of: Data("\r\n\r\n".utf8)) == nil, !done, error == nil {
                answer(connection, body: body, seen: all)
                return
            }
            let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    /// The port, once the listener has one.
    func port() async throws -> UInt16 {
        for _ in 0..<100 {
            if let port = listener.port?.rawValue, port != 0 { return port }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw URLError(.cannotConnectToHost)
    }

    func stop() { listener.cancel() }
}
