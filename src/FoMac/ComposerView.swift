import AppKit
import FoCore
import SwiftUI
import UniformTypeIdentifiers

/// Fo web's composer: a 720pt pill (radius 28, 8pt inset) with 16/24 Inter text.
struct ComposerView: View {
    let store: ChatStore
    /// Starts a live voice conversation (shown when there's nothing to send).
    var onVoice: (() -> Void)?
    /// Starts or stops dictation into this composer.
    var onDictate: (() -> Void)?
    @Environment(Dictation.self) private var dictation: Dictation?
    @FocusState private var editing: Bool
    @State private var filePicker = false
    @State private var importDestination: String?
    @State private var dropActive = false
    @State private var textHeight: CGFloat = 24

    private static let lineHeight: CGFloat = 24
    private static let maxLines: CGFloat = 8

    private var text: Binding<String> {
        Binding(get: { store.draft.text }, set: { value in
            var draft = store.draft
            draft.text = value
            store.draft = draft
        })
    }

    private var phase: ChatStore.RunPhase { store.room.phase }
    private var running: Bool { phase == .waiting || phase == .responding || phase == .stopping }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice {
                Text(notice)
                    .font(.inter(13))
                    .foregroundStyle(FoColors.muted)
                    .padding(.leading, 20)
            }
            VStack(alignment: .leading, spacing: 6) {
                if !store.draft.files.isEmpty { attachments }
                HStack(alignment: .bottom, spacing: 2) {
                    if store.allowsAttachments {
                        circleButton("plus", label: "Attach files", filled: false) {
                            importDestination = store.draftDestination
                            filePicker = true
                        }
                    } else {
                        Color.clear.frame(width: 12, height: 40)
                    }
                    editor
                    trailingButtons
                }
            }
            .padding(8)
            .background(FoColors.field, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(dropActive ? Color.accentColor : .clear, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .onTapGesture { editing = true }
        }
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .fileImporter(isPresented: $filePicker, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { store.attach(urls, to: importDestination) }
            importDestination = nil
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $dropActive) { providers in
            guard store.allowsAttachments else { return false }
            let destination = store.draftDestination
            for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url = (item as? URL)
                        ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    if let url, url.isFileURL { Task { @MainActor in store.attach([url], to: destination) } }
                }
            }
            return !providers.isEmpty
        }
        .task { editing = true }
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            if store.draft.text.isEmpty {
                Text("Ask Fo anything...")
                    .font(.inter(16))
                    .foregroundStyle(FoColors.muted)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            TextEditor(text: text)
                .font(.inter(16))
                .foLines(16, lineHeight: Self.lineHeight)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .focused($editing)
                // New chat (and opening the composer) puts the cursor straight in the box, like Fo web.
                .onAppear { Task { @MainActor in editing = true } }
                .onChange(of: store.composerFocusRequest) { _, _ in Task { @MainActor in editing = true } }
                .accessibilityLabel("Message")
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) || press.modifiers.contains(.option)
                        || (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
                    if store.canSend { store.send(); return .handled }
                    return .ignored
                }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: min(max(textHeight, Self.lineHeight), Self.lineHeight * Self.maxLines), alignment: .top)
        // Measures the wrapped draft so the pill grows by whole lines, like the web textarea. It sits in the
        // background so a long draft can't push the editor past the pill; past 8 lines the editor scrolls.
        .background(alignment: .top) {
            Text(store.draft.text.isEmpty ? " " : store.draft.text + (store.draft.text.hasSuffix("\n") ? " " : ""))
                .font(.inter(16))
                .foLines(16, lineHeight: Self.lineHeight)
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .hidden()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
        }
        .clipped()
        // Web textarea: 8pt top/bottom, 4pt leading, 14pt trailing.
        .padding(.vertical, 8)
        .padding(.leading, 2)
        .padding(.trailing, 10)
    }

    /// Fo web's order: dictation waveform (while recording), Live Voice, Dictate, then Stop or Send.
    private var trailingButtons: some View {
        HStack(spacing: 4) {
            if let dictation, dictation.phase == .recording {
                DictationWaveform(level: dictation.level).padding(.trailing, 4).transition(.opacity)
            }
            if let onVoice, !phase.isRunning {
                circleButton("waveform", label: "Live Voice", filled: false, action: onVoice)
                    .help("Live Voice: talk hands-free")
                    .contextMenu { MicrophoneMenuItems() }
            }
            if let onDictate, let dictation {
                let on = dictation.active
                circleButton(dictation.phase == .connecting ? "ellipsis" : "mic", label: on ? "Stop Dictation" : "Dictate a Message",
                             filled: on, action: onDictate)
                    .disabled(dictation.phase == .finishing)
                    .help(on ? "Stop Dictation" : "Dictate a Message (hold \(HoldKey.current?.label ?? "Right ⌥ Option"))")
                    .contextMenu { MicrophoneMenuItems() }
            }
            if running && store.canSend {
                // Fo web: with text typed mid-reply, Stop steps back and Send adds the text to Fo's reply.
                circleButton("stop.fill", label: "Stop response", filled: false) { Task { await store.stop() } }
                circleButton("arrow.up", label: "Send message", filled: true) { store.send() }
            } else if running {
                circleButton("stop.fill", label: "Stop response", filled: true) { Task { await store.stop() } }
                    .disabled(phase == .stopping)
            } else if store.canSend {
                circleButton("arrow.up", label: "Send message", filled: true) { store.send() }
            } else if onVoice == nil && onDictate == nil {
                Color.clear.frame(width: 40, height: 40)
            }
        }
        .animation(.easeOut(duration: 0.15), value: dictation?.phase)
    }

    private var attachments: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(store.draft.files, id: \.self) { url in
                    HStack(spacing: 5) {
                        Label(url.lastPathComponent, systemImage: "doc").lineLimit(1)
                        Button { store.removeAttachment(url) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove " + url.lastPathComponent)
                    }
                    .font(.inter(12))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(FoColors.canvas.opacity(0.5), in: Capsule())
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 2)
        }
        .scrollIndicators(.never)
    }

    private func circleButton(_ symbol: String, label: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: filled ? 14 : 16, weight: .semibold))
                .foregroundStyle(filled ? FoColors.canvas : FoColors.muted)
                .frame(width: 40, height: 40)
                .background(filled ? FoColors.text : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    /// Run progress shows in the transcript; only workspace-level notices appear here.
    private var notice: String? {
        if store.creatingChat { return "Starting chat…" }
        if let error = dictation?.error { return error }
        if let reason = store.sendBlockedReason { return reason }
        if let error = store.workspaceError, store.selectedID == nil { return error }
        return nil
    }
}
