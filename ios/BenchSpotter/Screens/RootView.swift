import SpotterCore
import SwiftUI

/// The app's screens, side by side. The app is used with the phone in a pocket: these are for setup and for
/// finding faults, so they are plain and the type is large.
struct RootView: View {
    enum Tab: String, Hashable {
        case session, settings
        case firstRun = "first-run"
        case simulated
    }

    let model: AppModel
    @State private var tab: Tab
    /// The pages open on the Settings screen. Kept here, so the Session screen's setup card can open one.
    @State private var settingsPath: [SettingsView.Page]
    @Environment(\.scenePhase) private var scenePhase

    /// True when the screens must not show what a session said: the app is not in front. The phone takes a
    /// picture of the screen at that moment and keeps it for the app switcher, also after the session has
    /// ended and forgotten everything.
    static func coversContent(in phase: ScenePhase) -> Bool {
        phase != .active
    }

    init(model: AppModel) {
        self.model = model
        var first = Tab.session
        var pages: [SettingsView.Page] = []
        #if DEBUG
            // A debug run can open on any screen: `--screen first-run`. "glasses" and "advanced" are pages of
            // Settings.
            if let name = AppModel.screenArgument {
                switch name {
                case "glasses": (first, pages) = (.settings, [.glasses])
                case "advanced": (first, pages) = (.settings, [.advanced])
                default: first = Tab(rawValue: name) ?? .session
                }
            }
        #endif
        _tab = State(initialValue: first)
        _settingsPath = State(initialValue: pages)
    }

    /// Goes to where a setup step is done.
    private func open(_ place: SetupStep.Place) {
        tab = .settings
        switch place {
        case .brain: settingsPath = []
        case .glassesPage: settingsPath = [.glasses]
        }
    }

    var body: some View {
        TabView(selection: $tab) {
            SessionView(model: model, open: open)
                .tabItem { Label("Session", systemImage: "waveform") }
                .tag(Tab.session)
            SettingsView(model: model, path: $settingsPath)
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(Tab.settings)
            FirstRunView(model: model)
                .tabItem { Label("First run", systemImage: "checklist") }
                .tag(Tab.firstRun)
            #if DEBUG
                SimulatedGlassesView(model: model)
                    .tabItem { Label("Simulated", systemImage: "eyeglasses") }
                    .tag(Tab.simulated)
            #endif
        }
        // Never smaller than "extra large", whatever the phone is set to.
        .dynamicTypeSize(DynamicTypeSize.xLarge...)
        .overlay {
            if Self.coversContent(in: scenePhase) { Cover() }
        }
        // A pairing link that opened the app changes nothing by itself: the owner is asked first.
        .alert(
            "Pair with this brain?",
            isPresented: Binding(get: { model.proposedPairing != nil }, set: { if !$0 { model.declineProposedPairing() } })
        ) {
            Button("Pair") {
                model.acceptProposedPairing()
                if model.brainAddress != nil { Task { await model.checkBrain() } }
            }
            Button("Do not pair", role: .cancel) { model.declineProposedPairing() }
        } message: {
            Text(model.proposedPairingQuestion ?? "")
        }
        // The glasses ask to send their camera over Wi-Fi Aware. Asked once per pair of glasses, and only while
        // the app is in front: with the phone put away the link turns the request down by itself.
        .alert(
            "Pair the camera link?",
            isPresented: Binding(get: { model.linkPairingCode != nil }, set: { _ in })
        ) {
            Button("Pair") { model.answerLinkPairing(pair: true) }
            Button("Use the glasses' hotspot", role: .cancel) { model.answerLinkPairing(pair: false) }
        } message: {
            Text(Self.linkPairingQuestion(code: model.linkPairingCode ?? ""))
        }
        .alert(
            "Pairing link",
            isPresented: Binding(get: { model.linkNotice != nil }, set: { if !$0 { model.dismissLinkNotice() } })
        ) {
            Button("OK") { model.dismissLinkNotice() }
        } message: {
            Text(model.linkNotice ?? "")
        }
    }
}

extension RootView {
    /// The question for a camera-link pairing. The code is the kit's; the phone's own window may ask for it.
    static func linkPairingQuestion(code: String) -> String {
        "Your glasses ask to send their camera over Wi-Fi Aware, so this phone can stay on your own Wi-Fi and keep reaching the brain.\n\nCode: \(code)\n\nPress Pair, then follow the phone's own pairing window; it may ask for this code. This is asked once for each pair of glasses."
    }
}

/// What is shown in place of the screens while the app is not in front: the name, and nothing of a session.
private struct Cover: View {
    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "eyeglasses").font(.largeTitle)
                Text("Bench Spotter").font(.title2.bold())
            }
            .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Small pieces the screens share

/// A row with a name and a value that may run over several lines.
struct FactRow: View {
    let name: String
    let value: String

    init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }

    var body: some View {
        LabeledContent(name) {
            Text(value).multilineTextAlignment(.trailing)
        }
    }
}

/// A number of seconds (or anything else that counts) with a plus and a minus.
struct NumberRow: View {
    let name: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...600
    var step = 0.5
    var unit = "s"

    var body: some View {
        Stepper(value: $value, in: range, step: step) {
            LabeledContent(name, value: "\(Self.text(value)) \(unit)")
        }
    }

    static func text(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }
}

/// A list of words, typed with commas between them.
struct WordListField: View {
    let prompt: String
    @Binding var words: [String]
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(prompt, text: $text, axis: .vertical)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focused)
            .onAppear { text = words.joined(separator: ", ") }
            .onChange(of: text) { _, now in
                words = now.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
            .onChange(of: words) { _, now in
                // Changed from outside (a reset): show it, unless the owner is typing here.
                if !focused { text = now.joined(separator: ", ") }
            }
    }
}

/// The words for each state of the loop.
extension LoopState {
    var words: String {
        switch self {
        case .off: return "Off"
        case .starting: return "Starting"
        case .idle: return "Listening"
        case .hearing: return "Taking down a question"
        case .working: return "Asking the brain"
        case .speaking: return "Speaking"
        case .paused: return "Paused"
        case .connectionLost: return "Connection lost"
        case .ended: return "Ended"
        }
    }
}

extension Expect {
    var words: String {
        switch self {
        case .none: return "nothing"
        case .yesno: return "yes or no"
        case .reading: return "a reading"
        case .choice: return "a choice"
        }
    }
}

extension Hearing {
    var words: String {
        switch self {
        case .glasses: return "Glasses: their own speech recognition"
        case .stream: return "Stream: sound on the camera stream"
        case .headset: return "Headset: the glasses as a Bluetooth headset"
        }
    }
}

extension PictureWay {
    var words: String {
        switch self {
        case .frame: return "Frame: the newest frame of the stream"
        case .still: return "Still: taken when the question ends"
        }
    }
}
