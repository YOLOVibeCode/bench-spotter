import Foundation
import Security
import SpotterCore

/// Keeps the brain's address and token: in the Keychain, and nowhere else.
///
/// The two arrive together as one pairing link (`benchspotter://pair?url=...&token=...`), and they are kept
/// together as that one link. The token is never written to the app's settings, a file or a log.
struct PairingStore: Sendable {
    enum Problem: Error, Sendable, Equatable {
        /// The Keychain refused. The number is the system's status code.
        case keychain(Int32)
    }

    /// The name the entry is kept under.
    let service: String
    private let account = "brain"

    init(service: String = (Bundle.main.bundleIdentifier ?? "benchspotter") + ".pairing") {
        self.service = service
    }

    private var entry: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    func save(_ link: PairingLink) throws(Problem) {
        let data = Data(link.link.utf8)
        // Readable while the phone is locked, once it has been unlocked since it was switched on: a session
        // can start in a pocket. Never copied to another device.
        let fresh = entry.merging([
            kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { _, new in new }
        var status = SecItemAdd(fresh as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(entry as CFDictionary, [kSecValueData: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw .keychain(status) }
    }

    /// The saved link, or `nil` when there is none.
    func load() -> PairingLink? {
        let query = entry.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { _, new in new }
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data,
            let text = String(data: data, encoding: .utf8)
        else { return nil }
        return try? PairingLink(text)
    }

    func clear() {
        SecItemDelete(entry as CFDictionary)
    }
}
