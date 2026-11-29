import SpotterCore
import SwiftUI

/// The Session screen: what the guide is doing, the last question and answer, the walkthrough and its step,
/// Start and Stop, and a field to type a question for trying things with no speech.
///
/// Nothing on it is kept. What it shows comes from the session's memory and is gone when the session ends.
struct SessionView: View {
    let model: AppModel
    @State private var typed = ""

    private var runner: SessionRunner { model.runner }

    var body: some View {
        NavigationStack {
            List {
                state
                if let now = runner.snapshot, runner.isRunning {
                    walkthrough(now)
                    lastTurn(now)
                }
                typing
                details
            }
            .navigationTitle("Session")
        }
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

    private var state: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(headline).font(.largeTitle.bold())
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
                if model.brainAddress == nil {
                    Text("Not paired with a brain yet. Paste the pairing link under Settings.").foregroundStyle(.secondary)
                }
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
        } header: {
            Text("Type in place of speaking")
        } footer: {
            Text("For trying the app with no speech. \"Ask\" puts the key word in front. \"Say as it is\" sends the words alone, as for \"next\" or \"yes\".")
        }
    }

    private func send(withKeyWord: Bool) {
        let words = typed
        typed = ""
        Task { await runner.say(words, withKeyWord: withKeyWord) }
    }

    // MARK: Details, for finding faults

    private var details: some View {
        Section("Details") {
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

    private var glassesLine: String {
        let status = model.glasses
        var parts = ["session \(status.session.rawValue)", "camera \(status.stream.rawValue)"]
        if let battery = status.glasses?.battery { parts.append("battery \(battery) %") }
        if let heat = status.glasses?.heat, heat != .unknown { parts.append("heat \(heat.rawValue)") }
        if status.glasses == nil { parts = ["none in reach"] }
        return parts.joined(separator: ", ")
    }
}
