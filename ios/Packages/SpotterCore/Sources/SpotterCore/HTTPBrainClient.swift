import Foundation

/// The brain over HTTP: `POST /start`, `POST /ask`, `POST /end`, `GET /health`.
///
/// Every call carries `Authorization: Bearer <token>`. The answer to `/ask` is read as it arrives. Nothing is
/// kept: no cookies, no cache, no file (R9).
public final class HTTPBrainClient: BrainClient {
    private let baseURL: URL
    private let token: String
    private let timeouts: BrainTimeouts
    private let session: URLSession

    public init(baseURL: URL, token: String, timeouts: BrainTimeouts = BrainTimeouts(), session: URLSession? = nil) {
        self.baseURL = baseURL
        self.token = token
        self.timeouts = timeouts
        self.session = session ?? Self.makeSession(timeouts: timeouts)
    }

    public convenience init(pairing: PairingLink, timeouts: BrainTimeouts = BrainTimeouts()) {
        self.init(baseURL: pairing.url, token: pairing.token, timeouts: timeouts)
    }

    /// A session that keeps nothing and fails at once when there is no network, so the wearer hears the
    /// "connection lost" tone instead of a long silence.
    public static func makeSession(timeouts: BrainTimeouts = BrainTimeouts()) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeouts.silence
        configuration.timeoutIntervalForResource = max(timeouts.answer, timeouts.start)
        configuration.waitsForConnectivity = false
        configuration.allowsCellularAccess = true
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }

    // MARK: Calls

    public func start(session id: String, resume: WalkPlace?) async throws -> BrainStart {
        let body = try JSONEncoder().encode(SessionBody(session: id, resume: resume))
        let answer = try await call("start", method: "POST", body: body, timeout: timeouts.start)
        // The brain answers with a JSON object. Anything else that says "200" is another web server, or the
        // sign-in page of a network: say so now, not at the first question.
        guard BrainJSON.object(answer) != nil else { throw BrainTransportError.notHTTP }
        return BrainJSON.start(answer)
    }

    public func end(session id: String) async throws {
        let body = try JSONEncoder().encode(SessionBody(session: id, resume: nil))
        _ = try await call("end", method: "POST", body: body, timeout: timeouts.quick)
    }

    public func health() async throws -> BrainHealth {
        BrainJSON.health(try await call("health", method: "GET", body: nil, timeout: timeouts.quick))
    }

    public func ask(_ ask: AskRequest) -> AsyncThrowingStream<BrainEvent, any Error> {
        let prepared: URLRequest
        do {
            var request = self.request("ask", method: "POST", body: try JSONEncoder().encode(ask), timeout: timeouts.silence)
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            prepared = request
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        let session = self.session
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: prepared)
                    guard let http = response as? HTTPURLResponse else { throw BrainTransportError.notHTTP }
                    guard http.statusCode == 200 else {
                        var body = Data()
                        for try await byte in bytes where body.count < 4096 { body.append(byte) }
                        throw Self.refusal(status: http.statusCode, body: body)
                    }
                    let type = http.value(forHTTPHeaderField: "Content-Type")
                    guard type?.lowercased().hasPrefix("text/event-stream") == true else {
                        throw BrainTransportError.notEventStream(contentType: type)
                    }
                    // Read bytes, not lines: the line reader drops the empty line that ends an event.
                    var parser = SSEParser()
                    var ended = false
                    reading: for try await byte in bytes {
                        guard let raw = parser.push(byte), let event = BrainEvent(raw) else { continue }
                        continuation.yield(event)
                        switch event {
                        case .done, .error:
                            ended = true
                            break reading
                        default:
                            break
                        }
                    }
                    // A cancelled read ends without an error: look.
                    try Task.checkCancellation()
                    if !ended { throw BrainTransportError.endedEarly }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // The reader went away: close the connection. That is how the brain learns to stop.
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Plumbing

    private struct SessionBody: Encodable {
        var session: String
        var resume: WalkPlace?
    }

    private func request(_ path: String, method: String, body: Data?, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func call(_ path: String, method: String, body: Data?, timeout: TimeInterval) async throws -> Data {
        let (data, response) = try await session.data(for: request(path, method: method, body: body, timeout: timeout))
        guard let http = response as? HTTPURLResponse else { throw BrainTransportError.notHTTP }
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(status: http.statusCode, body: data) }
        return data
    }

    private static func refusal(status: Int, body: Data) -> BrainTransportError {
        let told = BrainJSON.errorEvent(BrainJSON.object(body))
        let say = told.map(\.say).flatMap { $0.isEmpty ? nil : $0 }
        return .http(status: status, code: told?.code, say: say)
    }
}
