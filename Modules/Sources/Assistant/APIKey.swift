import CommandAPI
import Foundation
import Security

/// Where the key of OpenCode Go is kept.
struct APIKey {
    /// Returns nil without a saved key.
    var read: () throws -> String?
    /// Removes the key if it is nil.
    var write: (String?) throws -> Void
    /// Whether the key comes from a file that only the user changes.
    var inFile: () -> Bool = { false }

    /// The key of the user's file, or the one in the keychain. macOS asks again for the keychain after each build that
    /// isn't signed with a certificate from Apple, and never for the file.
    static let saved = file(
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/capeshift/env"), orElse: keychain)

    /// Doesn't use `other` while the file has a key.
    static func file(_ url: URL, orElse other: APIKey) -> APIKey {
        APIKey(
            read: { try key(in: url) ?? other.read() },
            write: { value in
                guard try key(in: url) == nil else {
                    throw Failure.message("Capeshift uses the API key in \(name(url)). Change it there.")
                }
                try other.write(value)
            },
            // A file that can't be used still takes the place of the keychain, so that the user fixes it.
            inFile: { (try? key(in: url) == nil) != true })
    }

    /// Returns nil if there is no file or it has no key.
    private static func key(in url: URL) throws -> String? {
        // The attributes of a link would be its own.
        let url = url.resolvingSymlinksInPath()
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        guard let permissions = attributes[.posixPermissions] as? Int, permissions & 0o077 == 0 else {
            throw Failure.message("Other users can read the API key. Run chmod 600 \(name(url)) in the terminal.")
        }
        return key(in: try String(contentsOf: url, encoding: .utf8))
    }

    /// Reads the variable the way a shell does: the last one counts, with or without `export` and quotes.
    private static func key(in text: String) -> String? {
        text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            guard let equals = line.firstIndex(of: "=") else { return nil }
            let name = line[..<equals].split(whereSeparator: \.isWhitespace)
            guard name == ["OPENCODE_API_KEY"] || name == ["export", "OPENCODE_API_KEY"] else { return nil }
            let value = line[line.index(after: equals)...].split(whereSeparator: \.isWhitespace).first ?? ""
            if value.hasPrefix("#") { return "" }
            return value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }.last.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func name(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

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
