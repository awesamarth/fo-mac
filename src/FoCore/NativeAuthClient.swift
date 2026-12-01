import CryptoKit
import Foundation
import Security

public enum NativeAuthFailure: LocalizedError, Sendable {
    case unavailable
    case invalidCallback
    case invalidSession
    case rejected(Int)

    public var errorDescription: String? {
        switch self {
        case .unavailable: "Couldn’t open Wajo sign-in."
        case .invalidCallback: "Wajo didn’t return a valid sign-in response. Try again."
        case .invalidSession: "Wajo didn’t return a usable session. Try again."
        case .rejected(let status): "Wajo couldn’t complete sign-in (HTTP \(status))."
        }
    }
}

/// AuthenticationServices may invoke its Objective-C completion from Safari's XPC queue.
/// Build the callback outside the UI actor so only the task body requires the main executor.
public enum BrowserAuthHandoff {
    public nonisolated static func completion(
        _ handle: @escaping @MainActor @Sendable (URL?, (any Error)?) -> Void
    ) -> @Sendable (URL?, (any Error)?) -> Void {
        { url, error in
            Task { @MainActor in handle(url, error) }
        }
    }
}

/// One hosted sign-in attempt. The verifier belongs to this process and is never sent in the browser URL.
public struct NativeSignInAttempt: Sendable {
    let verifier: String
    public static let callbackScheme = "wajo"

    init(verifier: String) { self.verifier = verifier }

    public init() throws {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { throw NativeAuthFailure.unavailable }
        self.verifier = Self.base64URL(Data(bytes))
    }

    var challenge: String { Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    public func startURL() throws -> URL {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "login.wajo.ai"
        url.path = "/"
        url.queryItems = [
            URLQueryItem(name: "return_to", value: "wajo://auth"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        guard let result = url.url else { throw NativeAuthFailure.unavailable }
        return result
    }

    func code(from callback: URL) throws -> String {
        guard let url = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              url.scheme?.lowercased() == Self.callbackScheme,
              url.host?.lowercased() == "auth", url.path.isEmpty,
              url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
              !(url.queryItems ?? []).contains(where: { $0.name == "error" }),
              let codes = url.queryItems?.filter({ $0.name == "code" }), codes.count == 1,
              let code = codes[0].value, !code.isEmpty, code.utf8.count <= 4096,
              !code.contains(where: \.isWhitespace) else { throw NativeAuthFailure.invalidCallback }
        return code
    }

    private static func base64URL(_ bytes: Data) -> String {
        bytes.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public struct WajoSession: Sendable, Codable {
    public let accessToken: String
    let refreshToken: String
    let userID: String
    public let expiresAt: Date

    enum CodingKeys: String, CodingKey {
        case accessToken = "wajo_token"
        case refreshToken = "refresh_token"
        case userID = "user_id"
        case expiresAt = "session_expires_at"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try values.decode(String.self, forKey: .accessToken)
        refreshToken = try values.decode(String.self, forKey: .refreshToken)
        userID = try values.decode(String.self, forKey: .userID)
        let timestamp = try values.decode(String.self, forKey: .expiresAt)
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fractional = clock.date(from: timestamp)
        clock.formatOptions = [.withInternetDateTime]
        guard let date = fractional ?? clock.date(from: timestamp), !accessToken.isEmpty, !refreshToken.isEmpty,
              !userID.isEmpty, !accessToken.contains(where: \.isWhitespace) else { throw NativeAuthFailure.invalidSession }
        expiresAt = date
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(accessToken, forKey: .accessToken)
        try values.encode(refreshToken, forKey: .refreshToken)
        try values.encode(userID, forKey: .userID)
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        try values.encode(clock.string(from: expiresAt), forKey: .expiresAt)
    }
}

/// Wire model observed in the Android app. macOS browser handoff and live service access are tested separately.
public struct NativeAuthClient: Sendable {
    private let session: URLSession
    private struct Redemption: Encodable { let code: String; let codeVerifier: String }
    private struct Refresh: Encodable { let refreshToken: String }

    public init(session: URLSession? = nil) {
        self.session = session ?? URLSession(configuration: .ephemeral, delegate: RefuseRedirects(), delegateQueue: nil)
    }

    public func redeem(callback: URL, attempt: NativeSignInAttempt) async throws -> WajoSession {
        try await exchange(redeemRequest(callback: callback, attempt: attempt))
    }

    public func refresh(_ current: WajoSession) async throws -> WajoSession {
        try await exchange(post("/auth/native-refresh", body: Refresh(refreshToken: current.refreshToken)))
    }

    public func signOut(_ current: WajoSession) async throws {
        _ = try await request(post("/auth/native-signout", body: Refresh(refreshToken: current.refreshToken)))
    }

    func redeemRequest(callback: URL, attempt: NativeSignInAttempt) throws -> URLRequest {
        try post("/auth/native-redeem", body: Redemption(code: attempt.code(from: callback), codeVerifier: attempt.verifier))
    }

    private func post<Body: Encodable>(_ path: String, body: Body) throws -> URLRequest {
        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "login.wajo.ai"
        endpoint.path = path
        guard let url = endpoint.url else { throw NativeAuthFailure.unavailable }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    private func exchange(_ request: URLRequest) async throws -> WajoSession {
        let bytes = try await self.request(request)
        guard let session = try? JSONDecoder().decode(WajoSession.self, from: bytes),
              session.expiresAt > Date() else { throw NativeAuthFailure.invalidSession }
        return session
    }

    private func request(_ request: URLRequest) async throws -> Data {
        let (bytes, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw NativeAuthFailure.invalidSession }
        guard (200...299).contains(response.statusCode) else { throw NativeAuthFailure.rejected(response.statusCode) }
        return bytes
    }
}
