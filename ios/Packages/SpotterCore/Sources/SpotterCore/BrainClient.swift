import Foundation

/// The four calls to the brain (README, "Calls"). The same for every brain, so one can replace another.
public protocol BrainClient: Sendable {
    /// `POST /start`: starts the conversation. Returns when the brain is ready.
    /// `resume` is the place in a walkthrough the app remembers, for a brain that has lost it.
    func start(session: String, resume: WalkPlace?) async throws -> BrainStart

    /// `POST /ask`: the answer, as it is written. The stream ends after `done` or `error`. To cancel the answer,
    /// stop reading the stream (cancel the task that reads it): that closes the connection.
    func ask(_ request: AskRequest) -> AsyncThrowingStream<BrainEvent, any Error>

    /// `POST /end`: ends the conversation.
    func end(session: String) async throws

    /// `GET /health`.
    func health() async throws -> BrainHealth
}

extension BrainClient {
    public func start(session: String) async throws -> BrainStart {
        try await start(session: session, resume: nil)
    }
}

/// What can go wrong on the way to the brain and back.
public enum BrainTransportError: Error, Sendable, Equatable {
    /// The brain refused the call. `code` and `say` come from its answer, when it gave them.
    case http(status: Int, code: String?, say: String?)
    /// The answer to `/ask` was not an event stream.
    case notEventStream(contentType: String?)
    /// The stream stopped before `done` or `error`.
    case endedEarly
    /// Something answered that is not the brain: not HTTP at all, or a `/start` answered with something that
    /// is not the brain's JSON (a web page).
    case notHTTP
}

/// A failure, turned into what the wearer gets: a tone and one sentence.
public struct BrainProblem: Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// The brain cannot be reached.
        case unreachable
        /// The brain was reached and then went silent.
        case timedOut
        /// The answer broke off.
        case cutOff
        /// The brain did not accept the token.
        case refused
        /// The brain said what is wrong (an `error` event, or a refused call with a code).
        case brain
        case other
    }

    public var kind: Kind
    /// Short, for the screen: "unreachable", "http_401", "not_signed_in" ...
    public var code: String
    public var tone: Tone
    /// One sentence for the voice.
    public var say: String

    public init(kind: Kind, code: String, tone: Tone, say: String) {
        self.kind = kind
        self.code = code
        self.tone = tone
        self.say = say
    }

    /// True when the trouble is the link, not the brain: the "connection lost" kind.
    public var isConnection: Bool { kind == .unreachable || kind == .timedOut || kind == .cutOff }

    /// An `error` event from the brain: the error tone and the brain's own sentence.
    public init(event: BrainErrorEvent) {
        self.init(
            kind: event.code == "unauthorized" ? .refused : .brain, code: event.code, tone: .error,
            say: event.say.isEmpty ? Self.sentence(forCode: event.code) : event.say)
    }

    /// Sorts any error from a `BrainClient`. `nil` means the call was cancelled: there is nothing to tell.
    public static func classify(_ error: any Error) -> BrainProblem? {
        if error is CancellationError { return nil }
        if let transport = error as? BrainTransportError {
            switch transport {
            case .http(let status, let code, let say):
                if let code, !code.isEmpty {
                    var problem = BrainProblem(event: BrainErrorEvent(code: code, say: say ?? ""))
                    if status == 401 || status == 403 { problem.kind = .refused }
                    return problem
                }
                if status == 401 || status == 403 {
                    return BrainProblem(
                        kind: .refused, code: "http_\(status)", tone: .error,
                        say: say ?? "The brain did not accept the token. Pair the phone with the brain again.")
                }
                return BrainProblem(
                    kind: .other, code: "http_\(status)", tone: .error,
                    say: say ?? (status >= 500 ? "The brain had a problem. Ask again." : "The brain did not accept that."))
            case .endedEarly:
                return BrainProblem(kind: .cutOff, code: "cut_off", tone: .connectionLost, say: "The answer was cut off.")
            case .notEventStream, .notHTTP:
                return BrainProblem(
                    kind: .other, code: "not_the_brain", tone: .error,
                    say: "Something other than the brain answered. Check the brain's address.")
            }
        }
        if let url = error as? URLError {
            switch url.code {
            case .cancelled:
                return nil
            case .timedOut:
                return BrainProblem(kind: .timedOut, code: "timed_out", tone: .connectionLost, say: "The brain did not answer in time.")
            case .networkConnectionLost:
                return BrainProblem(kind: .cutOff, code: "cut_off", tone: .connectionLost, say: "The answer was cut off.")
            case .appTransportSecurityRequiresSecureConnection:
                return BrainProblem(
                    kind: .other, code: "address_not_allowed", tone: .error,
                    say: "The phone is not allowed to use the brain's address.")
            case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .dataNotAllowed,
                .internationalRoamingOff, .secureConnectionFailed, .resourceUnavailable:
                return BrainProblem(kind: .unreachable, code: "unreachable", tone: .connectionLost, say: "I cannot reach the brain.")
            default:
                return BrainProblem(
                    kind: .unreachable, code: "network_\(url.code.rawValue)", tone: .connectionLost,
                    say: "I cannot reach the brain.")
            }
        }
        return BrainProblem(kind: .other, code: "error", tone: .error, say: "Something went wrong. Ask again.")
    }

    /// A sentence for each of the brain's codes, for when the brain sent none.
    public static func sentence(forCode code: String) -> String {
        switch code {
        case "not_signed_in": return "Claude Code on the Mac is not signed in."
        case "busy": return "The brain is busy. Try again in a moment."
        case "timeout": return "That took too long. Ask again."
        case "brain_restarted": return "The brain had to start again. Ask once more."
        case "bad_request": return "The brain did not accept that."
        case "unauthorized": return "The brain did not accept the token. Pair the phone with the brain again."
        default: return "The brain reported a problem."
        }
    }
}
