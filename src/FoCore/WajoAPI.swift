import Foundation

/// Wajo's native services, as used by the Android app.
public enum WajoHost: String, Sendable {
    case agent = "agent.api.wajo.ai"
    case user = "user.api.wajo.ai"
}

public struct WajoAPIError: LocalizedError, Sendable {
    public let status: Int
    public let serverMessage: String?
    public var errorDescription: String? {
        if let serverMessage, !serverMessage.isEmpty, serverMessage.count < 200 { return serverMessage }
        return status == 0 ? "Couldn’t reach Wajo. Check your connection." : "Wajo couldn’t complete that (\(status))."
    }
}

/// Generic authenticated JSON calls for account, settings, and home data.
public protocol WajoAPI: Sendable {
    func call(_ host: WajoHost, _ method: String, _ path: String, body: [String: any Sendable]?) async throws -> JSONValue
}

public extension WajoAPI {
    func get(_ host: WajoHost, _ path: String) async throws -> JSONValue { try await call(host, "GET", path, body: nil) }
    func post(_ host: WajoHost, _ path: String, _ body: [String: any Sendable] = [:]) async throws -> JSONValue {
        try await call(host, "POST", path, body: body)
    }
}

extension NativeChatService: WajoAPI {
    public func call(_ host: WajoHost, _ method: String, _ path: String, body: [String: any Sendable]?) async throws -> JSONValue {
        var request = try request(path, method: method, body: nil, access: await accessToken(), host: host.rawValue)
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await transport.data(for: request) }
        catch { throw WajoAPIError(status: 0, serverMessage: nil) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw ChatFailure.signInRequired }
        let decoded = data.isEmpty ? JSONValue.object([:]) : ((try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null)
        guard (200...299).contains(status) else { throw WajoAPIError(status: status, serverMessage: decoded["message"]?.string) }
        return decoded
    }
}

public extension JSONValue {
    var object: [String: JSONValue] { if case .object(let o) = self { o } else { [:] } }
    var int: Int? { number.map { Int($0) } }
    var isNull: Bool { if case .null = self { true } else { false } }
    /// Wajo sends some 64-bit numbers (unix times, counts) as strings.
    var date: Date? {
        if let n = number { return Date(timeIntervalSince1970: n > 1e11 ? n / 1000 : n) }
        return string.flatMap(NativeHistory.parseDate)
    }
}
