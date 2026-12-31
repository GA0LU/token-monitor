#if canImport(Security)
import Foundation
import Security

/// 密钥只存在 macOS 钥匙串，仅限本机，不同步到 iCloud。
public struct KeychainStore: CredentialStore {
    public init() {}
    private func query(_ kind: AccountKind) -> [String: Any] { query(kind.rawValue) }
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.tokenmonitor.credentials",
         kSecAttrAccount as String: account]
    }
    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "钥匙串：\(SecCopyErrorMessageString(status, nil) as String? ?? "\(status)")"])
        }
    }
    private func read(_ account: String) throws -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return out as? Data
    }
    private func write(_ data: Data, _ account: String) throws {
        try remove(account)
        var q = query(account)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        try check(SecItemAdd(q as CFDictionary, nil))
    }
    private func remove(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    public func secret(for kind: AccountKind) throws -> String? { try read(kind.rawValue).flatMap { String(data: $0, encoding: .utf8) } }
    /// 只查是否存在，不读取内容，因此不会弹出钥匙串授权。
    public func has(_ kind: AccountKind) -> Bool {
        SecItemCopyMatching(query(kind) as CFDictionary, nil) == errSecSuccess
    }
    public func save(_ secret: String, for kind: AccountKind) throws { try write(Data(secret.utf8), kind.rawValue) }
    public func delete(_ kind: AccountKind) throws { try remove(kind.rawValue) }
}

extension KeychainStore: ProviderSecrets {
    private func account(_ id: UUID) -> String { "provider-\(id.uuidString)" }
    public func providerSecret(_ id: UUID) throws -> ProviderSecret? {
        try read(account(id)).flatMap { try? JSONDecoder().decode(ProviderSecret.self, from: $0) }
    }
    public func save(_ secret: ProviderSecret, provider id: UUID) throws { try write(try JSONEncoder().encode(secret), account(id)) }
    public func deleteProvider(_ id: UUID) throws { try remove(account(id)) }
}
#endif
