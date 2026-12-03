import AppKit
import AuthenticationServices
import FoCore
import SwiftUI
import WebKit

// Flows that Fo web runs on its own pages, done inside the app instead of opening the browser.

extension Notification.Name {
    /// Posted after the account is deleted, so the app signs out.
    static let foAccountDeleted = Notification.Name("foAccountDeleted")
    /// Getting started's "Connect your phone".
    static let foConnectPhone = Notification.Name("foConnectPhone")
}

/// Set when "Connect your phone" is chosen before General settings is on screen.
@MainActor enum PendingPhoneSheet { static var requested = false }

// MARK: In-app web sheet

/// A visible web page inside the app (provider sign-in for a connection, a bank's card check). It closes itself
/// when the page lands on `callbackScheme`, handing that URL back.
struct WebSheet: View {
    let title: String
    let url: URL
    let callbackScheme: String
    let onFinish: (URL?) -> Void
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.inter(15, .semibold))
                if loading { ProgressView().controlSize(.small).padding(.leading, 6) }
                Spacer()
                Button("Cancel") { onFinish(nil) }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16).frame(height: 48)
            Divider()
            WebPage(url: url, callbackScheme: callbackScheme, loading: $loading, onCallback: { onFinish($0) })
        }
        .frame(width: 560, height: 680)
    }
}

private struct WebPage: NSViewRepresentable {
    let url: URL
    let callbackScheme: String
    @Binding var loading: Bool
    let onCallback: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.load(URLRequest(url: url))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let parent: WebPage
        init(_ parent: WebPage) { self.parent = parent }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if let url = action.request.url, url.scheme?.lowercased() == parent.callbackScheme.lowercased() {
                parent.onCallback(url)
                return .cancel
            }
            return .allow
        }

        // Pop-up windows (some sign-in pages open one) load in the same sheet.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.targetFrame == nil { webView.load(action.request) }
            return nil
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { parent.loading = true }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { parent.loading = false }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { parent.loading = false }
    }
}

/// Google refuses sign-in inside app web views, so Google connections use the system sign-in sheet.
@MainActor
final class SystemSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = SystemSignIn()
    private var session: ASWebAuthenticationSession?

    func start(_ url: URL, scheme: String, done: @escaping @MainActor (URL?) -> Void) {
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { callback, _ in
            Task { @MainActor in done(callback) }
        }
        session.presentationContextProvider = self
        self.session = session
        session.start()
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible } ?? NSWindow() }
    }
}

// MARK: Add a card

/// Web/Android's "Add payment method": Wajo creates a Stripe SetupIntent, the card goes straight to Stripe
/// (Wajo never sees the number), any bank check runs in an in-app sheet, then Wajo saves the card.
struct CardEntrySheet: View {
    let account: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var expiry = ""
    @State private var cvc = ""
    @State private var label = ""
    @State private var saving = false
    @State private var error: String?
    @State private var bankCheck: URL?
    @State private var pending: (id: String, secret: String)?

    private static let publishableKey = "pk_live_51TUAaMDRrZ7NLHDqKFP7n3CIFRJRpJfqISuosWmDIf1GOGyNTzUizPHyMJq4aqpBF3Jgc22ER37g5nG44uEs9xIy00iaFTKHDj"
    private static let returnScheme = "fo-mac-card"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add payment method").font(.inter(17, .semibold))
            Text("Your card details go straight to Stripe – Wajo never sees or stores the full number.")
                .font(.inter(13)).foregroundStyle(FoColors.muted)
            FieldLabel(label: "Card number") {
                PillField(placeholder: "1234 1234 1234 1234", text: $number)
                    .onChange(of: number) { _, new in number = Self.formatNumber(new) }
            }
            HStack(spacing: 12) {
                FieldLabel(label: "Expiry") {
                    PillField(placeholder: "MM / YY", text: $expiry)
                        .onChange(of: expiry) { _, new in expiry = Self.formatExpiry(new) }
                }
                FieldLabel(label: "CVC") {
                    PillField(placeholder: "123", text: $cvc)
                        .onChange(of: cvc) { _, new in cvc = String(new.filter(\.isNumber).prefix(4)) }
                }
            }
            FieldLabel(label: "Card name", hint: "Optional, e.g. Personal or Work.") { PillField(placeholder: "", text: $label) }
            if let error { Text(error).font(.inter(13)).foregroundStyle(FoColors.warning) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(saving ? "Saving…" : "Save card") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || !valid)
            }
        }
        .padding(22)
        .frame(width: 440)
        .sheet(item: Binding(get: { bankCheck.map(IdentifiedURL.init) }, set: { bankCheck = $0?.url })) { item in
            WebSheet(title: "Confirm with your bank", url: item.url, callbackScheme: Self.returnScheme) { _ in
                bankCheck = nil
                Task { await finishAfterBankCheck() }
            }
        }
    }

    private var digits: String { number.filter(\.isNumber) }
    private var expiryParts: (Int, Int)? {
        let d = expiry.filter(\.isNumber)
        guard d.count == 4, let m = Int(d.prefix(2)), let y = Int(d.suffix(2)), (1...12).contains(m) else { return nil }
        return (m, 2000 + y)
    }
    private var valid: Bool { (13...19).contains(digits.count) && expiryParts != nil && (3...4).contains(cvc.count) }

    static func formatNumber(_ text: String) -> String {
        let d = String(text.filter(\.isNumber).prefix(19))
        return stride(from: 0, to: d.count, by: 4).map { i in
            let start = d.index(d.startIndex, offsetBy: i)
            return String(d[start..<(d.index(start, offsetBy: 4, limitedBy: d.endIndex) ?? d.endIndex)])
        }.joined(separator: " ")
    }

    static func formatExpiry(_ text: String) -> String {
        let d = String(text.filter(\.isNumber).prefix(4))
        return d.count > 2 ? d.prefix(2) + " / " + d.dropFirst(2) : d
    }

    private func save() {
        guard let (month, year) = expiryParts else { return }
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                let secret = try await account.createCardSetupIntent()
                let id = String(secret.components(separatedBy: "_secret_").first ?? secret)
                pending = (id, secret)
                let result = try await Self.stripe("setup_intents/\(id)/confirm", [
                    "client_secret": secret,
                    "payment_method_data[type]": "card",
                    "payment_method_data[card][number]": digits,
                    "payment_method_data[card][exp_month]": String(month),
                    "payment_method_data[card][exp_year]": String(year),
                    "payment_method_data[card][cvc]": cvc,
                    "return_url": "\(Self.returnScheme)://done",
                ])
                try await handle(result)
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "Couldn't add your card. Try again."
            }
        }
    }

    private func handle(_ intent: [String: Any]) async throws {
        switch intent["status"] as? String {
        case "succeeded":
            try await finish()
        case "requires_action":
            let next = intent["next_action"] as? [String: Any]
            if let redirect = next?["redirect_to_url"] as? [String: Any], let link = (redirect["url"] as? String).flatMap(URL.init) {
                bankCheck = link
            } else {
                error = "Your bank needs a check this app can't show. Try another card."
            }
        default:
            let last = (intent["last_setup_error"] as? [String: Any])?["message"] as? String
            error = last ?? "Couldn't add your card. Try again."
        }
    }

    private func finishAfterBankCheck() async {
        guard let pending else { return }
        saving = true
        defer { saving = false }
        do {
            let intent = try await Self.stripe("setup_intents/\(pending.id)?client_secret=\(pending.secret)", nil)
            if intent["status"] as? String == "succeeded" { try await finish() }
            else { error = "Your bank didn't confirm the card. Try again." }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "Couldn't add your card. Try again."
        }
    }

    private func finish() async throws {
        guard let pending else { return }
        try await account.confirmCard(setupIntentID: pending.id)
        account.notice = "Payment method added"
        dismiss()
    }

    /// Calls Stripe's API with the publishable key, as Stripe's own app SDKs do.
    private static func stripe(_ path: String, _ form: [String: String]?) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://api.stripe.com/v1/" + path)!)
        request.setValue("Bearer \(publishableKey)", forHTTPHeaderField: "Authorization")
        if let form {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            request.httpBody = form.map { key, value in
                "\(key.addingPercentEncoding(withAllowedCharacters: allowed)!)=\(value.addingPercentEncoding(withAllowedCharacters: allowed)!)"
            }.joined(separator: "&").data(using: .utf8)
        }
        let (data, _) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if let failure = json["error"] as? [String: Any] {
            throw DictationFailure((failure["message"] as? String) ?? "Couldn't add your card. Try again.")
        }
        return json
    }
}

private struct IdentifiedURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

// MARK: Change phone

/// Android's phone sheet: Wajo gives a code, you text it to Fo from the phone you want to use, and the number
/// updates once the text arrives.
struct PhoneSheet: View {
    let account: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var code: String?
    @State private var error: String?
    @State private var verified = false
    @State private var startPhone = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(account.profile?.phone.isEmpty == false ? "Change your phone" : "Connect your phone").font(.inter(17, .semibold))
            if verified {
                Label("Verified", systemImage: "checkmark.circle.fill").font(.inter(15, .medium)).foregroundStyle(.green)
                Text(account.profile?.phone ?? "").font(.inter(15))
            } else if let code {
                Text("Text this code to Fo from the phone you want to use.").font(.inter(14)).foregroundStyle(FoColors.muted)
                Text(code)
                    .font(.system(size: 30, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(FoColors.field, in: RoundedRectangle(cornerRadius: 14))
                if let line = account.foPhone {
                    Text("Or text it to \(FoPanel.formatPhone(line)).").font(.inter(14)).foregroundStyle(FoColors.muted).textSelection(.enabled)
                    PillButton(title: "Open Messages", filled: true) {
                        let body = code.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? code
                        if let url = URL(string: "sms:\(line)&body=\(body)") { NSWorkspace.shared.open(url) }
                    }
                }
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for your text…").font(.inter(13)).foregroundStyle(FoColors.muted)
                }
            } else if let error {
                Text(error).font(.inter(14)).foregroundStyle(FoColors.muted)
            } else {
                ProgressView().controlSize(.small)
            }
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(22)
        .frame(width: 420)
        .task {
            startPhone = account.profile?.phone ?? ""
            await account.loadFoLine()
            do { code = try await account.startPhoneVerification().code }
            catch {
                let message = (error as? LocalizedError)?.errorDescription ?? ""
                self.error = message.localizedCaseInsensitiveContains("too many") || message.contains("429")
                    ? "Too many codes for now. Try again in a little while."
                    : "Text verification isn’t available right now. Try again later."
                return
            }
            // The number changes on Wajo's side once the text arrives.
            while !Task.isCancelled, !verified {
                try? await Task.sleep(for: .seconds(3))
                await account.reloadProfile()
                if let phone = account.profile?.phone, !phone.isEmpty, phone != startPhone { verified = true }
            }
        }
    }
}

// MARK: Delete account

/// Android's delete flow: check it can be deleted, ask why (optional), then type your email to confirm.
struct DeleteAccountSheet: View {
    let account: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var blockers: [String]?
    @State private var reason = ""
    @State private var typed = ""
    @State private var deleting = false
    @State private var error: String?

    private var email: String { account.profile?.email ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Delete your account?").font(.inter(17, .semibold))
            Text("This permanently deletes your agents, chats, memory, schedules, connected accounts and files. It can't be undone.")
                .font(.inter(14)).foregroundStyle(FoColors.muted).fixedSize(horizontal: false, vertical: true)
            if let blockers, !blockers.isEmpty {
                ForEach(blockers, id: \.self) { Text($0).font(.inter(14)).foregroundStyle(FoColors.warning) }
            } else if blockers == nil {
                ProgressView().controlSize(.small)
            } else {
                FieldLabel(label: "Why are you leaving? (optional)", hint: "It helps us make Wajo better.") {
                    PillField(placeholder: "", text: $reason)
                }
                FieldLabel(label: "Type \(email) to confirm") { PillField(placeholder: email, text: $typed) }
            }
            if let error { Text(error).font(.inter(13)).foregroundStyle(FoColors.warning) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(deleting ? "Deleting…" : "Delete account", role: .destructive) { delete() }
                    .disabled(deleting || blockers?.isEmpty != true || typed.trimmingCharacters(in: .whitespaces).lowercased() != email.lowercased())
            }
        }
        .padding(22)
        .frame(width: 440)
        .task {
            do {
                let check = try await account.deletionPreflight()
                blockers = check.deletable ? check.blockers.filter { _ in false } : (check.blockers.isEmpty ? ["Your account can't be deleted right now."] : check.blockers)
            } catch {
                self.error = "Couldn't check whether your account can be deleted"
                blockers = ["Try again later."]
            }
        }
    }

    private func delete() {
        deleting = true
        Task {
            do {
                try await account.deleteAccount(confirmEmail: email, reason: reason)
                dismiss()
                NotificationCenter.default.post(name: .foAccountDeleted, object: nil)
            } catch {
                self.error = "Couldn't delete your account. Try again."
            }
            deleting = false
        }
    }
}

// MARK: Fo MCP

/// Fo web's "Fo MCP" page (`/user/apps`): use Fo from ChatGPT, Claude or Claude Code, connected assistants,
/// and webhooks.
struct FoMCPSettings: View {
    let account: AccountStore
    @State private var app = "chatgpt"
    @State private var copied = false
    @State private var helpShown = false
    @State private var addingWebhook = false
    @State private var secret: (name: String, value: String)?
    @State private var revoking: AssistantConnection?
    @State private var deleting: UserWebhook?

    private static let serverURL = "https://mcp.api.wajo.ai/fo"
    private static let connectedHint = "You'll connect using your Wajo account."

    private struct Guide {
        let id, name: String
        let steps: [(String, String, (String, String)?)]
        let endpointLabel, endpoint, copyLabel, hint, helpLabel, helpTip, guide: String
    }

    private static let guides: [Guide] = [
        Guide(id: "chatgpt", name: "ChatGPT",
              steps: [("Open ChatGPT plugins", "Go to Plugins, Add → Add custom MCP server.", ("Open ChatGPT plugins", "https://chatgpt.com/plugins")),
                      ("Add Fo as a plugin", "Name it Fo, paste the server URL, then select OAuth.", nil),
                      ("Sign in with Wajo", "Choose Create as a plugin and complete authorization with Wajo. Review the tools, then pick Fo in your chat.", nil)],
              endpointLabel: "Server URL", endpoint: serverURL, copyLabel: "Copy URL",
              hint: "Paste this in ChatGPT when you add the plugin. \(connectedHint)",
              helpLabel: "Using a team workspace?",
              helpTip: "On Business plans only admins and owners can add custom MCP servers; Enterprise and Edu admins can allow chosen members.",
              guide: "https://developers.openai.com/plugins/deploy/connect-chatgpt"),
        Guide(id: "claude", name: "Claude",
              steps: [("Open Claude connectors", "Go to Customize → Connectors, then choose + → Add custom connector.", ("Open Claude", "https://claude.ai/settings/connectors")),
                      ("Add Fo as a connector", "Name it Fo, paste the server URL, then choose Add.", nil),
                      ("Sign in with Wajo", "Choose Connect and complete authorization with Wajo. Enable Fo from the connectors menu in your conversation.", nil)],
              endpointLabel: "Server URL", endpoint: serverURL, copyLabel: "Copy URL",
              hint: "Paste this in Claude when you add the connector. \(connectedHint)",
              helpLabel: "Using a team workspace?",
              helpTip: "On Team and Enterprise plans, an owner adds the custom connector in Organization settings → Connectors. Members can then connect their own Wajo accounts.",
              guide: "https://support.claude.com/en/articles/11175166-get-started-with-custom-connectors-using-remote-mcp"),
        Guide(id: "claude-code", name: "Claude Code",
              steps: [("Add Fo from your terminal", "Copy the command and run it in your terminal. You need Claude Code installed.", nil),
                      ("Authenticate in Claude Code", "Start Claude Code and enter /mcp. Select Fo and follow the authentication prompt.", nil),
                      ("Sign in with Wajo", "Complete sign-in in your browser, then return to Claude Code to use Fo.", nil)],
              endpointLabel: "Install command", endpoint: "claude mcp add --transport http fo \(serverURL)", copyLabel: "Copy command",
              hint: "Run this in your terminal, then enter /mcp in Claude Code to authenticate.",
              helpLabel: "Need to check the connection?",
              helpTip: "Enter /mcp in Claude Code to see the Fo server and its authentication status. If sign-in is incomplete, choose Fo and authenticate again.",
              guide: "https://code.claude.com/docs/en/mcp"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsHeading(title: "Fo in your other apps",
                            detail: "Connect your assistant to your Wajo account. Ask in ChatGPT or Claude, and Fo gets it done in the real world.")
            ThemeLikeTabs(selection: $app, options: Self.guides.map { ($0.id, $0.name) })
                .padding(.bottom, 20)
            if let guide = Self.guides.first(where: { $0.id == app }) { guideView(guide) }
            if !account.assistantConnections.isEmpty {
                SettingsDivider()
                SettingsHeading(title: "Connected assistants \(account.assistantConnections.count)",
                                detail: "Apps that can ask Fo to act through your Wajo account.")
                ForEach(account.assistantConnections) { connection in
                    HStack(spacing: 12) {
                        Text(connection.clientName.prefix(1).uppercased()).font(.inter(16, .medium)).frame(width: 44, height: 44)
                            .background(FoColors.field, in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(connection.clientName).font(.inter(15, .medium))
                            if let date = connection.createTime {
                                Text("Connected \(date.formatted(.relative(presentation: .named)))").font(.inter(13)).foregroundStyle(FoColors.muted)
                            }
                        }
                        Spacer()
                        PillButton(title: "Disconnect") { revoking = connection }
                    }
                    .padding(.vertical, 4)
                }
            }
            SettingsDivider()
            HStack(alignment: .top) {
                SettingsHeading(title: "Webhooks", detail: "Get a signed POST when Fo replies, a reminder fires, or Fo reaches out – for devices and integrations that can't poll. Reply text is capped at 2,000 characters; the event says when it was cut and names the run.")
                Spacer(minLength: 16)
                PillButton(title: "Add webhook") { addingWebhook = true }
            }
            if account.webhooks.isEmpty {
                Text(account.webhooksLoaded ? "No webhooks yet. Add one and Fo will post each event to your endpoint." : "")
                    .font(.inter(14)).foregroundStyle(FoColors.muted)
            }
            ForEach(account.webhooks) { webhookRow($0) }
        }
        .task { await account.loadFoMCP() }
        .sheet(isPresented: $addingWebhook) { WebhookSheet(account: account) { secret = $0 } }
        .sheet(item: Binding(get: { secret.map { SecretItem(name: $0.name, value: $0.value) } }, set: { if $0 == nil { secret = nil } })) {
            SecretSheet(item: $0) { secret = nil }
        }
        .alert("Disconnect \(revoking?.clientName ?? "")?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } })) {
            Button("Keep connected", role: .cancel) { revoking = nil }
            Button("Disconnect", role: .destructive) {
                if let id = revoking?.familyId { Task { await account.revokeAssistant(id) } }
                revoking = nil
            }
        } message: { Text("It can no longer ask Fo to act for you until you connect it again.") }
        .alert("Delete \(deleting?.name ?? "webhook")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Keep webhook", role: .cancel) { deleting = nil }
            Button("Delete", role: .destructive) {
                if let id = deleting?.id { Task { await account.deleteWebhook(id) } }
                deleting = nil
            }
        } message: { Text("Deliveries to this endpoint stop immediately. Its signing secret can't be reused; add the webhook again to get a new one.") }
    }

    private func guideView(_ guide: Guide) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(guide.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 14) {
                    Text("\(index + 1)").font(.inter(13, .semibold)).frame(width: 26, height: 26)
                        .background(FoColors.field, in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text(step.0).font(.inter(15, .medium))
                        Text(step.1).font(.inter(14)).foregroundStyle(FoColors.muted).fixedSize(horizontal: false, vertical: true)
                        if let link = step.2, let url = URL(string: link.1) {
                            Link(destination: url) {
                                Label(link.0, systemImage: "arrow.up.right").font(.inter(14, .medium))
                            }
                            .tint(FoColors.text).padding(.top, 2)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(guide.endpointLabel).font(.inter(13, .medium)).foregroundStyle(FoColors.muted)
                HStack(spacing: 10) {
                    Text(guide.endpoint).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(guide.endpoint, forType: .string)
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                    } label: {
                        Label(copied ? "Copied!" : guide.copyLabel, systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.inter(14, .medium)).padding(.horizontal, 14).frame(height: 34)
                            .background(FoColors.canvas, in: Capsule()).contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Text(guide.hint).font(.inter(13)).foregroundStyle(FoColors.muted)
            }
            .padding(18)
            .background(FoColors.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack(spacing: 16) {
                Button { withAnimation { helpShown.toggle() } } label: {
                    Label(guide.helpLabel, systemImage: helpShown ? "chevron.up" : "chevron.down").font(.inter(14, .medium))
                }
                .buttonStyle(.plain)
                Spacer()
                if let url = URL(string: guide.guide) {
                    Link(destination: url) { Label("Official setup guide", systemImage: "arrow.up.right").font(.inter(14, .medium)) }
                        .tint(FoColors.text)
                }
            }
            if helpShown {
                Text(guide.helpTip).font(.inter(14)).foregroundStyle(FoColors.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: app) { _, _ in helpShown = false; copied = false }
    }

    private func webhookRow(_ hook: UserWebhook) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(hook.name).font(.inter(15, .medium)).lineLimit(1)
                    if hook.disabled {
                        Text("Disabled").font(.inter(11, .medium)).padding(.horizontal, 6).frame(height: 18)
                            .background(FoColors.field, in: Capsule())
                    }
                }
                Text(hook.url).font(.system(size: 12, design: .monospaced)).foregroundStyle(FoColors.muted).lineLimit(1)
                HStack(spacing: 6) {
                    ForEach(hook.eventKinds, id: \.self) { kind in
                        Text(UserWebhook.events.first { $0.id == kind }?.title ?? kind)
                            .font(.inter(11, .medium)).padding(.horizontal, 6).frame(height: 20)
                            .overlay(Capsule().strokeBorder(FoColors.line, lineWidth: 1))
                            .fixedSize()
                    }
                }
                Text(status(hook)).font(.inter(13)).foregroundStyle(FoColors.muted)
            }
            Spacer()
            PillButton(title: "Send test") { Task { await account.testWebhook(hook.id) } }
            PillButton(title: "Delete", destructive: true) { deleting = hook }
        }
        .padding(14)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(FoColors.line, lineWidth: 1))
        .padding(.top, 10)
    }

    private func status(_ hook: UserWebhook) -> String {
        if hook.disabled {
            let reason = hook.disabledReason == "gone" ? "the endpoint answered 410 Gone"
                : hook.disabledReason == "unreachable" ? "every delivery failed for three days" : "disabled"
            return "Disabled: \(reason). Send a test to turn it back on."
        }
        var parts = ["last delivery \(hook.lastDeliveryAt.map { $0.formatted(.relative(presentation: .named)) } ?? "never")"]
        if hook.consecutiveFailures > 0 { parts.append("\(hook.consecutiveFailures) failed in a row") }
        if !hook.lastError.isEmpty { parts.append(hook.lastError) }
        return parts.joined(separator: " · ")
    }
}

/// The tile tabs web uses for ChatGPT / Claude / Claude Code (same look as the theme control, text only).
private struct ThemeLikeTabs: View {
    @Binding var selection: String
    let options: [(String, String)]
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, title in
                Button { withAnimation(.easeOut(duration: 0.18)) { selection = value } } label: {
                    Text(title).font(.inter(15, .medium)).foregroundStyle(FoColors.text)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background {
                            if selection == value {
                                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(FoColors.canvas)
                                    .matchedGeometryEffect(id: "tab", in: space)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .padding(4)
        .background(FoColors.field, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct WebhookSheet: View {
    let account: AccountStore
    let onSecret: ((name: String, value: String)) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var events: Set<String> = []
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a webhook").font(.inter(17, .semibold))
            Text("Fo will POST a signed event to this URL. You get the signing secret once, after saving.")
                .font(.inter(13)).foregroundStyle(FoColors.muted)
            FieldLabel(label: "Name") { PillField(placeholder: "e.g. living room lamp", text: $name) }
            FieldLabel(label: "Endpoint URL", hint: "Must be https and reachable from the internet.") {
                PillField(placeholder: "https://example.com/wajo", text: $url)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Events").font(.inter(14, .medium))
                ForEach(UserWebhook.events, id: \.id) { event in
                    Toggle(isOn: Binding(get: { events.contains(event.id) },
                                         set: { if $0 { events.insert(event.id) } else { events.remove(event.id) } })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(event.title).font(.inter(14))
                            Text(event.detail).font(.inter(12)).foregroundStyle(FoColors.muted)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
                Text("Nothing selected means every event.").font(.inter(12)).foregroundStyle(FoColors.muted)
            }
            if let error { Text(error).font(.inter(13)).foregroundStyle(FoColors.warning) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(saving ? "Saving…" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty || !url.lowercased().hasPrefix("https://"))
            }
        }
        .padding(22)
        .frame(width: 460)
    }

    private func save() {
        saving = true
        Task {
            do {
                let kinds = UserWebhook.events.map(\.id).filter(events.contains)
                let value = try await account.addWebhook(name: name.trimmingCharacters(in: .whitespaces),
                                                         url: url.trimmingCharacters(in: .whitespaces), events: kinds)
                dismiss()
                if !value.isEmpty { onSecret((name, value)) }
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "Couldn't add the webhook. Try again."
            }
            saving = false
        }
    }
}

private struct SecretItem: Identifiable {
    let name, value: String
    var id: String { value }
}

private struct SecretSheet: View {
    let item: SecretItem
    let close: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Signing secret for \(item.name)").font(.inter(17, .semibold))
            (Text("Save this secret now.").bold() + Text(" Your endpoint uses it to verify each delivery's webhook-signature header. It's shown only once – if you lose it, delete this webhook and add it again."))
                .font(.inter(13)).foregroundStyle(FoColors.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(item.value).font(.system(size: 13, design: .monospaced)).textSelection(.enabled).lineLimit(2)
                Spacer()
                Button(copied ? "Copied!" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.value, forType: .string)
                    copied = true
                }
            }
            .padding(14).background(FoColors.field, in: RoundedRectangle(cornerRadius: 12))
            HStack { Spacer(); Button("I've saved it – close") { close() }.keyboardShortcut(.defaultAction) }
        }
        .padding(22)
        .frame(width: 460)
    }
}
