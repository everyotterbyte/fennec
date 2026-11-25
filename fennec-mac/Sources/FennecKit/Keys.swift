import Foundation
import Security

public enum Keys {
    public static func get(_ provider: String) throws -> String? {
        #if DEBUG
        if TestMode.home != nil { return TestMode.keys.withLock { $0[provider] } }
        #endif
        var query = identity(provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw FennecError("Could not read the \(provider) key from Keychain (\(status)).")
        }
        return value
    }
    public static func set(_ provider: String, value: String) throws {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }) else { throw FennecError("An API key cannot contain whitespace or control characters.") }
        #if DEBUG
        // A test run never touches the Keychain.
        if TestMode.home != nil { return TestMode.keys.withLock { $0[provider] = value.isEmpty ? nil : value } }
        #endif
        let query = identity(provider)
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw FennecError("Could not remove the Keychain key (\(status)).") }
        } else {
            let data = Data(value.utf8)
            var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
            if status == errSecItemNotFound {
                var item = query
                item[kSecValueData as String] = data
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = SecItemAdd(item as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw FennecError("Could not save the Keychain key (\(status)).") }
        }
    }
    private static func identity(_ provider: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.fennec.dictation", kSecAttrAccount as String: provider]
    }
}
