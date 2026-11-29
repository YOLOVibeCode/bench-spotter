import SwiftUI
import UIKit

/// The First run screen: the checks that answer the README's open questions U1 to U6 and U9, each with one
/// button and one written result. `docs/first-run.md` goes through them in order.
struct FirstRunView: View {
    let model: AppModel
    @State private var copied = false

    private var checks: FirstRunModel { model.firstRun }
    private var runner: SessionRunner { model.runner }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    FactRow("Session", sessionLine)
                    FactRow("Hearing set-up", model.settings.all.spotter.hearing.rawValue)
                    FactRow("Picture way", model.settings.all.spotter.pictureWay.rawValue)
                    if runner.phase == .off {
                        Button("Start a check session") { Task { await runner.start(brain: .standIn) } }
                    } else {
                        Button("Stop the session", role: .destructive) { Task { await runner.stop() } }
                    }
                    if let problem = runner.problem { Text(problem.say).foregroundStyle(.red) }
                    // A session that started and cannot hear: why each recogniser refused.
                    if runner.isRunning {
                        ForEach(runner.recogniserRefusals, id: \.self) { refusal in
                            Text("Did not start: \(refusal)").font(.callout).foregroundStyle(.red)
                        }
                        if let problem = runner.glassesProblem { Text(problem.say).foregroundStyle(.red) }
                        if let problem = runner.hearingProblem { Text(problem.say).foregroundStyle(.red) }
                    }
                } footer: {
                    Text("A check starts a session by itself when none runs, and leaves it running: press \"Stop the session\" when you are done, or fold the glasses. The session uses a stand-in guide on the phone, so the checks need neither the Mac nor Claude. Do them once for each hearing set-up you want to compare.")
                }

                ForEach(FirstRunModel.Check.allCases) { check in
                    section(for: check)
                }

                Section {
                    Button(copied ? "Copied" : "Copy the results") {
                        UIPasteboard.general.string = checks.report
                        copied = true
                    }
                    Button("Clear the pictures and the text shown here") { checks.clearShown() }
                } footer: {
                    Text("The copied text holds the numbers above and the settings in use. It holds no words that were heard, no pictures, no names and no addresses. Write the answers into the README, under \"Not known yet\". The pictures and the text shown here are dropped when the session ends.")
                }
            }
            .navigationTitle("First run")
        }
    }

    private var sessionLine: String {
        switch runner.phase {
        case .off: return "off"
        case .starting: return "starting"
        case .stopping: return "stopping"
        case .running:
            let brain = runner.brainChoice == .standIn ? "stand-in guide" : "the brain"
            return "\(runner.snapshot?.state.words.lowercased() ?? "running"), \(brain)"
        }
    }

    @ViewBuilder
    private func section(for check: FirstRunModel.Check) -> some View {
        let entry = checks.entry(check)
        Section {
            Text(check.how).font(.callout)
            if entry.state == .running {
                Button("Stop", role: .destructive) { checks.stop(check) }
                Text(entry.progress).foregroundStyle(.secondary)
            } else {
                Button(entry.state == .idle ? "Start" : "Start again") {
                    copied = false
                    checks.run(check)
                }
            }
            if !entry.result.isEmpty {
                Text(entry.result)
                    .foregroundStyle(entry.state == .failed ? .red : .primary)
                    .textSelection(.enabled)
            }
            if check == .smallPrint {
                ForEach(checks.pictures) { picture in
                    VStack(alignment: .leading) {
                        Text("\(picture.title): \(picture.facts)").font(.footnote).foregroundStyle(.secondary)
                        // At its real size, to judge small print. Drag to look around.
                        ScrollView([.horizontal, .vertical]) {
                            Image(uiImage: picture.image)
                        }
                        .frame(height: 320)
                    }
                }
            }
            if checks.linesFrom == check, !checks.lines.isEmpty {
                ForEach(checks.lines.filter(\.isFinal)) { line in
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: checks.hasKeyWord(line.text) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(checks.hasKeyWord(line.text) ? .green : .secondary)
                        Text(line.text).font(.callout)
                    }
                }
            }
        } header: {
            Text("\(check.question) · \(check.title)")
        }
    }
}
