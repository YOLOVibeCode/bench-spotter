import Foundation

/// What the owner should know about a brain's address before trusting it with words and pictures.
///
/// The brain is meant to be reached over the owner's own network. An address tells some of that: whether
/// the link is plain `http` (nothing on it is encrypted), and whether the address belongs to a private
/// network at all. Nothing here is refused; the screens say it, and the owner decides.
enum BrainAddress {
    /// True for an address on the phone itself, on a home or office network, or on a private network between
    /// the owner's own devices: `localhost`, names ending in `.local`, names with no dot in them, the address
    /// ranges kept for private networks (10.x, 172.16 to 172.31, 192.168.x, 169.254.x, 100.64 to 100.127),
    /// their IPv6 counterparts, and names ending in `ts.net`.
    static func isPrivate(_ url: URL) -> Bool {
        guard var host = url.host()?.lowercased(), !host.isEmpty else { return false }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host.removeLast() }
        if host == "localhost" || host.hasSuffix(".local") || host == "ts.net" || host.hasSuffix(".ts.net") { return true }

        if host.contains(":") {
            // IPv6: this device, addresses that stay on the local link, and the range kept for private networks.
            if host == "::1" { return true }
            guard let first = host.split(separator: ":", omittingEmptySubsequences: false).first, let head = UInt16(first, radix: 16)
            else { return false }
            return head & 0xFFC0 == 0xFE80 || head & 0xFE00 == 0xFC00
        }

        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { UInt8($0) }
        if parts.count == 4, numbers.count == 4 {
            switch (numbers[0], numbers[1]) {
            case (127, _), (10, _), (192, 168), (169, 254): return true
            case (172, 16...31): return true
            case (100, 64...127): return true
            default: return false
            }
        }
        // A name with no dot in it only means something on the local network.
        return parts.count == 1
    }

    /// True when the link itself is not encrypted.
    static func isPlainHTTP(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "http"
    }

    /// One or two sentences for the screen. Empty when there is nothing to warn about.
    static func warnings(for url: URL) -> [String] {
        var out: [String] = []
        if !isPrivate(url) {
            out.append("This address is not on a private network. Your words and the pictures from the glasses would leave your own network.")
        }
        if isPlainHTTP(url) {
            out.append("The link is not encrypted. Use it on a network that encrypts by itself (a VPN), not on a Wi-Fi that others use.")
        }
        return out
    }
}
