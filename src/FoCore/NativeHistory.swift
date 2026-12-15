import Foundation

/// Loosely typed JSON for payloads whose inner shape varies by tool.
public enum JSONValue: Decodable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let v = try? value.decode(Bool.self) { self = .bool(v) }
        else if let v = try? value.decode(Double.self) { self = .number(v) }
        else if let v = try? value.decode(String.self) { self = .string(v) }
        else if let v = try? value.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try value.decode([String: JSONValue].self)) }
    }

    public subscript(key: String) -> JSONValue? { if case .object(let o) = self { o[key] } else { nil } }
    public var string: String? {
        switch self {
        case .string(let s): s
        case .number(let n): n.rounded() == n ? String(Int64(n)) : String(n)
        default: nil
        }
    }
    public var number: Double? {
        switch self {
        case .number(let n): n
        case .string(let s): Double(s)
        default: nil
        }
    }
    public var bool: Bool? { if case .bool(let b) = self { b } else { nil } }
    public var array: [JSONValue] { if case .array(let a) = self { a } else { [] } }
    public var nonEmpty: String? { string.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
}

/// Builds the visible transcript from ListSessionEvents plus the session's artifacts, following Fo web/Android:
/// user and assistant text; replies Fo sent on other surfaces; and cards for call recordings and generated files.
/// Tool chatter, tool results, progress reports and system events stay hidden.
enum NativeHistory {
    struct Events: Decodable {
        struct Event: Decodable {
            struct Call: Decodable { let id: String?; let name: String?; let arguments: JSONValue?; let displayMeta: JSONValue? }
            struct Response: Decodable { let id: String?; let name: String?; let response: JSONValue?; let isError: Bool? }
            struct File: Decodable { let filename: String? }
            let id: String?
            let author: String?
            let text: String?
            let createdAt: String?
            let runId: String?
            let error: String?
            let fileRefs: [File]?
            let toolCalls: [Call]?
            let toolResponses: [Response]?
        }
        let events: [Event]?
        let latestRunStatus: String?
    }

    struct Artifacts: Decodable {
        struct Artifact: Decodable {
            let id: String?
            let kind: String?
            let hidden: Bool?
            let createdAt: JSONValue?
            let payload: JSONValue?
        }
        let artifacts: [Artifact]?
        let artifactRunIds: [String: String]?
    }

    /// User-role events the system injects for Fo (as Fo's apps hide them); they're context for Fo, not your messages.
    private static let injectedPrefixes = [
        "[Scheduled action firing now]", "[Recurring scheduled run]", "[CONNECTED: ", "[ESCALATION ",
        "The outbound phone call you placed", "[MESSAGE FROM ANOTHER FO]",
        "Directive from the user's private sidebar about this thread:",
        "Firsthand report from this agent's own linked call session:",
        "(system) I have provided the credential or OAuth grant for connector ",
        "(system) I have connected OAuth for connector ", "(system) I've saved my login for ",
        "(system) I've connected my payment card",
    ]

    /// Removes the note Wajo appends to a message that carried attachments.
    static func visibleUserText(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if injectedPrefixes.contains(where: { trimmed.hasPrefix($0) }) { return nil }
        return text.replacing(/\s*\[Attachments uploaded in this turn\.[\s\S]*?\]\s*$/, with: "")
    }

    /// Fo web's pill for a system event that started a run. Other system events stay hidden.
    static let eventLabels = [
        "scheduled_action": "Scheduled reminder fired", "heartbeat": "Heartbeat check-in",
        "goal_review": "Scheduled goal review", "travel_booking_update": "Travel update",
        "oauth-connected": "Account connected", "elevenlabs_postcall": "Phone call completed",
        "delivery_failed": "Email delivery failed", "sidebar_directive": "Instruction from a private chat",
        "sidebar_call_report": "Report from your agent's call", "peer_message": "Message from another Fo",
    ]

    /// An email that reached Fo's address, as Fo web shows it: the From/To/CC/Subject lines, then what the sender
    /// newly wrote; the older quoted part is kept apart. Wajo's notes for Fo (reply subject, thread anchors) drop.
    static func inboundEmail(_ raw: String) -> (text: String, quoted: String?)? {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var headers: [String] = []
        var index = 0
        while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
            let line = lines[index]
            if ["From:", "To:", "CC:", "Cc:", "Subject:"].contains(where: { line.hasPrefix($0) }) { headers.append(line) }
            index += 1
        }
        var rest = Array(lines[min(index, lines.count)...])
        func section(after marker: (String) -> Bool) -> [String]? {
            guard let start = rest.firstIndex(where: marker) else { return nil }
            return Array(rest[(start + 1)...])
        }
        let newly = section { $0.hasPrefix("What the sender newly wrote") }
        let body = section { $0 == "Body:" }
        var quoted: String?
        if var newly {
            if let end = newly.firstIndex(of: "Body:") { newly = Array(newly[..<end]) }
            let fresh = tidy(newly)
            if let body {
                let whole = tidy(body)
                if whole.hasPrefix(fresh) { quoted = String(whole.dropFirst(fresh.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            rest = newly
        } else if let body {
            rest = body
        }
        let text = tidy(rest)
        guard !headers.isEmpty || !text.isEmpty else { return nil }
        return ([headers.joined(separator: "\n"), text].filter { !$0.isEmpty }.joined(separator: "\n\n"),
                quoted?.isEmpty == false ? quoted : nil)
    }

    /// Blank-looking lines become blank, and long runs of them shrink to one gap.
    private static func tidy(_ lines: [String]) -> String {
        lines.map { $0.trimmingCharacters(in: .whitespaces).isEmpty ? "" : $0 }
            .joined(separator: "\n")
            .replacing(/\n{3,}/, with: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Fo web's card for a `schedule_action` result; nil when the result isn't one it shows.
    static func scheduledWork(_ result: JSONValue?) -> ChatMessage.ScheduledWork? {
        guard let result, let title = result["title"]?.nonEmpty?.trimmingCharacters(in: .whitespacesAndNewlines),
              let status = result["status"]?.string.flatMap(ChatMessage.ScheduledWork.Status.init(rawValue:)) else { return nil }
        let runText = result["run_at"]?.nonEmpty
        let runAt = runText.flatMap(parseDate)
        let cron = result["cron_expression"]?.nonEmpty
        if runText != nil, cron != nil { return nil }
        if runText != nil, runAt == nil { return nil }
        switch status {
        case .scheduled: guard runAt != nil else { return nil }
        case .recurring: guard cron != nil else { return nil }
        case .alreadyScheduled: break
        }
        return .init(title: title, status: status, runAt: runAt, cron: cron, timeZone: result["timezone"]?.nonEmpty)
    }

    /// Reply tools whose text is user-visible, and the argument that carries it.
    private static let replyTools = ["reply": "content", "reply_to_user": "message"]

    static func decode(events data: Data, artifacts artifactData: Data?) throws -> MessagePage {
        let history = try JSONDecoder().decode(Events.self, from: data)
        let artifacts = artifactData.flatMap { try? JSONDecoder().decode(Artifacts.self, from: $0) }

        struct Row { var time: Date; var order: Int; var run: String?; var message: ChatMessage }
        var rows: [Row] = []
        var lastTime = Date.distantPast
        var replyCalls: [String: String] = [:]      // tool call id → reply text
        var recipients: [String: String] = [:]      // place_call id → recipient name
        var callNames: [String: String] = [:]       // call_id → recipient name
        var waits: [String: InputRequest] = [:]     // wait_for_user_input id → request
        var waitLabels: [String: String] = [:]      // wait id → Fo's failed label
        var answered = Set<String>()
        var pendingWait: (request: InputRequest, time: Date, order: Int)?
        var schedules: [Row] = []
        var order = 0

        for event in history.events ?? [] {
            order += 1
            if let time = event.createdAt.flatMap(parseDate) { lastTime = time }
            let author = event.author ?? ""
            for call in event.toolCalls ?? [] {
                guard let id = call.id, let name = call.name else { continue }
                if let field = replyTools[name], let text = call.arguments?[field]?.nonEmpty { replyCalls[id] = text }
                if name == "place_call", let recipient = call.arguments?["recipient_name"]?.nonEmpty { recipients[id] = recipient }
                if name == "wait_for_user_input", let request = InputRequest(toolCallID: id, arguments: call.arguments) {
                    waits[id] = request
                    waitLabels[id] = call.displayMeta?["failedLabel"]?.nonEmpty
                    pendingWait = (request, lastTime, order)
                }
            }
            for response in event.toolResponses ?? [] {
                guard let id = response.id else { continue }
                if let request = waits[id] {
                    // Fo web: a code shows as a "Code entered" chip, never as the code itself; a typed answer as your message.
                    answered.insert(id)
                    if pendingWait?.request.toolCallID == id { pendingWait = nil }
                    let result = response.response
                    let status = result?["status"]?.string
                    let message: ChatMessage
                    if status == "answered", !request.isCode, let answer = result?["answer"]?.nonEmpty {
                        message = ChatMessage(id: "answer-\(id)", role: .user, text: answer)
                    } else if status == "answered" {
                        message = ChatMessage(id: "answer-\(id)", role: .assistant, text: "",
                                              card: .notice(.init(kind: .codeEntered, text: request.isCode ? "Code entered" : "Answered")))
                    } else {
                        message = ChatMessage(id: "answer-\(id)", role: .assistant, text: "",
                                              card: .notice(.init(kind: .noCode, text: waitLabels[id] ?? "No code")))
                    }
                    rows.append(Row(time: lastTime, order: order, run: event.runId, message: message))
                    continue
                }
                guard response.isError != true else { continue }
                if response.name == "schedule_action", let work = scheduledWork(response.response) {
                    schedules.append(Row(time: lastTime, order: order, run: event.runId,
                                         message: ChatMessage(id: "schedule-\(id)", role: .assistant, text: "", card: .schedule(work))))
                    continue
                }
                if response.name == "place_call", let callID = response.response?["call_id"]?.nonEmpty, let name = recipients[id] {
                    callNames[callID] = name
                }
                // Replies delivered to another surface don't appear as chat text, so show them here.
                if let text = replyCalls[id], let result = response.response,
                   result["delivered"]?.bool != false,
                   let surface = result["surface"]?.nonEmpty?.lowercased(), surface != "chat" {
                    // Say where it went only when it went: Wajo may skip the send and say so in `detail`.
                    let sent = result["delivered"]?.bool == true || result["message_id"]?.nonEmpty != nil
                    rows.append(Row(time: lastTime, order: order, run: event.runId,
                                    message: ChatMessage(id: "reply-\(id)", role: .assistant, text: text,
                                                         channel: sent ? surface : nil)))
                }
            }
            // Fo web's chip for a login saved through Wajo's secure form.
            if author == "system:credential-saved", let id = event.id {
                let site = (try? /saved my login for (\S+?)\.?\s/.firstMatch(in: (event.text ?? "") + " "))?.output.1
                let text = site.map { "\($0) login saved" } ?? "Login saved"
                rows.append(Row(time: lastTime, order: order, run: event.runId,
                                message: ChatMessage(id: id, role: .assistant, text: "", card: .notice(.init(kind: .login, text: text)))))
                continue
            }
            if author.hasPrefix("system:"), let id = event.id, !id.isEmpty {
                let source = String(author.dropFirst("system:".count))
                let message: ChatMessage?
                switch source {
                case "inbound_email", "inbound_alias_email":
                    message = (event.text ?? "").isEmpty ? nil : inboundEmail(event.text ?? "").map {
                        ChatMessage(id: id, role: .user, text: $0.text, channel: "email", quoted: $0.quoted)
                    }
                case "inbound_photon":
                    // A text you sent Fo by iMessage shows as your message.
                    let text = (event.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    message = text.isEmpty ? nil : ChatMessage(id: id, role: .user, text: text)
                default:
                    message = eventLabels[source].map { ChatMessage(id: id, role: .assistant, text: "", card: .event($0)) }
                }
                if let message { rows.append(Row(time: lastTime, order: order, run: event.runId, message: message)) }
                continue
            }
            guard let id = event.id, !id.isEmpty, author == "user" || author == "assistant",
                  event.error?.isEmpty != false else { continue }
            let files = event.fileRefs?.compactMap(\.filename).filter { !$0.isEmpty } ?? []
            var text = event.text ?? ""
            if author == "user" {
                guard let visible = visibleUserText(text) else { continue }
                text = visible
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty else { continue }
            rows.append(Row(time: lastTime, order: order, run: event.runId,
                            message: ChatMessage(id: id, role: author == "user" ? .user : .assistant, text: text, filenames: files)))
        }
        rows.sort { ($0.time, $0.order) < ($1.time, $1.order) }
        // Fo web attaches a scheduled-work card under Fo's words from the same run.
        for card in schedules {
            if let run = card.run, let index = rows.lastIndex(where: { $0.run == run }) {
                rows.insert(card, at: index + 1)
            } else {
                rows.insert(card, at: rows.firstIndex { ($0.time, $0.order) > (card.time, card.order) } ?? rows.endIndex)
            }
        }

        // Cards go after the last visible row of the run that produced them, otherwise by time.
        for artifact in artifacts?.artifacts ?? [] {
            guard let id = artifact.id, artifact.hidden != true,
                  let card = card(for: artifact, id: id, names: callNames) else { continue }
            let message = ChatMessage(id: "artifact-\(id)", role: .assistant, text: "", card: card)
            let run = artifacts?.artifactRunIds?[id]
            if let run, let index = rows.lastIndex(where: { $0.run == run }) {
                rows.insert(Row(time: rows[index].time, order: rows[index].order, run: run, message: message), at: index + 1)
            } else {
                let time = artifact.createdAt.flatMap(epochDate) ?? .distantFuture
                let index = rows.firstIndex { $0.time > time } ?? rows.endIndex
                rows.insert(Row(time: time, order: Int.max, run: run, message: message), at: index)
            }
        }
        // Still waiting: the latest request has no answer and is recent (web stops waiting after about 11 minutes).
        let awaiting = pendingWait.flatMap { wait -> InputRequest? in
            guard !answered.contains(wait.request.toolCallID), Date.now.timeIntervalSince(wait.time) < 15 * 60 else { return nil }
            return wait.request
        }
        let status = history.latestRunStatus?.lowercased() ?? ""
        let active = status.contains("running") || status.contains("queued") || status.contains("pending")
        return MessagePage(messages: rows.map(\.message), awaitingInput: awaiting, runActive: active)
    }

    /// The labels Fo web shows for an email thread and a private chat about one (`GET /v1/sessions/{id}`).
    static func roomInfo(_ data: Data) -> RoomInfo? {
        struct Detail: Decodable { let sharedRoomLabel: String?; let parentRoomLabel: String?; let parentSessionId: String? }
        struct Wrapped: Decodable { let session: Detail? }
        let decoder = JSONDecoder()
        guard let detail = (try? decoder.decode(Wrapped.self, from: data))?.session ?? (try? decoder.decode(Detail.self, from: data))
        else { return nil }
        func clean(_ s: String?) -> String? { s.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }
        let info = RoomInfo(sharedLabel: clean(detail.sharedRoomLabel), parentLabel: clean(detail.parentRoomLabel),
                            parentID: clean(detail.parentSessionId))
        return info.sharedLabel == nil && info.parentLabel == nil ? nil : info
    }

    private static func card(for artifact: Artifacts.Artifact, id: String, names: [String: String]) -> ChatMessage.Card? {
        guard let payload = artifact.payload else { return nil }
        switch artifact.kind {
        case "voice_call_record", "vendor_call_record":
            let turns = payload["transcript_turns"]?.array.compactMap { turn -> CallRecord.Turn? in
                guard let text = turn["text"]?.nonEmpty else { return nil }
                return CallRecord.Turn(fromFo: turn["author"]?.string == "assistant", text: text)
            } ?? []
            let outbound = payload["direction"]?.string != "CALL_DIRECTION_INBOUND"
            let callID = payload["call_id"]?.nonEmpty
            return .call(CallRecord(
                artifactID: id,
                name: callID.flatMap { names[$0] },
                phone: (outbound ? payload["callee_e164"] : payload["caller_e164"])?.nonEmpty,
                startedAt: payload["started_at"]?.number.map { Date(timeIntervalSince1970: $0 / 1000) },
                duration: Int(payload["duration_seconds"]?.number ?? 0),
                completed: payload["status"]?.string == "completed",
                turns: turns,
                hasAudio: payload["audio_gcs_path"]?.nonEmpty != nil))
        case "html_document":
            // The hero image (else any non-illustration slot image, else a generated one) is the cover.
            let images = payload["images"]?.array ?? []
            let slotted = images.filter { $0["slot"]?.nonEmpty != nil }
            let covers = slotted.filter { $0["kind"]?.string != "illustration" }
            let cover = covers.first { $0["kind"]?.string == "hero" } ?? covers.first
                ?? slotted.first { $0["origin"]?.string == "generated" }
            let expires = payload["expires_at_unix_ms"]?.number.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
            return .page(PageArtifact(artifactID: id, title: payload["title"]?.nonEmpty ?? "Page",
                                      lead: payload["lead"]?.nonEmpty,
                                      coverArtifactID: cover?["artifact_id"]?.nonEmpty, expiresAt: expires))
        case "generated_image", "browser_screenshot", "browser_download", "generated_document",
             "assistant_hand_back", "voice_memo":
            // The file-like kinds. Others (dashboards, purchase screenshots, diagnostics) aren't files.
            let type = payload["content_type"]?.nonEmpty
            let ext = type.flatMap { $0.split(separator: "/").last.map(String.init)?.split(separator: ";").first.map(String.init) }
            let fallback = artifact.kind == "voice_memo" ? "Voice memo" : artifact.kind == "browser_screenshot" ? "Screenshot" : "Image"
            guard let filename = (payload["filename"] ?? payload["name"] ?? payload["title"])?.nonEmpty
                    ?? (type?.hasPrefix("image/") == true || type?.hasPrefix("audio/") == true
                        ? fallback + (ext.map { ".\($0)" } ?? "") : nil) else { return nil }
            return .file(FileArtifact(artifactID: id, filename: filename,
                                      contentType: payload["content_type"]?.nonEmpty,
                                      byteSize: payload["byte_size"]?.number.map(Int.init)))
        default:
            return nil
        }
    }

    static func parseDate(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    private static func epochDate(_ value: JSONValue) -> Date? {
        if let ms = value.number { return Date(timeIntervalSince1970: ms / 1000) }
        return value.string.flatMap(parseDate)
    }
}
