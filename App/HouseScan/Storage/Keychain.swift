import Foundation
import Security

/// The OpenRouter key, and nothing else.
///
/// The key only ever comes from the user, through Settings, and only ever lives here. It is
/// never written into a project file, an export, a log line or a crash report, and the app
/// works entirely without one — the review pass is the only thing that needs it.
enum Keychain {
    private static let service = "com.housescan.HouseScan"
    private static let account = "openrouter-api-key"

    enum Failure: Error { case status(OSStatus) }

    static func apiKey() throws -> String {
        var query: [String: Any] = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let key = String(data: data, encoding: .utf8),
              !key.isEmpty
        else { throw Failure.status(status) }
        return key
    }

    static func setAPIKey(_ key: String) throws {
        // Copying a key out of documentation very often brings "Bearer " with it, which
        // produces "Bearer Bearer sk-..." and a 401 that reads as a missing header.
        var trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("bearer ") {
            trimmed = String(trimmed.dropFirst("bearer ".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = trimmed.data(using: .utf8), !trimmed.isEmpty else {
            try deleteAPIKey()
            return
        }
        var attributes: [String: Any] = baseQuery
        attributes[kSecValueData as String] = data
        // Stays on this device and only while it is unlocked: a measuring app has no reason
        // to put a paid API key in a backup or on another phone.
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        SecItemDelete(baseQuery as CFDictionary)
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.status(status) }
    }

    static func deleteAPIKey() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Failure.status(status)
        }
    }

    static var hasAPIKey: Bool { (try? apiKey()) != nil }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
