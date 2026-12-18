import Foundation
import Security

/// Each PC's device token lives in the Keychain, never in UserDefaults.
enum Keychain {
    private static let service = "io.github.maaziz77.rigwatch.token"

    private static func query(_ account: String) -> [CFString: Any] {
        var q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        #if os(macOS)
        q[kSecUseDataProtectionKeychain] = true
        #endif
        return q
    }

    static func set(_ token: String, for account: String) {
        SecItemDelete(query(account) as CFDictionary)
        var q = query(account)
        q[kSecValueData] = Data(token.utf8)
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(q as CFDictionary, nil)
        if status != errSecSuccess { Fallback.set(token, for: account) }
    }

    static func get(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var result: AnyObject?
        if SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data {
            return String(data: data, encoding: .utf8)
        }
        return Fallback.get(account)
    }

    static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
        Fallback.delete(account)
    }

    /// Unsigned local builds can't always use the data-protection keychain (it needs a team-signed app). Then the
    /// token goes to a file in the app's own sandboxed Application Support folder instead.
    private enum Fallback {
        static var dir: URL {
            let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("tokens", isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        static func set(_ token: String, for account: String) {
            try? Data(token.utf8).write(to: dir.appendingPathComponent(account), options: [.atomic, .completeFileProtection])
        }
        static func get(_ account: String) -> String? {
            (try? Data(contentsOf: dir.appendingPathComponent(account))).flatMap { String(data: $0, encoding: .utf8) }
        }
        static func delete(_ account: String) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(account))
        }
    }
}
