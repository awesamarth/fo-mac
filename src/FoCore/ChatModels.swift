import Foundation

public struct Conversation: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var pinned: Bool
    public var archived: Bool
    /// The server hasn't named this chat yet; Fo web shows the placeholder title muted.
    public var untitled: Bool
    /// Where the conversation happens, as Fo web names it: chat, email, voice, sms, imessage, whatsapp, …
    public var channel: String

    public init(id: String, title: String, pinned: Bool = false, archived: Bool = false, untitled: Bool = false,
                channel: String = "chat") {
        self.id = id
        self.title = title
        self.pinned = pinned
        self.archived = archived
        self.untitled = untitled
        self.channel = channel
    }

    /// Fo web's channel name for a session's `channel` (`SESSION_CHANNEL_EMAIL` → `email`, web/unspecified → `chat`).
    public static func channelName(_ raw: String?) -> String {
        let name = (raw ?? "").trimmingCharacters(in: .whitespaces).lowercased().replacing(/^session_channel_/, with: "")
        if name.isEmpty || name == "web" || name == "unspecified" { return "chat" }
        return name == "mail" ? "email" : name
    }
}

public struct ChatMessage: Identifiable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }
    public let id: String
    public let role: Role
    public var text: String
    public var filenames: [String]
    public var delivery: Delivery
    /// Rich content Fo produced, such as a call recording or a generated file.
    public var card: Card?
    /// Set when Fo's reply went out on another surface (for example SMS or email). On your side, `email` marks
    /// an email someone sent to Fo's address.
    public var channel: String?
    /// An email's older, quoted part, hidden behind "Show quoted text" like Fo web.
    public var quoted: String?

    public enum Delivery: Equatable, Sendable { case confirmed, sending, notSent, unconfirmed }

    public enum Card: Equatable, Sendable {
        case call(CallRecord)
        case file(FileArtifact)
        /// A page Fo published (Fo web's document card), opened at wajo.ai/d/<id>.
        case page(PageArtifact)
        /// A small status chip in the transcript, like Fo web's "x.com login saved" or "Code entered".
        case notice(Notice)
        /// Fo web's centred pill for something that started a run, like "Scheduled reminder fired".
        case event(String)
        /// Fo web's scheduled-work card under Fo's reply: a date tile, the title and when it runs.
        case schedule(ScheduledWork)
    }

    public struct ScheduledWork: Equatable, Sendable {
        public enum Status: String, Equatable, Sendable { case scheduled, recurring, alreadyScheduled = "already_scheduled" }
        public let title: String
        public let status: Status
        public let runAt: Date?
        public let cron: String?
        public let timeZone: String?
        public init(title: String, status: Status, runAt: Date?, cron: String?, timeZone: String?) {
            self.title = title; self.status = status; self.runAt = runAt; self.cron = cron; self.timeZone = timeZone
        }
    }

    public struct Notice: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case login, codeEntered, noCode }
        public let kind: Kind
        public let text: String
        public init(kind: Kind, text: String) { self.kind = kind; self.text = text }
    }

    public init(id: String = UUID().uuidString, role: Role, text: String, filenames: [String] = [],
                delivery: Delivery = .confirmed, card: Card? = nil, channel: String? = nil, quoted: String? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.filenames = filenames
        self.delivery = delivery
        self.card = card
        self.channel = channel
        self.quoted = quoted
    }
}

public struct CallRecord: Equatable, Sendable {
    public struct Turn: Equatable, Sendable {
        public let fromFo: Bool
        public let text: String
        public init(fromFo: Bool, text: String) { self.fromFo = fromFo; self.text = text }
    }
    public let artifactID: String
    public let name: String?
    public let phone: String?
    public let startedAt: Date?
    public let duration: Int
    public let completed: Bool
    public let turns: [Turn]
    public let hasAudio: Bool

    public init(artifactID: String, name: String?, phone: String?, startedAt: Date?, duration: Int,
                completed: Bool, turns: [Turn], hasAudio: Bool) {
        self.artifactID = artifactID; self.name = name; self.phone = phone; self.startedAt = startedAt
        self.duration = duration; self.completed = completed; self.turns = turns; self.hasAudio = hasAudio
    }
}

public struct PageArtifact: Equatable, Sendable {
    public let artifactID: String
    public let title: String
    public let lead: String?
    /// The cover image's own artifact, for the thumbnail.
    public let coverArtifactID: String?
    public let expiresAt: Date?

    public init(artifactID: String, title: String, lead: String?, coverArtifactID: String?, expiresAt: Date?) {
        self.artifactID = artifactID; self.title = title; self.lead = lead
        self.coverArtifactID = coverArtifactID; self.expiresAt = expiresAt
    }

    /// Fo web's "Open" link.
    public var url: URL { URL(string: "https://wajo.ai/d/\(artifactID)")! }
    public var expired: Bool { expiresAt.map { $0 <= Date() } ?? false }
}

public struct FileArtifact: Equatable, Sendable {
    public let artifactID: String
    public let filename: String
    public let contentType: String?
    public let byteSize: Int?

    public init(artifactID: String, filename: String, contentType: String?, byteSize: Int?) {
        self.artifactID = artifactID; self.filename = filename; self.contentType = contentType; self.byteSize = byteSize
    }

    private var mime: String { contentType?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? "" }
    /// Fo web shows these inline (SVG stays a file card).
    public var isImage: Bool { mime.hasPrefix("image/") && !mime.contains("svg") }
    public var isAudio: Bool { mime.hasPrefix("audio/") }
    public var isVideo: Bool { mime.hasPrefix("video/") }

    private static let officeLabels = [
        "vnd.openxmlformats-officedocument.wordprocessingml.document": "DOCX",
        "vnd.openxmlformats-officedocument.spreadsheetml.sheet": "XLSX",
        "vnd.openxmlformats-officedocument.presentationml.presentation": "PPTX",
    ]

    /// Fo web's label: the MIME subtype in capitals, e.g. "PLAIN" for text/plain, "DOCX" for Word.
    public var kindLabel: String {
        let subtype = contentType?.split(separator: "/").last.map(String.init)?.split(separator: ";").first.map(String.init)
        if let subtype, let office = Self.officeLabels[subtype] { return office }
        if let subtype, !subtype.isEmpty { return subtype.uppercased() }
        let ext = (filename as NSString).pathExtension
        return ext.isEmpty ? "FILE" : ext.uppercased()
    }
}

public struct Draft: Equatable, Codable, Sendable {
    public var text = ""
    public var files: [URL] = []
    /// Set when the message comes from a home suggestion card.
    public var suggestionID: String?

    public static let empty = Draft()
    public var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty }
    public init(text: String = "", files: [URL] = [], suggestionID: String? = nil) {
        self.text = text; self.files = files; self.suggestionID = suggestionID
    }
}

public struct ConversationPage: Equatable, Sendable {
    public var chats: [Conversation]
    public var next: String?
    public init(chats: [Conversation], next: String? = nil) { self.chats = chats; self.next = next }
}

public struct MessagePage: Equatable, Sendable {
    public var messages: [ChatMessage]
    public var older: String?
    /// Fo is waiting on an answer from you (its `wait_for_user_input` tool is still open).
    public var awaitingInput: InputRequest?
    /// Wajo says a run is still going in this chat (here, on another device, or one that took over after a steer).
    public var runActive: Bool
    /// What kind of room this is (an email thread, a private chat about one), when Wajo says.
    public var room: RoomInfo?
    public init(messages: [ChatMessage], older: String? = nil, awaitingInput: InputRequest? = nil, runActive: Bool = false,
                room: RoomInfo? = nil) {
        self.messages = messages; self.older = older; self.awaitingInput = awaitingInput; self.runActive = runActive
        self.room = room
    }
}

/// Fo web's room labels. An email thread others are on has `sharedLabel` (you ask Fo privately there); a private
/// chat about such a thread has `parentLabel` and the thread's id.
public struct RoomInfo: Equatable, Sendable {
    public var sharedLabel: String?
    public var parentLabel: String?
    public var parentID: String?
    public init(sharedLabel: String? = nil, parentLabel: String? = nil, parentID: String? = nil) {
        self.sharedLabel = sharedLabel; self.parentLabel = parentLabel; self.parentID = parentID
    }
}

/// Fo web's awaiting-input card: Fo's `wait_for_user_input` tool asks you for a one-time code or a short answer.
/// The answer is sent as an ordinary message while the tool waits; Wajo hands it to the waiting tool.
public struct InputRequest: Equatable, Sendable {
    public let toolCallID: String
    public let question: String
    public let hint: String?
    public let isCode: Bool
    public let codeLength: Int
    /// Web's reply to the card's ✕ button.
    public static let declineText = "I don't have the code."

    public init(toolCallID: String, question: String, hint: String?, isCode: Bool, codeLength: Int) {
        self.toolCallID = toolCallID; self.question = question; self.hint = hint
        self.isCode = isCode; self.codeLength = codeLength
    }

    /// Reads the tool's arguments (an object, or JSON text). Nil when Fo collects the answer itself (from email).
    public init?(toolCallID: String, arguments: JSONValue?) {
        var args = arguments
        if let text = arguments?.string, let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) {
            args = decoded
        }
        if args?["answer_source"]?.string == "agent_email" { return nil }
        let length = args?["code_length"]?.int ?? 6
        self.init(toolCallID: toolCallID, question: args?["question"]?.string ?? "",
                  hint: args?["hint"]?.nonEmpty, isCode: args?["input_kind"]?.string == "otp",
                  codeLength: (4...12).contains(length) ? length : 6)
    }
}

public enum RunEvent: Equatable, Sendable {
    case accepted
    /// A short user-facing progress line (Fo's "agentActivity"), shown while Fo works.
    case activity(String)
    /// Fo restarted its answer; discard partial text.
    case reset
    case delta(String)
    case final(String)
    /// Fo is waiting for your answer (a code or a short reply).
    case inputRequested(InputRequest)
    /// The wait ended (answered here or elsewhere, timed out, or cancelled); the tool call ID.
    case inputSettled(String)
    /// This message joined Fo's reply in progress (a mid-run "steer"); that reply continues on its own stream.
    case steered
    case finished
}

public enum ChatFailure: LocalizedError, Equatable, Sendable {
    case notSubmitted(String)
    case connectionLost
    case signInRequired
    case invalidResponse
    case runFailed

    public var errorDescription: String? {
        switch self {
        case .notSubmitted(let reason): reason
        case .connectionLost: "Couldn’t confirm the reply. Check the conversation before sending again."
        case .signInRequired: "Please sign in again."
        case .invalidResponse: "Fo returned an unreadable response."
        case .runFailed: "Fo couldn’t finish the reply. Check the conversation before sending again."
        }
    }
}

/// What the sidebar footer shows: who's signed in and on which plan.
public struct AccountSummary: Equatable, Sendable {
    public let name: String
    public let pictureURL: URL?
    public let plan: String?
    public init(name: String, pictureURL: URL?, plan: String?) { self.name = name; self.pictureURL = pictureURL; self.plan = plan }
}

/// Credentials for one live voice conversation with Fo (a LiveKit room issued by Wajo).
public struct VoiceRoom: Sendable, Equatable {
    public let sessionID: String
    public let serverURL: URL
    public let token: String
    public init(sessionID: String, serverURL: URL, token: String) {
        self.sessionID = sessionID; self.serverURL = serverURL; self.token = token
    }
}

public enum VoiceFailure: LocalizedError, Equatable, Sendable {
    case unavailable, busy, signInRequired, network

    public var errorDescription: String? {
        switch self {
        case .unavailable: "Voice conversations aren’t available for this account right now."
        case .busy: "Fo’s voice is busy. Try again in a moment."
        case .signInRequired: "Please sign in again."
        case .network: "Couldn’t start the voice conversation. Check your connection and try again."
        }
    }
}

public enum ConversationEdit: Sendable {
    case rename(String), pin(Bool), archive(Bool), delete
}

public protocol ChatService: Sendable {
    var allowsAttachments: Bool { get }
    func conversations(after: String?) async throws -> ConversationPage
    func archivedConversations() async throws -> [Conversation]
    /// A short-lived download link. `audio` requests an MP3 rendition of a call recording.
    func artifactURL(_ artifactID: String, audio: Bool) async throws -> URL
    func startVoiceCall() async throws -> VoiceRoom
    func account() async throws -> AccountSummary?
    func messages(in id: String, before: String?) async throws -> MessagePage
    func createConversation() async throws -> Conversation
    func send(_ draft: Draft, to id: String) -> AsyncThrowingStream<RunEvent, Error>
    func stop(in id: String) async throws
    func edit(_ edit: ConversationEdit, in id: String) async throws
    /// Hands an answer to Fo's waiting `wait_for_user_input` tool. Wajo replies at once; Fo's reply continues
    /// on the waiting run, not on this request.
    func answer(_ text: String, in id: String) async throws
    /// Follows the run going on in a chat from now on (Wajo's watch stream). Only open it while a run is active:
    /// with nothing running it stays silent.
    func watch(in id: String) -> AsyncThrowingStream<RunEvent, Error>
}

public extension ChatService {
    func watch(in id: String) -> AsyncThrowingStream<RunEvent, Error> { AsyncThrowingStream { $0.finish() } }

    func answer(_ text: String, in id: String) async throws {
        for try await event in send(Draft(text: text), to: id) where event == .finished { return }
    }
}

public extension ChatService {
    var allowsAttachments: Bool { true }
    func archivedConversations() async throws -> [Conversation] { [] }
    func artifactURL(_ artifactID: String, audio: Bool) async throws -> URL { throw ChatFailure.invalidResponse }
    func startVoiceCall() async throws -> VoiceRoom { throw VoiceFailure.unavailable }
    func account() async throws -> AccountSummary? { nil }
}

/// Pure geometry shared by the chat view and regression tests.
public struct TranscriptViewport: Equatable, Sendable {
    public var offset: Double
    public var contentHeight: Double
    public var viewHeight: Double

    public init(offset: Double, contentHeight: Double, viewHeight: Double) {
        self.offset = offset; self.contentHeight = contentHeight; self.viewHeight = viewHeight
    }

    public var isNearLatest: Bool { max(0, contentHeight - viewHeight - offset) <= 72 }

    public func offsetAfterPrepending(newContentHeight: Double) -> Double {
        max(0, offset + newContentHeight - contentHeight)
    }
}
