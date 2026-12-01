#if DEBUG
import FoCore
import Foundation

/// Explicit development mode for testing viewport and composer behavior without an account.
actor LocalWorkspace: ChatService {
    private var chats = [
        Conversation(id: "week", title: "Planning the week", pinned: true),
        Conversation(id: "reading", title: "Reading list"),
        Conversation(id: "ideas", title: "Weekend ideas"),
        Conversation(id: "packing", title: "Packing list", archived: true),
    ]
    private var history: [String: [ChatMessage]] = [
        "week": (1...28).map { number in
            number.isMultiple(of: 2)
                ? ChatMessage(id: "week-\(number)", role: .assistant, text: "Let’s keep it simple. Pick one thing to finish, block off time for it, and leave the rest as optional.\n\n**After that:** write down what went well and what you’d change next time.")
                : ChatMessage(id: "week-\(number)", role: .user, text: "Can you help me plan part \((number + 1) / 2)?")
        },
        "reading": [
            ChatMessage(role: .user, text: "Help me make a reading list for the weekend."),
            ChatMessage(role: .assistant, text: "Try one long read and one short piece. Save the rest for another weekend so the list stays manageable."),
        ],
        "ideas": [
            ChatMessage(role: .user, text: "Any low-key weekend ideas?"),
            ChatMessage(role: .assistant, text: "A long walk, a new café, or an afternoon without plans. Start with whichever feels like the least effort."),
        ],
    ]

    func conversations(after: String?) async throws -> ConversationPage {
        ConversationPage(chats: after == nil ? chats : [])
    }

    func messages(in id: String, before: String?) async throws -> MessagePage {
        let all = history[id, default: []]
        let end = before.flatMap(Int.init) ?? all.count
        guard (0...all.count).contains(end) else { throw ChatFailure.invalidResponse }
        let start = max(0, end - 12)
        return MessagePage(messages: Array(all[start..<end]), older: start > 0 ? String(start) : nil)
    }

    func createConversation() async throws -> Conversation {
        let chat = Conversation(id: UUID().uuidString, title: "New chat")
        chats.insert(chat, at: 0)
        return chat
    }

    nonisolated func send(_ draft: Draft, to id: String) -> AsyncThrowingStream<RunEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await Task.sleep(for: .milliseconds(120))
                    await addUser(draft, to: id)
                    continuation.yield(.accepted)
                    try await Task.sleep(for: .milliseconds(650))
                    let response = "Let’s take it one step at a time.\n\n**First:** tell me what a good outcome would look like, and I’ll help you narrow down the next step."
                    for part in response.split(separator: " ", omittingEmptySubsequences: false) {
                        try await Task.sleep(for: .milliseconds(37))
                        continuation.yield(.delta(String(part) + " "))
                    }
                    try Task.checkCancellation()
                    await addReply(response, to: id)
                    continuation.yield(.final(response))
                    continuation.yield(.finished)
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func stop(in id: String) async throws {}

    func edit(_ edit: ConversationEdit, in id: String) async throws {
        guard let index = chats.firstIndex(where: { $0.id == id }) else { throw ChatFailure.invalidResponse }
        switch edit {
        case .rename(let title): chats[index].title = title
        case .pin(let pinned): chats[index].pinned = pinned
        case .archive(let archived): chats[index].archived = archived
        case .delete:
            chats.remove(at: index)
            history[id] = nil
        }
    }

    private func addUser(_ draft: Draft, to id: String) {
        guard chats.contains(where: { $0.id == id }) else { return }
        history[id, default: []].append(ChatMessage(role: .user, text: draft.text, filenames: draft.files.map(\.lastPathComponent)))
    }

    private func addReply(_ text: String, to id: String) {
        guard chats.contains(where: { $0.id == id }) else { return }
        history[id, default: []].append(ChatMessage(role: .assistant, text: text))
    }
}
#endif
