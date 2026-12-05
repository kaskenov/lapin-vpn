import Foundation
import Security

/// Identifies the profile's generic-password item in the login keychain.
public func keychainItem(for profile: Profile) -> [String: Any] {
    [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: profile.keychainService,
        kSecAttrAccount as String: profile.keychainAccount,
    ]
}

public func readPassword(for profile: Profile, named name: String) throws -> String {
    var query = keychainItem(for: profile)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    guard status == errSecSuccess else {
        if status == errSecItemNotFound {
            throw LapinError("No saved password for '\(name)'. Run 'lapin password \(name)' first.")
        }
        throw LapinError("Keychain read failed: \(keychainMessage(status))")
    }
    guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else {
        throw LapinError("Keychain item does not contain a UTF-8 password.")
    }
    return password
}

public func storePassword(_ password: String, for profile: Profile) throws {
    let match = keychainItem(for: profile)
    let data = Data(password.utf8)

    // Update in place if the item already exists, otherwise add it.
    var status = SecItemUpdate(match as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if status == errSecItemNotFound {
        var item = match
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "lapin: \(profile.host)"
        status = SecItemAdd(item as CFDictionary, nil)
    }
    guard status == errSecSuccess else {
        throw LapinError("Keychain write failed: \(keychainMessage(status))")
    }
}

/// Checks for the item without reading its data, so it never triggers a keychain access prompt.
public func hasPassword(for profile: Profile) -> Bool {
    SecItemCopyMatching(keychainItem(for: profile) as CFDictionary, nil) == errSecSuccess
}

public func deletePassword(for profile: Profile) throws {
    let status = SecItemDelete(keychainItem(for: profile) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
        throw LapinError("Keychain delete failed: \(keychainMessage(status))")
    }
}

public func keychainMessage(_ status: OSStatus) -> String {
    (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
}
