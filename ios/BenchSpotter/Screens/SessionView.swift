import SpotterCore
import SwiftUI

/// The Session screen: what the guide is doing, Start and Stop, what is still to set up, the walkthrough and its
/// step, the last question and answer. Folded away below: a field to type a question for trying things with no
/// speech, and the details for finding faults.
///
/// Nothing on it is kept on the phone. What it shows comes from the session's memory and is gone when the session
/// ends. When the brain keeps a bench log on the Mac, a line under the state says so.
struct SessionView: View {
    let model: AppModel
    /// Opens the place where a setup step is done.
    var open: (SetupStep.Place) -> Void = { _ in }
    @State private var typed = ""
    @State private var typingShown = false
    @State private var detailsShown = false

    private var runner: SessionRunner { model.runner }

    var body: some View {
        NavigationStack {
            List {
                state
                if runner.phase == .off, SetupStep.cardShows(steps) { setupCard }
                if let now = runner.snapshot, runner.isRunning {
                    walkthrough(now)
                    lastTurn(now)
                }
                typing
                details
            }
            .navigationTitle("Session")
        }
        // A pairing from an earlier run is asked, once, whether the brain answers. Only "how are you" is sent.
        .task {
            if model.brainAddress != nil, model.brainReady == nil, runner.phase == .off { await model.checkBrain() }
        }
    }

    /// Said under the state when the brain keeps a bench log, so nobody is recorded without knowing it.
    static let benchLogLine = "The bench log is on: the Mac keeps what is said and seen."

    private var steps: [SetupStep] {
        SetupStep.steps(brainAddress: model.brainAddress, brainReady: model.brainReady, glasses: model.glasses)
    }

    // MARK: The state, Start and Stop

    private var headline: String {
        switch runner.phase {
        case .off: return runner.snapshot?.state == .ended ? "Ended" : "Off"
        case .starting: return "Starting"
        case .stopping: return "Stopping"
        case .running: return runner.snapshot?.state.words ?? "Starting"
        }
    }

    /// A sign and a colour for what the guide is doing, so the state can be read from across the bench.
    private var look: (symbol: String, colour: Color) {
        switch runner.phase {
        case .off: return ("power", .secondary)
        case .starting, .stopping: return ("hourglass", .secondary)
        case .running:
            switch runner.snapshot?.state ?? .starting {
            case .off, .ended: return ("power", .secondary)
            case .starting: return ("hourglass", .secondary)
            case .idle: return ("ear", .green)
            case .hearing: return ("waveform", .accentColor)
            case .working: return ("ellipsis.bubble", .accentColor)
            case .speaking: return ("speaker.wave.2.fill", .accentColor)
            case .paused: return ("pause.circle.fill", .orange)
            case .connectionLost: return ("wifi.exclamationmark", .red)
            }
        }
    }

    private var state: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Image(systemName: look.symbol).foregroundStyle(look.colour).accessibilityHidden(true)
                    Text(headline)
                }
                .font(.largeTitle.bold())
                Text(glassesSummary).font(.callout).foregroundStyle(.secondary)
                if model.brainLogs == true {
                    Label(SessionView.benchLogLine, systemImage: "book.closed")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(runner.waiting, id: \.self) { reason in
                    Text("Waiting: \(reason.words).").foregroundStyle(.orange)
                }
                if let problem = runner.problem {
                    Text(problem.say).foregroundStyle(.red)
                    if let detail = problem.detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                if let error = runner.snapshot?.lastError, runner.isRunning {
                    Text(error.say).foregroundStyle(.red)
                }
                if let problem = runner.glassesProblem, runner.isRunning {
                    Text(problem.say).foregroundStyle(.red)
                }
                if let problem = runner.hearingProblem, runner.isRunning {
                    Text(problem.say).foregroundStyle(.red)
                    if let detail = problem.detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .padding(.vertical, 4)
            .listRowSeparator(.hidden)
            switch runner.phase {
            case .off:
                Button {
                    Task { await runner.start() }
                } label: {
                    Text("Start").font(.title2.bold()).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .listRowSeparator(.hidden)
            case .starting, .running:
                Button(role: .destructive) {
                    Task { await runner.stop() }
                } label: {
                    Text("Stop").font(.title2.bold()).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            case .stopping:
                ProgressView()
            }
        }
    }

    // MARK: What is still to set up

    private var setupCard: some View {
        Section {
            ForEach(steps) { step in
                if step.state == .done {
                    stepRow(step)
                } else {
                    Button {
                        open(step.place)
                    } label: {
                        HStack {
                            stepRow(step)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            Text("Before the first session")
        } footer: {
            Text("Press a line to go where it is done. This goes away when everything is set up.")
        }
    }

    private func stepRow(_ step: SetupStep) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol(step.state)).foregroundStyle(colour(step.state)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title)
                Text(step.words).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func symbol(_ state: SetupStep.State) -> String {
        switch state {
        case .done: return "checkmark.circle.fill"
        case .toDo: return "exclamationmark.circle.fill"
        case .unknown: return "questionmark.circle"
        }
    }

    private func colour(_ state: SetupStep.State) -> Color {
        switch state {
        case .done: return .green
        case .toDo: return .orange
        case .unknown: return .secondary
        }
    }

    // MARK: The walkthrough, the last question and answer

    private func walkthrough(_ now: LoopSnapshot) -> some View {
        Section("Walkthrough") {
            if let walk = now.walk.walk {
                FactRow("Walkthrough", walk)
                FactRow("Step", "\(now.walk.step) of \(now.walk.total)")
                if let text = now.stepText { Text(text) }
                if now.walk.expect != .none { FactRow("The guide waits for", now.walk.expect.words) }
            } else {
                Text("None in progress.").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func lastTurn(_ now: LoopSnapshot) -> some View {
        Section("Last question") {
            Text(now.lastQuestion ?? "None yet.").foregroundStyle(now.lastQuestion == nil ? .secondary : .primary)
            if let heard = now.lastHeard {
                VStack(alignment: .leading, spacing: 2) {
                    Text("As the recogniser wrote it").font(.footnote).foregroundStyle(.secondary)
                    Text(heard).font(.callout)
                }
            }
        }
        Section("Last answer") {
            if let answer = now.lastAnswer {
                Text(answer)
            } else {
                // An answer is shown when it has been spoken to its end.
                Text(now.state == .working || now.state == .speaking ? "On its way." : "None yet.").foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Typing in place of speaking

    private var typing: some View {
        Section {
            DisclosureGroup("Type in place of speaking", isExpanded: $typingShown) {
                TextField("what is this connector for", text: $typed, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .disabled(!runner.isRunning)
                HStack {
                    Button("Ask") { send(withKeyWord: true) }
                        .buttonStyle(.borderedProminent)
                    Button("Say as it is") { send(withKeyWord: false) }
                        .buttonStyle(.bordered)
                }
                .disabled(!runner.isRunning || typed.trimmingCharacters(in: .whitespaces).isEmpty)
                Text("For trying the app with no speech. \"Ask\" puts the key word in front. \"Say as it is\" sends the words alone, as for \"next\" or \"yes\".")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func send(withKeyWord: Bool) {
        let words = typed
        typed = ""
        Task { await runner.say(words, withKeyWord: withKeyWord) }
    }

    // MARK: Details, for finding faults

    private var details: some View {
        Section {
            DisclosureGroup("Details, for finding faults", isExpanded: $detailsShown) { detailRows }
        }
    }

    @ViewBuilder
    private var detailRows: some View {
        Group {
            let settings = model.settings.all
            FactRow("Hearing set-up", settings.spotter.hearing.rawValue)
            if runner.isRunning {
                FactRow(
                    "Recogniser",
                    runner.recogniser.map { SessionPlan.Recogniser(rawValue: $0)?.words ?? $0 } ?? "not started yet")
                ForEach(runner.recogniserRefusals, id: \.self) { refusal in
                    Text("Did not start: \(refusal)").font(.footnote).foregroundStyle(.secondary)
                }
            }
            FactRow("Picture way", settings.spotter.pictureWay.rawValue)
            if let now = runner.snapshot, runner.isRunning {
                FactRow("Picture of the last question", picture(now.picture))
                if let seconds = now.timings.answerStartSeconds {
                    FactRow("Answer began after", String(format: "%.1f s", seconds))
                }
                if let brain = now.brain {
                    FactRow("Brain", [brain.brain, brain.model].compactMap { $0 }.joined(separator: ", "))
                }
                FactRow("Brain in reach", now.brainReachable ? "yes" : "no")
                FactRow("Answers so far", "\(now.turns)")
            }
            FactRow("Glasses", glassesLine)
            if let route = runner.route { FactRow("Sound goes", route.summary) }
            if let network = runner.network { FactRow("Network", network.summary) }
            if !runner.trace.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("The last start, step by step").font(.footnote).foregroundStyle(.secondary)
                    Text(runner.trace.joined(separator: "\n")).font(.footnote.monospaced())
                }
            }
        }
    }

    private func picture(_ outcome: PictureOutcome) -> String {
        switch outcome {
        case .notWanted: return "none needed"
        case .attached(let bytes): return "sent, \(max(1, bytes / 1024)) KB"
        case .missing(let why): return "missing: \(why)"
        }
    }

    /// One line about the glasses, under the state.
    private var glassesSummary: String {
        let status = model.glasses
        guard let glasses = status.glasses else {
            return status.registration == .registered ? "Glasses: none in reach" : "Glasses: not registered yet"
        }
        var parts = [glasses.folded == true ? "Glasses folded" : glasses.ready ? "Glasses ready" : glasses.connected ? "Glasses connected" : "Glasses not in reach"]
        if let battery = glasses.battery { parts.append("battery \(battery) %") }
        if glasses.heat == .hot || glasses.heat == .tooHot { parts.append("hot") }
        return parts.joined(separator: " · ")
    }

    private var glassesLine: String {
        let status = model.glasses
        var parts = ["session \(status.session.rawValue)", "camera \(status.stream.rawValue)"]
        if let battery = status.glasses?.battery { parts.append("battery \(battery) %") }
        if let heat = status.glasses?.heat, heat != .unknown { parts.append("heat \(heat.rawValue)") }
        if status.glasses == nil { parts = ["none in reach"] }
        return parts.joined(separator: ", ")
    }
}
