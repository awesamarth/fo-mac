import AppKit
import FoCore
import SwiftUI

enum WorkspacePage: Hashable {
    case chat, profile, settings(SettingsSection), discover
}

struct WorkspaceView: View {
    @Bindable var store: ChatStore
    var account: AccountStore?
    var onSignOut: (() -> Void)?
    @Binding var page: WorkspacePage
    @State private var foPanel = false
    @State private var profileMenu = false
    @State private var feedback = false
    @AppStorage("gettingStarted.hidden") private var checklistHidden = false
    @State private var renaming: Conversation?
    @State private var deleting: Conversation?
    @State private var titleDraft = ""
    @State private var archivedExpanded = false
    @AppStorage("sidebar.visible") private var sidebarVisible = true
    @State private var railMenu = false
    @State private var voice = VoiceCall()
    @State private var dictation = Dictation()

    /// Matches Fo web's 274pt sidebar column.
    private static let sidebarWidth: CGFloat = 274
    /// Fo web collapses to a 48pt icon rail; on the Mac it must also hold the window buttons (8–70pt),
    /// so the rail is 78pt and its icons are centred under them.
    private static let railWidth: CGFloat = 78
    /// Fo web's sidebar animation: 0.3s, cubic-bezier(0.32, 0.72, 0, 1).
    static let sidebarAnimation = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.3)

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                if sidebarVisible {
                    sidebar.frame(width: Self.sidebarWidth).transition(.opacity)
                } else {
                    rail.frame(width: Self.railWidth).transition(.opacity)
                }
            }
            .frame(width: sidebarVisible ? Self.sidebarWidth : Self.railWidth, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .top)
            .clipped()
            HStack(spacing: 0) {
                panel
                if foPanel, let account, page == .chat {
                    Rectangle().fill(FoColors.line).frame(width: 1)
                    FoPanel(account: account, store: store) { withAnimation(.easeOut(duration: 0.18)) { foPanel = false } }
                        .transition(.move(edge: .trailing))
                }
            }
                // Fo web insets the main panel 2pt from the shell and rounds it 12pt.
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.vertical, 2)
                .padding(.trailing, 2)
        }
        .background(FoColors.sidebar)
        .foregroundStyle(FoColors.text)
        .font(.inter(14))
        .ignoresSafeArea()
        .task { await store.loadChats() }
        .environment(dictation)
        .onAppear {
            HoldToTalk.shared.install()
            TextKeys.install()
            TextKeys.focusComposer = {
                guard page == .chat else { return false }
                store.focusComposer()
                return true
            }
            HoldToTalk.shared.begin = {
                guard page == .chat, !voice.active, account != nil, !dictation.active else { return false }
                dictation.start(store: store, account: account)
                return true
            }
            HoldToTalk.shared.end = { dictation.stop() }
            CallStatus.shared.show = { voice.minimized = false }
            CallStatus.shared.end = { voice.hangUp(store: store) }
            Notifier.shared.start(store: store, account: account) { id in
                store.select(id)
                page = .chat
                // "Fo needs your input" may come from a run started elsewhere: re-read so the code card shows.
                Task { await store.refreshRoom() }
            }
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if let flag = args.firstIndex(of: "--test-notification-sound"), args.indices.contains(flag + 1) {
                let name = args[flag + 1]
                Task { try? await Task.sleep(for: .seconds(3)); Notifier.shared.postSoundTest(name) }
            }
            #endif
        }
        .onChange(of: store.selectedID) { _, id in
            dictation.cancel()
            if voice.active { voice.minimized = true }
            if id != nil { page = .chat }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if page == .chat { Task { await store.refreshRoom() } }
        }
        .onChange(of: page) { _, _ in
            dictation.cancel()
            // Going somewhere else mid-call keeps the call running, minimized to the call bar.
            if voice.active { voice.minimized = true }
        }
        .sheet(isPresented: $store.searchPresented) { HistorySheet(store: store) }
        .sheet(isPresented: $feedback) { if let account { FeedbackSheet(account: account) } }
        // Fo web shows confirmations and errors as toasts, not dialogs.
        .overlay(alignment: .bottom) {
            if let notice = account?.notice {
                Text(notice)
                    .font(.inter(14, .medium))
                    .padding(.horizontal, 16).frame(height: 40)
                    .background(FoColors.field, in: Capsule())
                    .overlay(Capsule().strokeBorder(FoColors.line, lineWidth: 1))
                    .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
                    .padding(.bottom, 28)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: notice) {
                        try? await Task.sleep(for: .seconds(2.5))
                        withAnimation(.easeOut(duration: 0.2)) { account?.notice = nil }
                    }
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .animation(.easeOut(duration: 0.2), value: account?.notice)
        .sheet(item: $renaming) { chat in
            VStack(alignment: .leading, spacing: 14) {
                Text("Rename chat").font(.inter(17, .semibold))
                TextField("Chat name", text: $titleDraft)
                    .onSubmit { saveTitle(chat) }
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { renaming = nil }.keyboardShortcut(.cancelAction)
                    Button("Save") { saveTitle(chat) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(22)
            .frame(width: 370)
        }
        .alert("Delete chat?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { chat in
            Button("Cancel", role: .cancel) { deleting = nil }
            Button("Delete", role: .destructive) {
                deleting = nil
                Task { await store.edit(.delete, id: chat.id) }
            }
        } message: { chat in
            Text("Deleting “\(chat.title)” removes this conversation and its messages.")
        }
        .alert("Couldn’t complete the action", isPresented: Binding(
            get: { store.actionError != nil }, set: { if !$0 { store.dismissActionError() } }
        )) {
            Button("OK") { store.dismissActionError() }
        } message: {
            Text(store.actionError ?? "")
        }
    }

    // MARK: Main panel

    private var panel: some View {
        ZStack(alignment: .top) {
            switch page {
            case .chat:
                if let id = store.selectedID {
                    VStack(spacing: 0) {
                        TranscriptView(store: store, id: id).id(id)
                        ComposerView(store: store, onVoice: startVoice, onDictate: toggleDictation)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 24)
                    }
                } else if account != nil {
                    HomeView(store: store, account: account, onVoice: startVoice, onDictate: toggleDictation)
                } else {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        ComposerView(store: store, onVoice: startVoice)
                            .padding(.horizontal, 16).padding(.bottom, 24)
                    }
                }
            case .profile:
                if let account {
                    ProfilePageView(account: account, store: store) { page = .settings(.general) }
                }
            case .settings(let section):
                if let account {
                    SettingsView(account: account, section: Binding(get: { section }, set: { page = .settings($0) }))
                }
            case .discover:
                if let account { DiscoverView(account: account, store: store) { page = .chat } }
            }
            header

            if voice.active && !voice.minimized {
                VoiceCallView(call: voice, store: store)
                    .transition(.opacity)
            }
            if let session = voice.session {
                CallWatcher(call: voice, store: store, session: session)
                if voice.minimized {
                    // Sits at the very top, below the window's title-bar strip, over the page.
                    CallBar(call: voice, store: store, session: session)
                        .padding(.top, 10)
                        .padding(.horizontal, 120)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: voice.active)
        .animation(.easeOut(duration: 0.2), value: voice.minimized)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FoColors.canvas)
    }

    private var header: some View {
        ZStack {
            if store.selectedID != nil && page == .chat {
                // Fo web: 48pt avatar with a small "Fo" tag over its lower edge.
                ZStack(alignment: .bottom) {
                    FoAvatar(size: 48).padding(.bottom, 12)
                    Text("Fo")
                        .font(.inter(14, .bold))
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .background(FoColors.canvas.opacity(0.6), in: Capsule())
                }
                .padding(.top, 12)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(store.selectedChat.map { "Fo — \($0.title)" } ?? "Fo")
            }
            HStack(spacing: 10) {
                Spacer()
                if let account, page == .chat || page == .discover { invitePill(account) }
                if page == .chat, account != nil {
                    Rectangle().fill(FoColors.line).frame(width: 1, height: 18)
                    iconButton("slider.horizontal.3", label: "Fo details") {
                        withAnimation(.easeOut(duration: 0.18)) { foPanel.toggle() }
                    }
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 64, alignment: .center)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(height: 88, alignment: .top)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            if store.selectedID != nil && page == .chat {
                LinearGradient(colors: [FoColors.canvas, FoColors.canvas.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 88)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Title-bar row: window controls on the left, the sidebar toggle on the right.
            HStack {
                Spacer()
                iconButton("sidebar.left", label: "Hide sidebar", size: 32) { toggleSidebar() }
                    .help("Hide sidebar (⌘B)")
            }
            .frame(height: 32)

            HStack(spacing: 8) {
                WajoMark(size: 18)
                Text("Wajo").font(.inter(20, .semibold))
                // Fo web's Alpha badge: 12pt medium, dark text on a pastel gradient, 4pt radius.
                Text("Alpha")
                    .font(.inter(12, .medium))
                    .foregroundStyle(Color(white: 0.06))
                    .padding(.horizontal, 4)
                    .frame(height: 16)
                    .background(LinearGradient(colors: [Color(red: 0.98, green: 0.78, blue: 0.86), Color(red: 0.80, green: 0.84, blue: 0.99),
                                                        Color(red: 0.80, green: 0.96, blue: 0.86)],
                                               startPoint: .leading, endPoint: .trailing),
                                in: RoundedRectangle(cornerRadius: 4))
            }
            // The sidebar already insets by 8; this lines the mark up with the row icons below.
            .padding(.leading, 9)
            .padding(.top, 8)
            .padding(.bottom, 14)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Wajo Alpha")

            navRow("New chat", icon: "plus", help: "New chat (⇧⌘O)") { store.newChat(); page = .chat }
            navRow("Chat history", icon: "text.bubble", help: "Chat history (⇧⌘K)") { store.searchPresented = true }
            if account != nil {
                navRow("Discover", icon: "safari", help: "Discover", selected: page == .discover) { page = .discover }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    let pinned = store.conversations.filter { $0.pinned && !$0.archived }
                    let recents = store.conversations.filter { !$0.pinned && !$0.archived }
                    let archived = store.conversations.filter(\.archived)
                    if !pinned.isEmpty {
                        sectionTitle("Pinned")
                        ForEach(pinned) { chatRow($0) }
                    }
                    sectionTitle("Recents")
                    // Fo web lists five recents; the rest are in Chat history.
                    ForEach(recents.prefix(5)) { chatRow($0) }
                    if recents.count > 5 || store.nextPage != nil {
                        Button { store.searchPresented = true } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "ellipsis").frame(width: 16)
                                Text("View all")
                            }
                            .foregroundStyle(FoColors.muted)
                            .padding(.horizontal, 8)
                            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SidebarButtonStyle())
                    }
                    if store.listing && store.conversations.isEmpty {
                        ProgressView().controlSize(.small).padding(.leading, 16).padding(.vertical, 8)
                            .accessibilityLabel("Loading chats")
                    }
                    if let error = store.listError {
                        Text(error).font(.inter(12)).foregroundStyle(FoColors.muted).padding(.horizontal, 16)
                        Button("Try Again") { Task { await store.loadChats() } }
                            .buttonStyle(.link).font(.inter(12)).padding(.horizontal, 16)
                    }
                    if !archived.isEmpty {
                        Button {
                            archivedExpanded.toggle()
                        } label: {
                            HStack(spacing: 6) {
                                Text("Archived")
                                Text(archived.count.formatted()).foregroundStyle(FoColors.muted.opacity(0.7))
                                Image(systemName: archivedExpanded ? "arrowtriangle.down.fill" : "arrowtriangle.right.fill")
                                    .font(.system(size: 6))
                                Spacer()
                            }
                            .font(.inter(12, .medium))
                            .foregroundStyle(FoColors.muted)
                            .padding(.horizontal, 9)
                            .padding(.top, 16)
                            .padding(.bottom, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Archived, \(archived.count)")
                        .accessibilityValue(archivedExpanded ? "Expanded" : "Collapsed")
                        if archivedExpanded { ForEach(archived) { chatRow($0) } }
                    }
                }
                .padding(.bottom, 12)
            }
            .foScrollBar()
            if let account {
                if !checklistHidden, !account.checklist.isEmpty, account.checklist.values.contains(false) {
                    GettingStartedCard(account: account, hide: { checklistHidden = true }) { step in
                        switch step {
                        case .firstChat: store.newChat(); page = .chat
                        case .inviteFriend: page = .settings(.invites)
                        case .connectGoogle: page = .settings(.connections)
                        case .connectPhone:
                            PendingPhoneSheet.requested = true
                            page = .settings(.general)
                            NotificationCenter.default.post(name: .foConnectPhone, object: nil)
                        case .callFo, .emailFo: withAnimation { page = .chat; foPanel = true }
                        }
                    }
                    .padding(.bottom, 4)
                }
                footer(account)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Fo web's collapsed sidebar: the Wajo mark (which turns into the open-sidebar button on hover),
    /// New chat, Chat history, Discover, and the account picture at the bottom.
    private var rail: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 32) // window buttons
            RailToggle { toggleSidebar() }
                .padding(.top, 6).padding(.bottom, 8)
            railButton("plus", label: "New chat", help: "New chat (⇧⌘O)") { store.newChat(); page = .chat }
            railButton("text.bubble", label: "Chat history", help: "Chat history (⇧⌘K)") { store.searchPresented = true }
            if account != nil {
                railButton("safari", label: "Discover", help: "Discover", selected: page == .discover) { page = .discover }
            }
            Spacer(minLength: 0)
            if let account {
                Button { railMenu.toggle() } label: {
                    UserPicture(url: account.profile?.pictureURL, name: account.profile?.name ?? "", size: 24)
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(SidebarButtonStyle())
                .padding(.bottom, 8)
                .popover(isPresented: $railMenu, arrowEdge: .trailing) {
                    ProfileMenu(account: account, open: { page = $0 }, feedback: { feedback = true }, signOut: onSignOut)
                }
                .accessibilityLabel(account.profile?.name ?? "Account")
                .accessibilityHint("Opens the account menu")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func railButton(_ icon: String, label: String, help: String, selected: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14)).frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(SidebarButtonStyle())
        .background(selected ? FoColors.rowSelected : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.vertical, 2)
        .accessibilityLabel(label)
        .help(help)
    }

    /// Fo web's footer: picture, name and plan badge. Opens the account menu.
    private func footer(_ account: AccountStore) -> some View {
        Button { profileMenu.toggle() } label: {
            HStack(spacing: 8) {
                UserPicture(url: account.profile?.pictureURL, name: account.profile?.name ?? "", size: 24)
                Text(account.profile?.name ?? "").font(.inter(14, .semibold)).lineLimit(1)
                if let plan = account.plan?.badge {
                    Text(plan)
                        .font(.inter(12, .medium))
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(FoColors.line, lineWidth: 1))
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(FoColors.text)
            .padding(.horizontal, 4)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.bottom, 8)
        .popover(isPresented: $profileMenu, arrowEdge: .top) {
            ProfileMenu(account: account, open: { page = $0 }, feedback: { feedback = true }, signOut: onSignOut)
        }
        .accessibilityLabel("\(account.profile?.name ?? "Account")\(account.plan?.badge.map { ", \($0) plan" } ?? "")")
        .accessibilityHint("Opens the account menu")
    }

    private func invitePill(_ account: AccountStore) -> some View {
        Button { page = .settings(.invites) } label: {
            HStack(spacing: 6) {
                Image(systemName: "person.badge.plus").font(.system(size: 13))
                Text("Invite").font(.inter(14, .medium))
                if let left = account.invite?.remaining ?? account.plan?.inviteSeats, left > 0 {
                    Text("\(left)").font(.inter(11, .bold)).foregroundStyle(FoColors.canvas)
                        .frame(minWidth: 17, minHeight: 17).background(FoColors.text, in: Circle())
                }
            }
            .padding(.leading, 10).padding(.trailing, 6).frame(height: 28)
            .background(FoColors.canvas, in: Capsule())
            .overlay(Capsule().strokeBorder(LinearGradient(colors: [.blue, .purple, .pink, .orange], startPoint: .leading,
                                                           endPoint: .trailing).opacity(0.8), lineWidth: 1.2))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Invite friends\(account.invite?.remaining.map { ", \($0) invites left" } ?? "")")
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.inter(12, .medium))
            .foregroundStyle(FoColors.muted)
            .padding(.horizontal, 9)
            .padding(.top, 22)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }

    private func navRow(_ title: String, icon: String, help: String, selected: Bool = false,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 14, weight: .regular)).frame(width: 16, height: 16)
                Text(title)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 33)
            .background(selected ? FoColors.rowSelected : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarButtonStyle())
        .help(help)
    }

    private func iconButton(_ symbol: String, label: String, size: CGFloat = 28, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14)).frame(width: size, height: size).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(FoColors.muted)
        .accessibilityLabel(label)
        .help(label)
    }

    private func startVoice() {
        dictation.cancel()
        if voice.active { voice.minimized = false; return }
        voice.start(with: store)
    }

    private func toggleDictation() {
        dictation.toggle(store: store, account: account)
    }

    private func toggleSidebar() {
        withAnimation(Self.sidebarAnimation) { sidebarVisible.toggle() }
    }

    private func chatRow(_ chat: Conversation) -> some View {
        ChatRow(chat: chat, selected: page == .chat && store.selectedID == chat.id, select: { store.select(chat.id); page = .chat }) {
            if !chat.archived {
                Button(chat.pinned ? "Unpin" : "Pin") { edit(.pin(!chat.pinned), chat) }
            }
            Button("Rename…") { titleDraft = chat.title; renaming = chat }
            Button(chat.archived ? "Restore from Archive" : "Archive") { edit(.archive(!chat.archived), chat) }
            Divider()
            Button("Delete…", role: .destructive) { deleting = chat }
        }
    }

    private func saveTitle(_ chat: Conversation) {
        let title = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        renaming = nil
        edit(.rename(title), chat)
    }

    private func edit(_ change: ConversationEdit, _ chat: Conversation) {
        Task { await store.edit(change, id: chat.id) }
    }
}

private struct SidebarButtonStyle: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? FoColors.rowSelected : hovering ? FoColors.rowHover : .clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onHover { hovering = $0 }
    }
}

/// Fo web's chat icon by channel: a chat bubble, an envelope for email, a phone for calls; texts get the
/// Messages mark.
struct ChannelIcon: View {
    let channel: String

    var body: some View {
        switch channel {
        case "sms", "imessage", "whatsapp":
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.4, green: 0.86, blue: 0.4), Color(red: 0.16, green: 0.72, blue: 0.27)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(Image(systemName: "bubble.fill").font(.system(size: 8.5)).foregroundStyle(.white))
                .frame(width: 15, height: 15)
        default:
            Image(systemName: Self.symbol(channel))
        }
    }

    static func symbol(_ channel: String) -> String {
        switch channel {
        case "chat": "bubble.left"
        case "email": "envelope"
        case "voice": "phone"
        case "cron": "clock"
        case "hook": "link"
        case "slack": "number"
        case "telegram": "paperplane"
        case "x": "at"
        default: "globe"
        }
    }
}

private struct ChatRow<Actions: View>: View {
    let chat: Conversation
    let selected: Bool
    let select: () -> Void
    @ViewBuilder let actions: () -> Actions
    @State private var hovering = false

    private var rowFill: Color { selected ? FoColors.rowSelected : hovering ? FoColors.rowHover : .clear }

    var body: some View {
        Button(action: select) {
            HStack(spacing: 8) {
                Group {
                    if chat.archived { Image(systemName: "archivebox") }
                    else if chat.pinned { Image(systemName: "pin") }
                    else { ChannelIcon(channel: chat.channel) }
                }
                .font(.system(size: 13))
                .frame(width: 16, height: 16)
                Text(chat.title)
                    .lineLimit(1)
                    .foregroundStyle(chat.untitled ? FoColors.muted : FoColors.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 8)
            .padding(.trailing, 6)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(chat.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        // Like Fo web, the actions button overlays the title's end only on hover, so titles use the full width.
        .overlay(alignment: .trailing) {
            if hovering || selected {
                Menu(content: actions) { Image(systemName: "ellipsis").frame(width: 20, height: 20) }
                    .menuIndicator(.hidden)
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("Chat actions for " + chat.title)
                    .foregroundStyle(FoColors.muted)
                    .padding(.leading, 14)
                    .padding(.trailing, 6)
                    .frame(maxHeight: .infinity)
                    .background {
                        // Fade the title out under the button using the row's own fill.
                        ZStack { FoColors.sidebar; rowFill }
                            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.45)],
                                                 startPoint: .leading, endPoint: .trailing))
                    }
            }
        }
        .background(rowFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hovering = $0 }
        .contextMenu(menuItems: actions)
    }
}

private struct HistorySheet: View {
    let store: ChatStore
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.dismiss) private var dismiss

    private var results: [Conversation] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return needle.isEmpty ? store.conversations : store.conversations.filter { $0.title.localizedStandardContains(needle) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(FoColors.muted)
                TextField("Search chats", text: $query)
                    .textFieldStyle(.plain)
                    .font(.inter(15))
                    .focused($searchFocused)
                    .onSubmit { if let first = results.first { open(first) } }
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(17)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(results) { chat in
                        Button { open(chat) } label: {
                            HStack(spacing: 8) {
                                Group {
                                    if chat.archived { Image(systemName: "archivebox") }
                                    else { ChannelIcon(channel: chat.channel) }
                                }
                                .foregroundStyle(FoColors.muted)
                                .frame(width: 16)
                                Text(chat.title).lineLimit(1)
                                Spacer()
                            }
                            .font(.inter(14))
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if results.isEmpty {
                        Text("No chats found.").font(.inter(14)).foregroundStyle(FoColors.muted).padding(16)
                    }
                }
            }
            .foScrollBar()
        }
        .frame(width: 480, height: 315)
        .task { searchFocused = true }
    }

    private func open(_ chat: Conversation) { store.select(chat.id); dismiss() }
}


/// Fo web's Getting started checklist (sidebar).
private struct GettingStartedCard: View {
    let account: AccountStore
    let hide: () -> Void
    let open: (ChecklistStep) -> Void

    var body: some View {
        let done = ChecklistStep.allCases.filter { account.checklist[$0] == true }.count
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().stroke(FoColors.line, lineWidth: 2)
                    Circle().trim(from: 0, to: CGFloat(done) / CGFloat(ChecklistStep.allCases.count))
                        .stroke(Color.green, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
                }
                .frame(width: 16, height: 16)
                Text("Getting started").font(.inter(13, .medium)).foregroundStyle(FoColors.muted)
                Spacer()
                Button(action: hide) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(FoColors.muted)
                .accessibilityLabel("Hide Getting started").help("Hide Getting started")
            }
            .padding(.leading, 8)
            .frame(height: 32)
            ForEach(ChecklistStep.allCases, id: \.self) { step in
                let complete = account.checklist[step] == true
                Button { open(step) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: complete ? "checkmark.circle.fill" : "circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(complete ? Color.green : FoColors.field)
                        Text(step.title).font(.inter(14)).lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SidebarButtonStyle())
                .disabled(complete)
                .accessibilityValue(complete ? "Done" : "Not done")
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .background(FoColors.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

/// The rail's top button: the Wajo mark, which becomes the open-sidebar icon on hover (Fo web).
private struct RailToggle: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                WajoMark(size: 16).opacity(hovering ? 0 : 1)
                Image(systemName: "sidebar.left").font(.system(size: 14)).opacity(hovering ? 1 : 0)
            }
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.15), value: hovering)
        }
        .buttonStyle(SidebarButtonStyle())
        .onHover { hovering = $0 }
        .accessibilityLabel("Show sidebar")
        .help("Show sidebar (⌘B)")
    }
}
