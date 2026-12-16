import AppKit
import FoCore
import SwiftUI

@main
struct FoMacApp: App {
    @State private var previewStore: ChatStore? = Self.developmentWorkspace()
    @State private var account = MacSignIn()
    @State private var quick = QuickCompose()
    @State private var page: WorkspacePage = .chat
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("sidebar.visible") private var sidebarVisible = true
    private var store: ChatStore? { previewStore ?? account.workspace }

    private var scheme: ColorScheme? { appearance == "light" ? .light : appearance == "dark" ? .dark : nil }

    /// Reloads everything that can change elsewhere (web, phone): account, home, chats, and the open chat.
    @MainActor private func refreshAll() {
        Task {
            await account.accountStore?.refresh()
            await store?.refreshList()
            if let store, let id = store.selectedID, !store.room.phase.isRunning { await store.loadRoom(id, refresh: true) }
        }
    }

    var body: some Scene {
        WindowGroup("Fo", id: "workspace") {
            Group {
            if let store {
                WorkspaceView(store: store, account: account.accountStore,
                              onSignOut: account.workspace == nil ? nil : { Task { await account.signOut() } },
                              page: $page)
                    .task(id: account.accountStore.map(ObjectIdentifier.init)) { await account.accountStore?.refresh() }
                    .onReceive(NotificationCenter.default.publisher(for: .foAccountDeleted)) { _ in
                        Task { await account.signOut() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        refreshAll()
                    }
                    .onReceive(Timer.publish(every: 90, on: .main, in: .common).autoconnect()) { _ in
                        Task { await account.accountStore?.refreshHome() }
                    }
                    .disabled(account.busy)
                    .frame(minWidth: 720, minHeight: 470)
                    .alert("Fo account", isPresented: Binding(get: { account.message != nil }, set: {
                        if !$0 { account.dismissMessage() }
                    })) {
                        Button("OK") { account.dismissMessage() }
                    } message: {
                        Text(account.message ?? "")
                    }
            } else {
                AccountView(account: account)
                    .frame(minWidth: 720, minHeight: 470)
            }
            }
            .preferredColorScheme(scheme)
            .background(QuickComposeInstaller(quick: quick, store: { [account, previewStore] in previewStore ?? account.workspace }))
        }
        .defaultSize(width: 1120, height: 780)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Chat") { store?.newChat(); page = .chat }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(store == nil)
                Button("Chat History") { store?.searchPresented = true }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                    .disabled(store == nil)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { page = .settings(.general) }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(account.accountStore == nil)
            }
            CommandGroup(after: .sidebar) {
                Button("Home") { store?.newChat(); page = .chat }
                    .keyboardShortcut("1", modifiers: .command).disabled(store == nil)
                Button("Discover") { page = .discover }
                    .keyboardShortcut("2", modifiers: .command).disabled(account.accountStore == nil)
                Button("Profile") { page = .profile }
                    .keyboardShortcut("3", modifiers: .command).disabled(account.accountStore == nil)
                Divider()
                Button(sidebarVisible ? "Hide Sidebar" : "Show Sidebar") {
                    withAnimation(WorkspaceView.sidebarAnimation) { sidebarVisible.toggle() }
                }
                .keyboardShortcut("b", modifiers: .command)
                Divider()
            }
            CommandMenu("Chat") {
                Button("Refresh") { refreshAll() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(store == nil || account.busy)
                Button("Reload conversation") {
                    if let store, let id = store.selectedID { Task { await store.loadRoom(id, refresh: true) } }
                }
                .disabled(store?.selectedID == nil || store?.room.phase.isRunning == true || account.busy)
                if account.workspace != nil {
                    Divider()
                    Button("Sign Out") { Task { await account.signOut() } }
                        .disabled(!account.canSignOut)
                }
            }
        }

        MenuBarExtra {
            MenuBarActions(store: store, quick: quick)
        } label: {
            Image(nsImage: CallStatus.shared.active ? Self.menuBarCallIcon : Self.menuBarIcon)
                .accessibilityLabel(CallStatus.shared.active ? "Fo, call in progress" : "Fo")
        }
    }

    /// Fo's face with a dot beside it while a call is on, so you can tell Fo is listening from any app.
    private static let menuBarCallIcon: NSImage = {
        let face = menuBarIcon
        let image = NSImage(size: NSSize(width: 25, height: 18), flipped: false) { _ in
            face.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: 19.5, y: 6, width: 5.5, height: 5.5)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()

    /// Fo's round face as a template image, so macOS tints it for light and dark menu bars.
    private static let menuBarIcon: NSImage = {
        let image = Bundle.main.image(forResource: "fo-menubar") ?? NSImage(systemSymbolName: "face.smiling", accessibilityDescription: "Fo")!
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }()

    @MainActor private static func developmentWorkspace() -> ChatStore? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--local-preview") {
            return ChatStore(service: LocalWorkspace())
        }
        #endif
        return nil
    }
}

/// Brings the existing Fo window forward, or opens one if it was closed.
@MainActor
func showWorkspaceWindow(_ openWindow: OpenWindowAction) {
    NSApp.activate(ignoringOtherApps: true)
    if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("workspace") == true && $0.canBecomeMain }) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    } else {
        openWindow(id: "workspace")
    }
}

/// Registers the global Quick Compose shortcut once a window exists to provide `openWindow`.
private struct QuickComposeInstaller: View {
    let quick: QuickCompose
    let store: () -> ChatStore?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onAppear {
                quick.store = store
                quick.openMainWindow = { [openWindow] in showWorkspaceWindow(openWindow) }
                quick.install()
            }
    }
}

private struct MenuBarActions: View {
    let store: ChatStore?
    let quick: QuickCompose
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if CallStatus.shared.active {
            Button("Show Call") { CallStatus.shared.show?(); showWorkspaceWindow(openWindow) }
            Button("End Call") { CallStatus.shared.end?() }
            Divider()
        }
        Button("Open Fo") { showWorkspaceWindow(openWindow) }
        if let store {
            Button(quick.shortcutLabel.isEmpty ? "Quick Compose" : "Quick Compose (\(quick.shortcutLabel))") { quick.show() }
            Button("New Chat") { store.newChat(); showWorkspaceWindow(openWindow) }
            Button("Chat History") { store.searchPresented = true; showWorkspaceWindow(openWindow) }
        }
        Divider()
        Button("Quit Fo") { NSApp.terminate(nil) }
    }
}

/// Tokens measured from Fo web (neutral oklch scale). Dark values are exact; light values follow the same scale.
enum FoColors {
    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }
    private static func gray(_ value: CGFloat, _ alpha: CGFloat = 1) -> NSColor { NSColor(white: value / 255, alpha: alpha) }

    /// Main panel: oklch(0.145) / white.
    static let canvas = adaptive(light: gray(255), dark: gray(10))
    /// Window shell and sidebar: oklch(0.205) / oklch(0.985).
    static let sidebar = adaptive(light: gray(250), dark: gray(23))
    /// Cards and empty states: oklch(0.205) / oklch(0.985).
    static let card = adaptive(light: gray(250), dark: gray(23))
    /// Composer: oklch(0.269) / oklch(0.97).
    static let field = adaptive(light: gray(245), dark: gray(38))
    static let userBubble = adaptive(light: gray(10, 0.08), dark: gray(250, 0.3))
    static let assistantBubble = adaptive(light: gray(10, 0.04), dark: gray(255, 0.1))
    static let rowSelected = adaptive(light: gray(10, 0.05), dark: gray(255, 0.03))
    static let rowHover = adaptive(light: gray(10, 0.035), dark: gray(255, 0.025))
    /// oklch(0.371) / oklch(0.922).
    static let line = adaptive(light: gray(229), dark: gray(64))
    /// Every other table row: oklab(0.308 / 0.4) dark.
    static let tableStripe = adaptive(light: gray(10, 0.03), dark: gray(47, 0.4))
    static let text = adaptive(light: gray(10), dark: gray(250))
    static let muted = adaptive(light: gray(10, 0.6), dark: gray(250, 0.7))
    static let warning = Color(red: 0.93, green: 0.45, blue: 0.33)
    /// Kept for older call sites.
    static let bubble = field
}

extension Font {
    /// Inter ships in the app bundle (SIL OFL). Falls back to the system face if registration fails.
    static func inter(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom("Inter", size: size).weight(weight)
    }
}

/// Inter's natural line height is 1.21em. Fo web uses 24px lines for 16px text and 20px for 14px.
extension View {
    func foLines(_ size: CGFloat, lineHeight: CGFloat) -> some View {
        lineSpacing(max(0, lineHeight - size * 1.21))
    }
}

struct WajoMark: View {
    var size: CGFloat = 18
    var body: some View {
        Canvas { context, canvas in
            let unit = canvas.width / 24
            for (x, y, h) in [(0.0, 0.0, 14.4), (4.8, 14.4, 9.6), (9.6, 4.8, 9.6), (14.4, 14.4, 9.6), (19.2, 0.0, 14.4)] {
                context.fill(Path(CGRect(x: x * unit, y: y * unit, width: 4.8 * unit, height: h * unit)),
                             with: .color(FoColors.text))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct FoAvatar: View {
    var size: CGFloat = 48
    private static let image: NSImage? = Bundle.main.url(forResource: "fo-avatar", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    var body: some View {
        Group {
            if let image = Self.image {
                // The capture has 8pt of margin around a 52pt sphere.
                Image(nsImage: image).resizable().interpolation(.high)
                    .frame(width: size * 67.84 / 52, height: size * 67.84 / 52)
            } else {
                Circle().fill(FoColors.text)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}
