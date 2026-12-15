import Foundation
import Security

/// Keep the complete grant together. A settings file can refer to a saved
/// grant, but cannot change its network, reveal its key or widen permissions.
struct MobileBookmark: Codable {
    let code: String
    let access: MobileAccess
    let root: String

    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "dev.yam.workspace.mobile",
         kSecAttrAccount as String: id.uuidString]
    }

    static func load(_ id: UUID) -> (Pairing, MobileAccess)? {
        var fields = query(id)
        fields[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(fields as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let grant = try? JSONDecoder().decode(Self.self, from: data),
              grant.root == Paths.root.path, let pairing = Pairing(code: grant.code) else { return nil }
        return (pairing, grant.access)
    }

    static func save(_ id: UUID, _ invitation: Pairing, _ access: MobileAccess) -> Bool {
        let record = Self(code: invitation.code, access: access, root: Paths.root.path)
        guard let data = try? JSONEncoder().encode(record) else { return false }
        var fields = query(id)
        let changes = [kSecValueData as String: data]
        let result = SecItemUpdate(fields as CFDictionary, changes as CFDictionary)
        if result != errSecItemNotFound { return result == errSecSuccess }
        fields[kSecValueData as String] = data
        fields[kSecAttrLabel as String] = "YAM Mobile pairing"
        return SecItemAdd(fields as CFDictionary, nil) == errSecSuccess
    }

    static func remove(_ id: UUID) -> Bool {
        let status = SecItemDelete(query(id) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
