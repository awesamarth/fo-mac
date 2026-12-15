import Foundation

/// The first-party recent-sessions request observed in the Android client.
/// The token must come from an authorized Mac login, not a browser or Android session.
public struct NativeRecentClient: Sendable {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session { self.session = session }
        else {
            self.session = URLSession(configuration: .ephemeral, delegate: RefuseRedirects(), delegateQueue: nil)
        }
    }

    public func list(accessToken: String, after page: String? = nil, archived: Bool = false) async throws -> ConversationPage {
        guard !accessToken.isEmpty, !accessToken.contains(where: \.isWhitespace) else { throw ChatFailure.signInRequired }
        var url = URLComponents()
        url.scheme = "https"
        url.host = "agent.api.wajo.ai"
        url.path = "/v1/sessions:recent"
        url.queryItems = [
            URLQueryItem(name: "page_size", value: "30"),
            URLQueryItem(name: "self_only", value: "true"),
        ]
        // Android's archived list uses the same call with this filter.
        if archived { url.queryItems?.append(.init(name: "archive_filter", value: "RECENT_ARCHIVE_FILTER_ONLY")) }
        if let page, !page.isEmpty { url.queryItems?.append(.init(name: "page_token", value: page)) }
        guard let endpoint = url.url else { throw ChatFailure.invalidResponse }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (bytes, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ChatFailure.invalidResponse }
        if response.statusCode == 401 || response.statusCode == 403 { throw ChatFailure.signInRequired }
        guard (200...299).contains(response.statusCode) else { throw ChatFailure.invalidResponse }
        return try Self.decode(bytes, archived: archived)
    }

    public static func decode(_ data: Data, archived: Bool = false) throws -> ConversationPage {
        struct Recent: Decodable {
            var sessions: [Session]
            var pinnedSessions: [Session]?
            var nextPageToken: String?
        }
        struct Session: Decodable {
            var sessionId: String?
            var parentSessionId: String?
            var sessionName: String?
            var channel: String?
            var latestRunStatus: String?
            var system: Bool?
            var pinned: Bool?
        }
        let result = try JSONDecoder().decode(Recent.self, from: data)
        var ids = Set<String>()
        let rows = (result.pinnedSessions ?? []).map { ($0, true) } + result.sessions.map { ($0, false) }
        let chats = rows.compactMap { row, pinned -> Conversation? in
            let channel = Conversation.channelName(row.channel)
            // Fo web hides chats spawned from another one only when they're calls or never ran (a call's own
            // session); private chats about an email thread show.
            let spawned = row.parentSessionId?.isEmpty == false
            guard let id = row.sessionId, !id.isEmpty, row.system != true,
                  !spawned || (channel != "voice" && row.latestRunStatus?.isEmpty == false),
                  ids.insert(id).inserted else { return nil }
            let title = row.sessionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Conversation(id: id, title: title.isEmpty ? "Untitled chat" : title,
                                pinned: !archived && (pinned || row.pinned == true), archived: archived,
                                untitled: title.isEmpty, channel: channel)
        }
        return ConversationPage(chats: chats, next: result.nextPageToken.flatMap { $0.isEmpty ? nil : $0 })
    }
}

final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
