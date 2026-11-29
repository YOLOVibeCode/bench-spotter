#if DEBUG
    import SpotterCore
    import SwiftUI

    /// The Simulated glasses screen, in debug builds only: Meta's Mock Device Kit with a button for everything
    /// the wearer can do. With it the whole loop runs on a real phone with no glasses: the phone's own camera
    /// is the glasses' camera, and what is typed here (or said to the phone's microphone) is what the glasses
    /// "heard".
    ///
    /// A run with simulated glasses says that the wiring is right. It says nothing about real glasses.
    struct SimulatedGlassesView: View {
        let model: AppModel
        @State private var words = "Okay Spotter, what is this connector for?"
        @State private var feed = Feed.video
        @State private var liveSpeech = false
        @State private var battery = 80.0
        @State private var heat = GlassesStatus.Heat.fine

        enum Feed: String, CaseIterable {
            case video, backCamera, frontCamera

            var words: String {
                switch self {
                case .video: return "The test video"
                case .backCamera: return "This phone's back camera"
                case .frontCamera: return "This phone's front camera"
                }
            }
        }

        var body: some View {
            NavigationStack {
                List {
                    if let glasses = model.simulated {
                        picture
                        camera(glasses)
                        speech(glasses)
                        hands(glasses)
                        state(glasses)
                        Section {
                            Button("Remove the simulated glasses", role: .destructive) {
                                Task { await model.removeSimulatedGlasses() }
                            }
                        }
                    } else {
                        Section {
                            Button("Use simulated glasses") { Task { await model.useSimulatedGlasses() } }
                        } footer: {
                            Text("Debug builds only. Simulated glasses take the place of real ones until they are removed here or the app is closed. Then start a session on the Session screen, or run the checks of the First run screen.")
                        }
                    }
                    if let note = model.note { Section { Text(note).foregroundStyle(.secondary) } }
                }
                .navigationTitle("Simulated glasses")
            }
        }

        private var picture: some View {
            Section("What the camera stream shows") {
                if let preview = model.preview {
                    Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 240).frame(maxWidth: .infinity)
                } else {
                    Text("No picture yet. The stream runs while a session does.").foregroundStyle(.secondary)
                }
                FactRow("Session", model.glasses.session.rawValue)
            }
        }

        private func camera(_ glasses: SimulatedGlasses) -> some View {
            Section {
                Picker("Camera feed", selection: $feed) {
                    ForEach(Feed.allCases, id: \.self) { Text($0.words).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .onChange(of: feed) { _, now in
                    switch now {
                    case .video:
                        if let file = SimulatedGlasses.Bundled.feed { glasses.setFeed(.video(file)) }
                    case .backCamera: glasses.setFeed(.phoneCamera(front: false))
                    case .frontCamera: glasses.setFeed(.phoneCamera(front: true))
                    }
                }
                Button("Make the next full photo fail") { glasses.failNextPhoto() }
            } header: {
                Text("Camera")
            } footer: {
                Text("Choose the feed before the session starts. The phone's camera does not exist in the simulator.")
            }
        }

        private func speech(_ glasses: SimulatedGlasses) -> some View {
            Section {
                TextField("What the glasses hear", text: $words, axis: .vertical)
                    .autocorrectionDisabled()
                HStack {
                    Button("Say it") { glasses.say(words) }
                        .buttonStyle(.borderedProminent)
                    Button("Next") { glasses.say("next") }
                    Button("Yes") { glasses.say("yes") }
                    Button("No") { glasses.say("no") }
                }
                .buttonStyle(.bordered)
                Toggle("Hear through this phone's microphone", isOn: $liveSpeech)
                    .onChange(of: liveSpeech) { _, now in glasses.hearThroughThisDevice(now) }
                    .disabled(model.runner.phase != .off)
                Button("The recogniser goes quiet") { glasses.recogniserGoesQuiet() }
            } header: {
                Text("Speech")
            } footer: {
                Text("With the hearing set-up \"glasses\", the words arrive as if the glasses' own recogniser had written them. Set the microphone switch before the session starts. With the switch on, Meta's kit for simulated glasses does the listening with Apple's recogniser as the kit sets it up. This app cannot keep that recogniser on the phone: your voice may be sent to Apple to be turned into text.")
            }
        }

        private func hands(_ glasses: SimulatedGlasses) -> some View {
            Section("Hands") {
                Button("Double tap on the temple") { glasses.doubleTap() }
                Button("One tap on the temple (pause, resume)") { glasses.tapTemple() }
                Button("Tap and hold (ends the session)") { glasses.tapAndHoldTemple() }
                Button("Capture button, short") { glasses.pressCaptureButton(.short) }
                Button("Capture button, held") { glasses.pressCaptureButton(.hold) }
                Button("Capture button, twice") { glasses.pressCaptureButton(.double) }
                Button("\"Hey Meta, start Bench Spotter\"") { glasses.sayHeyMetaStart() }
            }
        }

        private func state(_ glasses: SimulatedGlasses) -> some View {
            Section("The glasses themselves") {
                HStack {
                    Button("Fold") { glasses.fold() }
                    Button("Unfold") { glasses.unfold() }
                    Button("Take off") { glasses.takeOff() }
                    Button("Put on") { glasses.putOn() }
                }
                .buttonStyle(.bordered)
                HStack {
                    Button("Switch off") { glasses.switchOff() }
                    Button("Switch on") { glasses.switchOn() }
                }
                .buttonStyle(.bordered)
                Picker("Heat", selection: $heat) {
                    Text("fine").tag(GlassesStatus.Heat.fine)
                    Text("warm").tag(GlassesStatus.Heat.warm)
                    Text("hot").tag(GlassesStatus.Heat.hot)
                    Text("too hot").tag(GlassesStatus.Heat.tooHot)
                }
                .onChange(of: heat) { _, now in glasses.setHeat(now) }
                VStack(alignment: .leading) {
                    Text("Battery: \(Int(battery)) %").font(.footnote).foregroundStyle(.secondary)
                    Slider(value: $battery, in: 0...100, step: 5) { editing in
                        if !editing { glasses.setBattery(Int(battery)) }
                    }
                }
            }
        }
    }
#endif
