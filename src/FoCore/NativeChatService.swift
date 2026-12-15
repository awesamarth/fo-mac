import Foundation
import UniformTypeIdentifiers

/// Wajo's native chat API. The wire shapes here are kept separate from the workspace models.
public struct NativeChatService: ChatService {
    private let token: @Sendable () async throws -> String
    private let session: URLSession
    var transport: URLSession { session }
    func accessToken() async throws -> String { try await token() }
    private let recent: NativeRecentClient
    /// Development only: receives raw payloads (`history`, `run`) so their shapes can be inspected.
    public typealias Tap = @Sendable (_ kind: String, _ payload: Data) -> Void
    private let tap: Tap?

    public init(credentials: NativeSessionStore, session: URLSession? = nil, tap: Tap? = nil) {
        self.init(token: { try await credentials.accessToken() }, session: session, tap: tap)
    }

    init(token: @escaping @Sendable () async throws -> String, session: URLSession? = nil, tap: Tap? = nil) {
        let transport = session ?? URLSession(configuration: .ephemeral, delegate: RefuseRedirects(), delegateQueue: nil)
        self.session = transport
        self.recent = NativeRecentClient(session: transport)
        self.token = token
        self.tap = tap
    }

    public var allowsAttachments: Bool { true }

    /// Android's per-message limits for uploads.
    static let maxFiles = 50
    static let maxTotalBytes = 78_643_200

    struct FileRef: Codable, Equatable {
        let id: String
        let filename: String?
        let contentType: String?
        let size: Int?
    }

    /// Uploads one file into the conversation (`agentnet.UploadSessionFile`).
    func upload(_ file: URL, to sessionID: String, remainingBytes: Int) async throws -> [FileRef] {
        let name = file.lastPathComponent
        let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey, .isRegularFileKey])
        guard values?.isRegularFile != false, let bytes = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            throw ChatFailure.notSubmitted("Couldn’t read \(name). Your draft is still here.")
        }
        guard bytes.count <= remainingBytes else {
            throw ChatFailure.notSubmitted("\(name) is too large to send. Your draft is still here.")
        }
        let contentType = values?.contentType?.preferredMIMEType ?? "application/octet-stream"
        let boundary = "wajo.boundary.\(UUID().uuidString)"
        var body = Data()
        func field(_ key: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("max_files", String(Self.maxFiles))
        field("max_total_bytes", String(max(1, remainingBytes)))
        let safeName = name.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\nContent-Type: \(contentType)\r\n\r\n".utf8))
        body.append(bytes)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var components = URLComponents()
        components.path = "/v1/sessions/upload"
        components.queryItems = [URLQueryItem(name: "session_id", value: try Self.segment(sessionID))]
        guard let path = components.string else { throw ChatFailure.invalidResponse }
        var request = try request(path, method: "POST", body: body, access: await token())
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 300
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ChatFailure.connectionLost }
        switch response.statusCode {
        case 200...299: break
        case 401, 403: throw ChatFailure.notSubmitted("Please sign in again. Your draft is still here.")
        case 413: throw ChatFailure.notSubmitted("\(name) is too large to send. Your draft is still here.")
        case 400, 415, 422: throw ChatFailure.notSubmitted("Fo can’t open \(name). Your draft is still here.")
        default: throw ChatFailure.notSubmitted("Couldn’t upload \(name). Check your connection and retry.")
        }
        struct Archive: Decodable { let files: [FileRef] }
        if let archive = try? JSONDecoder().decode(Archive.self, from: data) { return archive.files }
        guard let ref = try? JSONDecoder().decode(FileRef.self, from: data), !ref.id.isEmpty else {
            throw ChatFailure.notSubmitted("Couldn’t upload \(name). Your draft is still here.")
        }
        return [ref]
    }

    public func conversations(after cursor: String?) async throws -> ConversationPage {
        try await recent.list(accessToken: token(), after: cursor)
    }

    public func archivedConversations() async throws -> [Conversation] {
        try await recent.list(accessToken: token(), archived: true).chats
    }

    public func messages(in id: String, before cursor: String?) async throws -> MessagePage {
        // The Android ListSessionEvents call has no pagination arguments. Don't pass a web cursor to it.
        guard cursor == nil else { throw ChatFailure.invalidResponse }
        async let events = json(sessionPath(id, suffix: "/events"))
        // Cards are optional: a failed artifact list still shows the conversation.
        async let artifacts = try? json(sessionPath(id, suffix: "/artifacts"))
        // Room labels (email thread, private chat about one) are optional too.
        async let detail = try? json(sessionPath(id, suffix: ""))
        let bytes = try await events
        let extras = await artifacts
        tap?("history", bytes)
        if let extras { tap?("artifacts", extras) }
        var page = try Self.decodeHistory(bytes, artifacts: extras)
        page.room = await detail.flatMap(NativeHistory.roomInfo)
        return page
    }

    private struct AgentInput: Encodable { let agentId: String }

    public func agentID() async throws -> String {
        struct Agent: Decodable { let id: String }
        return try Self.segment(JSONDecoder().decode(Agent.self, from: await json("/v1/agentHandles/fo")).id)
    }

    public func startVoiceCall() async throws -> VoiceRoom {
        struct Output: Decodable { let sessionId: String; let livekitUrl: String; let participantToken: String }
        let agent: String
        let bytes: Data
        do {
            agent = try await agentID()
            let request = try request("/v1/voice:startAppCall", method: "POST",
                                      body: Self.encode(AgentInput(agentId: agent)), access: await token())
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw VoiceFailure.network }
            switch response.statusCode {
            case 200...299: bytes = data
            case 401, 403: throw VoiceFailure.signInRequired
            // Android treats these as "not available" / "busy" rather than generic failures.
            case 400, 404, 412: throw VoiceFailure.unavailable
            case 429, 503: throw VoiceFailure.busy
            default: throw VoiceFailure.network
            }
        } catch let failure as VoiceFailure {
            throw failure
        } catch ChatFailure.signInRequired {
            throw VoiceFailure.signInRequired
        } catch {
            throw VoiceFailure.network
        }
        guard let output = try? JSONDecoder().decode(Output.self, from: bytes),
              let url = URL(string: output.livekitUrl), ["wss", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, !output.participantToken.isEmpty else { throw VoiceFailure.network }
        return VoiceRoom(sessionID: output.sessionId, serverURL: url, token: output.participantToken)
    }

    public func createConversation() async throws -> Conversation {
        struct Output: Decodable { let sessionId: String }
        let agent = try await agentID()
        let path = "/v1/agents/\(agent)/sessions:generateId"
        let response = try JSONDecoder().decode(Output.self, from: await json(path, method: "POST", body: Self.encode(AgentInput(agentId: agent))))
        _ = try Self.segment(response.sessionId)
        return Conversation(id: response.sessionId, title: "Untitled chat", untitled: true)
    }

    public func send(_ draft: Draft, to id: String) -> AsyncThrowingStream<RunEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do { try await stream(draft, to: id, into: continuation); continuation.finish() }
                catch let error as ChatFailure { continuation.finish(throwing: error) }
                catch is CancellationError { continuation.finish(throwing: CancellationError()) }
                catch { continuation.finish(throwing: ChatFailure.connectionLost) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func artifactURL(_ artifactID: String, audio: Bool) async throws -> URL {
        struct Signed: Decodable { let signedUrl: String? }
        var path = "/v1/artifacts/\(try Self.segment(artifactID)):signedURL"
        if audio { path += "?format=ARTIFACT_URL_FORMAT_MP3" }
        let signed = try JSONDecoder().decode(Signed.self, from: await json(path))
        guard let value = signed.signedUrl, let url = URL(string: value), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false else { throw ChatFailure.invalidResponse }
        return url
    }

    public func stop(in id: String) async throws {
        _ = try await json(sessionPath(id, suffix: ":stop"), method: "POST", body: Self.emptyBody)
    }

    public func edit(_ edit: ConversationEdit, in id: String) async throws {
        struct Name: Encodable { let name: String }
        let path = try sessionPath(id)
        switch edit {
        case .rename(let value): _ = try await json(path + ":rename", method: "POST", body: Self.encode(Name(name: value)))
        case .pin(let value): _ = try await json(path + (value ? ":pin" : ":unpin"), method: "POST", body: Self.emptyBody)
        case .archive(let value): _ = try await json(path + (value ? ":archive" : ":unarchive"), method: "POST", body: Self.emptyBody)
        case .delete: _ = try await json(path, method: "DELETE")
        }
    }

    private static let emptyBody = Data("{}".utf8)

    private static func encode<T: Encodable>(_ input: T) throws -> Data { try JSONEncoder().encode(input) }

    static func segment(_ value: String) throws -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard !value.isEmpty, value.utf8.count <= 256, value.unicodeScalars.allSatisfy(allowed.contains) else {
            throw ChatFailure.invalidResponse
        }
        return value
    }

    private func sessionPath(_ id: String, suffix: String = "") throws -> String {
        "/v1/sessions/\(try Self.segment(id))\(suffix)"
    }

    #if DEBUG
    /// Development probe (debug builds only): an authenticated request to one of Wajo's own API hosts, returning
    /// the raw body and status. Never used by app features, and never sends the session to any other host.
    public func debugRequest(_ method: String, host: String, path rawPath: String) async -> (Int, Data) {
        guard ["agent.api.wajo.ai", "user.api.wajo.ai"].contains(host.lowercased()) else { return (0, Data()) }
        var path = rawPath
        if path.contains("{fo}"), let agent = try? await agentID() { path = path.replacingOccurrences(of: "{fo}", with: agent) }
        if path.contains("{me}"), let tag = try? await get(.user, "/v1/users/me/profile")["foTag"]?.string,
           let me = try? await get(.user, "/v1/users/fo-profile:view?foTag=\(tag)")["peer"]?["userId"]?.string {
            path = path.replacingOccurrences(of: "{me}", with: me)
        }
        guard let request = try? request(path, method: method, body: method == "POST" ? Data("{}".utf8) : nil,
                                         access: await token(), host: host),
              let (data, response) = try? await session.data(for: request) else { return (0, Data()) }
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }
    #endif

    /// Account details live on Wajo's user service (Android `getUserProfile` / `getMyPlan`).
    public func account() async throws -> AccountSummary? {
        struct Profile: Decodable { let displayName: String?; let firstName: String?; let lastName: String?; let pictureUrl: String? }
        struct Wrapped: Decodable { let profile: Profile? }
        struct Plan: Decodable { let tier: String? }
        async let profileBytes = json("/v1/users/me/profile", host: "user.api.wajo.ai")
        async let planBytes = try? json("/v1/users/me/plan", host: "user.api.wajo.ai")
        let data = try await profileBytes
        let decoder = JSONDecoder()
        guard let profile = (try? decoder.decode(Wrapped.self, from: data))?.profile ?? (try? decoder.decode(Profile.self, from: data))
        else { return nil }
        let full = [profile.firstName, profile.lastName].compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard let name = profile.displayName?.trimmingCharacters(in: .whitespaces).nonEmptyString ?? full.nonEmptyString
        else { return nil }
        let picture = profile.pictureUrl.flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
        let tier = await planBytes.flatMap { try? decoder.decode(Plan.self, from: $0) }?.tier
        return AccountSummary(name: name, pictureURL: picture, plan: tier.flatMap(Self.planBadge))
    }

    /// Short plan names as Fo web's badge shows them (Android: "Fo mini", "OG Fo", "OG Plus", "Fo Pro").
    static func planBadge(_ tier: String) -> String? {
        switch tier.lowercased() {
        case "micro": "Mini"
        case "standard": "OG"
        case "founding": "OG Plus"
        case "pro": "Pro"
        case "enterprise": "Enterprise"
        case "": nil
        default: tier.prefix(1).uppercased() + tier.dropFirst()
        }
    }

    func request(_ path: String, method: String, body: Data?, access: String,
                         host: String = "agent.api.wajo.ai") throws -> URLRequest {
        guard !access.isEmpty, !access.contains(where: \.isWhitespace),
              let url = URL(string: "https://\(host)" + path) else { throw ChatFailure.signInRequired }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    private func json(_ path: String, method: String = "GET", body: Data? = nil,
                      host: String = "agent.api.wajo.ai") async throws -> Data {
        let request = try request(path, method: method, body: body, access: await token(), host: host)
        let (bytes, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ChatFailure.invalidResponse }
        if response.statusCode == 401 || response.statusCode == 403 { throw ChatFailure.signInRequired }
        guard (200...299).contains(response.statusCode) else { throw ChatFailure.invalidResponse }
        return bytes
    }

    private func stream(_ draft: Draft, to id: String, into continuation: AsyncThrowingStream<RunEvent, Error>.Continuation) async throws {
        struct Input: Encodable { let chatMessage: String; let fileRefs: [FileRef]?; let acceptedSuggestionId: String? }
        guard draft.files.count <= Self.maxFiles else {
            throw ChatFailure.notSubmitted("Attach up to \(Self.maxFiles) files at a time. Your draft is still here.")
        }
        // Upload first; nothing is sent to Fo unless every file made it.
        var refs: [FileRef] = []
        var remaining = Self.maxTotalBytes
        for file in draft.files {
            try Task.checkCancellation()
            let uploaded: [FileRef]
            do {
                uploaded = try await upload(file, to: id, remainingBytes: remaining)
            } catch let failure as ChatFailure {
                throw failure
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ChatFailure.notSubmitted("Couldn’t upload \(file.lastPathComponent). Check your connection and retry.")
            }
            refs += uploaded
            remaining -= uploaded.reduce(0) { $0 + ($1.size ?? 0) }
        }
        let request: URLRequest
        do {
            request = try self.request(sessionPath(id, suffix: ":run"), method: "POST",
                                       body: Self.encode(Input(chatMessage: draft.text, fileRefs: refs.isEmpty ? nil : refs,
                                                                  acceptedSuggestionId: draft.suggestionID)),
                                       access: await token())
        } catch ChatFailure.signInRequired {
            throw ChatFailure.notSubmitted("Please sign in again. Your draft is still here.")
        } catch {
            throw ChatFailure.notSubmitted("Couldn’t prepare your message. Your draft is still here.")
        }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let response = response as? HTTPURLResponse else { throw ChatFailure.connectionLost }
        switch response.statusCode {
        case 200...299: break
        case 401, 403: throw ChatFailure.notSubmitted("Please sign in again. Your draft is still here.")
        case 400, 404, 413, 415, 422: throw ChatFailure.notSubmitted("Fo rejected the message. Your draft is still here.")
        case 429: throw ChatFailure.notSubmitted("Fo is receiving too many requests. Your draft is still here.")
        default: throw ChatFailure.connectionLost
        }

        try await readFrames(bytes, into: continuation)
    }

    /// Android reads one JSON document per line, optionally wrapped as {"result": ...}.
    private func readFrames(_ bytes: URLSession.AsyncBytes,
                            into continuation: AsyncThrowingStream<RunEvent, Error>.Continuation) async throws {
        var accepted = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            tap?("run", Data(line.utf8))
            guard let event = try Self.decodeFrame(line) else { continue }
            if !accepted {
                continuation.yield(.accepted)
                accepted = true
            }
            if event != .accepted { continuation.yield(event) }
            if event == .finished || event == .steered { return }
        }
        // Do not silently retry the POST when transport ends without a terminal frame.
        throw ChatFailure.connectionLost
    }

    public func watch(in id: String) -> AsyncThrowingStream<RunEvent, Error> {
        struct Body: Encodable { let fromCursor: String }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try self.request(sessionPath(id, suffix: ":watch"), method: "POST",
                                                   body: Self.encode(Body(fromCursor: "$")), access: await token())
                    let (bytes, response) = try await session.bytes(for: request)
                    defer { bytes.task.cancel() }
                    guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode) else {
                        throw ChatFailure.connectionLost
                    }
                    try await readFrames(bytes, into: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func decodeHistory(_ data: Data, artifacts: Data? = nil) throws -> MessagePage {
        try NativeHistory.decode(events: data, artifacts: artifacts)
    }

    static func decodeFrame(_ line: String) throws -> RunEvent? {
        struct Frame: Decodable {
            struct Marker: Decodable {}
            struct TextFrame: Decodable { let text: String? }
            struct End: Decodable { let status: String? }
            struct Activity: Decodable { let line: String? }
            struct Tool: Decodable {
                struct Meta: Decodable { let runningLabel: String? }
                let id: String?
                let name: String?
                let arguments: JSONValue?
                let displayLabel: String?
                let displayMeta: Meta?
            }
            struct ToolEnd: Decodable { let id: String?; let name: String? }
            let started: Marker?
            let userMessage: Marker?
            let reset: Marker?
            let agentActivity: Activity?
            let toolCall: Tool?
            let toolEnd: ToolEnd?
            let textDelta: TextFrame?
            let textFinal: TextFrame?
            let runDone: End?
            let steered: Marker?
            let error: Marker?
        }
        struct Envelope: Decodable { let result: Frame? }
        let data = Data(line.utf8)
        let decoder = JSONDecoder()
        let frame: Frame
        do {
            if let result = try decoder.decode(Envelope.self, from: data).result { frame = result }
            else { frame = try decoder.decode(Frame.self, from: data) }
        } catch { throw ChatFailure.connectionLost }
        if frame.error != nil { throw ChatFailure.runFailed }
        if frame.steered != nil { return .steered }
        if let end = frame.runDone {
            let status = end.status?.lowercased().replacingOccurrences(of: "agent_run_status_", with: "")
            switch status {
            case nil, "completed", "stopped": return .finished
            case "running": return nil
            default: throw ChatFailure.runFailed
            }
        }
        if frame.started != nil || frame.userMessage != nil { return .accepted }
        if frame.reset != nil { return .reset }
        if let line = frame.agentActivity?.line?.trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty {
            return .activity(line)
        }
        if let tool = frame.toolCall, tool.name == "wait_for_user_input", let id = tool.id,
           let request = InputRequest(toolCallID: id, arguments: tool.arguments) {
            return .inputRequested(request)
        }
        if let end = frame.toolEnd, end.name == "wait_for_user_input", let id = end.id { return .inputSettled(id) }
        if let tool = frame.toolCall {
            let label = (tool.displayMeta?.runningLabel ?? tool.displayLabel)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return label.flatMap { $0.isEmpty ? nil : .activity($0) }
        }
        if let text = frame.textDelta?.text, !text.isEmpty { return .delta(text) }
        if let text = frame.textFinal?.text, !text.isEmpty { return .final(text) }
        return nil
    }
}
