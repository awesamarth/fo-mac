import Foundation
import Observation

/// Everything outside the transcript: profile, home, settings, Discover. Reads Wajo's native user and agent APIs.
@MainActor
@Observable
public final class AccountStore {
    private let api: any WajoAPI

    public private(set) var profile: UserProfile?
    public private(set) var plan: PlanInfo?
    public private(set) var memberSince: Date?
    public private(set) var userID: String?

    // Home
    public private(set) var suggestions: [Suggestion] = []
    public private(set) var needsYou: [HomeItem] = []
    public private(set) var activity: [HomeItem] = []
    public private(set) var homeLoaded = false
    public private(set) var checklist: [ChecklistStep: Bool] = [:]

    // Fo panel
    public private(set) var foEmail: String?
    public private(set) var foPhone: String?
    public private(set) var madeByFo: [MadeByFo] = []

    // Settings
    public private(set) var invite: InviteInfo?
    public private(set) var contacts: [Contact] = []
    public private(set) var connections: [ConnectionItem] = []
    public private(set) var sendPermissions: [SendPermission] = []
    public private(set) var secondaryEmails: [(email: String, verified: Bool)] = []
    public private(set) var productNews = true
    public private(set) var dictationLanguage = ""
    public private(set) var webWidget: WebWidget?
    /// True once loading finished and there's no widget yet (web shows "Set up website chat").
    public private(set) var webWidgetMissing = false
    public private(set) var cards: [PaymentCard] = []
    /// Gift balance from Wajo (`/v1/me/agent-credits`), in cents.
    public private(set) var creditCents: Int?
    public private(set) var assistantConnections: [AssistantConnection] = []
    public private(set) var webhooks: [UserWebhook] = []
    public private(set) var webhooksLoaded = false

    // Profile page and Discover
    public private(set) var followers = 0
    public private(set) var following = 0
    public private(set) var promptCount = 0
    public private(set) var joinedMonth = ""
    public private(set) var impact: FoImpact?
    public private(set) var foType: FoTypeInfo?
    public private(set) var feed: [Fompt] = []
    public private(set) var myPrompts: [Fompt] = []
    public private(set) var savedPrompts: [Fompt] = []

    public private(set) var loadError: String?
    public var notice: String?

    public init(api: any WajoAPI) { self.api = api }

    // MARK: Refresh

    /// Profile, plan, and home. Runs on launch, ⌘R, and whenever Fo Mac becomes active.
    public func refresh() async {
        async let profileJSON = try? api.get(.user, "/v1/users/me/profile")
        async let planJSON = try? api.get(.user, "/v1/users/me/plan")
        async let accountJSON = try? api.get(.user, "/v1/users/me/account")
        async let inviteJSON = try? api.post(.user, "/v1/users/me/inviteCode")
        async let grantsJSON = try? api.get(.user, "/v1/users/me/oauth/grants")
        await refreshHome()
        if let json = await profileJSON { profile = UserProfile(json); loadError = nil } else if profile == nil {
            loadError = "Couldn’t load your profile."
        }
        if let json = await planJSON { plan = PlanInfo(json) }
        if let json = await accountJSON { memberSince = json["memberSince"]?.date }
        if let json = await inviteJSON { invite = InviteInfo(json) }
        let grants = await grantsJSON?["grants"]?.array ?? []
        if let tag = profile?.foTag, !tag.isEmpty {
            foEmail = "\(tag)@fo.wajo.ai"
            if userID == nil, let view = try? await api.get(.user, "/v1/users/fo-profile:view?foTag=\(Self.query(tag))") {
                applyPublicView(view)
            }
        }
        // Only steps that need an expensive check are remembered; the rest come from live data each time.
        let remembered = Set(UserDefaults.standard.stringArray(forKey: "checklist.remembered") ?? [])
        var steps: [ChecklistStep: Bool] = [
            .firstChat: !activity.isEmpty,
            .connectGoogle: grants.contains { $0["providerName"]?.string == "google" },
            .connectPhone: profile?.phoneVerified == true,
            .callFo: channels.contains { $0.contains("PHONE") || $0.contains("VOICE") || $0.contains("CALL") },
            .emailFo: channels.contains { $0.contains("EMAIL") },
            .inviteFriend: invite?.invitees.contains(where: \.joined) == true,
        ]
        for step in ChecklistStep.allCases where remembered.contains(step.rawValue) { steps[step] = true }
        checklist = steps
        if steps[.emailFo] != true { Task { await detectEmailToFo() } }
    }

    /// Wajo marks mail you sent Fo as `system:inbound_email` events (Android `gq1`). Checked once, then remembered.
    private func detectEmailToFo() async {
        let ids = activity.compactMap(\.sessionID).prefix(12)
        let found = await withTaskGroup(of: Bool.self) { group in
            for id in ids {
                group.addTask { [api] in
                    let events = try? await api.get(.agent, "/v1/sessions/\(id)/events")
                    return events?["events"]?.array.contains { $0["author"]?.string == "system:inbound_email" } ?? false
                }
            }
            for await hit in group where hit { group.cancelAll(); return true }
            return false
        }
        guard found else { return }
        checklist[.emailFo] = true
        var remembered = Set(UserDefaults.standard.stringArray(forKey: "checklist.remembered") ?? [])
        remembered.insert(ChecklistStep.emailFo.rawValue)
        UserDefaults.standard.set(Array(remembered), forKey: "checklist.remembered")
    }

    private var channels: [String] = []

    public func refreshHome() async {
        let open = "statuses=ATTENTION_STATUS_OPEN&pageSize=50"
        async let suggested = try? api.get(.agent, "/v1/attention:mine?\(open)&kinds=ATTENTION_KIND_SUGGESTED_ACTION")
        async let blocking = try? api.get(.agent, "/v1/attention:mine?\(open)&kinds=ATTENTION_KIND_BLOCKING_QUESTION"
            + "&kinds=ATTENTION_KIND_PURCHASE_APPROVAL&kinds=ATTENTION_KIND_CREDENTIAL_FIX")
        async let recent = try? api.get(.agent, "/v1/sessions:recent?page_size=30&self_only=true")
        if let json = await suggested {
            suggestions = json["items"]?.array.compactMap { item -> Suggestion? in
                guard let id = item["id"]?.string, let title = item["title"]?.nonEmpty else { return nil }
                return Suggestion(id: id, title: title, prompt: item["suggestedPrompt"]?.nonEmpty ?? title,
                                  category: item["category"]?.string ?? "", slot: item["suggestionSlot"]?.int ?? 99)
            }.sorted { $0.slot < $1.slot } ?? []
        }
        if let json = await blocking {
            needsYou = json["items"]?.array.compactMap { item -> HomeItem? in
                guard let id = item["id"]?.string else { return nil }
                return HomeItem(id: id, status: .needsYou, title: item["title"]?.nonEmpty ?? "Fo needs your input",
                                secondary: item["summary"]?.nonEmpty ?? item["source"]?.nonEmpty,
                                timestamp: item["createdAt"]?.date, sessionID: item["sessionId"]?.nonEmpty)
            } ?? []
        }
        if let json = await recent {
            let sessions = json["sessions"]?.array ?? []
            channels = sessions.compactMap { $0["channel"]?.string }
            activity = sessions.compactMap { s -> HomeItem? in
                guard let id = s["sessionId"]?.string, s["system"]?.bool != true else { return nil }
                let status: HomeItem.Status = switch s["latestRunStatus"]?.string ?? "" {
                case "running": .working
                case "completed": .done
                case "": .done
                default: .didntFinish
                }
                return HomeItem(id: id, status: status, title: s["sessionName"]?.nonEmpty ?? "Untitled chat",
                                secondary: s["summary"]?.nonEmpty, timestamp: s["lastActivityAt"]?.date, sessionID: id)
            }
        }
        homeLoaded = true
    }

    /// The Fo panel: phone line and recent things Fo made, gathered from recent chats.
    /// Your own line to Fo (Android `resolveOwnerTextLine`), not one of the agent's pooled numbers.
    public func loadFoLine() async {
        if foPhone == nil, let agent = try? await (api as? NativeChatService)?.agentID(),
           let json = try? await api.post(.agent, "/v1/agents/\(agent):resolveOwnerTextLine") {
            foPhone = json["lineE164"]?.nonEmpty
        }
    }

    public func loadFoPanel(recentSessions: [String]) async {
        await loadFoLine()
        let recentSessions = Array(Set(recentSessions + activity.compactMap(\.sessionID)))
        var made: [MadeByFo] = []
        await withTaskGroup(of: [MadeByFo].self) { group in
            for session in recentSessions.prefix(30) {
                group.addTask { [api] in
                    guard let json = try? await api.get(.agent, "/v1/sessions/\(session)/artifacts"),
                          let data = try? JSONSerialization.data(withJSONObject: ["events": []]),
                          let encoded = try? JSONEncoder().encode(EncodableJSON(json)),
                          let page = try? NativeHistory.decode(events: data, artifacts: encoded) else { return [] }
                    let dates = Dictionary(json["artifacts"]?.array.compactMap { a in a["id"]?.string.map { ($0, a["createdAt"]?.date) } } ?? [],
                                           uniquingKeysWith: { a, _ in a })
                    return page.messages.compactMap { message -> MadeByFo? in
                        guard let card = message.card else { return nil }
                        let artifactID = String(message.id.dropFirst("artifact-".count))
                        let date = dates[artifactID] ?? nil
                        switch card {
                        case .call(let call):
                            return MadeByFo(id: message.id, title: "Outbound Call",
                                            detail: "Call · \(call.completed ? "completed" : "not connected")", card: card,
                                            date: call.startedAt ?? date)
                        case .file(let file):
                            let size = file.byteSize.map { " · \(ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file))" } ?? ""
                            return MadeByFo(id: message.id, title: file.filename, detail: file.kindLabel + size, card: card, date: date)
                        case .page(let page):
                            return MadeByFo(id: message.id, title: page.title, detail: "Page", card: card, date: date)
                        case .notice:
                            return nil
                        }
                    }
                }
            }
            for await items in group { made += items }
        }
        madeByFo = made.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    // MARK: Profile page

    private func applyPublicView(_ view: JSONValue) {
        userID = view["peer"]?["userId"]?.string
        followers = view["counts"]?["followers"]?.int ?? 0
        following = view["counts"]?["following"]?.int ?? 0
        promptCount = view["counts"]?["fompts"]?.int ?? 0
        joinedMonth = view["joinedMonth"]?.date.map { date in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            let parts = calendar.dateComponents([.year, .month], from: date)
            return "\(calendar.standaloneMonthSymbols[(parts.month ?? 1) - 1]) \(parts.year ?? 0)"
        } ?? view["joinedMonth"]?.string ?? ""
    }

    public func loadProfilePage() async {
        if let tag = profile?.foTag, let view = try? await api.get(.user, "/v1/users/fo-profile:view?foTag=\(Self.query(tag))") {
            applyPublicView(view)
        }
        guard let userID else { return }
        async let impactJSON = try? api.get(.agent, "/v1/users/\(userID)/time-saved")
        async let typeJSON = try? api.get(.agent, "/v1/users/\(userID)/fo-type")
        async let promptsJSON = try? api.get(.user, "/v1/users/fompts:byProfile?userId=\(userID)")
        if let json = await impactJSON {
            impact = FoImpact(hoursSaved: json["hoursSaved"]?.number ?? 0, tasksDone: json["tasksDone"]?.int ?? 0,
                              hasData: json["hasData"]?.bool ?? false)
        }
        if let json = await typeJSON, let key = FoTypeInfo.key(json["type"]?.string ?? json["seenType"]?.string) {
            foType = FoTypeInfo(key: key, guessKey: FoTypeInfo.key(json["guess"]?.string))
        }
        if let json = await promptsJSON { myPrompts = json["fompts"]?.array.compactMap(Fompt.init) ?? [] }
    }

    /// Android `FoTypeRevealBody(guess)`: reveal your Fo type after guessing it.
    @discardableResult
    public func revealFoType(guess: String?) async -> Bool {
        await perform {
            let kind: (any Sendable)? = guess.map { "FO_TYPE_KIND_" + $0.uppercased() }
            _ = try await api.post(.agent, "/v1/users/me/fo-type:reveal", kind.map { ["guess": $0] } ?? [:])
            await refreshProfile()
            await loadProfilePage()
        }
    }

    /// Fo web's Discover sort: Top (server default), Most viewed, Most used.
    public enum FeedSort: String, CaseIterable, Sendable {
        case top = "FEED_SORT_TOP", views = "FEED_SORT_VIEWS", uses = "FEED_SORT_USES"
        public var label: String { switch self { case .top: "Top"; case .views: "Most viewed"; case .uses: "Most used" } }
    }

    public func loadFeed(query: String = "", sort: FeedSort = .top) async {
        var path = "/v1/users/fompts:feed?page_size=25"
        if !query.isEmpty { path += "&query=\(Self.query(query))" }
        if sort != .top { path += "&sort=\(sort.rawValue)" }
        do {
            feed = try await api.get(.user, path)["fompts"]?.array.compactMap(Fompt.init) ?? []
        } catch {
            notice = "Couldn’t load Discover."
        }
    }

    /// Fo web's Saved tab (Android `listMyLikedFompts`).
    public func loadSaved() async {
        do {
            savedPrompts = try await api.get(.user, "/v1/users/me/fompt-likes?page_size=25")["fompts"]?.array
                .compactMap(Fompt.init).map { var f = $0; f.saved = true; return f } ?? []
        } catch {
            notice = "Couldn’t load saved prompts."
        }
    }

    /// Fo web's bookmark: save (like) or unsave a prompt. Updates every list optimistically, and reverts on failure.
    public func setSaved(_ prompt: Fompt, _ saved: Bool) async {
        func apply(_ value: Bool) {
            for i in feed.indices where feed[i].id == prompt.id { feed[i].saved = value }
            for i in myPrompts.indices where myPrompts[i].id == prompt.id { myPrompts[i].saved = value }
            if value {
                if !savedPrompts.contains(where: { $0.id == prompt.id }) { var f = prompt; f.saved = true; savedPrompts.insert(f, at: 0) }
            } else {
                savedPrompts.removeAll { $0.id == prompt.id }
            }
        }
        apply(saved)
        do {
            if saved {
                _ = try await api.post(.user, "/v1/users/me/fompt-likes", ["shareSlug": prompt.shareSlug])
            } else {
                _ = try await api.post(.user, "/v1/users/me/fompt-likes:unlike",
                                       ["ref": ["ownerUserId": prompt.ownerUserID, "fomptId": prompt.id]])
            }
        } catch {
            apply(!saved)
            notice = saved ? "Couldn’t save that prompt." : "Couldn’t remove that prompt."
        }
    }

    // MARK: Settings loaders

    public func loadContacts() async {
        if let json = try? await api.get(.user, "/v1/users/me/contacts") {
            contacts = json["contacts"]?.array.map(Contact.init) ?? []
        }
    }

    public func loadConnections() async {
        async let providersJSON = try? api.get(.user, "/v1/oauth/providers")
        async let grantsJSON = try? api.get(.user, "/v1/users/me/oauth/grants")
        async let connectorsJSON = try? api.get(.agent, "/v1/connectors")
        async let mcpJSON = try? api.get(.agent, "/v1/mcp-servers")
        let grants = await grantsJSON?["grants"]?.array ?? []
        var byProvider: [String: [JSONValue]] = [:]
        for grant in grants { if let name = grant["providerName"]?.string { byProvider[name, default: []].append(grant) } }
        var items: [ConnectionItem] = []
        var seen = Set<String>()
        for p in await providersJSON?["providers"]?.array ?? [] {
            guard let name = p["name"]?.string, seen.insert(name.lowercased()).inserted else { continue }
            let mine = byProvider[name] ?? []
            items.append(ConnectionItem(id: "oauth:\(name)", name: Self.displayName(p["displayName"]?.nonEmpty ?? name),
                                        tagline: Self.tagline(name), kind: .oauth(providerName: name),
                                        accounts: mine.compactMap { $0["accountLabel"]?.nonEmpty },
                                        needsReconnect: mine.contains { $0["needsReconnect"]?.bool == true }))
        }
        for (name, mine) in byProvider where !seen.contains(name.lowercased()) {
            seen.insert(name.lowercased())
            items.append(ConnectionItem(id: "oauth:\(name)", name: mine.first?["providerDisplayName"]?.nonEmpty ?? name.capitalized,
                                        tagline: Self.tagline(name), kind: .oauth(providerName: name),
                                        accounts: mine.compactMap { $0["accountLabel"]?.nonEmpty }, needsReconnect: false))
        }
        for c in await connectorsJSON?["connectors"]?.array ?? [] {
            guard let id = c["id"]?.string, let name = c["metadata"]?["display_name"]?.nonEmpty ?? c["name"]?.nonEmpty,
                  seen.insert(name.lowercased()).inserted else { continue }
            items.append(ConnectionItem(id: "connector:\(id)", name: name,
                                        tagline: c["metadata"]?["tagline"]?.nonEmpty ?? c["description"]?.string ?? "",
                                        kind: .connector(id), accounts: [], needsReconnect: false))
        }
        for m in await mcpJSON?["mcpServers"]?.array ?? [] {
            guard let id = m["id"]?.string, let name = m["name"]?.nonEmpty, seen.insert(name.lowercased()).inserted else { continue }
            items.append(ConnectionItem(id: "mcp:\(id)", name: name, tagline: Self.tagline(name.lowercased()),
                                        kind: .mcp(id), accounts: [], needsReconnect: false))
        }
        connections = items.sorted { ($0.accounts.isEmpty ? 1 : 0, $0.name.lowercased()) < ($1.accounts.isEmpty ? 1 : 0, $1.name.lowercased()) }
    }

    public func loadWebWidget() async {
        do {
            webWidget = WebWidget(json: try await api.get(.agent, "/v1/webWidgets:mine"))
            webWidgetMissing = webWidget == nil
        } catch let error as WajoAPIError where error.status == 404 {
            webWidget = nil
            webWidgetMissing = true
        } catch {}
    }

    /// Creates the widget (web's "Set up website chat").
    @discardableResult
    public func createWebWidget() async -> Bool {
        await perform {
            webWidget = WebWidget(json: try await api.post(.agent, "/v1/webWidgets:create"))
            if webWidget == nil { await loadWebWidget() }
            webWidgetMissing = webWidget == nil
        }
    }

    /// Web's update call: any of `enabled`, `faq`, `name`, `confirmOrigin`, `resetOrigin`.
    @discardableResult
    public func updateWebWidget(_ body: [String: any Sendable], success: String? = nil) async -> Bool {
        await perform(success) {
            if let widget = WebWidget(json: try await api.post(.agent, "/v1/webWidgets:update", body)) { webWidget = widget }
        }
    }

    public func loadPermissions() async {
        if let json = try? await api.get(.user, "/v1/users/me/settings") {
            sendPermissions = json["connectedAccounts"]?.array.compactMap { a in
                guard let provider = a["providerId"]?.string else { return nil }
                return SendPermission(providerID: provider, accountKey: a["accountKey"]?.string ?? "",
                                      label: a["accountLabel"]?.nonEmpty ?? a["providerDisplayName"]?.string ?? "",
                                      enabled: a["agentSendEnabled"]?.bool ?? false)
            } ?? []
        }
    }

    public func loadGeneralExtras() async {
        if let json = try? await api.get(.user, "/v1/users/me/secondary-emails") {
            secondaryEmails = json["emails"]?.array.compactMap { e in e["email"]?.string.map { ($0, e["verified"]?.bool ?? false) } } ?? []
        }
    }

    public func loadNotifications() async {
        if let json = try? await api.get(.user, "/v1/users/me/push-preferences") { productNews = json["productNews"]?.bool ?? true }
    }

    public func loadKeyboard() async {
        if let json = try? await api.get(.user, "/v1/users/me/dictation-settings") { dictationLanguage = json["language"]?.string ?? "" }
    }

    public func loadPayments() async {
        async let cardsJSON = try? api.get(.user, "/v1/paymentCards")
        async let creditsJSON = try? api.get(.agent, "/v1/me/agent-credits")
        if let json = await cardsJSON { cards = json["cards"]?.array.compactMap(PaymentCard.init) ?? [] }
        if let json = await creditsJSON { creditCents = json["remainingCents"]?.int }
    }

    /// Step 1 of adding a card (Android `createCardSetupIntent`): a Stripe SetupIntent client secret.
    public func createCardSetupIntent() async throws -> String {
        guard let secret = try await api.post(.user, "/v1/paymentCards/setupIntent")["clientSecret"]?.nonEmpty else {
            throw WajoAPIError(status: 0, serverMessage: "The secure card form couldn't be prepared. Please try again.")
        }
        return secret
    }

    /// Step 3: tell Wajo the SetupIntent succeeded (Android `confirmConnectedCard`).
    public func confirmCard(setupIntentID: String) async throws {
        _ = try await api.post(.user, "/v1/paymentCards/confirm", ["setupIntentId": setupIntentID])
        await loadPayments()
    }

    @discardableResult
    public func updateCard(_ id: String, label: String? = nil, makeDefault: Bool? = nil) async -> Bool {
        var body: [String: any Sendable] = ["cardId": id]
        if let label { body["label"] = label }
        if let makeDefault { body["makeDefault"] = makeDefault }
        return await perform { _ = try await api.post(.user, "/v1/paymentCards/update", body); await loadPayments() }
    }

    @discardableResult
    public func removeCard(_ id: String) async -> Bool {
        await perform("Card removed") { _ = try await api.post(.user, "/v1/paymentCards/remove-card", ["cardId": id]); await loadPayments() }
    }

    // MARK: Fo MCP

    public func loadFoMCP() async {
        async let connections = try? api.get(.user, "/v1/assistantConnections")
        async let hooks = try? api.get(.agent, "/v1/webhooks")
        if let json = await connections { assistantConnections = json["connections"]?.array.compactMap(AssistantConnection.init) ?? [] }
        if let json = await hooks { webhooks = json["webhooks"]?.array.compactMap(UserWebhook.init) ?? []; webhooksLoaded = true }
    }

    @discardableResult
    public func revokeAssistant(_ familyID: String) async -> Bool {
        await perform("Disconnected") {
            _ = try await api.post(.user, "/v1/assistantConnections/\(familyID):revoke", ["familyId": familyID])
            await loadFoMCP()
        }
    }

    /// Adds a webhook and returns its signing secret, which Wajo shows only once.
    public func addWebhook(name: String, url: String, events: [String]) async throws -> String {
        let json = try await api.post(.agent, "/v1/webhooks", ["name": name, "url": url, "eventKinds": events])
        await loadFoMCP()
        return json["signingSecret"]?.nonEmpty ?? json["secret"]?.nonEmpty ?? json["webhook"]?["signingSecret"]?.string ?? ""
    }

    @discardableResult
    public func testWebhook(_ id: String) async -> Bool {
        await perform("Test sent") { _ = try await api.post(.agent, "/v1/webhooks/\(id):test"); await loadFoMCP() }
    }

    @discardableResult
    public func deleteWebhook(_ id: String) async -> Bool {
        await perform("Webhook deleted") { _ = try await api.call(.agent, "DELETE", "/v1/webhooks/\(id)", body: nil); await loadFoMCP() }
    }

    // MARK: Phone and account

    /// Android `startPhoneVerification`: a code to text to Fo from the new phone.
    public func startPhoneVerification() async throws -> (code: String, retryAfter: Int) {
        let json = try await api.post(.user, "/v1/users/me/phone-verification:start")
        guard let code = json["code"]?.nonEmpty else { throw WajoAPIError(status: 0, serverMessage: "Text verification isn’t available right now. Try again later.") }
        return (code, json["retryAfterSeconds"]?.int ?? 0)
    }

    /// Reloads the profile; used while waiting for the verification text to arrive.
    public func reloadProfile() async { await refreshProfile() }

    /// Android `getMyAccountDeletionPreflight`.
    public func deletionPreflight() async throws -> (deletable: Bool, blockers: [String]) {
        let json = try await api.get(.user, "/v1/users/me/account:deletionPreflight")
        let blockers = (json["blockers"]?.array.compactMap { $0.string ?? $0["message"]?.string } ?? [])
            + (json["soleOwnerOrgNames"]?.array.compactMap(\.string).map { "You're the only owner of \($0)." } ?? [])
        return (json["deletable"]?.bool ?? false, blockers)
    }

    /// Android `deleteMyAccount`. Irreversible.
    public func deleteAccount(confirmEmail: String, reason: String) async throws {
        _ = try await api.post(.user, "/v1/users/me/account:delete", ["confirmEmail": confirmEmail, "reason": reason])
    }

    // MARK: Writes

    @discardableResult
    private func perform(_ success: String? = nil, _ work: () async throws -> Void) async -> Bool {
        do {
            try await work()
            if let success { notice = success }
            return true
        } catch {
            notice = (error as? LocalizedError)?.errorDescription ?? "Couldn’t save. Try again."
            return false
        }
    }

    /// Saves Your Details (Android `ProfileUpsert`): empty strings clear a field.
    @discardableResult
    public func saveDetails(displayName: String, firstName: String, lastName: String, pronouns: String,
                            timezone: String, birthday: Birthday?) async -> Bool {
        var body: [String: any Sendable] = [:]
        func text(_ key: String, _ clear: String, _ value: String) {
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if v.isEmpty { body[clear] = true } else { body[key] = v }
        }
        text("displayName", "clearDisplayName", displayName)
        text("firstName", "clearFirstName", firstName)
        text("lastName", "clearLastName", lastName)
        text("pronouns", "clearPronouns", pronouns)
        if !timezone.isEmpty { body["timezone"] = timezone }
        if let birthday {
            var b: [String: any Sendable] = ["month": birthday.month, "day": birthday.day]
            if let year = birthday.year { b["year"] = year }
            body["birthday"] = b
        } else if profile?.birthday != nil {
            body["clearBirthday"] = true
        }
        return await perform("Saved") {
            _ = try await api.post(.user, "/v1/users/me/profile", body)
            await refreshProfile()
        }
    }

    @discardableResult
    public func saveCallIntro(_ intro: String) async -> Bool {
        await perform("Saved") {
            _ = try await api.post(.user, "/v1/users/me/profile", ["callIntro": intro.trimmingCharacters(in: .whitespacesAndNewlines)])
            await refreshProfile()
        }
    }

    @discardableResult
    public func saveNotices(taskDoneOff: Bool? = nil, replyOff: Bool? = nil) async -> Bool {
        var body: [String: any Sendable] = [:]
        if let taskDoneOff { body["taskDoneNoticesOff"] = taskDoneOff }
        if let replyOff { body["replyNoticesOff"] = replyOff }
        return await perform { _ = try await api.post(.user, "/v1/users/me/profile", body); await refreshProfile() }
    }

    @discardableResult
    public func savePublicProfile(bio: String, x: String, linkedin: String, website: String) async -> Bool {
        let fields: [String: any Sendable] = ["bio": bio, "xHandle": x.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")),
                                              "linkedinHandle": linkedin, "websiteUrl": website]
        return await perform("Saved") {
            _ = try await api.post(.user, "/v1/users/me/fo-public-profile", ["profile": fields])
            await refreshProfile()
        }
    }

    @discardableResult
    public func setFoTag(_ tag: String) async -> Bool {
        await perform("Fo tag updated") {
            _ = try await api.post(.user, "/v1/users/me/fo-profile:setTag", ["foTag": tag])
            await refreshProfile()
        }
    }

    public func saveAddress(_ address: SavedAddress) async -> Bool {
        await perform("Address saved") {
            if address.id.isEmpty {
                _ = try await api.post(.user, "/v1/users/me/addresses", ["address": address.body])
            } else {
                _ = try await api.post(.user, "/v1/users/me/addresses:update", ["id": address.id, "address": address.body])
            }
            await refreshProfile()
        }
    }

    public func deleteAddress(_ id: String) async {
        await perform { _ = try await api.post(.user, "/v1/users/me/addresses:delete", ["id": id]); await refreshProfile() }
    }

    public func setDefaultAddress(_ id: String) async {
        await perform { _ = try await api.post(.user, "/v1/users/me/addresses:setDefault", ["id": id]); await refreshProfile() }
    }

    public func setSendPermission(_ permission: SendPermission, enabled: Bool) async {
        await perform {
            _ = try await api.post(.user, "/v1/users/me/settings/connectedAccounts:setSendPermission",
                                   ["providerId": permission.providerID, "accountKey": permission.accountKey, "enabled": enabled])
            await loadPermissions()
        }
    }

    public func addSecondaryEmail(_ email: String) async -> Bool {
        await perform("Check your inbox for a code") {
            _ = try await api.post(.user, "/v1/users/me/secondary-emails", ["email": email])
            await loadGeneralExtras()
        }
    }

    public func removeSecondaryEmail(_ email: String) async {
        await perform { _ = try await api.post(.user, "/v1/users/me/secondary-emails:remove", ["email": email]); await loadGeneralExtras() }
    }

    public func setProductNews(_ on: Bool) async {
        await perform {
            _ = try await api.post(.user, "/v1/users/me/push-preferences:setProductNews", ["enabled": on, "source": "settings"])
            productNews = on
        }
    }

    /// A short-lived Deepgram token for dictation (Android `agentnet.MintDictationToken`).
    public func mintDictationToken() async throws -> String {
        guard let token = try await api.post(.agent, "/v1/voice:mintDictationToken", [:])["token"]?.string, !token.isEmpty else {
            throw URLError(.badServerResponse)
        }
        return token
    }

    public func setDictationLanguage(_ language: String) async {
        await perform { _ = try await api.post(.user, "/v1/users/me/dictation-settings:update", ["language": language])
            dictationLanguage = language }
    }

    /// Starts a connection in the browser (Android `generateOAuthAuthURL`).
    public func connectURL(provider: String, addAccount: Bool = false, returnTo: String = "wajo://oauth") async -> URL? {
        do {
            var body: [String: any Sendable] = ["providerName": provider, "returnTo": returnTo]
            if addAccount { body["addAccount"] = true }
            return try await api.post(.user, "/v1/users/me/oauth/auth-url", body)["authUrl"]?.nonEmpty.flatMap(URL.init(string:))
        } catch {
            notice = (error as? LocalizedError)?.errorDescription
            return nil
        }
    }

    public func disconnect(provider: String) async {
        guard let grants = try? await api.get(.user, "/v1/users/me/oauth/grants")["grants"]?.array,
              let id = grants.first(where: { $0["providerName"]?.string == provider })?["providerId"]?.string else { return }
        await perform("Disconnected") {
            _ = try await api.call(.user, "DELETE", "/v1/users/me/oauth/grants/\(id)", body: nil)
            await loadConnections()
        }
    }

    public func sendInvite(to email: String) async -> Bool {
        await perform("Invite sent") {
            _ = try await api.post(.user, "/v1/users/me/inviteCode:send", ["email": email])
            if let json = try? await api.post(.user, "/v1/users/me/inviteCode") { invite = InviteInfo(json) }
        }
    }

    public func redeem(code: String) async -> Bool {
        await perform("Code redeemed") {
            _ = try await api.post(.user, "/v1/users/me/codes:redeem", ["code": code])
            if let json = try? await api.get(.user, "/v1/users/me/plan") { plan = PlanInfo(json) }
        }
    }

    public func addContact(name: String, email: String, notes: String) async -> Bool {
        await perform("Contact added") {
            _ = try await api.post(.user, "/v1/users/me/contacts",
                                   ["displayName": name, "email": email, "notes": notes, "metadata": ["favorite": false]])
            await loadContacts()
        }
    }

    public func deleteContact(_ id: String) async {
        await perform { _ = try await api.call(.user, "DELETE", "/v1/users/me/contacts/\(id)", body: nil); await loadContacts() }
    }

    /// Android `submitChatFlag` (Leave feedback).
    public func sendFeedback(_ text: String, idea: Bool) async -> Bool {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return await perform("Thanks for the feedback") {
            _ = try await api.post(.user, "/v1/users/me/chat-flags",
                                   ["description": text, "kind": idea ? "FEEDBACK_KIND_IDEA" : "FEEDBACK_KIND_PROBLEM",
                                    "client": "mac", "appVersion": version, "attachments": [String]()])
        }
    }

    private func refreshProfile() async {
        if let json = try? await api.get(.user, "/v1/users/me/profile") { profile = UserProfile(json) }
    }

    // MARK: Helpers

    static func query(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? value
    }

    /// Fo web's names and taglines for common connections.
    static func tagline(_ name: String) -> String {
        let n = name.lowercased()
        let table: [(String, String)] = [
            ("google", "Gmail, Calendar & Drive"), ("1password", "Vaults & saved logins"), ("asana", "Tasks, projects & workflows"),
            ("github", "Repos, issues & PRs"), ("granola", "Meeting notes & transcripts"), ("hubspot", "CRM contacts & deals"),
            ("linear", "Issues & projects"), ("luma", "Events & registrations"), ("metaview", "Meeting notes & insights"),
            ("notion", "Pages & databases"), ("posthog", "Analytics, flags & experiments"), ("ramp", "Spend, expenses & approvals"),
            ("replit", "Code & deployments"), ("telegram", "Message Fo on Telegram"), ("zapier", "Automations across your apps"),
            ("x", "Posts & profile"),
        ]
        return table.first { n == $0.0 || n.hasPrefix($0.0 + "-") || n.contains($0.0) }?.1 ?? ""
    }

    static func displayName(_ raw: String) -> String {
        switch raw.lowercased() {
        case "notion": "Notion"
        case "granola": "Granola"
        case "hubspot": "HubSpot"
        default: raw.first.map { $0.isLowercase ? raw.prefix(1).uppercased() + raw.dropFirst() : raw } ?? raw
        }
    }
}

/// Re-encodes a decoded JSONValue (used to reuse the history decoder for artifact lists).
struct EncodableJSON: Encodable {
    let value: JSONValue
    init(_ value: JSONValue) { self.value = value }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch value {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        case .array(let a): try c.encode(a.map(EncodableJSON.init))
        case .object(let o): try c.encode(o.mapValues(EncodableJSON.init))
        }
    }
}
