import Foundation
import SpotterCore
import Synchronization

/// A brain that walks made-up procedures the way the real one does: one step per answer, "Step N of M", the
/// state before the text, "next" always moves on, a check picks the next step from the answer, a side question
/// leaves the walkthrough where it was. No Claude, no network, no notes.
///
/// Its three walkthroughs are about a desk lamp, one of each kind in the README:
/// a path ("lamp-power-path"), a checklist ("lamp-sturdy") and fault-finding ("lamp-no-light").
public final class WalkBrain: BrainClient {
    public struct Step: Sendable {
        public var say: String
        public var expect: Expect
        public var look: Bool
        /// The step to go to after "yes" (and after a plain "next"), and after "no". `nil` is the step that
        /// follows; 0 ends the walkthrough.
        public var yes: Int?
        public var no: Int?
        /// For a reading: a value below `limit` goes to `low`, anything else to `high`.
        public var limit: Double?
        public var low: Int?
        public var high: Int?

        public init(
            _ say: String, expect: Expect = .none, look: Bool = false, yes: Int? = nil, no: Int? = nil,
            limit: Double? = nil, low: Int? = nil, high: Int? = nil
        ) {
            self.say = say
            self.expect = expect
            self.look = look
            self.yes = yes
            self.no = no
            self.limit = limit
            self.low = low
            self.high = high
        }
    }

    public struct Walk: Sendable {
        public var id: String
        /// A request to be guided picks this walkthrough when it uses one of these words.
        public var words: [String]
        public var steps: [Step]

        public init(id: String, words: [String], steps: [Step]) {
            self.id = id
            self.words = words
            self.steps = steps
        }
    }

    /// The desk lamp.
    public static let lamp: [Walk] = [
        Walk(id: "lamp-power-path", words: ["power", "path", "current"], steps: [
            Step("The plug. Power comes in here from the wall."),
            Step("The switch on the cord. It breaks the live wire."),
            Step("The terminal block in the base. The cord ends here."),
            Step("The bulb holder. Two wires run up the arm to it."),
        ]),
        Walk(id: "lamp-sturdy", words: ["sturdy", "stable", "wobble"], steps: [
            Step("Check the three screws under the base. Say look when you have them in view.", look: true),
            Step("Check the joint in the arm. It should hold its place without drooping.", look: true),
            Step("Check the clamp that holds the shade.", look: true),
        ]),
        Walk(id: "lamp-no-light", words: ["light", "fault", "fix", "dark"], steps: [
            Step("Check the bulb. Is it screwed in firmly?", expect: .yesno, yes: 3, no: 2),
            Step("Screw the bulb in until it is snug."),
            Step("Measure the voltage at the bulb holder. What does the meter read?", expect: .reading, limit: 100, low: 4, high: 5),
            Step("There is no power at the holder. Look at the switch on the cord and say look.", look: true, yes: 0),
            Step("Power reaches the holder, so the bulb is the fault. Fit a new bulb. Does it light?", expect: .yesno, yes: 0, no: 0),
        ]),
    ]

    private struct Session {
        var walk: Int?
        var step = 0
        var history: [Int] = []
        var left: (walk: Int, step: Int)?
        var lost = false
    }

    private let recorder: EventRecorder
    private let walks: [Walk]
    private let state: Mutex<(session: Session, asks: [AskRequest], next: [FakeBrain.Reply], starts: Int, ends: Int)>

    public init(recorder: EventRecorder = EventRecorder(), walks: [Walk] = WalkBrain.lamp) {
        self.recorder = recorder
        self.walks = walks
        self.state = Mutex((Session(), [], [], 0, 0))
    }

    /// Every `/ask` so far.
    public var asks: [AskRequest] { state.withLock { $0.asks } }
    public var starts: Int { state.withLock { $0.starts } }
    public var ends: Int { state.withLock { $0.ends } }

    /// The next `/ask` gets this instead of the script: an error, a broken link. The walkthrough does not move.
    public func interject(_ replies: FakeBrain.Reply...) {
        state.withLock { $0.next += replies }
    }

    /// The brain was restarted and has lost the conversation. The next `/ask` finds its place again from the
    /// `resume` the app sends, as the real brain does.
    public func loseEverything() {
        state.withLock { $0.session = Session(lost: true) }
    }

    public func start(session: String, resume: WalkPlace?) async throws -> BrainStart {
        recorder.add("brain:start")
        state.withLock { $0.starts += 1 }
        return BrainStart(brain: "walk", model: "fake")
    }

    public func end(session: String) async throws {
        recorder.add("brain:end")
        state.withLock { state in
            state.ends += 1
            state.session = Session()
        }
    }

    public func health() async throws -> BrainHealth {
        BrainHealth(version: "0", brain: "walk", model: "fake", signedIn: true)
    }

    public func ask(_ request: AskRequest) -> AsyncThrowingStream<BrainEvent, any Error> {
        recorder.add(FakeBrain.line(for: request))
        let walks = self.walks
        let reply: FakeBrain.Reply = state.withLock { state in
            state.asks.append(request)
            if !state.next.isEmpty { return state.next.removeFirst() }
            var events: [BrainEvent] = []
            if state.session.lost {
                // Started again: say so, and take the place the app remembers.
                state.session = Session()
                events.append(.working)
                if let place = request.resume, let index = walks.firstIndex(where: { $0.id == place.walk }),
                    (1...walks[index].steps.count).contains(place.step)
                {
                    state.session.walk = index
                    state.session.step = place.step
                    state.session.history = [place.step]
                }
            }
            let (meta, text) = Self.answer(&state.session, request, walks)
            events.append(.meta(meta))
            events += Self.pieces(text).map(BrainEvent.text)
            events.append(.done(BrainDone(interrupted: false, firstTextMs: 1, totalMs: 2)))
            return FakeBrain.Reply(events)
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                for event in reply.events {
                    await Task.yield()
                    if Task.isCancelled { break }
                    continuation.yield(event)
                }
                if let failure = reply.failure, !Task.isCancelled {
                    continuation.finish(throwing: failure)
                } else {
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: The script

    private static func pieces(_ text: String) -> [String] {
        // Word by word, as an answer arrives from a real brain.
        text.split(separator: " ", omittingEmptySubsequences: true).map { $0 + " " }
    }

    private static func meta(_ session: Session, _ walks: [Walk]) -> WalkState {
        guard let index = session.walk else { return .none }
        let step = walks[index].steps[session.step - 1]
        return WalkState(
            walk: walks[index].id, step: session.step, total: walks[index].steps.count, expect: step.expect,
            look: step.look)
    }

    private static func go(_ session: inout Session, to step: Int, _ walks: [Walk], lead: String = "") -> (WalkState, String) {
        guard let index = session.walk else { return (.none, "No walkthrough is in progress.") }
        let steps = walks[index].steps
        guard step >= 1, step <= steps.count else {
            session.walk = nil
            session.step = 0
            session.history = []
            return (.none, "\(lead)That was the last step. The walkthrough is finished.")
        }
        session.step = step
        session.history.append(step)
        return (meta(session, walks), "\(lead)Step \(step) of \(steps.count). \(steps[step - 1].say)")
    }

    private static func answer(_ session: inout Session, _ request: AskRequest, _ walks: [Walk]) -> (WalkState, String) {
        let words = Set(request.text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let current: Step? = session.walk.map { walks[$0].steps[session.step - 1] }

        if request.kind == .command, let command = request.command {
            guard session.walk != nil, let current else {
                if command == .look {
                    return (.none, request.image == nil ? "No picture came with that." : "I see a desk lamp.")
                }
                if command == .more { return (.none, longAnswer) }
                return (.none, "No walkthrough is in progress.")
            }
            switch command {
            case .next:
                // "Next" always moves on. A check takes its usual outcome, and the guide says which.
                switch current.expect {
                case .yesno: return go(&session, to: current.yes ?? session.step + 1, walks, lead: "Taking that as a yes. ")
                case .reading: return go(&session, to: current.high ?? session.step + 1, walks, lead: "Taking the reading as normal. ")
                default: return go(&session, to: current.yes ?? session.step + 1, walks)
                }
            case .back:
                guard session.history.count >= 2 else { return (meta(session, walks), "This is the first step. \(current.say)") }
                session.history.removeLast()
                return go(&session, to: session.history.removeLast(), walks, lead: "Going back. ")
            case .where:
                let total = walks[session.walk!].steps.count
                let after = session.step < total ? "After it comes step \(session.step + 1)." : "It is the last step."
                return (meta(session, walks), "You are on step \(session.step) of \(total): \(current.say) \(after)")
            case .more:
                return (meta(session, walks), "Step \(session.step) in more words. \(longAnswer)")
            case .look:
                var place = meta(session, walks)
                place.look = request.image == nil
                let seen = "I see it. That looks right for step \(session.step)."
                return (place, request.image == nil ? "No picture came with that. Say look again." : seen)
            case .leave:
                session.left = (session.walk!, session.step)
                let text = "Leaving the walkthrough. I will remember step \(session.step)."
                session.walk = nil
                session.step = 0
                session.history = []
                return (.none, text)
            }
        }

        if let left = session.left, !words.isDisjoint(with: ["back", "return", "resume"]), session.walk == nil {
            session.left = nil
            session.walk = left.walk
            session.history = []
            return go(&session, to: left.step, walks, lead: "Back to it. ")
        }
        if request.text.lowercased().contains("guide me") || request.text.lowercased().contains("walk me") {
            guard let index = walks.firstIndex(where: { !words.isDisjoint(with: $0.words) }) else {
                // R15: say first that the notes have no procedure.
                return (
                    WalkState(walk: nil, expect: .yesno),
                    "The notes have no procedure for that. I can put a list together from the notes. Do you want that?"
                )
            }
            session.walk = index
            session.left = nil
            session.history = []
            return go(&session, to: 1, walks)
        }
        if request.kind == .reply, let current {
            switch current.expect {
            case .yesno:
                if let yes = ReplyGrammar.yesOrNo(Array(request.text.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init))) {
                    return go(&session, to: (yes ? current.yes : current.no) ?? session.step + 1, walks, lead: yes ? "Good. " : "Right. ")
                }
            case .reading:
                if let value = number(in: request.text), let limit = current.limit {
                    let low = value < limit
                    return go(
                        &session, to: (low ? current.low : current.high) ?? session.step + 1, walks,
                        lead: "\(low ? "That is too low" : "That is enough"). ")
                }
            default:
                break
            }
            return (meta(session, walks), "I did not catch that. \(current.say)")
        }

        // A plain question, also in the middle of a walkthrough: answered, and the walkthrough stays put.
        let picture = request.image == nil ? "No picture came with it." : "A picture came with it."
        let text = request.detail == .long ? longAnswer : "That is part of the desk lamp. \(picture)"
        return (meta(session, walks), text)
    }

    private static let longAnswer =
        "This is the long answer. It has more to say. It goes on for a while. It names every part. It gives the reason. It ends here."

    private static let digits: [String: Double] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
        "ten": 10, "eleven": 11, "twelve": 12, "twenty": 20, "thirty": 30, "hundred": 100,
    ]

    /// The first number in a spoken reading: "230 volts", "three point three volts".
    static func number(in text: String) -> Double? {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "." }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.filter { !$0.isEmpty }
        for (index, word) in words.enumerated() {
            if let value = Double(word) { return value }
            if let whole = digits[word] {
                if index + 2 < words.count, words[index + 1] == "point", let part = digits[words[index + 2]] {
                    return whole + part / 10
                }
                if index + 1 < words.count, words[index + 1] == "hundred" { return whole * 100 }
                return whole
            }
        }
        return nil
    }
}
