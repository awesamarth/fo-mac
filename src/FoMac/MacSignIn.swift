import AppKit
import AuthenticationServices
import FoCore
import Observation
import OSLog
import SwiftUI

@MainActor
@Observable
final class MacSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var browser: ASWebAuthenticationSession?
    private var anchor: NSWindow?
    private var generation = UUID()
    private let auth = NativeAuthClient()
    private let credentials = MacSignIn.sessionStore()
    private let log = Logger(subsystem: "io.github.awesamarth.fo", category: "SignIn")

    private(set) var workspace: ChatStore?
    private(set) var accountStore: AccountStore?
    private(set) var restoring = true
    private(set) var busy = false
    private(set) var message: String?
    var canSignOut: Bool { !busy && workspace?.hasActiveRun == false }

    func restore() async {
        guard restoring, !busy else { return }
        busy = true
        defer { restoring = false; busy = false }
        do {
            if try await credentials.restore() { openWorkspace() }
        } catch {
            message = "Couldn’t read your saved session from Keychain."
        }
    }

    func start() {
        guard !restoring, !busy, workspace == nil else { return }
        message = nil
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow
                ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else {
            log.notice("No visible workspace window for sign-in.")
            message = NativeAuthFailure.unavailable.errorDescription
            return
        }
        do {
            let attempt = try NativeSignInAttempt()
            let ticket = UUID()
            generation = ticket
            let completion = BrowserAuthHandoff.completion { [weak self] url, error in
                guard let self, generation == ticket else { return }
                browser = nil
                anchor = nil
                guard let url else {
                    busy = false
                    if let error = error as NSError? {
                        // Domain/code only: never log callback URLs, credentials, or provider text.
                        log.notice("Browser handoff ended: \(error.domain, privacy: .public) / \(error.code, privacy: .public)")
                    }
                    if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                        message = NativeAuthFailure.unavailable.errorDescription
                    }
                    return
                }
                Task { await complete(url, attempt: attempt) }
            }
            let signIn = ASWebAuthenticationSession(url: try attempt.startURL(),
                                                    callback: .customScheme(NativeSignInAttempt.callbackScheme),
                                                    completionHandler: completion)
            anchor = window
            browser = signIn
            busy = true
            signIn.presentationContextProvider = self
            // The system owns the login UI and authorizes its own callback. No global URL handler is installed.
            if !signIn.start() {
                log.notice("AuthenticationServices did not start the browser handoff.")
                generation = UUID()
                browser = nil
                anchor = nil
                busy = false
                message = NativeAuthFailure.unavailable.errorDescription
            }
        } catch {
            message = NativeAuthFailure.unavailable.errorDescription
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor ?? NSApp.keyWindow ?? NSWindow()
    }

    private func complete(_ url: URL, attempt: NativeSignInAttempt) async {
        defer { busy = false }
        do {
            let session = try await auth.redeem(callback: url, attempt: attempt)
            if !(await credentials.install(session)) {
                message = "Couldn’t save your session to Keychain. You may need to sign in next time."
            }
            openWorkspace()
        } catch {
            message = (error as? NativeAuthFailure)?.errorDescription ?? "Couldn’t connect to Wajo. Try again."
        }
    }

    private static func sessionStore() -> NativeSessionStore {
        let keychain = "io.github.awesamarth.fo.session"
        #if DEBUG
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = support.appendingPathComponent("Fo", isDirectory: true)
        // The app used to be called "Fo Mac"; bring an existing debug session across once.
        let old = support.appendingPathComponent("Fo Mac/native-session.json")
        let file = folder.appendingPathComponent("native-session.json")
        if !FileManager.default.fileExists(atPath: file.path), FileManager.default.fileExists(atPath: old.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? FileManager.default.moveItem(at: old, to: file)
        }
        return NativeSessionStore(file: file,
                                  migratingKeychainService: keychain)
        #else
        return NativeSessionStore(keychainService: keychain)
        #endif
    }

    private func openWorkspace() {
        let service = NativeChatService(credentials: credentials, tap: Self.developerTap())
        #if DEBUG
        // `--probe <list> --dump-shapes <dir>`: GET each "host path" line and save its redacted shape.
        let arguments = ProcessInfo.processInfo.arguments
        if let flag = arguments.firstIndex(of: "--probe"), arguments.indices.contains(flag + 1),
           let out = arguments.firstIndex(of: "--dump-shapes").flatMap({ arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }),
           let list = try? String(contentsOfFile: arguments[flag + 1], encoding: .utf8) {
            Task.detached {
                for (index, line) in list.split(separator: "\n").enumerated() {
                    var parts = line.split(separator: " ", maxSplits: 1).map(String.init)
                    var method = "GET"
                    if parts.first == "POST", parts.count == 2 {
                        method = "POST"
                        parts = parts[1].split(separator: " ", maxSplits: 1).map(String.init)
                    }
                    guard parts.count == 2 else { continue }
                    let (status, body) = await service.debugRequest(method, host: parts[0], path: parts[1])
                    let shape = (status >= 400 ? body : JSONShape.redact(body)) ?? Data("<\(body.count) bytes, not JSON>".utf8)
                    var header = Data("// \(status) \(parts[0])\(parts[1])\n".utf8)
                    header.append(shape)
                    let name = String(format: "probe-%03d.json", index)
                    try? header.write(to: URL(fileURLWithPath: out).appendingPathComponent(name))
                }
                try? Data().write(to: URL(fileURLWithPath: out).appendingPathComponent("probe-done"))
            }
        }
        #endif
        let store = ChatStore(service: service)
        #if DEBUG
        // Test hook: `--attach-draft <file>` puts one file in the new-chat draft. Nothing is sent automatically.
        if let flag = arguments.firstIndex(of: "--attach-draft"), arguments.indices.contains(flag + 1) {
            store.attach([URL(fileURLWithPath: arguments[flag + 1])])
        }
        #endif
        workspace = store
        accountStore = AccountStore(api: service)
    }

    /// Debug builds launched with `--dump-shapes <dir>` save redacted payload shapes there. Never on by default.
    private static func developerTap() -> NativeChatService.Tap? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--dump-shapes"), arguments.indices.contains(flag + 1) else { return nil }
        let folder = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let counter = Counter()
        return { kind, payload in
            guard let shape = JSONShape.redact(payload) else { return }
            let name = String(format: "%04d-%@.json", counter.next(), kind)
            try? shape.write(to: folder.appendingPathComponent(name), options: .atomic)
        }
        #else
        return nil
        #endif
    }

    func dismissMessage() { message = nil }

    func signOut() async {
        guard canSignOut else { return }
        busy = true
        defer { busy = false }
        message = nil
        do {
            let result = try await credentials.signOut()
            workspace = nil
            accountStore = nil
            if result == .serverUnreachable {
                message = "Signed out on this Mac. Couldn’t end the server session."
            }
        } catch {
            message = "Couldn’t remove your session from Keychain. You’re still signed in."
        }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}

struct AccountView: View {
    let account: MacSignIn

    var body: some View {
        VStack(spacing: 14) {
            FoAvatar(size: 72)
            Text("Fo").font(.inter(28, .semibold))
            Text("Your conversations, on your Mac.").font(.inter(15)).foregroundStyle(FoColors.muted)
            if account.restoring {
                ProgressView().controlSize(.small).padding(.top, 8).accessibilityLabel("Checking your session")
            } else {
                Button { account.start() } label: {
                    Text(account.busy ? "Signing in…" : "Sign in to Fo")
                        .font(.inter(15, .medium))
                        .foregroundStyle(FoColors.canvas)
                        .padding(.horizontal, 22)
                        .frame(height: 40)
                        .background(FoColors.text, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(account.busy)
                .opacity(account.busy ? 0.6 : 1)
                .padding(.top, 8)
                if let message = account.message {
                    Text(message).font(.inter(13)).foregroundStyle(FoColors.muted)
                }
            }
        }
        .foregroundStyle(FoColors.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FoColors.canvas)
        .overlay(alignment: .topLeading) {
            HStack(spacing: 8) {
                WajoMark(size: 18)
                Text("Wajo").font(.inter(20, .semibold))
            }
            .foregroundStyle(FoColors.text)
            .padding(.leading, 24)
            .padding(.top, 48)
        }
        .ignoresSafeArea()
        .task { await account.restore() }
    }
}
