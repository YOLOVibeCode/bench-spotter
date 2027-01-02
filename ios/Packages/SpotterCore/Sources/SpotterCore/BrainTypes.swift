import Foundation

/// A place in a walkthrough: enough for the brain to find it again after it was restarted.
public struct WalkPlace: Sendable, Equatable, Codable {
    public var walk: String
    public var step: Int
    public var total: Int

    public init(walk: String, step: Int, total: Int) {
        self.walk = walk
        self.step = step
        self.total = total
    }

    /// The place of a walkthrough in progress. `nil` outside one.
    public init?(_ state: WalkState) {
        guard let walk = state.walk else { return nil }
        self.init(walk: walk, step: state.step, total: state.total)
    }
}

/// The body of `POST /ask` (README, "Calls").
public struct AskRequest: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable { case question, reply, command }
    public enum Command: String, Sendable, Codable { case next, back, `where`, more, look, leave }
    public enum Detail: String, Sendable, Codable { case short, long }

    public var session: String
    /// The wearer's words.
    public var text: String
    public var kind: Kind
    /// Set when `kind` is `command`.
    public var command: Command?
    /// The picture, as JPEG data. It travels as base64 text.
    public var image: Data?
    public var detail: Detail
    /// Where the wearer is in a walkthrough, as the app remembers it. The brain uses it only when it has lost
    /// the conversation, so that a walkthrough survives a restart of the brain (R14).
    public var resume: WalkPlace?

    public init(
        session: String, text: String, kind: Kind = .question, command: Command? = nil, image: Data? = nil,
        detail: Detail = .short, resume: WalkPlace? = nil
    ) {
        self.session = session
        self.text = text
        self.kind = kind
        self.command = command
        self.image = image
        self.detail = detail
        self.resume = resume
    }
}

/// The end of an answer (the `done` event).
public struct BrainDone: Sendable, Equatable {
    /// True when the answer was replaced or cancelled before it was complete.
    public var interrupted: Bool
    /// Milliseconds from the call to the first piece of text, measured by the brain.
    public var firstTextMs: Int?
    public var totalMs: Int?

    public init(interrupted: Bool = false, firstTextMs: Int? = nil, totalMs: Int? = nil) {
        self.interrupted = interrupted
        self.firstTextMs = firstTextMs
        self.totalMs = totalMs
    }
}

/// Something went wrong in the brain (the `error` event, and the body of a refused call).
public struct BrainErrorEvent: Sendable, Equatable {
    /// `not_signed_in`, `busy`, `timeout`, `brain_restarted`, `bad_request`; `unauthorized` on a refused call.
    public var code: String
    /// One sentence the app can speak. Empty when the brain sent none.
    public var say: String

    public init(code: String, say: String = "") {
        self.code = code
        self.say = say
    }

    public static let brainRestarted = "brain_restarted"
}

/// One event of the answer stream of `/ask` (README, "Events on /ask").
public enum BrainEvent: Sendable, Equatable {
    /// Where the wearer is. Sent before any text.
    case meta(WalkState)
    /// The brain is looking something up.
    case working
    /// A piece of the spoken answer.
    case text(String)
    case done(BrainDone)
    case error(BrainErrorEvent)
}

/// What `/start` answers.
public struct BrainStart: Sendable, Equatable {
    public var brain: String?
    public var model: String?

    public init(brain: String? = nil, model: String? = nil) {
        self.brain = brain
        self.model = model
    }
}

/// What `/health` answers.
public struct BrainHealth: Sendable, Equatable {
    public var version: String?
    public var brain: String?
    public var model: String?
    /// Whether Claude Code on the Mac is signed in. `nil` when the brain did not say.
    public var signedIn: Bool?
    /// Whether the brain keeps a bench log on the Mac: every message and answer, with the pictures. `nil` when
    /// the brain did not say, as a brain from before the log does not.
    public var benchLog: Bool?

    public init(version: String? = nil, brain: String? = nil, model: String? = nil, signedIn: Bool? = nil, benchLog: Bool? = nil) {
        self.version = version
        self.brain = brain
        self.model = model
        self.signedIn = signedIn
        self.benchLog = benchLog
    }
}

// MARK: - Reading what the brain sends

/// The brain's JSON is read leniently: a missing or oddly typed field falls back to a safe value, so a small
/// change on the brain's side does not silence the guide.
enum BrainJSON {
    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func object(_ text: String) -> [String: Any]? { object(Data(text.utf8)) }

    static func string(_ value: Any?) -> String? {
        switch value {
        case let text as String: return text
        case let number as NSNumber: return number.stringValue
        default: return nil
        }
    }

    static func int(_ value: Any?) -> Int? {
        switch value {
        case let number as NSNumber: return number.intValue
        case let text as String: return Int(text.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    static func bool(_ value: Any?) -> Bool? {
        switch value {
        case let number as NSNumber: return number.boolValue
        case let text as String:
            switch text.lowercased() {
            case "yes", "true", "1": return true
            case "no", "false", "0": return false
            default: return nil
            }
        default: return nil
        }
    }

    static func walkState(_ fields: [String: Any]) -> WalkState {
        var step = int(fields["step"]) ?? 0
        var total = int(fields["total"]) ?? 0
        // The state line writes "step=3/34": accept that form too.
        if let text = fields["step"] as? String, text.contains("/") {
            let halves = text.split(separator: "/")
            step = halves.first.flatMap { Int($0) } ?? 0
            total = halves.dropFirst().first.flatMap { Int($0) } ?? total
        }
        return WalkState(
            walk: string(fields["walk"]), step: step, total: total,
            expect: string(fields["expect"]).flatMap { Expect(rawValue: $0.lowercased()) } ?? .none,
            look: bool(fields["look"]) ?? false)
    }

    static func errorEvent(_ fields: [String: Any]?) -> BrainErrorEvent? {
        guard let fields, let code = string(fields["code"]) ?? string(fields["error"]) else { return nil }
        return BrainErrorEvent(code: code, say: string(fields["say"]) ?? "")
    }

    static func start(_ data: Data) -> BrainStart {
        let fields = object(data) ?? [:]
        return BrainStart(brain: string(fields["brain"]), model: string(fields["model"]))
    }

    static func health(_ data: Data) -> BrainHealth {
        let fields = object(data) ?? [:]
        let signedIn = bool(fields["signedIn"]) ?? bool(fields["signed_in"]) ?? bool(fields["loggedIn"])
        return BrainHealth(
            version: string(fields["version"]), brain: string(fields["brain"]), model: string(fields["model"]),
            signedIn: signedIn, benchLog: bool(fields["benchLog"]))
    }
}

extension BrainEvent {
    /// Reads one event of the stream. `nil` for an event this app does not know, which is skipped.
    public init?(_ event: SSEEvent) {
        let fields = BrainJSON.object(event.data)
        switch event.event {
        case "meta":
            guard let fields else { return nil }
            self = .meta(BrainJSON.walkState(fields))
        case "working":
            self = .working
        case "text", "message":
            if let fields {
                guard let text = BrainJSON.string(fields["text"]) else { return nil }
                self = .text(text)
            } else if let text = (try? JSONSerialization.jsonObject(with: Data(event.data.utf8), options: .fragmentsAllowed)) as? String {
                self = .text(text)  // one JSON string
            } else {
                self = .text(event.data)  // plain text
            }
        case "done":
            self = .done(BrainDone(
                interrupted: BrainJSON.bool(fields?["interrupted"]) ?? false,
                firstTextMs: BrainJSON.int(fields?["firstTextMs"]), totalMs: BrainJSON.int(fields?["totalMs"])))
        case "error":
            self = .error(BrainJSON.errorEvent(fields) ?? BrainErrorEvent(code: "error", say: ""))
        default:
            return nil
        }
    }
}
