import Foundation
import Network
import Synchronization

/// A very small HTTP server on this Mac's own address, for testing the brain client against real sockets:
/// answers that arrive in pieces, a reader that goes away, an answer that never comes.
final class MiniServer: Sendable {
    struct Request: Sendable {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
    }

    /// One connection, from the server's side.
    final class Peer: Sendable {
        private let connection: NWConnection
        private let closed = Mutex<(done: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

        init(_ connection: NWConnection) {
            self.connection = connection
        }

        /// Sends bytes. Returns false when the other side has gone.
        @discardableResult
        func send(_ data: Data) async -> Bool {
            await withCheckedContinuation { continuation in
                connection.send(content: data, completion: .contentProcessed { error in
                    continuation.resume(returning: error == nil)
                })
            }
        }

        @discardableResult
        func send(_ text: String) async -> Bool { await send(Data(text.utf8)) }

        /// A whole answer with a JSON body, then the connection is closed.
        func respond(status: Int, json: String) async {
            let body = Data(json.utf8)
            await send("HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n")
            await send(body)
            close()
        }

        /// The head of an event stream. The body follows with `send`, and ends with `close()`.
        func beginEventStream() async {
            await send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n")
        }

        func close() {
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [connection] _ in
                connection.cancel()
            })
        }

        /// Returns when the other side has closed the connection. False when it has not within `seconds`.
        func waitForClose(seconds: Double = 3) async -> Bool {
            let timer = Task {
                try? await Task.sleep(for: .seconds(seconds))
                self.release()
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let already = closed.withLock { state in
                    if state.done { return true }
                    state.waiters.append(continuation)
                    return false
                }
                if already { continuation.resume() }
            }
            timer.cancel()
            return closed.withLock { $0.done }
        }

        fileprivate func markClosed() {
            closed.withLock { $0.done = true }
            release()
        }

        private func release() {
            let waiters = closed.withLock { state in
                let waiters = state.waiters
                state.waiters = []
                return waiters
            }
            for waiter in waiters { waiter.resume() }
        }

        /// Keeps reading after the request, only to notice the other side going away.
        fileprivate func watch() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, complete, error in
                guard let self else { return }
                if complete || error != nil {
                    self.markClosed()
                } else {
                    self.watch()
                }
            }
        }
    }

    typealias Handler = @Sendable (Request, Peer) async -> Void

    /// A lock in a box, so that closures can share it.
    private final class Box<Value: Sendable>: Sendable {
        private let value: Mutex<Value>
        init(_ value: Value) { self.value = Mutex(value) }
        func with<Result: Sendable>(_ body: (inout Value) -> Result) -> Result { value.withLock { body(&$0) } }
    }

    private let listener: NWListener
    private let queue: DispatchQueue
    let port: UInt16
    private let received: Box<[Request]>

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    /// Every request so far.
    var requests: [Request] { received.with { $0 } }

    init(handler: @escaping Handler) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        self.listener = listener
        let queue = DispatchQueue(label: "mini-server")
        self.queue = queue
        let received = Box<[Request]>([])
        self.received = received
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            let peer = Peer(connection)
            connection.stateUpdateHandler = { state in
                switch state {
                case .failed, .cancelled: peer.markClosed()
                default: break
                }
            }
            Self.read(connection, Data()) { request in
                guard let request else {
                    connection.cancel()
                    return
                }
                received.with { $0.append(request) }
                peer.watch()
                Task { await handler(request, peer) }
            }
        }
        port = try await withCheckedThrowingContinuation { continuation in
            let resumed = Box(false)
            let first: @Sendable () -> Bool = {
                resumed.with { done in
                    let was = done
                    done = true
                    return !was
                }
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard let port = listener.port?.rawValue else { return }
                    if first() { continuation.resume(returning: port) }
                case .failed(let error):
                    if first() { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
    }

    /// Reads one request: the head up to the empty line, then as many body bytes as Content-Length says.
    private static func read(_ connection: NWConnection, _ buffer: Data, _ done: @escaping @Sendable (Request?) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, complete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = parse(buffer) {
                done(request)
            } else if complete || error != nil {
                done(nil)
            } else {
                read(connection, buffer, done)
            }
        }
    }

    private static func parse(_ buffer: Data) -> Request? {
        guard let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[buffer.startIndex..<headEnd.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")[...]
        guard let first = lines.popFirst() else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = buffer[headEnd.upperBound...]
        guard body.count >= length else { return nil }
        return Request(method: String(parts[0]), path: String(parts[1]), headers: headers, body: Data(body.prefix(length)))
    }
}
