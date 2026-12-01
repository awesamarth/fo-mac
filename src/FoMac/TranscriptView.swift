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
                if showsTyping {
                    TypingBubble(activity: room.activity)
                }
                if case .failed(let reason) = room.phase {
                    Label(reason, systemImage: "exclamationmark.circle")
                        .font(.inter(13))
                        .foregroundStyle(FoColors.warning)
                        .frame(maxWidth: .infinity, alignment: room.messages.last?.role == .user ? .trailing : .leading)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidth = $0 }
            // Fo web: 752pt column with 16pt gutters; 88pt clears the floating header.
            .padding(.horizontal, 16)
            .padding(.top, 88)
            .padding(.bottom, 24)
            .frame(maxWidth: 752)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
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
            .accessibilityLabel("You: " + message.text)
        } else if let card = message.card {
            HStack(spacing: 0) {
                switch card {
                case .call(let call): CallCardView(call: call, link: link)
                case .file(let file): FileCardView(file: file, link: link)
                }
                Spacer(minLength: 0)
            }
        } else if !message.text.isEmpty {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(Self.paragraphs(message.text).enumerated()), id: \.offset) { _, paragraph in
                        Text(paragraph)
                            .font(.inter(16))
                            .foregroundLines(16)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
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
