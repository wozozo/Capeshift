import CommandAPI
import Foundation
import Security

/// Where the key of OpenCode Go is kept.
struct APIKey {
    /// Returns nil without a saved key.
    var read: () throws -> String?
    /// Removes the key if it is nil.
    var write: (String?) throws -> Void

    static let keychain = APIKey(
        read: {
            var query = item
            query[kSecReturnData] = true
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            try check(status)
            return (result as? Data).map { String(decoding: $0, as: UTF8.self) }
        },
        write: { key in
            guard let key else {
                let status = SecItemDelete(item as CFDictionary)
                if status != errSecItemNotFound { try check(status) }
                return
            }
            let value = [kSecValueData: Data(key.utf8)]
            let status = SecItemUpdate(item as CFDictionary, value as CFDictionary)
            guard status == errSecItemNotFound else { return try check(status) }
            try check(SecItemAdd(item.merging(value) { $1 } as CFDictionary, nil))
        })

    private static let item: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword, kSecAttrService: "com.wozozo.Capeshift", kSecAttrAccount: "opencode-go",
    ]

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "Error \(status)"
            throw Failure.message("Couldn’t use the API key in your keychain. \(reason)")
        }
    }
}
