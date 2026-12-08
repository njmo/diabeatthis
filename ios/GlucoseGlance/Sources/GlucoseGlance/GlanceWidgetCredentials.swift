import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct GlanceWidgetCredentials: Codable, Equatable {
    public let generation: UUID
    public let revision: UUID
    public let sourceURL: String
    public let sourceToken: String
    public let grant: String
    public let expiresAtMs: Int64
    public let project: String

    public init(generation: UUID, revision: UUID = UUID(), sourceURL: String, sourceToken: String, grant: String, expiresAtMs: Int64, project: String = GlanceWidgetRefresh.productionProject) {
        self.generation = generation; self.revision = revision; self.sourceURL = sourceURL; self.sourceToken = sourceToken
        self.grant = grant; self.expiresAtMs = expiresAtMs; self.project = project
    }

    public func valid(nowMs: Int64) -> Bool {
        GlanceWidgetRefresh.admissionURL(project: project) != nil && expiresAtMs > nowMs && expiresAtMs <= nowMs + 86_430_000 &&
            grant.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil &&
            !sourceToken.isEmpty && sourceToken.utf8.count <= 4096 && nightscoutRequest() != nil
    }

    public func nightscoutRequest() -> URLRequest? {
        guard var components = URLComponents(string: sourceURL), components.scheme == "https",
              let host = components.host, !host.isEmpty, components.user == nil,
              components.password == nil, components.query == nil, components.fragment == nil else { return nil }
        let path = components.path.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        components.path = path + "/api/v1/entries.json"
        components.queryItems = [URLQueryItem(name: "count", value: "12"),
            URLQueryItem(name: "find[type]", value: "sgv"), URLQueryItem(name: "token", value: sourceToken)]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 7)
        request.httpMethod = "GET"
        return request
    }
}

#if canImport(Security)
import Security

/// Only local app-group Keychain items. Nothing here enters a snapshot file,
/// preferences, WidgetKit push payload, log, or backup.
public struct GlanceWidgetVault {
    public let group: String
    private let service = "pl.diabeatthis.glucose-glance.widget-v1"
    public init(group: String) { self.group = group }
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service,
         kSecAttrAccount as String:account, kSecAttrAccessGroup as String:group,
         kSecAttrSynchronizable as String:false]
    }
    private func read(_ account: String) -> Data? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }
    private func write(_ account: String, _ data: Data) throws {
        let q = query(account)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String:data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw CocoaError(.fileWriteNoPermission) }
        var item = q
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = data
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw CocoaError(.fileWriteNoPermission) }
    }
    public func credentials() -> GlanceWidgetCredentials? {
        guard let data = read("credentials"), data.count <= 16_384 else { return nil }
        return try? JSONDecoder().decode(GlanceWidgetCredentials.self, from:data)
    }
    public func setCredentials(_ credentials: GlanceWidgetCredentials) throws {
        try write("credentials", JSONEncoder().encode(credentials))
    }
    /// Staging is deliberately separate from widget-readable active credentials.
    public func stageCredentials(_ credentials: GlanceWidgetCredentials) throws {
        try write("staged-credentials", JSONEncoder().encode(credentials))
    }
    public func stagedCredentials() -> GlanceWidgetCredentials? {
        guard let data = read("staged-credentials"), data.count <= 16_384 else { return nil }
        return try? JSONDecoder().decode(GlanceWidgetCredentials.self, from:data)
    }
    public func clearStagedCredentials() throws {
        let result = SecItemDelete(query("staged-credentials") as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw CocoaError(.fileWriteNoPermission) }
    }
    public func clearCredentials() throws {
        let result = SecItemDelete(query("credentials") as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw CocoaError(.fileWriteNoPermission) }
    }
    public func widgetToken() -> String? {
        guard let data = read("push-token"), let token = String(data:data,encoding:.utf8),
              token.range(of:"^(?:[0-9a-f]{2}){16,128}$",options:.regularExpression) != nil else { return nil }
        return token
    }
    public func setWidgetToken(_ token: String?) throws {
        if let token, token.range(of:"^(?:[0-9a-f]{2}){16,128}$",options:.regularExpression) != nil {
            try write("push-token",Data(token.utf8))
        } else {
            let result = SecItemDelete(query("push-token") as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else { throw CocoaError(.fileWriteNoPermission) }
        }
    }
}
#endif
