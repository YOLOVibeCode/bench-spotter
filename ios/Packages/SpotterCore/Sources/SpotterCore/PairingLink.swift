import Foundation

/// The brain's address and token as one link, to paste into the app:
///
///     benchspotter://pair?url=<brain address>&token=<token>
///
/// The brain makes it (`npm run pair`); the app keeps it in the Keychain.
public struct PairingLink: Sendable, Equatable {
    public static let scheme = "benchspotter"

    /// The brain's address: http or https, with a host.
    public let url: URL
    public let token: String

    public enum Problem: Error, Sendable, Equatable {
        /// Not a `benchspotter://pair?...` link.
        case notAPairingLink
        case missingAddress
        /// The address does not start with http:// or https://.
        case addressNotHTTP
        case addressHasNoHost
        case missingToken
    }

    public init(url: URL, token: String) throws {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw Problem.addressNotHTTP
        }
        guard let host = url.host(), !host.isEmpty else { throw Problem.addressHasNoHost }
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw Problem.missingToken }
        self.url = url
        self.token = token
    }

    /// Reads a pasted link. Spaces and line breaks around it are ignored.
    public init(_ link: String) throws {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == Self.scheme,
            parts.host?.lowercased() == "pair"
        else { throw Problem.notAPairingLink }
        let items = parts.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let address = value("url"), !address.isEmpty else { throw Problem.missingAddress }
        guard let token = value("token"), !token.isEmpty else { throw Problem.missingToken }
        guard let url = URL(string: address) else { throw Problem.addressNotHTTP }
        try self.init(url: url, token: token)
    }

    /// The link, with the address and the token percent-encoded.
    public var link: String {
        "\(Self.scheme)://pair?url=\(Self.encode(url.absoluteString))&token=\(Self.encode(token))"
    }

    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: plain) ?? text
    }
}

extension PairingLink: CustomStringConvertible, CustomDebugStringConvertible {
    /// The token is never printed: not in a log, not in a failed test.
    public var description: String { "PairingLink(url: \(url.absoluteString), token: hidden)" }
    public var debugDescription: String { description }
}
