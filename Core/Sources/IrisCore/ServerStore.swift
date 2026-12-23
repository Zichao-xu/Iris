import Foundation
import Observation
import Security

/// The servers the viewer added. Passwords stay in the keychain.
@MainActor @Observable public final class ServerStore {
    public private(set) var servers: [WebDAVServer]
    private static let key = "servers", service = "io.github.zichao-xu.iris.webdav"

    public init() {
        servers = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([WebDAVServer].self, from: $0) } ?? []
    }

    public func add(_ server: WebDAVServer, password: String) {
        SecItemDelete(query(server) as CFDictionary)
        var item = query(server)
        item[kSecValueData as String] = Data(password.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
        servers.removeAll { $0 == server }
        servers.append(server)
        save()
    }
    public func remove(_ server: WebDAVServer) {
        SecItemDelete(query(server) as CFDictionary)
        servers.removeAll { $0 == server }
        save()
    }
    public func client(for server: WebDAVServer) -> WebDAVClient {
        var item = query(server), result: CFTypeRef?
        item[kSecReturnData as String] = true
        SecItemCopyMatching(item as CFDictionary, &result)
        return WebDAVClient(server: server, password: (result as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "")
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(servers), forKey: Self.key) }
    private func query(_ server: WebDAVServer) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: "\(server.user)@\(server.url.absoluteString)"]
    }
}
