import Foundation
import Security

protocol SessionPersistence: Sendable {
    func read() throws -> WajoSession?
    func write(_ session: WajoSession) throws
    func clear() throws
}

struct SessionKeychain: SessionPersistence {
    private let service: String

    init(service: String) { self.service = service }

    private var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "wajo-native-session",
         kSecAttrSynchronizable as String: false]
    }

    func read() throws -> WajoSession? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else { throw NativeAuthFailure.invalidSession }
        return try JSONDecoder().decode(WajoSession.self, from: data)
    }

    func write(_ session: WajoSession) throws {
        let data = try JSONEncoder().encode(session)
        let fields = [kSecValueData as String: data]
        let status = SecItemUpdate(item as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            try check(SecItemAdd(item.merging(fields) { _, new in new } as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    func clear() throws {
        let status = SecItemDelete(item as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw OSStatusError(status: status) }
    }

    private struct OSStatusError: Error { let status: OSStatus }
}

/// Development storage: a private file (0600 in a 0700 folder), excluded from backups.
/// Keychain ACLs for apps without an Apple Team ID are tied to each build's code hash, so rebuilt
/// dev builds would otherwise ask for Keychain access every time. Release builds use the Keychain.
struct SessionFile: SessionPersistence {
    let url: URL
    /// A Keychain item from earlier builds, moved into the file once and then removed.
    let legacy: SessionKeychain?

    func read() throws -> WajoSession? {
        if FileManager.default.fileExists(atPath: url.path) {
            return try JSONDecoder().decode(WajoSession.self, from: Data(contentsOf: url))
        }
        guard let legacy, let session = try legacy.read() else { return nil }
        try write(session)
        try? legacy.clear()
        return session
    }

    func write(_ session: WajoSession) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let staged = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: staged.path, contents: try JSONEncoder().encode(session),
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: staged)
        } else {
            try FileManager.default.moveItem(at: staged, to: url)
        }
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

/// Owns one account. API calls share a single refresh so rotated refresh tokens aren't used concurrently.
public actor NativeSessionStore {
    private let auth: NativeAuthClient
    private let persistence: any SessionPersistence
    private var current: WajoSession?
    private var refreshTask: Task<WajoSession, Error>?
    private var signingOut = false

    public init(keychainService: String, auth: NativeAuthClient = NativeAuthClient()) {
        self.auth = auth
        self.persistence = SessionKeychain(service: keychainService)
    }

    /// Development builds: see `SessionFile`.
    public init(file: URL, migratingKeychainService service: String?, auth: NativeAuthClient = NativeAuthClient()) {
        self.auth = auth
        self.persistence = SessionFile(url: file, legacy: service.map(SessionKeychain.init(service:)))
    }

    init(auth: NativeAuthClient, persistence: any SessionPersistence) {
        self.auth = auth
        self.persistence = persistence
    }

    public func restore() throws -> Bool {
        if current != nil { return true }
        current = try persistence.read()
        return current != nil
    }

    /// A Keychain failure doesn't discard the active sign-in. The caller can warn it's memory-only.
    public func install(_ session: WajoSession) -> Bool {
        current = session
        do { try persistence.write(session); return true }
        catch { return false }
    }

    public func accessToken() async throws -> String {
        guard let current, !signingOut else { throw ChatFailure.signInRequired }
        if current.expiresAt.timeIntervalSinceNow >= 60 { return current.accessToken }
        let task: Task<WajoSession, Error>
        if let refreshTask { task = refreshTask }
        else {
            task = Task { try await renew(current) }
            refreshTask = task
        }
        let session = try await task.value
        guard !signingOut, self.current != nil else { throw ChatFailure.signInRequired }
        return session.accessToken
    }

    private func renew(_ previous: WajoSession) async throws -> WajoSession {
        defer { refreshTask = nil }
        do {
            let refreshed = try await auth.refresh(previous)
            guard refreshed.userID == previous.userID else { throw NativeAuthFailure.invalidSession }
            _ = install(refreshed)
            return refreshed
        } catch NativeAuthFailure.rejected(let status) where [400, 401, 403].contains(status) {
            throw ChatFailure.signInRequired
        }
    }

    public enum SignOutResult: Sendable { case complete, serverUnreachable }

    public func signOut() async throws -> SignOutResult {
        guard !signingOut else { return .complete }
        signingOut = true
        defer { signingOut = false }
        if let refreshTask { _ = try? await refreshTask.value }
        try persistence.clear()
        let previous = current
        current = nil
        guard let previous else { return .complete }
        do { try await auth.signOut(previous); return .complete }
        catch { return .serverUnreachable }
    }
}
