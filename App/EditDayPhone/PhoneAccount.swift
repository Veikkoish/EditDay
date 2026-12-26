import EditDayInboxKit
import Foundation
import Security

/// The phone's place on the server, in the Keychain: never in a backup, never on another device.
struct PhoneAccount: Codable, Equatable {
    var address: URL
    var token: String

    private static let service = "com.fridaybuilds.EditDayPhone.inbox"
    private static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "server"]
    }

    static func load() -> PhoneAccount? {
        var found: CFTypeRef?
        let ask = query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(PhoneAccount.self, from: data)
    }

    func save() throws(InboxError) {
        guard let data = try? JSONEncoder().encode(self) else { throw .badAnswer }
        SecItemDelete(Self.query as CFDictionary)
        // After the first unlock, because parts are sent while the phone is locked.
        let item = Self.query.merging([kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw .file("The phone’s Keychain did not take the key.") }
    }

    static func delete() { SecItemDelete(query as CFDictionary) }
}
