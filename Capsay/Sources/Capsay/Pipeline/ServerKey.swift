import Foundation
import Security

/// The AI server's API key, kept in the Keychain under the server's host, so a key entered for
/// one server is never sent to another.
enum ServerKey {
    static var service = "local.capsay.app.server"

    private static func query(_ host: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: host]
    }

    static func get(_ host: String) -> String {
        var found: CFTypeRef?
        let ask = query(host).merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// An empty key removes it. False when the Keychain refused.
    @discardableResult static func set(_ key: String, _ host: String) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { return [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query(host) as CFDictionary)) }
        let value = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(query(host) as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query(host).merging(value) { $1 } as CFDictionary, nil) }
        return status == errSecSuccess
    }

    /// Versions up to 5.0.1 kept the key in the settings file.
    static func migrate(_ defaults: UserDefaults = .standard) {
        guard let old = defaults.string(forKey: "serverKey"),
              let host = LocalServer.url(defaults.string(forKey: "serverAddress") ?? "").map(LocalServer.account) else { return }
        if set(old, host) { defaults.removeObject(forKey: "serverKey") }
    }
}
