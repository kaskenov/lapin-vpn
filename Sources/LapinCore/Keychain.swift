import Foundation
import Security

/// Identifies the profile's generic-password item in the login keychain; nil for a profile
/// without keychain keys (it uses `passwordCommand`).
public func keychainItem(for profile: Profile) -> [String: Any]? {
    guard let service = profile.keychainService, let account = profile.keychainAccount else { return nil }
    return [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
    ]
}

/// The saved password, or nil when the keychain has no item for the profile.
public func readPassword(for profile: Profile) throws -> String? {
    guard var query = keychainItem(for: profile) else { return nil }
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else {
        throw LapinError("Keychain read failed: \(keychainMessage(status))")
    }
    guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else {
        throw LapinError("Keychain item does not contain a UTF-8 password.")
    }
    return password
}

public func storePassword(_ password: String, for profile: Profile) throws {
    guard let match = keychainItem(for: profile) else {
        throw LapinError("The profile has no keychainService and keychainAccount to save the password under.")
    }
    let data = Data(password.utf8)

    // Update in place if the item already exists, otherwise add it.
    var status = SecItemUpdate(match as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if status == errSecItemNotFound {
        var item = match
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "lapin: \(profile.gateway)"
        status = SecItemAdd(item as CFDictionary, nil)
    }
    guard status == errSecSuccess else {
        throw LapinError("Keychain write failed: \(keychainMessage(status))")
    }
}

/// Checks for the item without reading its data, so it never triggers a keychain access prompt.
public func hasPassword(for profile: Profile) -> Bool {
    guard let item = keychainItem(for: profile) else { return false }
    return SecItemCopyMatching(item as CFDictionary, nil) == errSecSuccess
}

public func deletePassword(for profile: Profile) throws {
    guard let item = keychainItem(for: profile) else { return }
    let status = SecItemDelete(item as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
        throw LapinError("Keychain delete failed: \(keychainMessage(status))")
    }
}

public func keychainMessage(_ status: OSStatus) -> String {
    (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
}
