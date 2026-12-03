import Foundation

public struct Birthday: Equatable, Sendable {
    public var month: Int
    public var day: Int
    public var year: Int?
    public init(month: Int, day: Int, year: Int?) { self.month = month; self.day = day; self.year = year }
}

public struct SavedAddress: Identifiable, Equatable, Sendable {
    public var id: String
    public var label, firstName, lastName, line1, line2, city, region, postalCode, country, phone: String

    public init(id: String = "", label: String = "", firstName: String = "", lastName: String = "", line1: String = "",
                line2: String = "", city: String = "", region: String = "", postalCode: String = "", country: String = "",
                phone: String = "") {
        self.id = id; self.label = label; self.firstName = firstName; self.lastName = lastName; self.line1 = line1
        self.line2 = line2; self.city = city; self.region = region; self.postalCode = postalCode; self.country = country
        self.phone = phone
    }

    init(_ json: JSONValue) {
        func s(_ k: String) -> String { json[k]?.string ?? "" }
        self.init(id: s("id"), label: s("label"), firstName: s("firstName"), lastName: s("lastName"),
                  line1: json["line1"]?.string ?? s("address1"), line2: json["line2"]?.string ?? s("address2"),
                  city: s("city"), region: s("region"), postalCode: s("postalCode"), country: s("country"), phone: s("phone"))
    }

    var body: [String: any Sendable] {
        ["label": label, "firstName": firstName, "lastName": lastName, "line1": line1, "line2": line2, "city": city,
         "region": region, "postalCode": postalCode, "country": country, "phone": phone]
    }

    public var summary: String {
        [line1, line2, [city, region, postalCode].filter { !$0.isEmpty }.joined(separator: " "), country]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

public struct UserProfile: Equatable, Sendable {
    public var email = ""
    public var displayName = ""
    public var firstName = ""
    public var lastName = ""
    public var phone = ""
    public var pronouns = ""
    public var timezone = ""
    public var birthday: Birthday?
    public var callIntro = ""
    public var pictureURL: URL?
    public var foTag = ""
    public var bio = ""
    public var xHandle = ""
    public var linkedinHandle = ""
    public var websiteURL = ""
    public var addresses: [SavedAddress] = []
    public var defaultAddressID = ""
    public var taskDoneNoticesOff = false
    public var replyNoticesOff = false
    public var phoneVerified = false
    public var createdAt: Date?

    public init() {}

    init(_ json: JSONValue) {
        email = json["email"]?.string ?? ""
        displayName = json["displayName"]?.string ?? ""
        firstName = json["firstName"]?.string ?? ""
        lastName = json["lastName"]?.string ?? ""
        phone = json["phoneE164"]?.nonEmpty ?? json["phone"]?.string ?? ""
        pronouns = json["pronouns"]?.string ?? ""
        timezone = json["timezone"]?.string ?? ""
        if let b = json["birthday"], let m = b["month"]?.int, let d = b["day"]?.int, m > 0, d > 0 {
            birthday = Birthday(month: m, day: d, year: b["year"]?.int)
        }
        callIntro = json["callIntro"]?.string ?? ""
        pictureURL = json["pictureUrl"]?.nonEmpty.flatMap(URL.init(string:))
        foTag = json["foTag"]?.string ?? ""
        let pub = json["foPublic"] ?? .null
        bio = pub["bio"]?.string ?? ""
        xHandle = pub["xHandle"]?.string ?? ""
        linkedinHandle = pub["linkedinHandle"]?.string ?? ""
        websiteURL = pub["websiteUrl"]?.string ?? ""
        addresses = json["addresses"]?.array.map(SavedAddress.init) ?? []
        defaultAddressID = json["defaultAddressId"]?.string ?? ""
        taskDoneNoticesOff = json["taskDoneNoticesOff"]?.bool ?? false
        replyNoticesOff = json["replyNoticesOff"]?.bool ?? false
        phoneVerified = json["phoneVerifiedAt"]?.nonEmpty != nil
        createdAt = json["createTime"]?.date
    }

    /// What Fo web shows first: display name, else first name, else the email's local part.
    public var name: String {
        if !displayName.isEmpty { return displayName }
        if !firstName.isEmpty { return firstName }
        return email.split(separator: "@").first.map(String.init) ?? "You"
    }

    public var greetingName: String { firstName.isEmpty ? name : firstName }
}

public struct PlanInfo: Equatable, Sendable {
    public let tier: String
    public let tasksPerDay: Int?
    public let inviteSeats: Int?
    public let features: [String]

    init(_ json: JSONValue) {
        tier = json["tier"]?.string ?? ""
        tasksPerDay = json["caps"]?["tasksPerDay"]?.int
        inviteSeats = json["inviteSeats"]?.int
        features = json["features"]?.array.compactMap(\.string) ?? []
    }

    /// The plan's display name, as Fo's apps show it.
    public var name: String {
        switch tier {
        case "micro": "Fo mini"
        case "standard": "OG Fo"
        case "founding": "OG Plus"
        case "pro": "Fo Pro"
        case "enterprise": "Enterprise"
        default: tier.capitalized
        }
    }

    public var badge: String? { tier.isEmpty ? nil : NativeChatService.planBadge(tier) }
}

/// A home-screen suggestion (attention item of kind SUGGESTED_ACTION).
public struct Suggestion: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let prompt: String
    public let category: String
    public let slot: Int
}

/// A row in the home tabs, shaped like Fo web's home items.
public struct HomeItem: Identifiable, Equatable, Sendable {
    public enum Status: String, Sendable { case needsYou, scheduled, working, done, didntFinish }
    public let id: String
    public let status: Status
    public let title: String
    public let secondary: String?
    public let timestamp: Date?
    public let sessionID: String?

    /// Fo web's `Es`: "Started …", "Finished …", "Didn't finish: …", "Stopped …".
    public func detail(_ format: (Date) -> String) -> String {
        if status == .needsYou { return secondary ?? "" }
        let when = timestamp.map(format) ?? ""
        switch status {
        case .working: return "Started \(when)"
        case .done: return "Finished \(when)"
        case .didntFinish: return "Stopped \(when)"
        default: return secondary ?? "Scheduled"
        }
    }
}

public struct InviteInfo: Equatable, Sendable {
    public struct Invitee: Identifiable, Equatable, Sendable {
        public let id: String
        public let label: String
        public let joined: Bool
    }
    public let shareURL: URL?
    public let remaining: Int?
    public let invitees: [Invitee]

    init(_ json: JSONValue) {
        shareURL = json["shareUrl"]?.nonEmpty.flatMap(URL.init(string:))
        if let limit = json["maxUses"]?.int { remaining = Swift.max(0, limit - (json["usedCount"]?.int ?? 0)) } else { remaining = nil }
        invitees = json["invites"]?.array.enumerated().map { index, item in
            let label = item["displayName"]?.nonEmpty ?? item["email"]?.nonEmpty ?? "Invite"
            return Invitee(id: item["userId"]?.nonEmpty ?? item["email"]?.nonEmpty ?? "\(index)", label: label,
                           joined: item["state"]?.string?.lowercased().contains("join") == true || (item["joinedAtUnix"]?.number ?? 0) > 0)
        } ?? []
    }
}

public struct Contact: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let email: String
    public let phone: String
    public let notes: String
    public let category: String
    public let favorite: Bool
    public let detail: String

    init(_ json: JSONValue) {
        id = json["id"]?.string ?? UUID().uuidString
        name = json["displayName"]?.string ?? ""
        email = json["email"]?.string ?? ""
        phone = json["phoneE164"]?.string ?? ""
        notes = json["notes"]?.string ?? ""
        category = json["metadata"]?["category"]?.string ?? ""
        favorite = json["metadata"]?["favorite"]?.bool ?? false
        let e = json["enrichment"] ?? .null
        detail = [e["roleTitle"]?["value"]?.string, e["organization"]?["value"]?.string].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

public struct ConnectionItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case oauth(providerName: String), connector(String), mcp(String) }
    public let id: String
    public let name: String
    public let tagline: String
    public let kind: Kind
    public var accounts: [String]
    public var needsReconnect: Bool
}

public struct SendPermission: Identifiable, Equatable, Sendable {
    public var id: String { providerID + "|" + accountKey }
    public let providerID: String
    public let accountKey: String
    public let label: String
    public var enabled: Bool
}

public struct FoImpact: Equatable, Sendable {
    public let hoursSaved: Double
    public let tasksDone: Int
    public let hasData: Bool
}

public struct FoTypeInfo: Equatable, Sendable {
    public let key: String
    public let guessKey: String?
    public var name: String { Self.copy[key]?.0 ?? key.replacingOccurrences(of: "_", with: " ").capitalized }
    public var subtitle: String { Self.copy[key]?.1 ?? "" }
    public var catchphrase: String { Self.copy[key]?.2 ?? "" }
    public var guessName: String? { guessKey.flatMap { Self.copy[$0]?.0 } }

    /// Fo web's `fo-type.copy`.
    public static func displayName(_ key: String) -> String { copy[key]?.0 ?? key.replacingOccurrences(of: "_", with: " ").capitalized }

    /// Every type, in Wajo's order, for guessing before the reveal.
    public static var allKeys: [String] { ["type_a", "hot_mess", "founder", "vulture", "fomo"] + copy.keys.filter { !["type_a", "hot_mess", "founder", "vulture", "fomo"].contains($0) }.sorted() }

    static let copy: [String: (String, String, String)] = [
        "type_a": ("Type A", "The Nag", "Per my last email/text."),
        "hot_mess": ("Hot Mess", "The Dumpster Fire", "Wait, that was today?"),
        "founder": ("“Founder”", "Wannabe CEO", "We’re pre-revenue but post-vision."),
        "vulture": ("Vulture", "The Opportunist", "Saw the job post 4 seconds after it went up."),
        "fomo": ("FOMO", "The Clout Chaser and Influencer", "Who’s going? I’m going. Who else is going?"),
    ]

    static func key(_ raw: String?) -> String? {
        guard let raw, raw.hasPrefix("FO_TYPE_KIND_"), raw != "FO_TYPE_KIND_UNSPECIFIED" else { return nil }
        return raw.dropFirst("FO_TYPE_KIND_".count).lowercased()
    }
}

public struct Fompt: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let prompt: String
    public let ownerName: String
    public let ownerPicture: URL?
    public let ownerOG: Bool
    public let uses: Int
    public let views: Int
    /// Saving (Fo web's bookmark) is a "like" on Wajo's API; unliking needs the owner's user id.
    public let ownerUserID: String
    public let shareSlug: String
    public var saved: Bool

    init?(_ card: JSONValue) {
        let f = card["fompt"] ?? card
        guard let id = f["id"]?.string else { return nil }
        self.id = id
        ownerUserID = f["ownerUserId"]?.string ?? card["owner"]?["userId"]?.string ?? ""
        shareSlug = f["shareSlug"]?.string ?? ""
        saved = card["liked"]?.bool ?? false
        let first = f["items"]?.array.first
        prompt = first?["prompt"]?.string ?? ""
        title = f["title"]?.nonEmpty ?? first?["title"]?.nonEmpty ?? String(prompt.prefix(60))
        ownerName = card["owner"]?["displayName"]?.nonEmpty ?? card["owner"]?["foTag"]?.string ?? ""
        ownerPicture = card["owner"]?["pictureUrl"]?.nonEmpty.flatMap(URL.init(string:))
        ownerOG = card["ownerOgFo"]?.bool ?? false
        uses = f["stats"]?["uses"]?.int ?? 0
        views = f["stats"]?["views"]?.int ?? 0
    }
}

public struct MadeByFo: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let card: ChatMessage.Card
    public let date: Date?
}

public enum ChecklistStep: String, CaseIterable, Sendable {
    case firstChat = "first-chat", connectGoogle = "connect-google", connectPhone = "connect-phone"
    case callFo = "call-fo", emailFo = "email-fo", inviteFriend = "invite-friend"

    public var title: String {
        switch self {
        case .firstChat: "Start first chat with Fo"
        case .connectGoogle: "Connect Google Account"
        case .connectPhone: "Connect your phone"
        case .callFo: "Call Fo"
        case .emailFo: "Email Fo"
        case .inviteFriend: "Invite a friend"
        }
    }
}

/// Website chat widget (`/v1/webWidgets:mine`), as on Fo web's Settings › Website chat.
public struct WebWidget: Equatable, Sendable {
    public var key: String
    public var agentName: String
    public var pinnedOrigin: String
    public var originConfirmed: Bool
    public var enabled: Bool
    public var faq: String
    public var faqDrafted: Bool
    public var faqDraftFailed: Bool

    init?(json: JSONValue) {
        guard let key = json["key"]?.string, !key.isEmpty else { return nil }
        self.key = key
        agentName = json["agentName"]?.string ?? ""
        pinnedOrigin = json["pinnedOrigin"]?.string ?? ""
        originConfirmed = json["originConfirmed"]?.bool ?? false
        enabled = json["enabled"]?.bool ?? false
        faq = json["faq"]?.string ?? ""
        faqDrafted = json["faqDrafted"]?.bool ?? false
        faqDraftFailed = json["faqDraftFailed"]?.bool ?? false
    }

    /// The tag visitors' pages load (web's snippet).
    public var snippet: String {
        "<script defer src=\"https://wajo.ai/widget/loader.js\" data-wajo-widget=\"\(key)\"></script>"
    }
}

/// An app connected to Fo over MCP (`/v1/assistantConnections`), e.g. ChatGPT or Claude.
public struct AssistantConnection: Identifiable, Equatable, Sendable {
    public var id: String { familyId }
    public let familyId: String
    public let clientName: String
    public let createTime: Date?

    init?(_ json: JSONValue) {
        guard let family = json["familyId"]?.string, !family.isEmpty else { return nil }
        familyId = family
        clientName = json["clientName"]?.nonEmpty ?? json["clientId"]?.string ?? "Assistant"
        createTime = json["createTime"]?.string.flatMap(WajoDate.parse)
    }
}

/// A user webhook (`/v1/webhooks`), as on Fo web's Fo MCP page.
public struct UserWebhook: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let url: String
    public let eventKinds: [String]
    public let disabled: Bool
    public let disabledReason: String
    public let lastDeliveryAt: Date?
    public let consecutiveFailures: Int
    public let lastError: String

    init?(_ json: JSONValue) {
        guard let id = json["id"]?.string, !id.isEmpty else { return nil }
        self.id = id
        name = json["name"]?.string ?? ""
        url = json["url"]?.string ?? ""
        eventKinds = json["eventKinds"]?.array.compactMap(\.string) ?? []
        disabled = json["status"]?.string?.uppercased().contains("DISABLED") ?? false
        disabledReason = json["disabledReason"]?.string ?? ""
        // Wajo sends epoch milliseconds as strings.
        let millis = json["lastDeliveryAtMs"]?.string.flatMap(Double.init) ?? json["lastDeliveryAtMs"]?.number ?? 0
        lastDeliveryAt = millis > 0 ? Date(timeIntervalSince1970: millis / 1000) : nil
        consecutiveFailures = json["consecutiveFailures"]?.int ?? json["consecutiveFailures"]?.string.flatMap(Int.init) ?? 0
        lastError = json["lastError"]?.string ?? ""
    }

    /// Web's event names and titles.
    public static let events: [(id: String, title: String, detail: String)] = [
        ("USER_WEBHOOK_EVENT_KIND_CONVERSATION_REPLY", "Conversation replies", "A turn in one of your conversations finished, on any channel."),
        ("USER_WEBHOOK_EVENT_KIND_SCHEDULE_FIRED", "Scheduled actions", "A reminder or scheduled action fired and finished."),
        ("USER_WEBHOOK_EVENT_KIND_PROACTIVE_MESSAGE", "Proactive messages", "Fo reached out to you on its own."),
    ]
}

/// A saved card (`/v1/paymentCards`, Android `ConnectedCard`).
public struct PaymentCard: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let isDefault: Bool
    public let brand: String
    public let last4: String
    public let expMonth: Int?
    public let expYear: Int?

    init?(_ json: JSONValue) {
        guard let id = json["id"]?.nonEmpty ?? json["cardId"]?.nonEmpty else { return nil }
        self.id = id
        label = json["label"]?.string ?? ""
        isDefault = json["isDefault"]?.bool ?? false
        brand = json["brand"]?.string ?? ""
        last4 = json["last4"]?.string ?? ""
        expMonth = json["expMonth"]?.int
        expYear = json["expYear"]?.int
    }

    /// Android `"%1$s •••• %2$s · Expires %3$s"`.
    public var summary: String {
        let name = brand.isEmpty ? "Card" : brand.prefix(1).uppercased() + brand.dropFirst()
        var text = "\(name) •••• \(last4)"
        if let expMonth, let expYear { text += " · Expires \(String(format: "%02d", expMonth))/\(expYear % 100)" }
        return text
    }
}

/// Parses Wajo's RFC 3339 timestamps, with or without fractional seconds.
enum WajoDate {
    static func parse(_ text: String) -> Date? {
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }
}
