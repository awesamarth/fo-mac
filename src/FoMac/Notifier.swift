import AppKit
import FoCore
import UserNotifications

/// Mac notifications, as Fo web describes them in Settings › Notifications: tell you when an agent finishes, or
/// stops and needs you, while you're in another app. Clicking one opens that chat.
///
/// - Replies to messages sent from this Mac come straight from the run (with the reply text).
/// - Everything else (scheduled tasks, Fo reaching out, other devices, "needs you" items) comes from the same
///   home data Fo web uses, checked every 30 seconds while Fo Mac isn't the active app.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    private weak var store: ChatStore?
    private weak var account: AccountStore?
    private var openChat: ((String) -> Void)?
    private var loop: Task<Void, Never>?
    /// Last activity time seen per session, and "needs you" items already known.
    private var seenActivity: [String: Date] = [:]
    private var seenNeeds: Set<String> = []
    private var baselined = false
    /// Sessions this Mac just notified about directly, so the poll doesn't repeat them.
    private var recentlyNotified: [String: Date] = [:]

    private var finishedRuns: Bool { UserDefaults.standard.object(forKey: "notify.finishedRuns") as? Bool ?? true }
    private var sound: Bool { UserDefaults.standard.object(forKey: "notify.sound") as? Bool ?? true }

    func start(store: ChatStore, account: AccountStore?, openChat: @escaping (String) -> Void) {
        self.store = store
        self.account = account
        self.openChat = openChat
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        Task {
            if await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
        }
        store.onReplyFinished = { [weak self] id, text in self?.replyFinished(id, text) }
        Self.installChime()
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    // MARK: Sources

    private func replyFinished(_ id: String, _ text: String) {
        guard finishedRuns, !looking(at: id) else { return }
        recentlyNotified[id] = .now
        let title = store?.conversations.first { $0.id == id }.map { $0.untitled ? "Fo" : $0.title } ?? "Fo"
        post(id: "reply-\(id)-\(Date.now.timeIntervalSince1970)", title: title, body: Self.preview(text) ?? "Fo replied.", session: id)
    }

    private func poll() async {
        guard let account else { return }
        // The app refreshes home itself while it's in front; in the background this keeps it current.
        if !NSApp.isActive { await account.refreshHome() }
        let away = !NSApp.isActive

        for item in account.needsYou where !seenNeeds.contains(item.id) {
            seenNeeds.insert(item.id)
            if baselined, away {
                post(id: "needs-\(item.id)", title: item.title, body: item.secondary ?? "Fo needs your input.", session: item.sessionID)
            }
        }

        for item in account.activity {
            guard let session = item.sessionID, let when = item.timestamp else { continue }
            let previous = seenActivity[session]
            seenActivity[session] = when
            guard baselined, away, finishedRuns, let previous, when > previous.addingTimeInterval(1) else {
                if baselined, away, finishedRuns, previous == nil, when > Date.now.addingTimeInterval(-120) {
                    notifyActivity(item, session: session) // a brand-new chat, e.g. Fo reaching out
                }
                continue
            }
            notifyActivity(item, session: session)
        }
        baselined = true
        recentlyNotified = recentlyNotified.filter { $0.value > Date.now.addingTimeInterval(-180) }
    }

    private func notifyActivity(_ item: HomeItem, session: String) {
        guard recentlyNotified[session] == nil, item.status != .working else { return }
        recentlyNotified[session] = .now
        let body: String = switch item.status {
        case .didntFinish: "Didn't finish" + (item.secondary.map { ": \($0)" } ?? ".")
        default: item.secondary ?? "Fo finished."
        }
        post(id: "activity-\(session)-\(item.timestamp?.timeIntervalSince1970 ?? 0)", title: item.title, body: body, session: session)
    }

    // MARK: Posting and opening

    private func looking(at id: String) -> Bool {
        NSApp.isActive && store?.selectedID == id
    }

    private func post(id: String, title: String, body: String, session: String?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // Fo web's chime, played by macOS with the banner (so Focus and the system's sound settings apply).
        if sound { content.sound = Self.chimeSound }
        if let session { content.userInfo = ["sessionID": session] }
        content.threadIdentifier = session ?? "fo"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// Notification Center doesn't look inside the app bundle for a custom sound; it finds them in
    /// ~/Library/Sounds (shown by its log: a bundled name falls back to the default Tri-Tone). So Fo Mac keeps a
    /// copy of its chime there.
    private static let chimeName = "Fo Mac Chime.wav"
    private static var chimeSound: UNNotificationSound {
        installChime() ? UNNotificationSound(named: UNNotificationSoundName(chimeName)) : .default
    }

    @discardableResult
    private static func installChime() -> Bool {
        guard let source = Bundle.main.url(forResource: "fo-chime", withExtension: "wav"),
              let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return false }
        let folder = library.appendingPathComponent("Sounds", isDirectory: true)
        let target = folder.appendingPathComponent(chimeName)
        let files = FileManager.default
        if files.contentsEqual(atPath: source.path, andPath: target.path) { return true }
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            if files.fileExists(atPath: target.path) { try files.removeItem(at: target) }
            try files.copyItem(at: source, to: target)
            return true
        } catch {
            return false
        }
    }

    /// The first lines of a reply, without Markdown symbols.
    static func preview(_ text: String) -> String? {
        let plain = text
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"[*_`#>]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty else { return nil }
        return plain.count > 180 ? String(plain.prefix(179)) + "…" : plain
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let session = response.notification.request.content.userInfo["sessionID"] as? String
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.canBecomeMain && $0.isVisible }?.makeKeyAndOrderFront(nil)
            if let session { openChat?(session) }
        }
    }

    /// While Fo Mac is in front, the chat itself shows what happened.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.content.userInfo["debugSound"] != nil ? [.banner, .sound] : []
    }

    #if DEBUG
    /// Debug only: `--test-notification-sound <name>` posts one notification using that sound name.
    func postSoundTest(_ name: String) {
        let content = UNMutableNotificationContent()
        content.title = "Fo Mac sound test"
        content.body = name
        content.sound = UNNotificationSound(named: UNNotificationSoundName(name))
        content.userInfo = ["debugSound": name]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "sound-test-\(Date.now.timeIntervalSince1970)", content: content, trigger: nil))
    }
    #endif
}
