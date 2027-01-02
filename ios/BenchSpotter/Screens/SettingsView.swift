import SpotterCore
import SwiftUI

/// The Settings screen: the pairing with the brain, the glasses, the key word and the voice, with the rest under
/// Advanced: how the wearer is heard, how the picture is taken, the lengths of the windows, sound and network.
///
/// Every setting is a first guess that the first run on glasses may change. A change takes effect at the
/// next session. The brain's address and token are not settings: they are kept in the Keychain.
struct SettingsView: View {
    let model: AppModel
    /// The pages open on top of the screen. Kept by the tabs, so the Session screen can open a page.
    @Binding var path: [Page]
    @State private var link = ""
    @State private var address = ""
    @State private var token = ""
    @State private var pairingNote: String?

    enum Page: Hashable {
        case glasses, advanced
    }

    var body: some View {
        @Bindable var store = model.settings
        NavigationStack(path: $path) {
            Form {
                brain
                Section {
                    NavigationLink(value: Page.glasses) {
                        FactRow("Glasses", glassesLine)
                    }
                } footer: {
                    Text("Registering with the Meta AI app, allowing the camera and the microphone, and the camera stream.")
                }
                keyWord(store)
                voice(store)
                Section {
                    NavigationLink("Advanced", value: Page.advanced)
                } footer: {
                    Text("How you are heard, how the picture is taken, the windows of time, sound and network, and setting everything back.")
                }
                about
            }
            .navigationTitle("Settings")
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .glasses: GlassesSetupView(model: model)
                case .advanced: AdvancedSettingsView(model: model)
                }
            }
        }
    }

    private var glassesLine: String {
        let status = model.glasses
        guard let glasses = status.glasses else { return status.registration == .registered ? "none in reach" : "not registered" }
        return glasses.ready ? "ready" : (glasses.connected ? "connected" : "not in reach")
    }

    // MARK: The brain

    private var brain: some View {
        Section {
            FactRow("Paired with", model.brainAddress ?? "nothing yet")
            if model.brainAddress != nil { brainState }
            if let logs = model.brainLogs { FactRow("Bench log", logs ? "On: kept on the Mac" : "Off: nothing is kept") }
            ForEach(model.brainAddressWarnings, id: \.self) { warning in
                Text(warning).font(.callout).foregroundStyle(.orange)
            }
            PasteButton(payloadType: String.self) { strings in
                let text = strings.first ?? ""
                Task { @MainActor in pair { try model.pair(with: text) } }
            }
            DisclosureGroup("Other ways to pair") {
                // The link has the token in it, so what is typed or pasted here is shown as dots.
                SecureField("Paste the pairing link here", text: $link)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Pair with this link") {
                    pair { try model.pair(with: link) }
                    link = ""
                }
                .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                TextField("By hand: http://address:8791", text: $address)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                SecureField("Token", text: $token)
                Button("Keep this address and token") {
                    pair { try model.pair(address: address, token: token) }
                    token = ""
                }
                .disabled(address.isEmpty || token.isEmpty)
            }
            if let pairingNote { Text(pairingNote).foregroundStyle(.secondary) }
            Button("Check the brain") { Task { await model.checkBrain() } }
                .disabled(model.brainAddress == nil)
            if let check = model.brainCheck { Text(check) }
            if model.brainAddress != nil {
                Button("Forget the brain", role: .destructive) {
                    model.forgetBrain()
                    pairingNote = nil
                }
            }
        } header: {
            Text("Brain")
        } footer: {
            Text("On the Mac, \"npm run pair\" in the brain folder puts the pairing link on the clipboard. Press Paste. The address and the token are kept in the phone's Keychain, and the token is never shown. Pairing asks the brain once whether it answers. The bench log is switched on and off on the Mac, in the brain's settings.")
        }
    }

    /// Whether the brain answered when it was last asked.
    @ViewBuilder
    private var brainState: some View {
        switch model.brainReady {
        case true?:
            Label("Answers", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case false?:
            Label("Did not answer", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case nil:
            Label(model.brainCheck == "Asking ..." ? "Asking ..." : "Not checked yet", systemImage: "questionmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    private func pair(_ work: () throws -> Void) {
        do {
            try work()
            pairingNote = "Paired."
            // Asked at once, so the owner sees whether the brain answers without another press.
            Task { await model.checkBrain() }
        } catch {
            pairingNote = AppModel.explain(error)
        }
    }

    // MARK: About

    private var about: some View {
        Section {
            FactRow("Version", Self.versionLine(Bundle.main.infoDictionary ?? [:]))
        } header: {
            Text("About")
        } footer: {
            Text("Bench Spotter is not affiliated with Meta, Ray-Ban or Anthropic.")
        }
    }

    /// "0.2.0 (build 2)", from the app's Info.plist.
    static func versionLine(_ info: [String: Any]) -> String {
        let version = info["CFBundleShortVersionString"] as? String ?? "unknown"
        guard let build = info["CFBundleVersion"] as? String else { return version }
        return "\(version) (build \(build))"
    }

    // MARK: The key word

    private func keyWord(_ store: SettingsStore) -> some View {
        @Bindable var store = store
        return Section {
            TextField("Okay Spotter", text: $store.all.spotter.keyWord)
                .autocorrectionDisabled()
            VStack(alignment: .leading) {
                Text("Other spellings").font(.footnote).foregroundStyle(.secondary)
                WordListField(prompt: "ok spotter, hey spotter", words: $store.all.spotter.keyWordSpellings)
            }
            Toggle("Also take a word one letter away", isOn: $store.all.spotter.keyWordFuzzy)
        } header: {
            Text("Key word")
        } footer: {
            Text("The word that starts a question. The spellings are other ways a recogniser may write it, with commas between them. The First run screen shows how yours writes it.")
        }
    }

    // MARK: The voice

    private func voice(_ store: SettingsStore) -> some View {
        @Bindable var store = store
        let voices = Speaker.voices(language: store.all.voice.language)
        return Section {
            Picker("Voice", selection: $store.all.spotter.voice) {
                Text("The best one installed").tag(String?.none)
                ForEach(voices) { Text($0.label).tag(String?.some($0.id)) }
            }
            VStack(alignment: .leading) {
                Text("Speed").font(.footnote).foregroundStyle(.secondary)
                Slider(value: $store.all.spotter.speechRate, in: 0.3...0.7)
            }
            Button("Try the voice") { Task { await model.tryVoice() } }
            Button("Play the six tones") { Task { await model.playTones() } }
            if let note = model.soundNote { Text(note).foregroundStyle(.secondary) }
        } header: {
            Text("Voice and tones")
        } footer: {
            Text("Better voices are fetched in the phone's own settings: Accessibility, Read & Speak, Voices. The app cannot fetch them.")
        }
    }
}

/// The Advanced page of Settings: how the wearer is heard, how the picture is taken, the lengths of the windows,
/// sound and network, and setting every setting back. The first run on glasses is what decides most of these.
struct AdvancedSettingsView: View {
    let model: AppModel
    @State private var confirmReset = false

    var body: some View {
        @Bindable var store = model.settings
        Form {
            hearing(store)
            picture(store)
            windows(store)
            sound(store)
            Section {
                Button("Back to the first guesses", role: .destructive) { confirmReset = true }
            } footer: {
                Text("Sets every setting back, on this page and the Settings screen. The pairing with the brain stays.")
            }
        }
        .navigationTitle("Advanced")
        .confirmationDialog("Set every setting back to its first guess?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Set them back", role: .destructive) { model.settings.reset() }
        }
    }

    // MARK: Hearing

    private func hearing(_ store: SettingsStore) -> some View {
        @Bindable var store = store
        return Section {
            Picker("Hearing set-up", selection: $store.all.spotter.hearing) {
                ForEach(Hearing.allCases, id: \.self) { Text($0.words).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            if store.all.spotter.hearing == .glasses {
                NumberRow(name: "Restart the listening every", value: $store.all.spotter.hearingRestartSeconds, range: 10...600, step: 5)
            } else {
                Picker("iPhone recogniser", selection: $store.all.voice.recogniser) {
                    Text("The first that starts").tag(VoiceSettings.Recogniser.automatic)
                    Text("New: speech").tag(VoiceSettings.Recogniser.speech)
                    Text("New: dictation").tag(VoiceSettings.Recogniser.dictation)
                    Text("Older one").tag(VoiceSettings.Recogniser.legacy)
                }
                TextField("Language, such as en-US", text: $store.all.voice.language)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                VStack(alignment: .leading) {
                    Text("Words worth expecting").font(.footnote).foregroundStyle(.secondary)
                    WordListField(prompt: "part names, with commas between them", words: $store.all.voice.extraWords)
                }
                Button("Prepare the iPhone's speech recognition") { Task { await model.prepareRecogniser() } }
                if let note = model.recogniserNote { Text(note).font(.callout) }
            }
            if store.all.spotter.hearing == .headset {
                Toggle("Only with a Bluetooth microphone", isOn: $store.all.voice.headsetNeedsBluetooth)
                NumberRow(name: "Wait for the voice route", value: $store.all.voice.headsetRouteWaitSeconds, range: 0...10)
            }
        } header: {
            Text("Hearing")
        } footer: {
            Text(hearingFooter(store.all.spotter.hearing))
        }
    }

    private func hearingFooter(_ hearing: Hearing) -> String {
        switch hearing {
        case .glasses:
            return "The glasses turn speech into text themselves. Full sound quality, and a session can start with the phone locked. The glasses' recogniser is reported to go quiet after about a minute, so it is restarted on a timer."
        case .stream:
            return "The microphones' sound comes with the camera stream and the iPhone turns it into text. Full sound quality, and a session can start with the phone locked."
        case .headset:
            return "The glasses work as a Bluetooth headset and the iPhone turns the sound into text. The sound is voice quality, and a session can only start with the app open: a locked phone cannot open the microphone."
        }
    }

    // MARK: The picture

    private func picture(_ store: SettingsStore) -> some View {
        @Bindable var store = store
        return Section {
            Picker("Picture way", selection: $store.all.spotter.pictureWay) {
                ForEach(PictureWay.allCases, id: \.self) { Text($0.words).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Toggle("\"Read that\" takes a full photo", isOn: $store.all.spotter.photoOnRequest)
            NumberRow(
                name: "Longest side sent",
                value: Binding(get: { Double(store.all.spotter.maxPictureSide) }, set: { store.all.spotter.maxPictureSide = Int($0) }),
                range: 320...1280, step: 160, unit: "pixels")
            NumberRow(name: "Wait for the picture", value: $store.all.spotter.pictureWaitSeconds, range: 0.5...15)
        } header: {
            Text("Picture")
        } footer: {
            Text("A fresh picture goes with a question, \"look\", \"next\" and a spoken reply. The full photo stops the camera stream for a few seconds; leave it off until the First run shows that small print cannot be read without it.")
        }
    }

    // MARK: The windows

    private func windows(_ store: SettingsStore) -> some View {
        @Bindable var store = store
        return Section {
            NumberRow(name: "Follow-up, after an answer", value: $store.all.spotter.followUpSeconds, range: 0...60, step: 1)
            NumberRow(name: "Reply, after the guide asked", value: $store.all.spotter.replySeconds, range: 10...600, step: 10)
            NumberRow(name: "Wait after the key word alone", value: $store.all.spotter.keyWordWaitSeconds, range: 1...20)
            NumberRow(name: "Quiet after finished text", value: $store.all.spotter.endSilenceAfterFinal, range: 0.3...6, step: 0.1)
            NumberRow(name: "Quiet after unfinished text", value: $store.all.spotter.endSilenceAfterPartial, range: 0.5...8, step: 0.1)
            NumberRow(name: "Quiet on the microphone", value: $store.all.spotter.endSilenceAudio, range: 0.3...6, step: 0.1)
            NumberRow(name: "Quiet after \"and\", \"the\", \"um\"", value: $store.all.spotter.endSilenceUnfinished, range: 0.5...10, step: 0.5)
            NumberRow(name: "Deaf after the guide spoke", value: $store.all.spotter.ownVoiceTailSeconds, range: 0...10)
            NumberRow(name: "Drop its own words for", value: $store.all.spotter.ownVoiceMatchSeconds, range: 0...30, step: 1)
        } header: {
            Text("Windows")
        } footer: {
            Text("How long the guide takes words without the key word, how much quiet ends a question, and for how long it ignores what may be its own voice.")
        }
    }

    // MARK: Sound and network

    private func sound(_ store: SettingsStore) -> some View {
        @Bindable var store = store
        return Section {
            Toggle("Keep the app awake with silence", isOn: $store.all.voice.silenceKeepsAwake)
            Toggle("Let other apps' sound go on", isOn: $store.all.voice.mixWithOtherSound)
            Toggle("Sound only on a Bluetooth device", isOn: $store.all.voice.soundOnlyOnGlasses)
            VStack(alignment: .leading) {
                Text("Loudness of the tones").font(.footnote).foregroundStyle(.secondary)
                Slider(value: $store.all.voice.toneVolume, in: 0...1)
            }
            Toggle("Watch the phone's network", isOn: $store.all.voice.watchNetwork)
            if store.all.voice.watchNetwork {
                NumberRow(name: "Gone for this long counts", value: $store.all.voice.networkLostSeconds, range: 0...30)
            }
        } header: {
            Text("Sound and network")
        } footer: {
            Text("\"Keep the app awake\" is for the glasses and stream set-ups: switch it on when the lock test of the First run shows that the phone puts the app to sleep in a pocket.")
        }
    }
}
