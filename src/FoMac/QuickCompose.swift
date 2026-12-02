import AppKit
import Carbon.HIToolbox
import FoCore
import SwiftUI

/// A system-wide shortcut registered with Carbon's hot-key API (no Accessibility permission needed).
/// Created and used on the main thread only; Carbon delivers hot-key events there too.
final class GlobalHotKey: @unchecked Sendable {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private(set) var label = ""

    /// Tries each shortcut in order and keeps the first one no other app owns.
    init?(candidates: [(keyCode: UInt32, modifiers: UInt32, label: String)], action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return noErr }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { hotKey.action() }
            return noErr
        }, 1, &spec, context, &handler)
        guard installed == noErr else { return nil }
        for candidate in candidates {
            let id = EventHotKeyID(signature: OSType(0x466F4D63), id: 1) // "FoMc"
            if RegisterEventHotKey(candidate.keyCode, candidate.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr {
                label = candidate.label
                return
            }
        }
        if let handler { RemoveEventHandler(handler) }
        return nil
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}

/// Borderless panels can't take keyboard focus unless they say so.
private final class QuickComposePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Fo from anywhere: a floating prompt that starts a new chat and brings the main window forward.
@MainActor
final class QuickCompose {
    private var panel: QuickComposePanel?
    private var hotKey: GlobalHotKey?
    private var resignObserver: NSObjectProtocol?
    var store: () -> ChatStore? = { nil }
    var openMainWindow: () -> Void = {}
    var shortcutLabel: String { hotKey?.label ?? "" }

    func install() {
        guard hotKey == nil else { return }
        let option = UInt32(optionKey), control = UInt32(controlKey)
        // ⌥Space is ChatGPT's launcher, and it doesn't reserve it through this API, so avoid it entirely.
        let shift = UInt32(shiftKey)
        hotKey = GlobalHotKey(candidates: [
            (UInt32(kVK_Space), control | option, "⌃⌥Space"),
            (UInt32(kVK_ANSI_F), control | option, "⌃⌥F"),
            (UInt32(kVK_ANSI_F), control | option | shift, "⌃⌥⇧F"),
        ]) { [weak self] in
            MainActor.assumeIsolated { self?.toggle() }
        }
    }

    func toggle() {
        if let panel, panel.isVisible { close() } else { show() }
    }

    func show() {
        guard store() != nil else {
            // Not signed in yet: bring up the main window instead.
            openMainWindow()
            return
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView = NSHostingView(rootView: QuickComposeView(submit: { [weak self] text in self?.submit(text) },
                                                                     cancel: { [weak self] in self?.close() }))
        // Like Spotlight: open on the screen the mouse is on.
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.maxY - frame.height * 0.28))
        }
        // Like Spotlight: the panel takes the keyboard without activating Fo Mac, so it works over any app and
        // doesn't depend on macOS agreeing to switch apps.
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { panel?.orderOut(nil) }

    private func makePanel() -> QuickComposePanel {
        let panel = QuickComposePanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 74),
                                      styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        return panel
    }

    private func submit(_ text: String) {
        guard let store = store(), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        close()
        store.newChat()
        var draft = store.draft
        draft.text = text
        store.draft = draft
        store.send()
        openMainWindow()
    }
}

private struct QuickComposeView: View {
    let submit: (String) -> Void
    let cancel: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    #if DEBUG
    @State private var demoObserver: NSObjectProtocol?
    #endif

    var body: some View {
        HStack(spacing: 12) {
            FoAvatar(size: 30)
            TextField("Ask Fo anything...", text: $text)
                .textFieldStyle(.plain)
                .font(.inter(18))
                .foregroundStyle(FoColors.text)
                .focused($focused)
                .onSubmit { submit(text) }
                .onExitCommand(perform: cancel)
            Text("↩").font(.inter(14, .medium)).foregroundStyle(FoColors.muted).opacity(text.isEmpty ? 0 : 1)
        }
        .padding(.horizontal, 20)
        .frame(width: 640, height: 74)
        .background(FoColors.field, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(FoColors.line, lineWidth: 1))
        .onAppear {
            focused = true
            #if DEBUG
            // Demo recordings only (debug builds): `local.fo-mac.demo.type` types its text here one key at a time,
            // like a person, then presses Return. The panel, field and send path are the real ones.
            demoObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("local.fo-mac.demo.type"), object: nil, queue: .main) { note in
                guard let message = note.object as? String else { return }
                Task { @MainActor in
                    for character in message {
                        text.append(character)
                        try? await Task.sleep(for: .milliseconds(Int.random(in: 45...95)))
                    }
                    try? await Task.sleep(for: .milliseconds(450))
                    submit(text)
                }
            }
            #endif
        }
        #if DEBUG
        .onDisappear { if let demoObserver { DistributedNotificationCenter.default().removeObserver(demoObserver) } }
        #endif
    }
}
