import Foundation
import Security

/// Printer passwords and API keys.
public enum Keychain {
    private static let service = "dev.lippalabs.smartspool.printer"

    private static func query(_ printerID: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: printerID.uuidString,
        ]
    }

    public static func setSecret(_ secret: String, for printerID: UUID) throws {
        let value = [kSecValueData as String: Data(secret.utf8)]
        var status = SecItemUpdate(query(printerID) as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(printerID).merging(value) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw PrinterError.keychain(status) }
    }

    public static func secret(for printerID: UUID) throws -> String? {
        var request = query(printerID)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw PrinterError.keychain(status) }
        return String(decoding: data, as: UTF8.self)
    }

    public static func removeSecret(for printerID: UUID) throws {
        let status = SecItemDelete(query(printerID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PrinterError.keychain(status) }
    }
}
