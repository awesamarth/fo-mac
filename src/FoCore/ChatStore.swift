import Foundation
import Observation

@MainActor
@Observable
public final class ChatStore {
    public enum RunPhase: Equatable, Sendable {
        case idle, sending, waiting, responding, stopping, failed(String)
        public var isRunning: Bool {
            switch self {
            case .sending, .waiting, .responding, .stopping: true
            case .idle, .failed: false
            }
        }
    }

    public struct Room: Equatable {
        public var messages: [ChatMessage] = []
        public var older: String?
        public var loaded = false
        public var loading = false
        public var error: String?
        public var phase: RunPhase = .idle
        /// Fo's latest progress line for the current run, shown until text arrives.
        public var activity: String?
        /// Fo is waiting for a code or a short answer from you (Fo web's awaiting-input card).
        public var awaitingInput: InputRequest?
        /// Email-thread and private-chat labels, when this room is one.
        public var info: RoomInfo?
        public var sendRevision = 0
        public var prependRevision = 0

        public init(loaded: Bool = false) { self.loaded = loaded }
    }

    public private(set) var conversations: [Conversation] = []
    public private(set) var selectedID: String?
    public private(set) var rooms: [String: Room] = [:]
    public private(set) var listing = false
    public private(set) var nextPage: String?
    public private(set) var listError: String?
    public private(set) var actionError: String?
    public private(set) var workspaceError: String?
    public private(set) var account: AccountSummary?
    public var searchPresented = false
    /// Called once a reply to a message sent from this Mac has finished, with the chat ID and the reply text.
    public var onReplyFinished: (@MainActor (String, String) -> Void)?

    private let service: any ChatService
    private var drafts: [String: Draft] = [:]
    private var pending: [String: Task<Void, Never>] = [:]
    private var flushers: [String: Task<Void, Never>] = [:]
    private var chunks: [String: String] = [:]
    private var creating = false
    /// Input requests answered from this Mac; a history snapshot taken before Wajo records the answer can't revive them.
    private var answeredInputs = Set<String>()
    /// Messages sent while Fo was already replying, by outgoing message ID.
    private var steerTasks: [String: Task<Void, Never>] = [:]
    private var watchdogs: [String: Task<Void, Never>] = [:]
    private var workspaceDraft = "draft"

    public init(service: any ChatService) { self.service = service }

    public var room: Room { selectedID.flatMap { rooms[$0] } ?? Room() }
    public var draftDestination: String { selectedID ?? workspaceDraft }
    public var draft: Draft {
        get { drafts[draftDestination, default: .empty] }
        set { drafts[draftDestination] = newValue }
    }
    public var selectedChat: Conversation? { conversations.first { $0.id == selectedID } }
    public var canSend: Bool {
        // A background refresh of a loaded chat doesn't block sending (and doesn't flicker the Send button).
        guard draft.canSend, !creating, selectedID == nil || room.loaded else { return false }
        // Fo is waiting for a typed answer: only text goes to it.
        if room.awaitingInput.map({ !$0.isCode }) == true { return draft.files.isEmpty }
        switch room.phase {
        case .idle, .failed: return true
        // Like Fo web, text can join Fo's reply in progress; files can't.
        case .waiting, .responding: return draft.files.isEmpty
        case .sending, .stopping: return false
        }
    }

    /// Why Send is unavailable while Fo replies (Fo web's wording).
    public var sendBlockedReason: String? {
        if selectedID != nil, room.awaitingInput.map({ !$0.isCode }) == true, !draft.files.isEmpty {
            return "Remove the attached files first: the agent can only take a text reply while it waits."
        }
        guard selectedID != nil, room.phase == .waiting || room.phase == .responding, !draft.files.isEmpty else { return nil }
        return "Remove the attached files first: only text can be added to a running turn."
    }
    public var creatingChat: Bool { creating }
    public var hasActiveRun: Bool { creating || rooms.values.contains { $0.phase.isRunning } }
    public var allowsAttachments: Bool { service.allowsAttachments }

    public func loadChats(more: Bool = false) async {
        if listing || (more && nextPage == nil) { return }
        listing = true
        listError = nil
        defer { listing = false }
        do {
            let page = try await service.conversations(after: more ? nextPage : nil)
            if more {
                conversations = unique(conversations + page.chats, by: \.id)
            } else {
                // Archived chats come from a separate list. Keep the last known set if that call fails.
                let archived = (try? await service.archivedConversations()) ?? conversations.filter(\.archived)
                conversations = unique(page.chats + archived, by: \.id)
            }
            nextPage = page.next
            if !more, account == nil { account = try? await service.account() }
        } catch {
            listError = (error as? ChatFailure) == .signInRequired ? ChatFailure.signInRequired.errorDescription : "Couldn’t load chat history."
        }
    }

    /// Picks up server-side titles and order without dropping pages that are already loaded.
    public func refreshList() async {
        guard !listing, let page = try? await service.conversations(after: nil) else { return }
        let fresh = Set(page.chats.map(\.id))
        conversations = page.chats + conversations.filter { !fresh.contains($0.id) }
    }

    /// Bumped when the composer should take keyboard focus (New chat, opening a chat).
    public private(set) var composerFocusRequest = 0
    public func newChat() { selectedID = nil; workspaceError = nil; composerFocusRequest += 1 }
    /// Puts the cursor in the message box (the / shortcut).
    public func focusComposer() { composerFocusRequest += 1 }

    /// Starts a new chat with `text`, as Fo web does for suggestion cards and "Try it".
    public func startChat(_ text: String, suggestionID: String? = nil) {
        newChat()
        drafts[workspaceDraft] = Draft(text: text, files: drafts[workspaceDraft]?.files ?? [], suggestionID: suggestionID)
        send()
    }

    public func select(_ id: String) {
        selectedID = id
        Task { await loadRoom(id) }
    }

    public func loadRoom(_ id: String, refresh: Bool = false) async {
        guard rooms[id]?.loading != true, rooms[id]?.phase.isRunning != true,
              refresh || rooms[id]?.loaded != true else { return }
        rooms[id, default: Room()].loading = true
        rooms[id, default: Room()].error = nil
        defer { rooms[id, default: Room()].loading = false }
        do {
            let page = try await service.messages(in: id, before: nil)
            // Never overwrite a pending optimistic send with an earlier server snapshot.
            guard rooms[id]?.phase.isRunning != true else { return }
            rooms[id, default: Room()].messages = unique(page.messages, by: \.id)
            rooms[id, default: Room()].older = page.older
            if let info = page.room { rooms[id, default: Room()].info = info }
            rooms[id, default: Room()].awaitingInput = unanswered(page.awaitingInput)
            rooms[id, default: Room()].loaded = true
            rooms[id, default: Room()].phase = .idle
            if page.runActive, pending[id] == nil {
                // Fo is mid-reply (from another device, or before this app restarted): follow it, like web.
                rooms[id, default: Room()].phase = .waiting
                ensureWatchdog(id)
                let follower = Task { await follow(id) }
                pending[id] = follower
                Task { _ = await follower.result; if pending[id] == follower { pending[id] = nil } }
            }
        } catch {
            rooms[id, default: Room()].error = "Couldn’t load this conversation."
        }
    }

    public func loadOlder() async {
        guard let id = selectedID, let cursor = rooms[id]?.older, rooms[id]?.loading != true else { return }
        rooms[id, default: Room()].loading = true
        rooms[id, default: Room()].error = nil
        defer { rooms[id, default: Room()].loading = false }
        do {
            let page = try await service.messages(in: id, before: cursor)
            let existing = rooms[id, default: Room()].messages
            let known = Set(existing.map(\.id))
            let incoming = unique(page.messages.filter { !known.contains($0.id) }, by: \.id)
            rooms[id, default: Room()].messages = incoming + existing
            rooms[id, default: Room()].older = page.older == cursor ? nil : page.older
            if !incoming.isEmpty { rooms[id, default: Room()].prependRevision += 1 }
        } catch {
            rooms[id, default: Room()].error = "Couldn’t load earlier messages."
        }
    }

    public func attach(_ files: [URL], to destination: String? = nil) {
        guard allowsAttachments else { return }
        let key = destination ?? draftDestination
        guard key == workspaceDraft || conversations.contains(where: { $0.id == key }) else { return }
        var value = drafts[key, default: .empty]
        value.files = unique(value.files + files.filter(\.isFileURL), by: \.self)
        drafts[key] = value
    }

    public func removeAttachment(_ url: URL) {
        var value = draft
        value.files.removeAll { $0 == url }
        draft = value
    }

    public func send() {
        guard canSend else { return }
        // Fo web: while Fo waits for a typed answer, the composer's message is that answer.
        if selectedID != nil, room.awaitingInput.map({ !$0.isCode }) == true {
            let answer = draft.text
            draft = .empty
            answerInput(answer)
            return
        }
        let submitted = draft
        if let id = selectedID {
            draft = .empty
            start(submitted, in: id, steering: rooms[id]?.phase.isRunning == true)
        } else {
            workspaceError = nil
            creating = true
            Task {
                defer { creating = false }
                do {
                    let chat = try await service.createConversation()
                    let currentDraft = drafts[workspaceDraft, default: .empty]
                    if currentDraft == submitted { drafts[workspaceDraft] = .empty }
                    conversations.insert(chat, at: 0)
                    rooms[chat.id] = Room(loaded: true)
                    if selectedID == nil { selectedID = chat.id }
                    start(submitted, in: chat.id)
                } catch {
                    workspaceError = "Couldn’t start the chat. Your draft is still here."
                }
            }
        }
    }

    public func stop() async {
        guard let id = selectedID, let phase = rooms[id]?.phase,
              phase == .waiting || phase == .responding else { return }
        rooms[id, default: Room()].phase = .stopping
        do {
            try await service.stop(in: id)
            pending[id]?.cancel()
            pending[id] = nil
            flush(id: id)
            rooms[id, default: Room()].phase = .idle
        } catch {
            if rooms[id]?.phase == .stopping {
                rooms[id, default: Room()].phase = pending[id] == nil ? .idle : phase
                actionError = "Couldn’t stop Fo. Check whether the reply is still running."
            }
        }
    }

    /// Answers Fo's open question (a code or a short reply). Like Fo web, the answer goes out as an ordinary
    /// message while Fo's tool waits; Wajo passes it to the tool. A code shows as a "Code entered" chip, not the code.
    public func answerInput(_ text: String) {
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = selectedID, let request = rooms[id]?.awaitingInput, !answer.isEmpty else { return }
        let declined = answer == InputRequest.declineText
        let chip: ChatMessage
        if request.isCode || declined {
            chip = ChatMessage(role: .assistant, text: "", delivery: .sending,
                               card: .notice(.init(kind: declined ? .noCode : .codeEntered,
                                                   text: declined ? "No code" : "Code entered")))
        } else {
            chip = ChatMessage(role: .user, text: answer, delivery: .sending)
        }
        answeredInputs.insert(request.toolCallID)
        rooms[id, default: Room()].awaitingInput = nil
        rooms[id, default: Room()].messages.append(chip)
        rooms[id, default: Room()].sendRevision += 1
        // Fo carries on in the run that asked; keep its stream (if this Mac has one) and show progress meanwhile.
        if rooms[id]?.phase.isRunning != true { rooms[id, default: Room()].phase = .waiting }
        rooms[id, default: Room()].activity = nil
        Task {
            do {
                try await service.answer(answer, in: id)
                changeDelivery(chip.id, in: id, to: .confirmed)
            } catch {
                if case ChatFailure.notSubmitted = error {
                    // It didn't reach Fo: bring the card back.
                    answeredInputs.remove(request.toolCallID)
                    rooms[id, default: Room()].messages.removeAll { $0.id == chip.id }
                    rooms[id, default: Room()].awaitingInput = request
                    if pending[id] == nil { rooms[id, default: Room()].phase = .idle }
                    actionError = "Couldn’t send that to Fo. Try again."
                    return
                }
                changeDelivery(chip.id, in: id, to: .confirmed)
            }
            // With no live stream here (the question came while this Mac wasn't watching), follow along by reading history.
            if pending[id] == nil { await followAfterAnswer(id) }
        }
    }

    /// Re-reads history until Fo has replied (or asks something else), for answers given without a live stream.
    private func followAfterAnswer(_ id: String) async {
        let before = rooms[id]?.messages.filter { $0.role == .assistant && !$0.text.isEmpty }.count ?? 0
        for _ in 0..<90 {
            try? await Task.sleep(for: .seconds(2))
            guard pending[id] == nil, let page = try? await service.messages(in: id, before: nil) else { continue }
            let replies = page.messages.filter { $0.role == .assistant && !$0.text.isEmpty }.count
            let next = page.awaitingInput.flatMap { answeredInputs.contains($0.toolCallID) ? nil : $0 }
            if replies > before || next != nil {
                rooms[id, default: Room()].messages = unique(page.messages, by: \.id)
                rooms[id, default: Room()].older = page.older
                if let info = page.room { rooms[id, default: Room()].info = info }
                rooms[id, default: Room()].awaitingInput = next
                rooms[id, default: Room()].phase = .idle
                if replies > before, let text = page.messages.last(where: { $0.role == .assistant && !$0.text.isEmpty })?.text {
                    onReplyFinished?(id, text)
                }
                await refreshList()
                return
            }
        }
        if pending[id] == nil, rooms[id]?.phase == .waiting { rooms[id, default: Room()].phase = .idle }
    }

    /// Fo web's ✕ on the code card.
    public func declineInput() { answerInput(InputRequest.declineText) }

    /// Re-reads the open chat (for example when Fo asks for input from another device).
    public func refreshRoom() async {
        guard let id = selectedID, rooms[id]?.phase.isRunning != true else { return }
        await loadRoom(id, refresh: true)
    }

    public func edit(_ edit: ConversationEdit, id: String) async {
        actionError = nil
        do {
            try await service.edit(edit, in: id)
            guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
            switch edit {
            case .rename(let title): conversations[index].title = title; conversations[index].untitled = false
            case .pin(let value): conversations[index].pinned = value
            case .archive(let value): conversations[index].archived = value
            case .delete:
                pending[id]?.cancel()
                pending[id] = nil
                flushers[id]?.cancel()
                flushers[id] = nil
                chunks[id] = nil
                conversations.remove(at: index)
                drafts[id] = nil
                rooms[id] = nil
                if selectedID == id { newChat() }
            }
        } catch {
            actionError = "Couldn’t update the conversation."
        }
    }

    public func dismissActionError() { actionError = nil }

    public func startVoiceCall() async throws -> VoiceRoom { try await service.startVoiceCall() }

    /// After a voice conversation, show it the way the web does: as a chat in history.
    public func openAfterVoice(_ sessionID: String) async {
        await refreshList()
        if conversations.contains(where: { $0.id == sessionID }) {
            select(sessionID)
            await loadRoom(sessionID, refresh: true)
        }
    }

    public func artifactURL(_ artifactID: String, audio: Bool) async throws -> URL {
        try await service.artifactURL(artifactID, audio: audio)
    }

    /// Re-reads a conversation after a run so cards (calls, files) appear. Skips if a new run started.
    private func reconcile(_ id: String) async {
        guard rooms[id]?.phase.isRunning != true, rooms[id]?.loading != true,
              let page = try? await service.messages(in: id, before: nil),
              rooms[id]?.phase.isRunning != true else { return }
        let current = rooms[id, default: Room()].messages
        // Keep optimistic rows when the server snapshot looks older than what's on screen.
        guard page.messages.filter({ $0.card == nil }).count >= current.filter({ $0.card == nil }).count else { return }
        if page.messages != current { rooms[id, default: Room()].messages = page.messages }
        rooms[id, default: Room()].older = page.older
        if let info = page.room { rooms[id, default: Room()].info = info }
        rooms[id, default: Room()].awaitingInput = unanswered(page.awaitingInput)
    }

    /// `steering`: Fo is already replying here. Wajo either adds the message to that reply (this request gets
    /// `steered` and the reply's stream carries on), or stops that reply and starts a new one for it.
    private func start(_ draft: Draft, in id: String, steering: Bool = false) {
        let outgoing = ChatMessage(role: .user, text: draft.text, filenames: draft.files.map(\.lastPathComponent),
                                   delivery: .sending)
        rooms[id, default: Room()].messages.append(outgoing)
        rooms[id, default: Room()].loaded = true
        if !steering { rooms[id, default: Room()].phase = .sending }
        rooms[id, default: Room()].sendRevision += 1
        ensureWatchdog(id)

        let task = Task {
            var replyID = UUID().uuidString
            var accepted = false
            var finished = false
            var superseded = false
            var ownsRun = !steering
            do {
                for try await event in service.send(draft, to: id) {
                    try Task.checkCancellation()
                    if event == .steered {
                        changeDelivery(outgoing.id, in: id, to: .confirmed)
                        if ownsRun { superseded = true }
                        break
                    }
                    if steering, !ownsRun {
                        // Fo's earlier reply had already ended, so this request carries a new one.
                        ownsRun = true
                        if pending[id] == nil {
                            pending[id] = steerTasks[outgoing.id]
                            if rooms[id]?.phase.isRunning != true { rooms[id, default: Room()].phase = .waiting }
                        }
                    }
                    if event == .accepted {
                        accepted = true
                        changeDelivery(outgoing.id, in: id, to: .confirmed)
                        if rooms[id]?.phase == .sending { rooms[id, default: Room()].phase = .waiting }
                        continue
                    }
                    apply(event, in: id, replyID: &replyID)
                    if event == .finished { finished = true }
                }
                if steering, !ownsRun {
                    // Added to the reply in progress. If nothing here is following that reply any more, follow it.
                    if pending[id] == nil, rooms[id]?.phase.isRunning == true {
                        pending[id] = steerTasks[outgoing.id]
                        await follow(id)
                        if pending[id] == steerTasks[outgoing.id] { pending[id] = nil }
                    }
                    return
                }
                if superseded {
                    // A message sent meanwhile stopped this reply and Wajo started a new one; follow that one.
                    flush(id: id)
                    await follow(id)
                    if pending[id] == sendTask(for: id, steering: steering, outgoing: outgoing.id) { pending[id] = nil }
                    return
                }
                guard finished else { throw ChatFailure.connectionLost }
                completeRun(id, replyID: replyID)
            } catch {
                if Task.isCancelled { return }
                flush(id: id)
                if steering, !ownsRun {
                    // Fo's reply in progress is untouched; only this message failed.
                    if case ChatFailure.notSubmitted = error, !accepted {
                        if drafts[id, default: .empty] == .empty { drafts[id] = draft }
                        rooms[id, default: Room()].messages.removeAll { $0.id == outgoing.id }
                    } else if !accepted {
                        changeDelivery(outgoing.id, in: id, to: .unconfirmed)
                    }
                    actionError = (error as? ChatFailure)?.errorDescription ?? ChatFailure.connectionLost.errorDescription!
                    return
                }
                if case ChatFailure.notSubmitted = error, !accepted {
                    // Restore only when doing so won't overwrite a newer draft.
                    if drafts[id, default: .empty] == .empty { drafts[id] = draft }
                    rooms[id, default: Room()].messages.removeAll { $0.id == outgoing.id }
                } else if !accepted {
                    changeDelivery(outgoing.id, in: id, to: .unconfirmed)
                }
                let message = (error as? ChatFailure)?.errorDescription ?? ChatFailure.connectionLost.errorDescription!
                rooms[id, default: Room()].activity = nil
                rooms[id, default: Room()].phase = .failed(message)
            }
            if pending[id] == sendTask(for: id, steering: steering, outgoing: outgoing.id) { pending[id] = nil }
        }
        if steering {
            steerTasks[outgoing.id] = task
            Task { _ = await task.result; steerTasks[outgoing.id] = nil }
        } else {
            pending[id] = task
        }
    }

    /// The task started for a send: the room's own run, or a message sent while Fo was replying.
    private func sendTask(for id: String, steering: Bool, outgoing: String) -> Task<Void, Never>? {
        steering ? steerTasks[outgoing] : pending[id]
    }

    /// One frame of Fo's reply, written into the bubble `replyID`.
    private func apply(_ event: RunEvent, in id: String, replyID: inout String) {
        switch event {
        case .accepted, .steered:
            break
        case .activity(let line):
            if messageIndex(replyID, in: id).map({ rooms[id]?.messages[$0].text.isEmpty == true }) ?? true {
                rooms[id, default: Room()].activity = line
            }
        case .reset:
            flushers[id]?.cancel()
            flushers[id] = nil
            chunks[id] = nil
            if let index = messageIndex(replyID, in: id) { rooms[id, default: Room()].messages[index].text = "" }
        case .delta(let text):
            rooms[id, default: Room()].activity = nil
            replyID = replyAfterAnswers(id: id, replyID: replyID)
            ensureReply(id: id, replyID: replyID)
            if rooms[id]?.phase != .stopping { rooms[id, default: Room()].phase = .responding }
            chunks[id, default: ""] += text
            if flushers[id] == nil {
                flushers[id] = Task {
                    do { try await Task.sleep(for: .milliseconds(48)) } catch { return }
                    flush(id: id)
                }
            }
        case .final(let text):
            rooms[id, default: Room()].activity = nil
            replyID = replyAfterAnswers(id: id, replyID: replyID)
            ensureReply(id: id, replyID: replyID)
            flush(id: id)
            if let index = messageIndex(replyID, in: id) {
                rooms[id, default: Room()].messages[index].text = text
            }
            if rooms[id]?.phase != .stopping { rooms[id, default: Room()].phase = .responding }
        case .inputRequested(let request):
            guard !answeredInputs.contains(request.toolCallID) else { break }
            flush(id: id)
            rooms[id, default: Room()].activity = nil
            rooms[id, default: Room()].awaitingInput = request
        case .inputSettled(let toolCallID):
            if rooms[id]?.awaitingInput?.toolCallID == toolCallID { rooms[id, default: Room()].awaitingInput = nil }
        case .finished:
            flush(id: id)
        }
    }

    /// Fo's reply ended normally.
    private func completeRun(_ id: String, replyID: String) {
        rooms[id, default: Room()].activity = nil
        let stopped = rooms[id]?.phase == .stopping
        if !stopped { rooms[id, default: Room()].phase = .idle }
        let replyText = messageIndex(replyID, in: id).flatMap { rooms[id]?.messages[$0].text } ?? ""
        // New chats are named on the server after the first reply; cards arrive with the stored history.
        Task {
            await reconcile(id)
            await refreshList()
            if !stopped { onReplyFinished?(id, replyText) }
            try? await Task.sleep(for: .seconds(5))
            await refreshList()
        }
    }

    /// Follows a run this Mac didn't start, or lost track of: Wajo's watch stream while the run is going, then
    /// the stored history. Fo web does the same after a steer.
    private func follow(_ id: String) async {
        var replyID = UUID().uuidString
        for _ in 0..<3 {
            guard !Task.isCancelled else { return }
            guard let page = try? await service.messages(in: id, before: nil) else {
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            guard page.runActive else { await settle(id, with: page); return }
            do {
                for try await event in service.watch(in: id) {
                    try Task.checkCancellation()
                    apply(event, in: id, replyID: &replyID)
                    if event == .finished || event == .steered { break }
                }
            } catch {
                if Task.isCancelled { return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        if let page = try? await service.messages(in: id, before: nil), !Task.isCancelled { await settle(id, with: page) }
    }

    /// Shows the stored history as the end of the reply in progress (the chat as it would look reopened).
    private func settle(_ id: String, with page: MessagePage) async {
        flush(id: id)
        let before = rooms[id]?.messages.last(where: { $0.role == .assistant && !$0.text.isEmpty })?.text
        rooms[id, default: Room()].messages = unique(page.messages, by: \.id)
        rooms[id, default: Room()].older = page.older
        if let info = page.room { rooms[id, default: Room()].info = info }
        rooms[id, default: Room()].awaitingInput = unanswered(page.awaitingInput)
        rooms[id, default: Room()].activity = nil
        if rooms[id]?.phase.isRunning == true { rooms[id, default: Room()].phase = .idle }
        if let text = page.messages.last(where: { $0.role == .assistant && !$0.text.isEmpty })?.text, text != before {
            onReplyFinished?(id, text)
        }
        await refreshList()
    }

    /// While a reply shows as in progress, checks with Wajo every 15 seconds. If Wajo has finished but this Mac
    /// still shows Fo working (a lost stream, a reply that moved to another stream), the chat settles from
    /// history instead of waiting forever.
    private func ensureWatchdog(_ id: String) {
        guard watchdogs[id] == nil else { return }
        watchdogs[id] = Task {
            defer { watchdogs[id] = nil }
            var quiet = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let phase = rooms[id]?.phase, phase.isRunning else { return }
                guard phase != .sending, phase != .stopping,
                      let page = try? await service.messages(in: id, before: nil) else { continue }
                if page.runActive { quiet = 0; continue }
                quiet += 1
                // Twice in a row, so a reply that's just finishing on its own stream isn't cut short.
                guard quiet >= 2, rooms[id]?.phase.isRunning == true else { continue }
                pending[id]?.cancel()
                pending[id] = nil
                await settle(id, with: page)
                return
            }
        }
    }

    /// After you answer Fo's question mid-run, its next words start a new bubble below your answer.
    private func replyAfterAnswers(id: String, replyID: String) -> String {
        guard let messages = rooms[id]?.messages, let index = messages.firstIndex(where: { $0.id == replyID }),
              messages[(index + 1)...].contains(where: { $0.card != nil || $0.role == .user }) else { return replyID }
        flush(id: id)
        return UUID().uuidString
    }

    private func unanswered(_ request: InputRequest?) -> InputRequest? {
        request.flatMap { answeredInputs.contains($0.toolCallID) ? nil : $0 }
    }

    private func ensureReply(id: String, replyID: String) {
        if messageIndex(replyID, in: id) == nil {
            rooms[id, default: Room()].messages.append(ChatMessage(id: replyID, role: .assistant, text: ""))
        }
    }

    private func flush(id: String) {
        flushers[id]?.cancel()
        flushers[id] = nil
        guard let text = chunks.removeValue(forKey: id),
              let index = rooms[id]?.messages.lastIndex(where: { $0.role == .assistant && $0.card == nil }) else { return }
        rooms[id, default: Room()].messages[index].text += text
    }

    private func messageIndex(_ message: String, in id: String) -> Int? {
        rooms[id]?.messages.firstIndex { $0.id == message }
    }

    private func changeDelivery(_ message: String, in id: String, to delivery: ChatMessage.Delivery) {
        if let index = messageIndex(message, in: id) {
            rooms[id, default: Room()].messages[index].delivery = delivery
        }
    }
}

private func unique<T, ID: Hashable>(_ values: [T], by keyPath: KeyPath<T, ID>) -> [T] {
    var seen = Set<ID>()
    return values.filter { seen.insert($0[keyPath: keyPath]).inserted }
}
