import Foundation
import Security

/// What the React Native app left on this device. This app installs over it under the same
/// bundle id, so it inherits its keychain items and its files.
enum LegacyApp {
    static func signIn() -> Credentials? {
        guard let data = item("wna_credentials_v2"), let old = LegacySignIn.decode(data) else { return nil }
        return Credentials(baseURL: Credentials.normalise(old.baseURL), apiKey: old.apiKey)
    }

    /// The id the old app registered for alerts with. Using it again makes this the same
    /// device to the push service, instead of a second one that gets every alert twice.
    static var pushDeviceID: String? {
        item("EXDeviceInstallationUUIDKey").flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Expo stores the account name as data, under a service that varies by version.
    private static func item(_ key: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: Data(key.utf8),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess else { return nil }
        return found as? Data
    }
}
