import Foundation
import SpotterCoreTesting
import Testing
@testable import SpotterCore

/// The brain client against a real server on this Mac's own address. No Claude, no brain: the server says
/// what each test tells it to.
@Suite("The brain over HTTP")
struct HTTPBrainClientTests {
    private func client(_ server: MiniServer, token: String = "test-token", timeouts: BrainTimeouts = BrainTimeouts(start: 5, silence: 5, answer: 20, quick: 5)) -> HTTPBrainClient {
        HTTPBrainClient(baseURL: server.baseURL, token: token, timeouts: timeouts)
    }

    private func collect(_ stream: AsyncThrowingStream<BrainEvent, any Error>) async throws -> [BrainEvent] {
        var events: [BrainEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }

    private func json(_ data: Data) -> [String: Any] {
        BrainJSON.object(data) ?? [:]
    }

    @Test("start: bearer token, JSON body, brain and model back")
    func start() async throws {
        let server = try await MiniServer { _, peer in
            await peer.respond(status: 200, json: #"{"session":"s-1","brain":"fake","model":"fake-model"}"#)
        }
        defer { server.stop() }
        let info = try await client(server).start(session: "s-1")
        #expect(info == BrainStart(brain: "fake", model: "fake-model"))

        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/start")
        #expect(request.headers["authorization"] == "Bearer test-token")
        #expect(request.headers["content-type"] == "application/json")
        #expect(json(request.body)["session"] as? String == "s-1")
        #expect(json(request.body).count == 1)  // exactly the README's body
    }

    @Test("start again after the brain lost its place: the place travels with it")
    func startWithResume() async throws {
        let server = try await MiniServer { _, peer in await peer.respond(status: 200, json: "{}") }
        defer { server.stop() }
        _ = try await client(server).start(session: "s-1", resume: WalkPlace(walk: "lamp-check", step: 3, total: 5))
        let resume = json(try #require(server.requests.first).body)["resume"] as? [String: Any]
        #expect(resume?["walk"] as? String == "lamp-check")
        #expect(resume?["step"] as? Int == 3)
        #expect(resume?["total"] as? Int == 5)
    }

    @Test("health says whether the brain keeps a bench log, and a brain that does not say leaves it unknown")
    func healthBenchLog() async throws {
        for (json, expected) in [
            (#"{"version":"0.2.0","brain":"claude-code","model":"fast","signedIn":true,"benchLog":true}"#, true as Bool?),
            (#"{"version":"0.2.0","brain":"claude-code","model":"fast","signedIn":true,"benchLog":false}"#, false),
            (#"{"version":"0.1.0","brain":"claude-code","model":"fast","signedIn":true}"#, nil),
        ] {
            let server = try await MiniServer { _, peer in await peer.respond(status: 200, json: json) }
            defer { server.stop() }
            #expect(try await client(server).health().benchLog == expected, "\(json)")
        }
    }

    @Test("end and health")
    func endAndHealth() async throws {
        let server = try await MiniServer { request, peer in
            if request.path == "/health" {
                await peer.respond(status: 200, json: #"{"version":"0.1.0","brain":"claude-code","model":"fast","signedIn":true}"#)
            } else {
                await peer.respond(status: 200, json: #"{"session":"s-1","ended":true}"#)
            }
        }
        defer { server.stop() }
        let brain = client(server)
        try await brain.end(session: "s-1")
        let health = try await brain.health()
        #expect(health == BrainHealth(version: "0.1.0", brain: "claude-code", model: "fast", signedIn: true))

        let requests = server.requests
        #expect(requests.map(\.path) == ["/end", "/health"])
        #expect(requests.map(\.method) == ["POST", "GET"])
        #expect(json(requests[0].body)["session"] as? String == "s-1")
        #expect(requests.allSatisfy { $0.headers["authorization"] == "Bearer test-token" })
    }

    @Test("ask: the body, and the events as they arrive")
    func ask() async throws {
        let server = try await MiniServer { _, peer in
            await peer.beginEventStream()
            await peer.send(": open\n\n")
            await peer.send("event: meta\ndata: {\"walk\":\"lamp-check\",\"step\":1,\"total\":5,\"expect\":\"none\",\"look\":false}\n\n")
            await peer.send("event: working\ndata: {}\n\n: ping\n\n")
            // An event cut in two by the network.
            await peer.send("event: text\ndata: {\"text\":\"Step 1 ")
            try? await Task.sleep(for: .milliseconds(30))
            await peer.send("of 5. \"}\n\nevent: text\ndata: {\"text\":\"Unplug the lamp.\"}\n\n")
            await peer.send("event: done\ndata: {\"interrupted\":false,\"firstTextMs\":12,\"totalMs\":40}\n\n")
            peer.close()
        }
        defer { server.stop() }
        let picture = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: 0x42, count: 60_000)
        let request = AskRequest(session: "s-1", text: "guide me through the lamp check", image: picture)
        let events = try await collect(client(server).ask(request))
        #expect(events == [
            .meta(WalkState(walk: "lamp-check", step: 1, total: 5)), .working, .text("Step 1 of 5. "),
            .text("Unplug the lamp."), .done(BrainDone(interrupted: false, firstTextMs: 12, totalMs: 40)),
        ])

        let sent = try #require(server.requests.first)
        #expect(sent.method == "POST")
        #expect(sent.path == "/ask")
        #expect(sent.headers["authorization"] == "Bearer test-token")
        #expect(sent.headers["accept"] == "text/event-stream")
        let body = json(sent.body)
        #expect(body["session"] as? String == "s-1")
        #expect(body["text"] as? String == "guide me through the lamp check")
        #expect(body["kind"] as? String == "question")
        #expect(body["detail"] as? String == "short")
        #expect((body["image"] as? String).flatMap { Data(base64Encoded: $0) } == picture)
    }

    @Test("ask: text arrives while the answer is still being written, not at the end")
    func streaming() async throws {
        let server = try await MiniServer { _, peer in
            await peer.beginEventStream()
            await peer.send("event: text\ndata: {\"text\":\"one\"}\n\n")
            _ = await peer.waitForClose(seconds: 2)  // the answer stays open until the test has seen the first piece
        }
        defer { server.stop() }
        var iterator = client(server).ask(AskRequest(session: "s-1", text: "hello")).makeAsyncIterator()
        #expect(try await iterator.next() == .text("one"))
    }

    @Test("cancel = close: when the reader goes away the connection is closed")
    func cancelCloses() async throws {
        let peers = PeerBox()
        let server = try await MiniServer { _, peer in
            peers.set(peer)
            await peer.beginEventStream()
            await peer.send("event: text\ndata: {\"text\":\"one\"}\n\n")
        }
        defer { server.stop() }
        let brain = client(server)
        let reader = Task {
            var seen: [BrainEvent] = []
            for try await event in brain.ask(AskRequest(session: "s-1", text: "hello")) {
                seen.append(event)
                try await Task.sleep(for: .seconds(30))  // still "listening" to the answer
            }
            return seen
        }
        let peer = try #require(await peers.wait())
        try await Task.sleep(for: .milliseconds(100))
        reader.cancel()
        #expect(await peer.waitForClose(seconds: 3))
        _ = await reader.result
    }

    @Test("ask: a stream that ends without done is a broken answer")
    func endsEarly() async throws {
        let server = try await MiniServer { _, peer in
            await peer.beginEventStream()
            await peer.send("event: text\ndata: {\"text\":\"Pin one is \"}\n\n")
            peer.close()
        }
        defer { server.stop() }
        var events: [BrainEvent] = []
        var failure: (any Error)?
        do {
            for try await event in client(server).ask(AskRequest(session: "s-1", text: "hello")) { events.append(event) }
        } catch {
            failure = error
        }
        #expect(events == [.text("Pin one is ")])  // what arrived is still handed on
        #expect(failure as? BrainTransportError == .endedEarly)
        let caught = try #require(failure)
        #expect(BrainProblem.classify(caught)?.tone == .connectionLost)
    }

    @Test("ask: an error event ends the stream without a failure")
    func errorEvent() async throws {
        let server = try await MiniServer { _, peer in
            await peer.beginEventStream()
            await peer.send("event: error\ndata: {\"code\":\"busy\",\"say\":\"Claude could not answer just now.\"}\n\n")
            peer.close()
        }
        defer { server.stop() }
        let events = try await collect(client(server).ask(AskRequest(session: "s-1", text: "hello")))
        #expect(events == [.error(BrainErrorEvent(code: "busy", say: "Claude could not answer just now."))])
    }

    @Test("a wrong token: refused, with the brain's own sentence")
    func unauthorized() async throws {
        let server = try await MiniServer { _, peer in
            await peer.respond(status: 401, json: #"{"code":"unauthorized","say":"The brain did not accept the token."}"#)
        }
        defer { server.stop() }
        let brain = client(server, token: "wrong")
        let expected = BrainTransportError.http(status: 401, code: "unauthorized", say: "The brain did not accept the token.")
        await #expect(throws: expected) { try await brain.start(session: "s-1") }
        await #expect(throws: expected) { _ = try await brain.health() }
        await #expect(throws: expected) { _ = try await self.collect(brain.ask(AskRequest(session: "s-1", text: "hello"))) }
        let problem = try #require(BrainProblem.classify(expected))
        #expect(problem.kind == .refused)
        #expect(problem.tone == .error)
        #expect(problem.say == "The brain did not accept the token.")
    }

    @Test("a refusal with no body still names its status")
    func refusalWithoutBody() async throws {
        let server = try await MiniServer { _, peer in await peer.respond(status: 503, json: "") }
        defer { server.stop() }
        await #expect(throws: BrainTransportError.http(status: 503, code: nil, say: nil)) {
            try await self.client(server).end(session: "s-1")
        }
    }

    @Test("something that is not the brain answers")
    func notAnEventStream() async throws {
        let server = try await MiniServer { _, peer in await peer.respond(status: 200, json: #"{"hello":"world"}"#) }
        defer { server.stop() }
        await #expect(throws: BrainTransportError.notEventStream(contentType: "application/json")) {
            _ = try await self.collect(self.client(server).ask(AskRequest(session: "s-1", text: "hello")))
        }
    }

    @Test("start: a web page that says 200 is not the brain, and the session says so at once")
    func startAnsweredByAWebPage() async throws {
        let server = try await MiniServer { _, peer in
            await peer.respond(status: 200, json: "<html><body>Sign in to this network</body></html>")
        }
        defer { server.stop() }
        var failure: (any Error)?
        do { _ = try await client(server).start(session: "s-1") } catch { failure = error }
        let caught = try #require(failure)
        let problem = try #require(BrainProblem.classify(caught))
        #expect(problem.code == "not_the_brain")

        // In a session: the error tone and the sentence at the start, not the listening tone.
        let recorder = EventRecorder()
        let rig = LoopRig(brain: client(server), recorder: recorder)
        await rig.loop.start()
        await rig.loop.settle()
        #expect(recorder.take() == ["tone:error", "say:Something other than the brain answered. Check the brain's address."])
        let now = await rig.loop.snapshot
        #expect(now.lastError?.code == "not_the_brain")
        #expect(now.brain == nil)
    }

    @Test("nothing is listening: unreachable, at once")
    func nothingListening() async throws {
        // A server that has stopped: its port is free again.
        let server = try await MiniServer { _, peer in peer.close() }
        let url = server.baseURL
        server.stop()
        try await Task.sleep(for: .milliseconds(100))
        let brain = HTTPBrainClient(baseURL: url, token: "t", timeouts: BrainTimeouts(start: 5, silence: 5, answer: 20, quick: 5))
        let began = ContinuousClock.now
        var failure: (any Error)?
        do { _ = try await brain.health() } catch { failure = error }
        let caught = try #require(failure)
        let problem = try #require(BrainProblem.classify(caught))
        #expect(problem.kind == .unreachable)
        #expect(problem.tone == .connectionLost)
        #expect(ContinuousClock.now - began < .seconds(3))
    }

    @Test("time-out: the brain accepts the call and then says nothing")
    func silence() async throws {
        let server = try await MiniServer { _, peer in
            await peer.beginEventStream()
            await peer.send(": open\n\n")
            _ = await peer.waitForClose(seconds: 10)
        }
        defer { server.stop() }
        let brain = client(server, timeouts: BrainTimeouts(start: 5, silence: 1, answer: 20, quick: 5))
        let began = ContinuousClock.now
        var failure: (any Error)?
        do { _ = try await collect(brain.ask(AskRequest(session: "s-1", text: "hello"))) } catch { failure = error }
        let took = ContinuousClock.now - began
        let caught = try #require(failure)
        let problem = try #require(BrainProblem.classify(caught))
        #expect(problem.kind == .timedOut)
        #expect(problem.tone == .connectionLost)
        #expect(took > .milliseconds(800) && took < .seconds(4))
    }

    @Test("time-out: start never answers")
    func startTimesOut() async throws {
        let server = try await MiniServer { _, peer in _ = await peer.waitForClose(seconds: 10) }
        defer { server.stop() }
        let brain = client(server, timeouts: BrainTimeouts(start: 1, silence: 5, answer: 20, quick: 5))
        var failure: (any Error)?
        do { _ = try await brain.start(session: "s-1") } catch { failure = error }
        let caught = try #require(failure)
        #expect(BrainProblem.classify(caught)?.kind == .timedOut)
    }

    @Test("the keep-alive line keeps a slow answer alive")
    func keepAlive() async throws {
        let server = try await MiniServer { _, peer in
            await peer.beginEventStream()
            for _ in 0..<4 {
                try? await Task.sleep(for: .milliseconds(600))
                await peer.send(": ping\n\n")
            }
            await peer.send("event: text\ndata: {\"text\":\"Here it is.\"}\n\nevent: done\ndata: {}\n\n")
            peer.close()
        }
        defer { server.stop() }
        // 2.4 seconds without an event, but never more than a second without a byte.
        let brain = client(server, timeouts: BrainTimeouts(start: 5, silence: 1, answer: 20, quick: 5))
        let events = try await collect(brain.ask(AskRequest(session: "s-1", text: "hello")))
        #expect(events == [.text("Here it is."), .done(BrainDone())])
    }

    @Test("the address may have a path, with or without a slash at its end")
    func addressWithPath() async throws {
        let server = try await MiniServer { _, peer in await peer.respond(status: 200, json: "{}") }
        defer { server.stop() }
        for base in ["/spotter", "/spotter/"] {
            let brain = HTTPBrainClient(baseURL: URL(string: server.baseURL.absoluteString + base)!, token: "t")
            _ = try await brain.health()
        }
        #expect(server.requests.map(\.path) == ["/spotter/health", "/spotter/health"])
    }

    @Test("nothing is kept: the session has no cache, no cookies, no credentials")
    func nothingKept() {
        let configuration = HTTPBrainClient.makeSession().configuration
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(!configuration.waitsForConnectivity)
    }

    @Test("a pairing link is all the client needs")
    func fromPairingLink() async throws {
        let server = try await MiniServer { _, peer in await peer.respond(status: 200, json: "{}") }
        defer { server.stop() }
        let link = try PairingLink(url: server.baseURL, token: "paired-token")
        _ = try await HTTPBrainClient(pairing: try PairingLink(link.link)).health()
        #expect(server.requests.first?.headers["authorization"] == "Bearer paired-token")
    }
}

/// Hands a server's connection to the test that is waiting for it.
private actor PeerBox {
    private var peer: MiniServer.Peer?
    private var waiters: [CheckedContinuation<MiniServer.Peer?, Never>] = []

    nonisolated func set(_ peer: MiniServer.Peer) {
        Task { await self.store(peer) }
    }

    private func store(_ peer: MiniServer.Peer) {
        self.peer = peer
        for waiter in waiters { waiter.resume(returning: peer) }
        waiters = []
    }

    func wait() async -> MiniServer.Peer? {
        if let peer { return peer }
        return await withCheckedContinuation { waiters.append($0) }
    }
}
