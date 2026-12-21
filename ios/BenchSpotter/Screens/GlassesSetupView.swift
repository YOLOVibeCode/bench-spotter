import SwiftUI

/// The glasses page of Settings: what the app knows about the glasses, the setup steps that open the Meta AI
/// app, and what the camera stream is asked for.
struct GlassesSetupView: View {
    let model: AppModel

    var body: some View {
        @Bindable var store = model.settings
        let glasses = model.glasses
        Form {
            Section("Glasses") {
                FactRow("Meta's kit", kit(glasses.kit))
                FactRow("Registered", glasses.registration.rawValue)
                FactRow("Camera allowed", glasses.camera.rawValue)
                FactRow("Microphone allowed", glasses.microphone.rawValue)
                FactRow("Glasses", pair(glasses.glasses))
                if let battery = glasses.glasses?.battery { FactRow("Battery", "\(battery) %") }
                if let heat = glasses.glasses?.heat, heat != .unknown { FactRow("Heat", heat.rawValue) }
                FactRow("Session", glasses.session.rawValue)
                FactRow("Camera stream", glasses.stream.rawValue)
                FactRow("Camera link", glasses.linkPairing.words)
                FactRow("Taps and button", glasses.inputsActive ? "on" : "off")
                FactRow("\"Hey Meta, start\"", model.voiceStart.isListening ? "listening" : "not listening")
                if let problem = glasses.problem {
                    Text(problem.say).foregroundStyle(.red)
                    if let detail = problem.detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            Section {
                Button("Register with the Meta AI app") { Task { await model.register() } }
                Button("Allow the camera") { Task { await model.allowCamera() } }
                Button("Allow the microphone") { Task { await model.allowMicrophone() } }
                if let note = model.note { Text(note).foregroundStyle(.secondary) }
            } header: {
                Text("Setup")
            } footer: {
                Text("Each of these opens the Meta AI app. Do them once, before the first session, with developer mode switched on in the Meta AI app. They cannot be done while a session runs.")
            }
            Section {
                Picker("Size", selection: $store.all.glasses.resolution) {
                    Text("360 x 640").tag(GlassesConfig.Resolution.low)
                    Text("504 x 896").tag(GlassesConfig.Resolution.medium)
                    Text("720 x 1280").tag(GlassesConfig.Resolution.high)
                }
                Picker("Frames a second", selection: $store.all.glasses.frameRate) {
                    ForEach(GlassesConfig.frameRates, id: \.self) { Text("\($0)").tag($0) }
                }
                NumberRow(name: "A frame is too old after", value: $store.all.glasses.maxFrameAgeSeconds, range: 0.5...10)
                Picker("Link", selection: $store.all.glasses.cameraLink) {
                    ForEach(CameraLink.allCases, id: \.self) { Text($0.words).tag($0) }
                }
                Toggle("Take the double tap and the button", isOn: $store.all.glasses.useInputs)
            } header: {
                Text("Camera stream")
            } footer: {
                Text("These take effect when the app is next opened, not at the next session. Bringing the app back to the front is not enough: close it fully (swipe it away in the app switcher) and open it again. A low frame rate keeps the camera ready for little power. Wi-Fi Aware needs iOS 26.5 or later and a pairing once, with a code on this screen; without one the glasses' hotspot is used.")
            }
        }
        .navigationTitle("Glasses")
    }

    private func kit(_ kit: GlassesStatus.Kit) -> String {
        switch kit {
        case .notConfigured: return "not started"
        case .ready: return "ready"
        case .failed: return "failed"
        }
    }

    private func pair(_ glasses: GlassesStatus.Glasses?) -> String {
        guard let glasses else { return "none in reach" }
        // The glasses' own name is not shown: it can be a person's name, and screens get photographed.
        if glasses.needsUpdate { return "need an update" }
        if glasses.folded == true { return "folded" }
        if glasses.ready { return "ready" }
        return glasses.connected ? "connected" : "not in reach"
    }
}
