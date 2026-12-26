import Foundation
import Security

/// Pure identity policy; the shared item has its own permission-grant epoch.
/// Reusing a credential does not restore a deleted grant's identity.
enum APIProviderCredentialEpoch {
    static func next(existingID: UUID?, credentialMatches: Bool, newID: () -> UUID = { UUID() }) -> UUID {
        if credentialMatches, let existingID { return existingID }
        return newID()
    }
}

/// BYOK credentials are separate from the unchanged ChatGPT OAuth Keychain.
/// Private/shared items use different service namespaces because an omitted access
/// group can otherwise match items across every group available to this process.
/// Saving a valid API key stores both the private copy and the device-only shared
/// keyboard copy; removing the key deletes both. Never uses App Group files or iCloud sync.
public enum APIProviderCredentials {
    private struct Record: Codable {
        let id: UUID
        let secret: String
    }
    private static let service = SharedStore.appBundleID + ".api-provider.v08"
    static let privateAccessGroup = SharedStore.keychainPrefix + SharedStore.appBundleID
    static let sharedAccessGroup = SharedStore.sharedKeychainGroup
    // Internal for offline inspection of namespace/permission boundaries; performs no Keychain I/O.
    static func query(_ provider: AIProviderID, shared: Bool) -> [CFString: Any] {
        let group = shared ? sharedAccessGroup : privateAccessGroup
        let q: [CFString: Any] = [kSecClass:kSecClassGenericPassword,
            kSecAttrService:service + (shared ? ".keyboard" : ".private"),
            kSecAttrAccount:provider.rawValue, kSecAttrAccessGroup:group, kSecAttrSynchronizable:false]
        return q
    }
    private static func readRecord(_ provider: AIProviderID, shared: Bool) throws -> Record {
        guard provider != .chatGPT else { throw APIProviderFailure.unsupportedProvider }
        var q = query(provider, shared:shared); q[kSecReturnData] = true; q[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { throw APIProviderFailure.credentialMissing }
        guard status == errSecSuccess, let bytes = item as? Data,
              let value = try? JSONDecoder().decode(Record.self, from:bytes) else { throw APIProviderFailure.keychainUnavailable }
        try APITranslationProvider.validateCredential(value.secret)
        return value
    }
    private static func write(_ record: Record, provider: AIProviderID, shared: Bool) throws {
        let q = query(provider, shared:shared), bytes = try JSONEncoder().encode(record)
        let change: [CFString: Any] = [kSecValueData:bytes, kSecAttrAccessible:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(q as CFDictionary, change as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw APIProviderFailure.keychainUnavailable }
        var insert = q; insert[kSecValueData] = bytes; insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { throw APIProviderFailure.keychainUnavailable }
    }
    /// Stores the credential locally and mirrors it to the device-only shared keyboard keychain by default.
    /// Saving does not prove API or quota availability.
    public static func save(_ credential: String, provider: AIProviderID, allowKeyboard: Bool = true) throws {
        guard provider != .chatGPT else { throw APIProviderFailure.unsupportedProvider }
        try APITranslationProvider.validateCredential(credential)
        let previous = try? readRecord(provider, shared:false)
        let record = Record(id:APIProviderCredentialEpoch.next(existingID:previous?.id,
            credentialMatches:previous?.secret == credential), secret:credential)
        try write(record, provider:provider, shared:false)
        do {
            if allowKeyboard { try publishKeyboardGrant(record, provider:provider) }
            else { try removeItem(provider, shared:true) }
        } catch {
            try? removeItem(provider, shared:true)
            if let previous { try? write(previous, provider:provider, shared:false) }
            else { try? removeItem(provider, shared:false) }
            throw APIProviderFailure.keychainUnavailable
        }
    }
    public static func read(provider: AIProviderID, keyboardOnly: Bool = false) throws -> String {
        try readRecord(provider, shared:keyboardOnly).secret
    }
    static func readWithIdentity(provider: AIProviderID, keyboardOnly: Bool) throws -> (secret: String, id: UUID) {
        let record = try readRecord(provider, shared: keyboardOnly)
        return (record.secret, record.id)
    }
    /// Non-secret identity for fencing in-flight requests when a credential changes.
    public static func identity(provider: AIProviderID, keyboardOnly: Bool = false) throws -> UUID {
        try readRecord(provider, shared:keyboardOnly).id
    }
    public static func hasCredential(provider: AIProviderID, keyboardOnly: Bool = false) -> Bool {
        (try? readRecord(provider, shared:keyboardOnly)) != nil
    }
    public static func setKeyboardAllowed(provider: AIProviderID, allowed: Bool) throws {
        if allowed { try publishKeyboardGrant(readRecord(provider, shared:false), provider:provider) }
        else { try removeItem(provider, shared:true) }
    }
    private static func publishKeyboardGrant(_ privateRecord: Record, provider: AIProviderID) throws {
        // A routine catalog refresh of the same still-authorized key keeps the
        // existing mirror UUID. After revocation the mirror is absent, so a new
        // grant receives a fresh identity even though the private key is unchanged.
        let previous = try? readRecord(provider, shared:true)
        let grant = Record(id:APIProviderCredentialEpoch.next(existingID:previous?.id,
            credentialMatches:previous?.secret == privateRecord.secret), secret:privateRecord.secret)
        try write(grant, provider:provider, shared:true)
    }
    private static func removeItem(_ provider: AIProviderID, shared: Bool) throws {
        let status = SecItemDelete(query(provider, shared:shared) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw APIProviderFailure.keychainUnavailable }
    }
    /// Removes only this service's local API key; server-side revocation remains in its official console.
    public static func remove(provider: AIProviderID) throws {
        guard provider != .chatGPT else { throw APIProviderFailure.unsupportedProvider }
        try removeItem(provider, shared:true)
        try removeItem(provider, shared:false)
    }
}
