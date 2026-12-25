import Foundation
import Observation
import Security

/// Remembered credentials live in the keychain. Session-only credentials never go to disk.
@MainActor @Observable public final class ServerStore {
    public private(set) var servers: [WebDAVServer]
    private var sessionPasswords: [WebDAVServer: String] = [:]
    private static let key = "servers", service = "io.github.zichao-xu.iris.webdav"

    public init() {
        servers = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([WebDAVServer].self, from: $0) } ?? []
    }

    public func add(_ server: WebDAVServer, password: String, remember: Bool) -> Bool {
        let key = query(server)
        if !remember {
            let status = SecItemDelete(key as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { return false }
            sessionPasswords[server] = password
            markUsed(server)
            return true
        }
        let data = [kSecValueData as String: Data(password.utf8)]
        var status = SecItemUpdate(key as CFDictionary, data as CFDictionary)
        if status == errSecItemNotFound {
            var item = key.merging(data) { _, value in value }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { return false }
        sessionPasswords[server] = nil
        markUsed(server)
        return true
    }
    private func markUsed(_ server: WebDAVServer) {
        guard servers.last != server else { return }
        servers.removeAll { $0 == server }
        servers.append(server)
        save()
    }
    public func remove(_ server: WebDAVServer) -> Bool {
        let status = SecItemDelete(query(server) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { return false }
        sessionPasswords[server] = nil
        servers.removeAll { $0 == server }
        save()
        return true
    }

    public func passwordInfo(for server: WebDAVServer) -> (count: Int, remembered: Bool)? {
        guard let value = password(for: server), !value.isEmpty else { return nil }
        return (value.count, sessionPasswords[server] == nil)
    }

    public func client(for server: WebDAVServer) -> WebDAVClient {
        WebDAVClient(server: server, password: password(for: server) ?? "")
    }
    public func password(for server: WebDAVServer) -> String? {
        guard servers.contains(server) else { return nil }
        if let secret = sessionPasswords[server] { return secret }
        var item = query(server), result: CFTypeRef?
        item[kSecReturnData as String] = true
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess else { return nil }
        return (result as? Data).map { String(decoding: $0, as: UTF8.self) }
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(servers), forKey: Self.key) }
    private func query(_ server: WebDAVServer) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: "\(server.user)@\(server.url.absoluteString)"]
    }
}
