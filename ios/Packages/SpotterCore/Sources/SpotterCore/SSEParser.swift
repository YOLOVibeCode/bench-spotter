import Foundation

/// One event of a server-sent event stream.
public struct SSEEvent: Sendable, Equatable {
    /// The name on the `event:` line. "message" when the server gave none.
    public var event: String
    /// The `data:` lines, joined with line breaks. Empty when the event had none.
    public var data: String
    public var id: String?

    public init(event: String, data: String = "", id: String? = nil) {
        self.event = event
        self.data = data
        self.id = id
    }
}

/// Reads a server-sent event stream a few bytes at a time.
///
/// It works on bytes, not lines, because an event ends at an empty line and `URLSession`'s line reader drops
/// empty lines. It takes LF, CRLF and CR line ends, skips comment lines (the brain's keep-alive), joins several
/// `data:` lines, and does not care where the network cut the stream into pieces.
///
/// One step away from the standard: an event that has a name and no data is still handed on, because the
/// brain's `working` event has no data.
public struct SSEParser: Sendable {
    private var line: [UInt8] = []
    private var event = ""
    private var data: [String] = []
    private var sawData = false
    private var id: String?
    private var afterCR = false
    private var atStart = true

    public init() {}

    /// Takes the next bytes. Returns the events they completed.
    public mutating func push(_ bytes: some Sequence<UInt8>) -> [SSEEvent] {
        var out: [SSEEvent] = []
        for byte in bytes {
            if let event = push(byte) { out.append(event) }
        }
        return out
    }

    /// Takes one byte. Returns the event it completed, if it did.
    public mutating func push(_ byte: UInt8) -> SSEEvent? {
        if afterCR {
            afterCR = false
            if byte == 0x0A { return nil }  // the LF of a CRLF pair
        }
        guard byte == 0x0A || byte == 0x0D else {
            line.append(byte)
            return nil
        }
        afterCR = byte == 0x0D
        var bytes = line
        line.removeAll(keepingCapacity: true)
        if atStart {
            atStart = false
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }  // a byte-order mark
        }
        return take(String(decoding: bytes, as: UTF8.self))
    }

    private mutating func take(_ line: String) -> SSEEvent? {
        if line.isEmpty {
            defer {
                event = ""
                data = []
                sawData = false
            }
            guard sawData || !event.isEmpty else { return nil }
            return SSEEvent(event: event.isEmpty ? "message" : event, data: data.joined(separator: "\n"), id: id)
        }
        if line.hasPrefix(":") { return nil }  // a comment: the keep-alive
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "event": event = String(value)
        case "data":
            data.append(String(value))
            sawData = true
        case "id": id = String(value)
        default: break  // "retry" and anything unknown
        }
        return nil
    }
}
