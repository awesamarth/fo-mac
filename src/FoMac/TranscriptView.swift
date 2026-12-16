import FoCore
import SwiftUI

struct TranscriptView: View {
    let store: ChatStore
    let id: String

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var viewport = TranscriptViewport(offset: 0, contentHeight: 0, viewHeight: 0)
    @State private var followsLatest = true
    @State private var interacting = false
    @State private var loadAnchor: TranscriptViewport?
    @State private var prependReady = false
    @State private var columnWidth: CGFloat = 720

    private var room: ChatStore.Room { store.rooms[id] ?? .init() }

    var body: some View {
        ScrollView {
            // Keep each bubble associated with its message ID. Growing text does not replace the row.
            VStack(alignment: .leading, spacing: 24) {
                if room.older != nil {
                    HStack {
                        Spacer()
                        Button("Load earlier messages") { loadEarlier() }
                            .buttonStyle(.link).disabled(room.loading)
                        Spacer()
                    }.font(.caption)
                }
                if room.loading && room.messages.isEmpty {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                        .accessibilityLabel("Loading conversation")
                }
                if let error = room.error {
                    HStack {
                        Text(error).foregroundStyle(.secondary)
                        Button("Try Again") {
                            if room.older != nil { loadEarlier() }
                            else { Task { await store.loadRoom(id, refresh: true) } }
                        }.buttonStyle(.link)
                    }.font(.callout)
                }
                ForEach(room.messages) { message in
                    MessageBubble(message: message, reserve: columnWidth * 0.2,
                                  link: { [store] id, audio in try await store.artifactURL(id, audio: audio) })
                }
                if let request = room.awaitingInput, request.isCode {
                    InputRequestCard(request: request, busy: room.phase.isRunning && room.phase != .waiting,
                                     submit: { store.answerInput($0) }, decline: { store.declineInput() })
                        .id(request.toolCallID)
                } else if showsTyping {
                    TypingBubble(activity: room.activity)
                }
                if case .failed(let reason) = room.phase {
                    Label(reason, systemImage: "exclamationmark.circle")
                        .font(.inter(13))
                        .foregroundStyle(FoColors.warning)
                        .frame(maxWidth: .infinity, alignment: room.messages.last?.role == .user ? .trailing : .leading)
                }
            }
            // Fo web: 752pt column with 16pt gutters; 88pt clears the floating header.
            .padding(.horizontal, 16)
            .padding(.top, 88)
            .padding(.bottom, 24)
            .frame(maxWidth: 752)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        // The column's width comes from the scroll area, never from the rows: rows size themselves from it, so
        // measuring them would feed back into their own layout.
        .onScrollGeometryChange(for: CGFloat.self) { min($0.containerSize.width, 752) - 32 } action: { _, width in
            if abs(width - columnWidth) > 0.5 { columnWidth = max(width, 0) }
        }
        .foScrollBar(position: $position) { dragging in
            interacting = dragging
            if !dragging { followsLatest = viewport.isNearLatest }
        }
        .onScrollPhaseChange { old, new in
            let active = new == .tracking || new == .interacting || new == .decelerating
            interacting = active
            if active && new != .tracking || !active && old == .decelerating {
                followsLatest = viewport.isNearLatest
            }
        }
        .onScrollGeometryChange(for: TranscriptViewport.self) { geometry in
            TranscriptViewport(offset: geometry.contentOffset.y + geometry.contentInsets.top,
                               contentHeight: geometry.contentSize.height + geometry.contentInsets.bottom,
                               viewHeight: geometry.containerSize.height)
        } action: { previous, measured in
            viewport = measured
            if let anchor = loadAnchor, prependReady, abs(measured.contentHeight - anchor.contentHeight) > 0.5 {
                withoutAnimation { position.scrollTo(y: anchor.offsetAfterPrepending(newContentHeight: measured.contentHeight)) }
                loadAnchor = nil
                prependReady = false
            } else if loadAnchor == nil, interacting {
                followsLatest = measured.isNearLatest
            } else if loadAnchor == nil, followsLatest,
                      measured.contentHeight != previous.contentHeight || measured.viewHeight != previous.viewHeight {
                withoutAnimation { position.scrollTo(edge: .bottom) }
            }
        }
        .onChange(of: room.sendRevision) { _, _ in
            if followsLatest && !interacting { jumpToLatest() }
        }
        .onChange(of: room.prependRevision) { _, _ in
            prependReady = loadAnchor != nil
            // This also covers layouts where the geometry callback preceded the state update.
            if let anchor = loadAnchor, abs(viewport.contentHeight - anchor.contentHeight) > 0.5 {
                withoutAnimation { position.scrollTo(y: anchor.offsetAfterPrepending(newContentHeight: viewport.contentHeight)) }
                loadAnchor = nil
                prependReady = false
            }
        }
        .overlay(alignment: .bottom) {
            if !followsLatest && !room.messages.isEmpty {
                Button { jumpToLatest() } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 28, height: 28)
                        .background(FoColors.canvas, in: Circle())
                        .overlay(Circle().strokeBorder(FoColors.line, lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Jump to latest")
                .help("Jump to latest")
                .padding(.bottom, 16)
            }
        }
    }

    /// Shown until Fo's first words arrive, so the wait is visible where the reply will appear.
    private var showsTyping: Bool {
        switch room.phase {
        case .sending, .waiting: room.messages.last?.role != .assistant || room.messages.last?.text.isEmpty == true
        default: false
        }
    }

    private func loadEarlier() {
        guard !room.loading else { return }
        loadAnchor = viewport
        prependReady = false
        followsLatest = false
        let revision = room.prependRevision
        Task {
            await store.loadOlder()
            if room.prependRevision == revision { loadAnchor = nil; prependReady = false }
        }
    }

    private func jumpToLatest() {
        loadAnchor = nil
        prependReady = false
        followsLatest = true
        withoutAnimation { position.scrollTo(edge: .bottom) }
    }

    private func withoutAnimation(_ change: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }
}

/// Fo web bubbles: 16/24 Inter, radius 24, max 80% of the column. User 30% white, Fo 10% white.
/// Vertical padding includes Inter's half-leading so heights match the web's 24pt lines.
private struct MessageBubble: View {
    let message: ChatMessage
    /// Space kept free beside the bubble so it never exceeds 80% of the column.
    let reserve: CGFloat
    let link: ArtifactLink

    var body: some View {
        if message.role == .user {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 0) {
                    Spacer(minLength: reserve)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(message.filenames.enumerated()), id: \.offset) { _, filename in
                            Label(filename, systemImage: "paperclip").font(.inter(13)).foregroundStyle(FoColors.muted)
                        }
                        if !message.text.isEmpty {
                            Text(message.text)
                                .font(.inter(16))
                                .foregroundLines(16)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let quoted = message.quoted { QuotedText(text: quoted) }
                    }
                    .padding(.horizontal, 15)
                    .padding(.vertical, 13.3)
                    .background(FoColors.userBubble, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                }
                if message.delivery == .unconfirmed {
                    Label("Delivery not confirmed", systemImage: "exclamationmark.circle")
                        .font(.inter(13))
                        .foregroundStyle(FoColors.warning)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityElement(children: .combine)
            .accessibilityLabel((message.channel == "email" ? "Email: " : "You: ") + message.text)
        } else if let card = message.card {
            HStack(spacing: 0) {
                switch card {
                case .call(let call): CallCardView(call: call, link: link)
                case .file(let file): FileCardView(file: file, link: link)
                case .page(let page): PageCardView(page: page, link: link)
                case .notice(let notice): NoticeChip(notice: notice, sending: message.delivery == .sending)
                case .event(let label): EventPill(label: label)
                case .schedule(let work): ScheduledWorkCard(work: work)
                }
                Spacer(minLength: 0)
            }
        } else if !message.text.isEmpty {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(ReplyBlock.parse(message.text).enumerated()), id: \.offset) { _, block in
                        switch block {
                        case .prose(let text):
                            Text(Self.joined(Self.paragraphs(text)))
                                .font(.inter(16))
                                .foregroundLines(16)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        case .table(let table):
                            ReplyTable(minimumWidth: max(0, reserve * 4 - 30), rows: table.rows, alignments: table.alignments)
                        }
                    }
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 17.3)
                .background(FoColors.assistantBubble, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(alignment: .bottomLeading) {
                    if let channel = message.channel {
                        Label("Sent via \(Self.surfaceName(channel))", systemImage: "arrow.up.forward")
                            .font(.inter(12))
                            .foregroundStyle(FoColors.muted)
                            .padding(.leading, 14)
                            .offset(y: 20)
                    }
                }
                .padding(.bottom, message.channel == nil ? 0 : 18)
                Spacer(minLength: reserve)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Fo: " + message.text)
        }
    }

    static func surfaceName(_ surface: String) -> String {
        switch surface {
        case "sms": "SMS"
        case "rcs": "RCS"
        case "imessage": "iMessage"
        case "email": "email"
        default: surface.prefix(1).uppercased() + surface.dropFirst()
        }
    }

    /// Paragraphs in one string. The gap is a line in a tiny font: with the 24pt line spacing it comes to
    /// about 8pt, the web's paragraph gap, and copying gives a plain blank line between paragraphs.
    static func joined(_ paragraphs: [AttributedString]) -> AttributedString {
        var gap = AttributedString("\n\n")
        gap.font = .inter(3)
        var result = AttributedString()
        for (index, paragraph) in paragraphs.enumerated() {
            if index > 0 { result += gap }
            result += paragraph
        }
        return result
    }

    /// Blank lines start paragraphs (8pt apart, like the web). Bullets render as bullets.
    static func paragraphs(_ text: String) -> [AttributedString] {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { block in
                let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
                    let trimmed = line.drop { $0 == " " }
                    if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                        return String(repeating: " ", count: line.count - trimmed.count) + "•\u{2002}" + trimmed.dropFirst(2)
                    }
                    return String(line)
                }.joined(separator: "\n")
                var styled = (try? AttributedString(markdown: lines, options: options)) ?? AttributedString(lines)
                // Fo web shows links in the text colour, underlined.
                for run in styled.runs where run.link != nil {
                    styled[run.range].underlineStyle = .single
                    styled[run.range].foregroundColor = FoColors.text
                }
                return styled
            }
    }
}

/// Dots while Fo works, plus Fo's own progress line when it sends one.
private struct TypingBubble: View {
    let activity: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .semibold))
                .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating)
            if let activity {
                Text(activity)
                    .font(.inter(14))
                    .lineLimit(1)
                    .transition(.opacity)
            }
        }
        .foregroundStyle(FoColors.muted)
        .frame(height: 24)
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
        .background(FoColors.assistantBubble, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .animation(.easeOut(duration: 0.2), value: activity)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(activity.map { "Fo is working: \($0)" } ?? "Fo is replying")
    }
}

private extension View {
    func foregroundLines(_ size: CGFloat) -> some View { foLines(size, lineHeight: 24) }
}

/// Fo web's pill for what started a run, centred between messages: "Scheduled reminder fired".
private struct EventPill: View {
    let label: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles").font(.system(size: 11))
            Text(label).font(.inter(12, .medium))
        }
        .foregroundStyle(FoColors.muted)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(FoColors.line, lineWidth: 1))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

/// Fo web's card for scheduled work: a calendar tile (or a clock for recurring work), the title, and when it runs.
private struct ScheduledWorkCard: View {
    let work: ChatMessage.ScheduledWork

    var body: some View {
        HStack(spacing: 12) {
            if let runAt = work.status == .recurring ? nil : work.runAt {
                DateTile(date: runAt)
            } else {
                Image(systemName: "clock").font(.system(size: 16)).foregroundStyle(FoColors.muted).frame(width: 44, height: 44)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(work.title).font(.inter(15, .medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(Self.when(work)).font(.inter(14)).foregroundStyle(FoColors.muted)
            }
        }
        .padding(14)
        .background(FoColors.assistantBubble, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// Fo web's wording: "Tomorrow at 9 AM", "Friday at 6:30 PM", "Dec 10 at 9 AM", "Recurring: …".
    static func when(_ work: ChatMessage.ScheduledWork, now: Date = .now) -> String {
        let cadence = work.cron.map { cron in "\(cron)\(work.timeZone.map { " (\($0))" } ?? "")" }
        switch work.status {
        case .scheduled:
            return work.runAt.map { at($0, now: now) } ?? ""
        case .recurring:
            return "Recurring: \(cadence ?? "")"
        case .alreadyScheduled:
            if let runAt = work.runAt { return "Already scheduled · \(at(runAt, now: now))" }
            return cadence.map { "Already scheduled: \($0)" } ?? "Already scheduled; cadence not returned"
        }
    }

    /// Fo web formats these in en-US ("Dec 10 at 9 AM") whatever the system language.
    static let us = Locale(identifier: "en_US")

    private static func at(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        let day: String
        if days == 0, date >= now { day = "Today" }
        else if days == 1 { day = "Tomorrow" }
        else if (2...6).contains(days) { day = date.formatted(.dateTime.weekday(.wide).locale(us)) }
        else if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            day = date.formatted(.dateTime.month(.abbreviated).day().locale(us))
        } else {
            day = date.formatted(.dateTime.month(.abbreviated).day().year().locale(us))
        }
        let minute = calendar.component(.minute, from: date)
        let time = minute == 0 ? date.formatted(.dateTime.hour(.defaultDigits(amPM: .abbreviated)).locale(us))
                               : date.formatted(.dateTime.hour(.defaultDigits(amPM: .abbreviated)).minute(.twoDigits).locale(us))
        return "\(day) at \(time)"
    }
}

/// Fo web's calendar tile: the short weekday over a warm glow, and the day of the month.
private struct DateTile: View {
    let date: Date

    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(FoColors.field)
            LinearGradient(colors: [Color(red: 0.94, green: 0.33, blue: 0.27), Color(red: 0.98, green: 0.6, blue: 0.3)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(height: 24).offset(y: -8).blur(radius: 4).opacity(0.6)
            VStack(spacing: 0) {
                Text(date.formatted(.dateTime.weekday(.abbreviated).locale(ScheduledWorkCard.us)))
                    .font(.inter(10, .semibold)).foregroundStyle(Color(red: 0.96, green: 0.42, blue: 0.36))
                Text(date.formatted(.dateTime.day())).font(.inter(16, .bold)).foregroundStyle(FoColors.text)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(FoColors.line.opacity(0.6), lineWidth: 0.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(ScheduledWorkCard.us)))
    }
}

/// An email's older, quoted part behind Fo web's "Show quoted text".
private struct QuotedText: View {
    let text: String
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(open ? "Hide quoted text" : "Show quoted text") {
                withAnimation(.easeOut(duration: 0.2)) { open.toggle() }
            }
            .buttonStyle(.plain)
            .font(.inter(12))
            .opacity(0.7)
            if open {
                Text(text)
                    .font(.inter(14))
                    .opacity(0.8)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
    }
}

/// Fo web's status chip: "x.com login saved", "Code entered".
private struct NoticeChip: View {
    let notice: ChatMessage.Notice
    var sending = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: notice.kind == .login ? "key" : "questionmark.circle")
                .font(.system(size: 14))
                .foregroundStyle(FoColors.muted)
            Image(systemName: notice.kind == .noCode ? "xmark" : "checkmark")
                .font(.system(size: 11, weight: .semibold))
            Text(notice.text).font(.inter(14))
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(FoColors.assistantBubble, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .opacity(sending ? 0.6 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(notice.text)
    }
}

/// Fo web's awaiting-input card: Fo asks for a one-time code (or a short answer) and waits for it.
private struct InputRequestCard: View {
    let request: InputRequest
    let busy: Bool
    let submit: (String) -> Void
    let decline: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private var canSubmit: Bool { !busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            FoAvatar(size: 30).padding(.top, request.question.isEmpty ? 10 : 2)
            VStack(alignment: .leading, spacing: 10) {
                if !request.question.isEmpty {
                    Text(request.question)
                        .font(.inter(15))
                        .foregroundStyle(FoColors.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    TextField(request.isCode ? "Enter the code" : "Type your answer…", text: $text)
                        .textFieldStyle(.plain)
                        .font(request.isCode ? .system(size: 16, weight: .medium, design: .monospaced) : .inter(16))
                        .focused($focused)
                        .onSubmit { send() }
                        .padding(.horizontal, 14)
                        .frame(width: request.isCode ? 240 : 360, height: 40)
                        .background(FoColors.canvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(focused ? FoColors.muted : FoColors.line, lineWidth: 1.5))
                        .accessibilityLabel(request.isCode ? "Verification code" : "Your answer")
                    Button(action: send) {
                        Text("Enter").font(.inter(15, .medium))
                            .foregroundStyle(canSubmit ? FoColors.canvas : FoColors.muted)
                            .padding(.horizontal, 18).frame(height: 40)
                            .background(canSubmit ? FoColors.text : FoColors.field, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmit)
                    if request.isCode {
                        Rectangle().fill(FoColors.line).frame(width: 1, height: 22)
                        Button(action: decline) {
                            Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                                .frame(width: 32, height: 32).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(FoColors.muted)
                        .disabled(busy)
                        .help("I don't have the code")
                        .accessibilityLabel("I don't have the code")
                    }
                }
                .padding(6)
                .background(FoColors.assistantBubble, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(FoColors.line, lineWidth: 1))
                if let hint = request.hint {
                    Text(hint).font(.inter(13)).foregroundStyle(FoColors.muted)
                }
            }
            Spacer(minLength: 0)
        }
        .onAppear { Task { @MainActor in focused = true } }
    }

    private func send() {
        guard canSubmit else { return }
        submit(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

