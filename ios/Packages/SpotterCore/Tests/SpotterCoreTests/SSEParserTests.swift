import Foundation
import Testing
@testable import SpotterCore

@Suite("Reading an event stream")
struct SSEParserTests {
    private func parse(_ text: String, pieceSize: Int = .max) -> [SSEEvent] {
        var parser = SSEParser()
        let bytes = Array(text.utf8)
        var out: [SSEEvent] = []
        var index = 0
        while index < bytes.count {
            let end = min(bytes.count, index + min(pieceSize, bytes.count))
            out += parser.push(bytes[index..<end])
            index = end
        }
        return out
    }

    static let stream = [
        ": open", "", "event: meta", "data: {\"walk\":\"none\"}", "", ": ping", "", "event: working", "data: {}", "",
        "event: text", "data: {\"text\":\"Step 1 of 5. \"}", "", "event: text", "data: {\"text\":\"Unplug the lamp.\"}", "",
        "event: done", "data: {\"interrupted\":false}", "", "",
    ]

    static let expected = [
        SSEEvent(event: "meta", data: "{\"walk\":\"none\"}"), SSEEvent(event: "working", data: "{}"),
        SSEEvent(event: "text", data: "{\"text\":\"Step 1 of 5. \"}"),
        SSEEvent(event: "text", data: "{\"text\":\"Unplug the lamp.\"}"),
        SSEEvent(event: "done", data: "{\"interrupted\":false}"),
    ]

    @Test("LF, CRLF and CR line ends", arguments: ["\n", "\r\n", "\r"])
    func lineEnds(_ ending: String) {
        #expect(parse(Self.stream.joined(separator: ending)) == Self.expected)
    }

    @Test("the stream cut into pieces of any size", arguments: [1, 2, 3, 5, 8, 13, 64])
    func splitChunks(_ size: Int) {
        #expect(parse(Self.stream.joined(separator: "\r\n"), pieceSize: size) == Self.expected)
        #expect(parse(Self.stream.joined(separator: "\n"), pieceSize: size) == Self.expected)
    }

    @Test("comment lines are skipped, also inside an event")
    func comments() {
        #expect(parse(": ping\n\n: ping\n\n") == [])
        #expect(parse("event: text\n: a comment\ndata: hello\n\n") == [SSEEvent(event: "text", data: "hello")])
    }

    @Test("several data lines are joined with line breaks")
    func multiLineData() {
        #expect(parse("data: one\ndata: two\ndata:\ndata: four\n\n") == [SSEEvent(event: "message", data: "one\ntwo\n\nfour")])
    }

    @Test("an event with a name and no data is still handed on")
    func nameOnly() {
        #expect(parse("event: working\n\n") == [SSEEvent(event: "working", data: "")])
        // An empty line on its own is nothing.
        #expect(parse("\n\n\n") == [])
    }

    @Test("one space after the colon is dropped, and only one")
    func spaceAfterColon() {
        #expect(parse("data:tight\n\n") == [SSEEvent(event: "message", data: "tight")])
        #expect(parse("data:  two spaces\n\n") == [SSEEvent(event: "message", data: " two spaces")])
        #expect(parse("data\n\n") == [SSEEvent(event: "message", data: "")])
    }

    @Test("the id is kept, retry and unknown fields are ignored")
    func otherFields() {
        #expect(parse("id: 7\nretry: 1000\nwhatever: x\ndata: a\n\n") == [SSEEvent(event: "message", data: "a", id: "7")])
    }

    @Test("an event that was never ended is not handed on")
    func unfinished() {
        #expect(parse("event: text\ndata: half") == [])
    }

    @Test("text that is not ASCII, cut in the middle of a character")
    func unicode() {
        let text = "event: text\ndata: {\"text\":\"3,3 V \u{2013} caf\u{00E9} \u{1F4A1}\"}\n\n"
        #expect(parse(text, pieceSize: 1) == [SSEEvent(event: "text", data: "{\"text\":\"3,3 V \u{2013} caf\u{00E9} \u{1F4A1}\"}")])
    }

    @Test("a byte-order mark at the start is skipped")
    func byteOrderMark() {
        var parser = SSEParser()
        let bytes: [UInt8] = [0xEF, 0xBB, 0xBF] + Array("event: done\ndata: {}\n\n".utf8)
        #expect(parser.push(bytes) == [SSEEvent(event: "done", data: "{}")])
    }
}

@Suite("The brain's events")
struct BrainEventTests {
    @Test("meta")
    func meta() {
        let event = BrainEvent(SSEEvent(event: "meta", data: #"{"walk":"lamp-check","step":2,"total":5,"expect":"yesno","look":false}"#))
        #expect(event == .meta(WalkState(walk: "lamp-check", step: 2, total: 5, expect: .yesno, look: false)))
    }

    @Test("meta outside a walkthrough")
    func metaNone() {
        let event = BrainEvent(SSEEvent(event: "meta", data: #"{"walk":"none","step":0,"total":0,"expect":"none","look":false}"#))
        #expect(event == .meta(.none))
        if case .meta(let state)? = event { #expect(!state.isActive) }
    }

    @Test("meta written loosely is still read")
    func metaLoose() {
        // Numbers as text, look as yes or no, the step as "3/34", an expect this app does not know.
        #expect(BrainEvent(SSEEvent(event: "meta", data: #"{"walk":"w","step":"3","total":"34","expect":"READING","look":"yes"}"#))
            == .meta(WalkState(walk: "w", step: 3, total: 34, expect: .reading, look: true)))
        #expect(BrainEvent(SSEEvent(event: "meta", data: #"{"walk":"w","step":"3/34","expect":"something new"}"#))
            == .meta(WalkState(walk: "w", step: 3, total: 34, expect: .none, look: false)))
        #expect(BrainEvent(SSEEvent(event: "meta", data: #"{"walk":null}"#)) == .meta(.none))
        #expect(BrainEvent(SSEEvent(event: "meta", data: "not json")) == nil)
    }

    @Test("working, with data and without")
    func working() {
        #expect(BrainEvent(SSEEvent(event: "working", data: "{}")) == .working)
        #expect(BrainEvent(SSEEvent(event: "working", data: "")) == .working)
    }

    @Test("text")
    func text() {
        #expect(BrainEvent(SSEEvent(event: "text", data: #"{"text":"Step 1 of 5. "}"#)) == .text("Step 1 of 5. "))
        #expect(BrainEvent(SSEEvent(event: "text", data: #""a JSON string""#)) == .text("a JSON string"))
        #expect(BrainEvent(SSEEvent(event: "text", data: "plain words")) == .text("plain words"))
        #expect(BrainEvent(SSEEvent(event: "text", data: #"{"other":1}"#)) == nil)
    }

    @Test("done")
    func done() {
        #expect(BrainEvent(SSEEvent(event: "done", data: #"{"interrupted":false,"firstTextMs":512,"totalMs":1840}"#))
            == .done(BrainDone(interrupted: false, firstTextMs: 512, totalMs: 1840)))
        #expect(BrainEvent(SSEEvent(event: "done", data: #"{"interrupted":true,"firstTextMs":null,"totalMs":40}"#))
            == .done(BrainDone(interrupted: true, firstTextMs: nil, totalMs: 40)))
        #expect(BrainEvent(SSEEvent(event: "done", data: "")) == .done(BrainDone()))
    }

    @Test("error")
    func error() {
        #expect(BrainEvent(SSEEvent(event: "error", data: #"{"code":"not_signed_in","say":"Claude Code is not signed in."}"#))
            == .error(BrainErrorEvent(code: "not_signed_in", say: "Claude Code is not signed in.")))
        #expect(BrainEvent(SSEEvent(event: "error", data: "")) == .error(BrainErrorEvent(code: "error", say: "")))
    }

    @Test("an event this app does not know is skipped")
    func unknown() {
        #expect(BrainEvent(SSEEvent(event: "something-new", data: "{}")) == nil)
    }

    @Test("the body of /ask is the README's table")
    func askBody() throws {
        let request = AskRequest(
            session: "s-1", text: "next", kind: .command, command: .next, image: Data([0xFF, 0xD8, 0xFF]), detail: .short)
        let object = try #require(BrainJSON.object(try JSONEncoder().encode(request)))
        #expect(object["session"] as? String == "s-1")
        #expect(object["text"] as? String == "next")
        #expect(object["kind"] as? String == "command")
        #expect(object["command"] as? String == "next")
        #expect(object["image"] as? String == "/9j/")  // JPEG, base64
        #expect(object["detail"] as? String == "short")
        #expect(object["resume"] == nil)

        // A question: no command, no picture; "where" and "long" are spelled as the brain expects.
        let plain = try #require(BrainJSON.object(try JSONEncoder().encode(AskRequest(session: "s-1", text: "what is this?"))))
        #expect(Set(plain.keys) == ["session", "text", "kind", "detail"])
        #expect(plain["kind"] as? String == "question")
        let place = try #require(BrainJSON.object(try JSONEncoder().encode(
            AskRequest(session: "s-1", text: "where was I", kind: .command, command: .where, detail: .long,
                       resume: WalkPlace(walk: "lamp-check", step: 2, total: 5)))))
        #expect(place["command"] as? String == "where")
        #expect(place["detail"] as? String == "long")
        #expect((place["resume"] as? [String: Any])?["walk"] as? String == "lamp-check")
        #expect((place["resume"] as? [String: Any])?["step"] as? Int == 2)
    }

    @Test("walk state travels as the brain writes it")
    func walkStateCoding() throws {
        let none = String(decoding: try JSONEncoder().encode(WalkState.none), as: UTF8.self)
        #expect(none.contains("\"walk\":\"none\""))
        let state = WalkState(walk: "lamp-check", step: 2, total: 5, expect: .yesno, look: true)
        #expect(try JSONDecoder().decode(WalkState.self, from: JSONEncoder().encode(state)) == state)
        #expect(try JSONDecoder().decode(WalkState.self, from: Data(#"{"walk":"none"}"#.utf8)) == .none)
        #expect(WalkPlace(WalkState.none) == nil)
        #expect(WalkPlace(state) == WalkPlace(walk: "lamp-check", step: 2, total: 5))
    }
}
