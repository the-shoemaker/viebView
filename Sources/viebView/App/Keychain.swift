import Foundation
import Security

enum Keychain {
    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: Bundle.main.bundleIdentifier ?? "GlassFin", kSecAttrAccount: account]
    }

    /// The demo's own, gone when it quits. It once wrote its Seerr over the real one: nothing of it may ever get in here, or see what's in here.
    nonisolated(unsafe) private static var demo: [String: String] = [:]
    private static let lock = NSLock()

    static func read(_ account: String) -> String? {
        if AppInfo.isDemo { return lock.withLock { demo[account] } }
        var q = query(account)
        q[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String?, _ account: String) {
        if AppInfo.isDemo { lock.withLock { demo[account] = value }; return }
        SecItemDelete(query(account) as CFDictionary)
        guard let value else { return }
        var q = query(account)
        q[kSecValueData] = Data(value.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }
}
