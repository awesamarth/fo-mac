import AppKit
import FoCore
import SwiftUI
import UserNotifications

enum SettingsSection: String, CaseIterable, Hashable {
    case general = "General", address = "Address", contacts = "Contacts", payments = "Payments", foMCP = "Fo MCP", invites = "Invites"
    case connections = "Connections", permissions = "Permissions", websiteChat = "Website chat"
    case notifications = "Notifications", keyboard = "Keyboard", microphone = "Microphone"

    var keywords: [String] {
        switch self {
        case .general: ["name", "display", "phone", "pronouns", "timezone", "birthday", "call intro", "plan", "public profile",
                        "fo tag", "bio", "theme", "email", "delete account", "contact us", "badges"]
        case .address: ["home", "work", "shipping", "addresses"]
        case .contacts: ["people", "friends"]
        case .payments: ["card", "credit card", "spending", "balance", "transactions"]
        case .foMCP: ["mcp", "chatgpt", "claude", "claude code", "webhook", "assistant", "apps"]
        case .invites: ["invite", "friends", "referral"]
        case .connections: ["google", "calendar", "mcp", "connectors", "integrations"]
        case .permissions: ["gmail", "send as", "email"]
        case .websiteChat: ["website", "faq", "widget"]
        case .notifications: ["alerts", "sound", "replies", "updates"]
        case .keyboard: ["shortcut", "dictation", "language", "quick compose", "hold to talk"]
        case .microphone: ["mic", "input", "headphones", "bluetooth", "audio", "voice"]
        }
    }
}

struct SettingsView: View {
    let account: AccountStore
    @Binding var section: SettingsSection
    @State private var search = ""

    var body: some View {
        HStack(alignment: .top, spacing: 40) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Settings").font(.inter(34)).padding(.bottom, 24)
                ForEach(filtered, id: \.self) { item in
                    Button { section = item } label: {
                        Text(item.rawValue).font(.inter(15)).foregroundStyle(section == item ? FoColors.text : FoColors.muted)
                            .padding(.horizontal, 20).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                            .background(section == item ? FoColors.field : .clear, in: Capsule()).contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: 220)
            .padding(.leading, 40)
            .padding(.top, 40)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Settings sections")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Spacer()
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").foregroundStyle(FoColors.muted)
                            TextField("Search", text: $search).textFieldStyle(.plain).font(.inter(15))
                        }
                        .padding(.horizontal, 16).frame(width: 280, height: 44)
                        .background(FoColors.field, in: Capsule())
                    }
                    .padding(.bottom, 20)
                    content.id(section)
                }
                .frame(maxWidth: 960, alignment: .leading)
                .padding(.top, 40)
                .padding(.trailing, 40)
                .padding(.bottom, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Edge to edge, so the scrollbar runs along the panel's right side like the chat's.
            .foScrollBar()
        }
        .foregroundStyle(FoColors.text)
        .onChange(of: search) { _, _ in if let first = filtered.first, !filtered.contains(section) { section = first } }
    }

    private var filtered: [SettingsSection] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        // Fo MCP is part of the plans above Fo mini, as on web.
        let all = SettingsSection.allCases.filter { $0 != .foMCP || (account.plan.map { !$0.tier.isEmpty && $0.tier != "micro" } ?? false) }
        guard !q.isEmpty else { return all }
        return all.filter { $0.rawValue.lowercased().contains(q) || $0.keywords.contains { $0.contains(q) } }
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .general: GeneralSettings(account: account)
        case .address: AddressSettings(account: account)
        case .contacts: ContactSettings(account: account)
        case .payments: PaymentSettings(account: account)
        case .foMCP: FoMCPSettings(account: account)
        case .invites: InviteSettings(account: account)
        case .connections: ConnectionSettings(account: account)
        case .permissions: PermissionSettings(account: account)
        case .websiteChat: WebsiteChatSettings(account: account)
        case .notifications: NotificationSettings(account: account)
        case .keyboard: KeyboardSettings(account: account)
        case .microphone: MicrophoneSettings()
        }
    }
}

// MARK: Building blocks

struct SettingsHeading: View {
    let title: String
    var detail: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.inter(20, .medium))
            if let detail { Text(detail).font(.inter(15)).foregroundStyle(FoColors.muted).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.bottom, 16)
    }
}

struct FieldLabel<Content: View>: View {
    let label: String
    var hint: String?
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.inter(14, .medium))
            content()
            if let hint { Text(hint).font(.inter(14)).foregroundStyle(FoColors.muted).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

struct PillField: View {
    let placeholder: String
    @Binding var text: String
    var onCommit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.inter(16))
            .focused($focused)
            .onSubmit(onCommit)
            .onChange(of: focused) { was, now in if was && !now { onCommit() } }
            .padding(.horizontal, 16)
            .frame(height: 48)
            .background(FoColors.field, in: Capsule())
    }
}

struct PillButton: View {
    let title: String
    var filled = false
    var destructive = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.inter(15, .medium))
                .foregroundStyle(destructive ? Color.red : filled ? FoColors.canvas : FoColors.text)
                .padding(.horizontal, 18).frame(height: 40)
                .background(filled ? FoColors.text : FoColors.field, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Fo web's select: the oval field itself opens the list (no inner system popup).
struct FoSelect<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]
    var placeholder: Value?

    private var label: String { options.first { $0.0 == selection }?.1 ?? "" }

    var body: some View {
        Menu {
            Picker("", selection: $selection) {
                ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 8) {
                Text(label)
                    .font(.inter(16))
                    .foregroundStyle(selection == placeholder ? FoColors.muted : FoColors.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FoColors.muted)
            }
            .padding(.leading, 20).padding(.trailing, 18)
            .frame(height: 48)
            .background(FoColors.field, in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityValue(label)
    }
}

/// Fo web's theme control: three equal tiles with an icon over the label, the chosen one darker.
struct ThemePicker: View {
    @Binding var selection: String
    private let options = [("system", "System", "display"), ("light", "Light", "sun.max"), ("dark", "Dark", "moon")]
    @Namespace private var selected

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, title, icon in
                Button { withAnimation(.easeOut(duration: 0.18)) { selection = value } } label: {
                    VStack(spacing: 6) {
                        Image(systemName: icon).font(.system(size: 15))
                        Text(title).font(.inter(15, .medium))
                    }
                    .foregroundStyle(FoColors.text)
                    .frame(maxWidth: .infinity, minHeight: 76)
                    .background {
                        if selection == value {
                            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(FoColors.canvas)
                                .matchedGeometryEffect(id: "tile", in: selected)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .padding(4)
        .background(FoColors.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct SettingsDivider: View {
    var body: some View { Rectangle().fill(FoColors.line).frame(height: 1).padding(.vertical, 32) }
}

private func webLink(_ path: String) -> URL { URL(string: "https://wajo.ai" + path)! }

// MARK: General

struct GeneralSettings: View {
    let account: AccountStore
    @AppStorage("appearance") private var appearance = "system"
    @State private var displayName = ""
    @State private var firstName = ""
    @State private var lastName = ""
    @State private var pronouns = ""
    @State private var timezone = ""
    @State private var month = 0
    @State private var day = ""
    @State private var year = ""
    @State private var callIntro = ""
    @State private var bio = ""
    @State private var xHandle = ""
    @State private var linkedin = ""
    @State private var website = ""
    @State private var tag = ""
    @State private var changingPhone = false
    @State private var deletingAccount = false
    @State private var newEmail = ""
    @State private var code = ""
    @State private var redeeming = false
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsHeading(title: "Your Details",
                            detail: "How Fo addresses you and reaches you. Your email is set by how you sign in and can't be changed here.")
            HStack(spacing: 14) {
                UserPicture(url: account.profile?.pictureURL, name: account.profile?.name ?? "", size: 50)
                Text(account.profile?.email ?? "").font(.inter(17, .medium))
                if let since = account.memberSince {
                    Text("Member since \(since.formatted(.dateTime.month(.abbreviated).day().year()))")
                        .font(.inter(15)).foregroundStyle(FoColors.muted)
                }
                Spacer()
            }
            .padding(16)
            .background(FoColors.field, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            FieldLabel(label: "Display name") { PillField(placeholder: "Display name", text: $displayName, onCommit: saveDetails) }
            HStack(alignment: .top, spacing: 20) {
                FieldLabel(label: "First name") { PillField(placeholder: "First", text: $firstName, onCommit: saveDetails) }
                FieldLabel(label: "Last name") { PillField(placeholder: "Last", text: $lastName, onCommit: saveDetails) }
            }
            HStack(alignment: .top, spacing: 20) {
                FieldLabel(label: "Phone", hint: "Call Fo, or text over iMessage, SMS or RCS, from this number.") {
                    HStack {
                        Text(account.profile?.phone.isEmpty == false ? account.profile!.phone : "Not connected").font(.inter(16))
                        Spacer()
                        Button { changingPhone = true } label: { Image(systemName: "pencil") }
                            .buttonStyle(.plain).help("Change your phone").accessibilityLabel("Change your phone")
                    }
                    .padding(.horizontal, 16).frame(height: 48).background(FoColors.field, in: Capsule())
                }
                Spacer().frame(maxWidth: .infinity)
            }
            HStack(alignment: .top, spacing: 20) {
                FieldLabel(label: "Pronouns", hint: "Fo uses these when referring to you, including to other people.") {
                    PillField(placeholder: "she/her, they/them, he/him", text: $pronouns, onCommit: saveDetails)
                }
                FieldLabel(label: "Timezone") {
                    FoSelect(selection: $timezone, options: timezones.map { ($0, $0) })
                    .onChange(of: timezone) { old, new in if loaded && old != new { saveDetails() } }
                }
            }
            FieldLabel(label: "Birthday", hint: "Fo uses this to celebrate with you and to fill in forms that ask for it.") {
                HStack(spacing: 12) {
                    FoSelect(selection: $month,
                             options: [(0, "Month")] + (1...12).map { ($0, Calendar.current.monthSymbols[$0 - 1]) },
                             placeholder: 0)
                    .onChange(of: month) { old, new in if loaded && old != new { saveDetails() } }
                    PillField(placeholder: "Day", text: $day, onCommit: saveDetails)
                    PillField(placeholder: "Year (optional)", text: $year, onCommit: saveDetails)
                }
            }
            FieldLabel(label: "Call intro",
                       hint: "How Fo introduces itself when it calls someone for you. Fo then says why it is calling and that the call is recorded.") {
                PillField(placeholder: "This is Fo, \(firstName.isEmpty ? "your" : firstName + "'s") assistant", text: $callIntro) {
                    guard callIntro != (account.profile?.callIntro ?? "") else { return }
                    Task { await account.saveCallIntro(callIntro) }
                }
            }
            SettingsDivider()
            SettingsHeading(title: "Plan")
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.plan?.name ?? "—").font(.inter(24, .medium))
                    Text(planDetail).font(.inter(15)).foregroundStyle(FoColors.muted)
                }
                Spacer()
                if redeeming {
                    HStack {
                        PillField(placeholder: "Code", text: $code) { redeem() }.frame(width: 200)
                        Button { redeem() } label: {
                            Image(systemName: "arrow.right")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(FoColors.canvas)
                                .frame(width: 40, height: 40)
                                .background(FoColors.text, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityLabel("Redeem code")
                        .help("Redeem")
                    }
                } else {
                    Button("Have a code to upgrade?") { redeeming = true }.buttonStyle(.plain).font(.inter(15, .medium))
                }
            }
            .padding(20)
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FoColors.line, lineWidth: 1))
            SettingsDivider()
            SettingsHeading(title: "Public profile", detail: "Shown on your profile to people signed in to Wajo.")
            FieldLabel(label: "Fo tag") {
                HStack(spacing: 2) {
                    Text("@").foregroundStyle(FoColors.muted)
                    TextField("", text: $tag).textFieldStyle(.plain).onSubmit {
                        let clean = tag.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
                        guard !clean.isEmpty, clean != account.profile?.foTag else { return }
                        Task { if !(await account.setFoTag(clean)) { tag = account.profile?.foTag ?? "" } }
                    }
                }
                .font(.inter(16)).padding(.horizontal, 16).frame(height: 48).background(FoColors.field, in: Capsule())
            }
            FieldLabel(label: "Bio", hint: "\(bio.count) / 160") {
                TextField("A line or two about you", text: $bio, axis: .vertical).textFieldStyle(.plain).font(.inter(16))
                    .lineLimit(2...4).padding(14).background(FoColors.field, in: RoundedRectangle(cornerRadius: 20))
                    .onChange(of: bio) { _, new in if new.count > 160 { bio = String(new.prefix(160)) } }
                    .onSubmit(savePublic)
            }
            FieldLabel(label: "X") { PillField(placeholder: "@handle", text: $xHandle, onCommit: savePublic) }
            FieldLabel(label: "LinkedIn") { PillField(placeholder: "linkedin.com/in/you", text: $linkedin, onCommit: savePublic) }
            FieldLabel(label: "Website") { PillField(placeholder: "yoursite.com", text: $website, onCommit: savePublic) }
            SettingsDivider()
            SettingsHeading(title: "Badges", detail: "Earn badges as you reach milestones, from completing your first task to inviting teammates, making a payment, and creating agents.")
            SettingsDivider()
            SettingsHeading(title: "Theme", detail: "Choose how Wajo looks on this device. System follows your device settings.")
            ThemePicker(selection: $appearance)
            SettingsDivider()
            SettingsHeading(title: "Email addresses", detail: "Add other email addresses you own. Once verified, mail you send from them reaches your agent just like mail from your primary address.")
            HStack(alignment: .bottom, spacing: 12) {
                FieldLabel(label: "Add an email address") { PillField(placeholder: "you@email.com", text: $newEmail) }
                PillButton(title: "Add email") {
                    let email = newEmail
                    Task { if await account.addSecondaryEmail(email) { newEmail = "" } }
                }
                .disabled(!newEmail.contains("@"))
            }
            VStack(spacing: 0) {
                emailRow(account.profile?.email ?? "", tag: "Default", removable: false)
                ForEach(account.secondaryEmails, id: \.email) { entry in
                    emailRow(entry.email, tag: entry.verified ? "Verified" : "Unverified", removable: true)
                }
            }
            SettingsDivider()
            SettingsHeading(title: "Contact us")
            (Text("If you have any questions please contact us at ") + Text("[support@wajo.ai](mailto:support@wajo.ai)").underline()
             + Text(". Read the ") + Text("[Privacy Notice](https://wajo.ai/privacy)").underline() + Text("."))
                .font(.inter(15)).foregroundStyle(FoColors.muted).tint(FoColors.text)
            SettingsDivider()
            SettingsHeading(title: "Delete account", detail: "Permanently delete your account and everything your agents have stored.")
            Button { deletingAccount = true } label: {
                Text("Delete account…").font(.inter(15, .medium)).foregroundStyle(.red)
                    .padding(.horizontal, 18).frame(height: 40).background(FoColors.field, in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .task {
            await account.loadGeneralExtras()
            load()
        }
        .onChange(of: account.profile) { _, _ in load() }
        .sheet(isPresented: $changingPhone) { PhoneSheet(account: account) }
        .sheet(isPresented: $deletingAccount) { DeleteAccountSheet(account: account) }
        // Getting started's "Connect your phone" opens this sheet.
        .onReceive(NotificationCenter.default.publisher(for: .foConnectPhone)) { _ in PendingPhoneSheet.requested = false; changingPhone = true }
        .onAppear { if PendingPhoneSheet.requested { PendingPhoneSheet.requested = false; changingPhone = true } }
    }

    private var planDetail: String {
        var parts = ["Your current plan"]
        if let tasks = account.plan?.tasksPerDay { parts.append("\(tasks.formatted()) tasks a day") }
        return parts.joined(separator: " · ")
    }

    private var timezones: [String] {
        var list = TimeZone.knownTimeZoneIdentifiers
        if !timezone.isEmpty && !list.contains(timezone) { list.insert(timezone, at: 0) }
        return list
    }

    private func load() {
        guard let p = account.profile else { return }
        loaded = false
        displayName = p.displayName; firstName = p.firstName; lastName = p.lastName; pronouns = p.pronouns
        timezone = p.timezone.isEmpty ? TimeZone.current.identifier : p.timezone
        month = p.birthday?.month ?? 0
        day = p.birthday.map { "\($0.day)" } ?? ""
        year = p.birthday?.year.map { "\($0)" } ?? ""
        callIntro = p.callIntro; bio = p.bio; xHandle = p.xHandle; linkedin = p.linkedinHandle; website = p.websiteURL; tag = p.foTag
        DispatchQueue.main.async { loaded = true }
    }

    private func saveDetails() {
        guard loaded, let p = account.profile else { return }
        let birthday: Birthday? = (month > 0 && Int(day) != nil) ? Birthday(month: month, day: Int(day)!, year: Int(year)) : nil
        let changed = displayName != p.displayName || firstName != p.firstName || lastName != p.lastName || pronouns != p.pronouns
            || timezone != p.timezone || birthday != p.birthday
        guard changed else { return }
        Task { await account.saveDetails(displayName: displayName, firstName: firstName, lastName: lastName, pronouns: pronouns,
                                         timezone: timezone, birthday: birthday) }
    }

    private func savePublic() {
        guard let p = account.profile,
              bio != p.bio || xHandle != p.xHandle || linkedin != p.linkedinHandle || website != p.websiteURL else { return }
        Task { await account.savePublicProfile(bio: bio, x: xHandle, linkedin: linkedin, website: website) }
    }

    private func redeem() {
        let value = code.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return }
        Task { if await account.redeem(code: value) { redeeming = false; code = "" } }
    }

    private func emailRow(_ email: String, tag: String, removable: Bool) -> some View {
        HStack {
            Text(email).font(.inter(15))
            Text(tag).font(.inter(12, .medium)).padding(.horizontal, 8).frame(height: 22)
                .background(FoColors.field, in: Capsule()).foregroundStyle(FoColors.muted)
            Spacer()
            if removable {
                Button("Remove") { Task { await account.removeSecondaryEmail(email) } }.buttonStyle(.plain)
                    .font(.inter(14)).foregroundStyle(FoColors.muted)
            }
        }
        .padding(.vertical, 10)
    }
}

// MARK: Address

struct AddressSettings: View {
    let account: AccountStore
    @State private var editing: SavedAddress?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsHeading(title: "Addresses", detail: "Used to pre-fill checkout when your agent shops for you. Your default is the one it uses unless you say otherwise – your agent can add addresses as you shop.")
            let addresses = account.profile?.addresses ?? []
            if addresses.isEmpty {
                Text("No addresses saved – your agent will ask when you first check out.").font(.inter(15)).foregroundStyle(FoColors.muted)
            }
            ForEach(addresses) { address in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(address.label.isEmpty ? "\(address.firstName) \(address.lastName)" : address.label).font(.inter(15, .medium))
                            if address.id == account.profile?.defaultAddressID {
                                Text("Default").font(.inter(12, .medium)).padding(.horizontal, 8).frame(height: 22)
                                    .background(FoColors.field, in: Capsule())
                            }
                        }
                        Text(address.summary).font(.inter(14)).foregroundStyle(FoColors.muted)
                    }
                    Spacer()
                    Menu {
                        Button("Edit…") { editing = address }
                        if address.id != account.profile?.defaultAddressID {
                            Button("Make default") { Task { await account.setDefaultAddress(address.id) } }
                        }
                        Button("Delete", role: .destructive) { Task { await account.deleteAddress(address.id) } }
                    } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                .padding(16)
                .background(FoColors.field, in: RoundedRectangle(cornerRadius: 16))
            }
            PillButton(title: "Add address") { editing = SavedAddress() }.padding(.top, 8)
        }
        .sheet(item: $editing) { address in AddressForm(account: account, address: address) }
    }
}

private struct AddressForm: View {
    let account: AccountStore
    @State var address: SavedAddress
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(address.id.isEmpty ? "Add address" : "Edit address").font(.inter(18, .semibold))
            Form {
                TextField("Label (Home, Work…)", text: $address.label)
                TextField("First name", text: $address.firstName)
                TextField("Last name", text: $address.lastName)
                TextField("Address line 1", text: $address.line1)
                TextField("Address line 2", text: $address.line2)
                TextField("City", text: $address.city)
                TextField("State / region", text: $address.region)
                TextField("Postal code", text: $address.postalCode)
                TextField("Country", text: $address.country)
                TextField("Phone", text: $address.phone)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { Task { if await account.saveAddress(address) { dismiss() } } }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 420)
    }
}

// MARK: Contacts

struct ContactSettings: View {
    let account: AccountStore
    @State private var query = ""
    @State private var adding = false
    @State private var name = ""
    @State private var email = ""
    @State private var notes = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("People you and Fo know. Fo adds anyone new you mention, and when you and someone on Wajo add each other, your Fos can message each other.")
                .font(.inter(15)).foregroundStyle(FoColors.muted)
            HStack {
                PillButton(title: "Add") { adding = true }
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(FoColors.muted)
                    TextField("Search…", text: $query).textFieldStyle(.plain).font(.inter(15))
                }
                .padding(.horizontal, 14).frame(height: 40).background(FoColors.field, in: Capsule())
            }
            let shown = account.contacts.filter {
                query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.email.localizedCaseInsensitiveContains(query)
            }
            VStack(spacing: 0) {
                ForEach(shown) { contact in
                    HStack(spacing: 12) {
                        UserPicture(url: nil, name: contact.name.isEmpty ? contact.email : contact.name, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(contact.name.isEmpty ? "No name yet" : contact.name).font(.inter(15, .medium))
                                .foregroundStyle(contact.name.isEmpty ? FoColors.muted : FoColors.text)
                            Text([contact.email, contact.phone, contact.detail].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.inter(14)).foregroundStyle(FoColors.muted).lineLimit(1)
                        }
                        Spacer()
                        Menu {
                            if !contact.email.isEmpty {
                                Button("Copy email") {
                                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(contact.email, forType: .string)
                                }
                            }
                            Button("Delete", role: .destructive) { Task { await account.deleteContact(contact.id) } }
                        } label: { Image(systemName: "ellipsis") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .accessibilityLabel("Manage \(contact.email)")
                    }
                    .padding(.vertical, 10)
                    Divider()
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Better with someone you know").font(.inter(15, .medium))
                Text("Invite someone to Wajo. Your trusted circle starts with a conversation.").font(.inter(14)).foregroundStyle(FoColors.muted)
            }
            .padding(.top, 12)
        }
        .task { await account.loadContacts() }
        .sheet(isPresented: $adding) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Add contact").font(.inter(18, .semibold))
                Form {
                    TextField("Name", text: $name)
                    TextField("Email", text: $email)
                    TextField("Notes", text: $notes)
                }
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { adding = false }.keyboardShortcut(.cancelAction)
                    Button("Add") {
                        Task {
                            if await account.addContact(name: name, email: email, notes: notes) {
                                adding = false; name = ""; email = ""; notes = ""
                            }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.isEmpty && email.isEmpty)
                }
            }
            .padding(22).frame(width: 400)
        }
    }
}

// MARK: Payments

struct PaymentSettings: View {
    let account: AccountStore
    @State private var adding = false
    @State private var renaming: PaymentCard?
    @State private var newLabel = ""
    @State private var removing: PaymentCard?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsHeading(title: "Payment methods", detail: "Link a card so your agent can make purchases on your behalf. Your card details are held securely by Stripe – we never see or store the full number.")
            ForEach(account.cards) { card in
                HStack(spacing: 12) {
                    Image(systemName: "creditcard").font(.system(size: 16))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.label.isEmpty ? card.summary : card.label).font(.inter(15, .medium))
                        if !card.label.isEmpty { Text(card.summary).font(.inter(13)).foregroundStyle(FoColors.muted) }
                    }
                    if card.isDefault {
                        Text("Default").font(.inter(12, .medium)).padding(.horizontal, 8).frame(height: 22)
                            .background(FoColors.canvas, in: Capsule())
                    }
                    Spacer()
                    Menu {
                        if !card.isDefault { Button("Make default") { Task { await account.updateCard(card.id, makeDefault: true) } } }
                        Button("Rename…") { newLabel = card.label; renaming = card }
                        Divider()
                        Button("Remove", role: .destructive) { removing = card }
                    } label: { Image(systemName: "ellipsis").frame(width: 28, height: 28) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("Card actions")
                }
                .padding(14).background(FoColors.field, in: RoundedRectangle(cornerRadius: 14))
            }
            if account.cards.isEmpty { Text("No payment method yet.").font(.inter(14)).foregroundStyle(FoColors.muted) }
            if account.cards.count < 5 {
                PillButton(title: "Add payment method") { adding = true }
            } else {
                Text("You can save up to 5 cards.").font(.inter(13)).foregroundStyle(FoColors.muted)
            }
            SettingsDivider()
            SettingsHeading(title: "Balance",
                            detail: (account.creditCents ?? 0) > 0
                                ? "\(Self.dollars(account.creditCents ?? 0)) gift balance from Wajo – used automatically for agent purchases."
                                : "No outstanding balance.")
        }
        .task { await account.loadPayments() }
        .sheet(isPresented: $adding) { CardEntrySheet(account: account) }
        .sheet(item: $renaming) { card in
            VStack(alignment: .leading, spacing: 14) {
                Text("Card name").font(.inter(17, .semibold))
                TextField("Card name", text: $newLabel)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { renaming = nil }.keyboardShortcut(.cancelAction)
                    Button("Save") {
                        let label = newLabel.trimmingCharacters(in: .whitespaces)
                        renaming = nil
                        Task { await account.updateCard(card.id, label: label) }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22).frame(width: 360)
        }
        .alert("Remove this card?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Cancel", role: .cancel) { removing = nil }
            Button("Remove", role: .destructive) {
                if let id = removing?.id { Task { await account.removeCard(id) } }
                removing = nil
            }
        } message: { Text(removing?.summary ?? "") }
    }

    private static func dollars(_ cents: Int) -> String {
        (Double(cents) / 100).formatted(.currency(code: "USD"))
    }
}

// MARK: Invites

struct InviteSettings: View {
    let account: AccountStore
    @State private var email = ""
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsHeading(title: "Invite friends", detail: "Invite friends to \(account.plan?.name ?? "Fo") by email or invite link.")
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Your \(account.plan?.name ?? "Fo") invite link").font(.inter(15, .medium))
                    Spacer()
                    if let left = account.invite?.remaining ?? account.plan?.inviteSeats {
                        Text("\(left) invites left").font(.inter(14)).foregroundStyle(FoColors.muted)
                    }
                }
                Text("A secret worth sharing").font(.inter(20, .medium))
                Text("They’ll start on \(account.plan?.name ?? "Fo"), just like you. One invite is used when they join.")
                    .font(.inter(15)).foregroundStyle(FoColors.muted)
                if let url = account.invite?.shareURL {
                    HStack {
                        Text(url.absoluteString).font(.inter(14)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer()
                        PillButton(title: copied ? "Link copied" : "Copy link", filled: true) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url.absoluteString, forType: .string)
                            copied = true
                        }
                    }
                }
            }
            .padding(20)
            .background(FoColors.field, in: RoundedRectangle(cornerRadius: 20))
            HStack(alignment: .bottom, spacing: 12) {
                FieldLabel(label: "Send as email invite") { PillField(placeholder: "friend@email.com", text: $email) }
                PillButton(title: "Send invite") {
                    let target = email
                    Task { if await account.sendInvite(to: target) { email = "" } }
                }
                .disabled(!email.contains("@"))
            }
            let joined = account.invite?.invitees ?? []
            if joined.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No friends have joined yet").font(.inter(16, .medium))
                    Text("Send an email invite or share your link. Friends appear here once they join.").font(.inter(14))
                        .foregroundStyle(FoColors.muted)
                }
                .padding(.top, 12)
            } else {
                ForEach(joined) { invitee in
                    HStack { Text(invitee.label); Spacer(); Text(invitee.joined ? "Joined" : "Invited").foregroundStyle(FoColors.muted) }
                        .font(.inter(15))
                }
            }
        }
    }
}

// MARK: Connections

struct ConnectionSettings: View {
    let account: AccountStore
    @State private var query = ""
    @State private var signIn: SignInPage?
    @State private var keyInfo: ConnectionItem?

    struct SignInPage: Identifiable {
        let provider: String
        let url: URL
        var id: String { url.absoluteString }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(FoColors.muted)
                TextField("Search", text: $query).textFieldStyle(.plain).font(.inter(15))
            }
            .padding(.horizontal, 14).frame(height: 40).background(FoColors.field, in: Capsule())
            let shown = account.connections.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            let connected = shown.filter { !$0.accounts.isEmpty }
            let other = shown.filter { $0.accounts.isEmpty }
            if !connected.isEmpty {
                Text("Connected").font(.inter(16, .medium)).padding(.top, 8)
                ForEach(connected) { row($0) }
            }
            Text("Not connected").font(.inter(16, .medium)).padding(.top, 8)
            if account.connections.isEmpty { ProgressView().controlSize(.small) }
            ForEach(other) { row($0) }
            VStack(alignment: .leading, spacing: 4) {
                Text("Don't see the connector you need?").font(.inter(15, .medium))
                Text("Let us know what you'd like us to add.").font(.inter(14)).foregroundStyle(FoColors.muted)
            }
            .padding(.top, 16)
        }
        .task { await account.loadConnections() }
        .sheet(item: $signIn) { page in
            WebSheet(title: "Connect \(account.connections.first { $0.kind == .oauth(providerName: page.provider) }?.name ?? page.provider)", url: page.url, callbackScheme: "wajo") { _ in
                signIn = nil
                Task { await account.loadConnections() }
            }
        }
        .sheet(item: $keyInfo) { item in
            VStack(alignment: .leading, spacing: 14) {
                Text("Connect \(item.name)").font(.inter(17, .semibold))
                Text("\(item.name) connects with a key instead of a sign-in. This app can't save connection keys yet; ask Fo in a chat to connect it, and Fo will walk you through it.")
                    .font(.inter(14)).foregroundStyle(FoColors.muted).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Close") { keyInfo = nil }.keyboardShortcut(.cancelAction)
                }
            }
            .padding(22).frame(width: 420)
        }
    }

    private func row(_ item: ConnectionItem) -> some View {
        HStack(spacing: 12) {
            Text(item.name.prefix(1)).font(.inter(15, .semibold)).frame(width: 36, height: 36)
                .background(FoColors.field, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.inter(15, .medium))
                Text(item.accounts.isEmpty ? item.tagline : item.accounts.joined(separator: ", ")).font(.inter(14))
                    .foregroundStyle(item.needsReconnect ? FoColors.warning : FoColors.muted).lineLimit(1)
            }
            Spacer()
            switch item.kind {
            case .oauth(let provider):
                if item.accounts.isEmpty || item.needsReconnect {
                    PillButton(title: item.needsReconnect ? "Reconnect" : "Connect") { connect(provider) }
                } else {
                    Button("Add another account") { connect(provider, add: true) }.buttonStyle(.plain).font(.inter(14))
                        .foregroundStyle(FoColors.muted)
                    PillButton(title: "Disconnect") { Task { await account.disconnect(provider: provider) } }
                }
            default:
                PillButton(title: "Connect") { keyInfo = item }
            }
        }
        .padding(.vertical, 6)
    }

    private func connect(_ provider: String, add: Bool = false) {
        Task {
            guard let url = await account.connectURL(provider: provider, addAccount: add) else { return }
            if provider.lowercased().contains("google") || url.host?.contains("google") == true {
                SystemSignIn.shared.start(url, scheme: "wajo") { _ in Task { await account.loadConnections() } }
            } else {
                signIn = SignInPage(provider: provider, url: url)
            }
        }
    }
}

// MARK: Permissions

struct PermissionSettings: View {
    let account: AccountStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsHeading(title: "Send email from your Gmail", detail: "Let your agents send email from a connected Google account, as you. Mail goes out from your address, in your name, with no agent signature, and shows up in your Sent folder.")
            if account.sendPermissions.isEmpty {
                Text("Connect a Google account in Connections first.").font(.inter(14)).foregroundStyle(FoColors.muted)
            }
            ForEach(account.sendPermissions) { permission in
                Toggle(isOn: Binding(get: { permission.enabled },
                                     set: { value in Task { await account.setSendPermission(permission, enabled: value) } })) {
                    Text(permission.label).font(.inter(15))
                }
                .toggleStyle(.switch)
                .padding(14).background(FoColors.field, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .task { await account.loadPermissions() }
    }
}

struct WebsiteChatSettings: View {
    let account: AccountStore
    @State private var name = ""
    @State private var faq = ""
    @State private var copied = false
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let widget = account.webWidget {
                installed(widget)
                SettingsDivider()
                faqEditor(widget)
            } else if account.webWidgetMissing {
                SettingsHeading(title: "Website chat", detail: "Add a chat to your website. Visitors talk to Fo, and Fo answers from your FAQ.")
                PillButton(title: "Set up website chat", filled: true) { run { await account.createWebWidget() } }
                    .disabled(busy)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task { await account.loadWebWidget(); fill() }
        .onChange(of: account.webWidget?.key) { _, _ in fill() }
        // Web re-checks every few seconds until the site is detected.
        .task(id: account.webWidget?.pinnedOrigin.isEmpty ?? false) {
            while account.webWidget?.pinnedOrigin.isEmpty == true, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await account.loadWebWidget()
            }
        }
    }

    private func installed(_ widget: WebWidget) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                SettingsHeading(title: "Website chat", detail: "Paste this tag into your site's HTML, just before the closing body tag.")
                Spacer()
                Toggle("", isOn: Binding(get: { widget.enabled },
                                         set: { on in run { await account.updateWebWidget(["enabled": on]) } }))
                    .toggleStyle(.switch).labelsHidden().disabled(busy)
                    .accessibilityLabel("Website chat on")
            }
            VStack(alignment: .leading, spacing: 12) {
                Text(widget.snippet)
                    .font(.system(size: 13, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(widget.snippet, forType: .string)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                } label: {
                    Label(copied ? "Copied!" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.inter(14, .medium)).padding(.horizontal, 14).frame(height: 34)
                        .background(FoColors.canvas, in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FoColors.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(siteTitle(widget)).font(.inter(15, .medium))
                    Text(siteDetail(widget)).font(.inter(14)).foregroundStyle(FoColors.muted)
                }
                Spacer()
                if !widget.pinnedOrigin.isEmpty {
                    if !widget.originConfirmed {
                        PillButton(title: "Confirm", filled: true) {
                            run { await account.updateWebWidget(["confirmOrigin": true]) }
                        }
                    }
                    PillButton(title: "Reset") { run { await account.updateWebWidget(["resetOrigin": true]) } }
                }
            }
            .disabled(busy)
            .padding(16)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(FoColors.line, lineWidth: 1))
        }
    }

    private func faqEditor(_ widget: WebWidget) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsHeading(title: "FAQ", detail: "Fo answers visitors from this. Add your hours, prices, services and anything people often ask.")
            FieldLabel(label: "Chat name", hint: name.trimmingCharacters(in: .whitespaces).isEmpty ? "Give your chat a name." : nil) {
                PillField(placeholder: "", text: $name) {}
                    .onChange(of: name) { _, new in if new.count > 40 { name = String(new.prefix(40)) } }
            }
            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $faq)
                    .font(.inter(15))
                    .scrollContentBackground(.hidden)
                    .padding(12)
                    .frame(minHeight: 240)
                    .background(FoColors.field, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .onChange(of: faq) { _, new in if new.count > 4000 { faq = String(new.prefix(4000)) } }
                    .accessibilityLabel("FAQ")
                if let note = faqNote(widget) {
                    Text(note).font(.inter(13)).foregroundStyle(FoColors.muted)
                }
            }
            PillButton(title: "Save", filled: true) { save(widget) }
                .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty
                          || (name == widget.agentName && faq == widget.faq && !widget.faqDrafted))
        }
    }

    private func siteTitle(_ widget: WebWidget) -> String {
        if widget.pinnedOrigin.isEmpty { return "Not installed yet." }
        return widget.originConfirmed ? "Installed on \(widget.pinnedOrigin)" : "Detected on \(widget.pinnedOrigin). Is this your site?"
    }

    private func siteDetail(_ widget: WebWidget) -> String {
        if widget.pinnedOrigin.isEmpty { return "Open your site and it shows up here for you to confirm." }
        return widget.originConfirmed ? "The chat only shows on this site." : "Visitors can chat once you confirm it."
    }

    private func faqNote(_ widget: WebWidget) -> String? {
        if widget.faqDrafted { return "Drafted from your website. Review it before visitors rely on it." }
        if widget.faq.isEmpty && widget.faqDraftFailed { return "Fo couldn’t read your website to draft this. Write your FAQ here." }
        if widget.faq.isEmpty { return "Fo will draft this from your website once you confirm it, or write it yourself." }
        return nil
    }

    private func fill() {
        guard let widget = account.webWidget else { return }
        name = widget.agentName
        faq = widget.faq
    }

    private func save(_ widget: WebWidget) {
        var body: [String: any Sendable] = [:]
        let clean = name.trimmingCharacters(in: .whitespaces)
        if clean != widget.agentName { body["name"] = clean }
        if faq != widget.faq || widget.faqDrafted { body["faq"] = faq }
        run { await account.updateWebWidget(body, success: "Saved.") }
    }

    private func run(_ work: @escaping () async -> Bool) {
        busy = true
        Task { _ = await work(); busy = false; fill() }
    }
}

// MARK: Microphone

struct MicrophoneSettings: View {
    @Bindable private var mics = Microphones.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsHeading(title: "Microphone", detail: "Used for dictation and Live Voice.")
            VStack(alignment: .leading, spacing: 12) {
                FoSelect(selection: $mics.choice,
                         options: [("", mics.automaticLabel)] + mics.devices.map { device in
                             (device.uid, device.bluetooth ? "\(device.name) (lower audio quality)" : device.name)
                         })
                .frame(maxWidth: 480)
            }
            .padding(.bottom, 12)
            Text("Automatic uses your Mac's input unless that's a Bluetooth headset. Using a headset's mic switches it to low-quality call audio, so everything else playing in it sounds choppy. Automatic picks the built-in microphone instead.")
                .font(.inter(14)).foregroundStyle(FoColors.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 520, alignment: .leading)
        }
        .task { mics.reload() }
    }
}

// MARK: Notifications

struct NotificationSettings: View {
    let account: AccountStore
    @AppStorage("notify.finishedRuns") private var finishedRuns = true
    @AppStorage("notify.sound") private var sound = true
    @State private var authorized: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .top) {
                SettingsHeading(title: "Mac notifications", detail: "Get told when an agent finishes, or stops and needs you – a verification code, a purchase approval, a sign-in – while you are in another app.")
                Spacer()
                if authorized == true {
                    Text("On").font(.inter(14)).foregroundStyle(FoColors.muted)
                } else {
                    PillButton(title: "Turn on") {
                        Task {
                            authorized = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
                            if authorized == false,
                               let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            }
            toggle("Finished runs", "Say so when a run lands while you are elsewhere. Turning this off keeps the alerts for a run that stops and needs you.", $finishedRuns)
            toggle("Alert sound", "Play a chime alongside a notification when Fo isn't the app you are looking at.", $sound)
            toggle("Task updates while you're away", "When a task you started in a chat here finishes and that chat isn't open, we text you if your phone is connected, otherwise we email you.",
                   Binding(get: { !(account.profile?.taskDoneNoticesOff ?? false) },
                           set: { on in Task { await account.saveNotices(taskDoneOff: !on) } }))
            toggle("Replies", "When Fo finishes a reply and that chat isn't open, we send a push to your phone and to browsers where notifications are on.",
                   Binding(get: { !(account.profile?.replyNoticesOff ?? false) },
                           set: { on in Task { await account.saveNotices(replyOff: !on) } }))
            toggle("Product news", "Occasional updates about new things Fo can do.",
                   Binding(get: { account.productNews }, set: { on in Task { await account.setProductNews(on) } }))
        }
        .task {
            await account.loadNotifications()
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            authorized = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        }
    }

    private func toggle(_ title: String, _ detail: String, _ value: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.inter(20, .medium))
                Text(detail).font(.inter(15)).foregroundStyle(FoColors.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: value).toggleStyle(.switch).labelsHidden().accessibilityLabel(title)
        }
    }
}

// MARK: Keyboard

struct KeyboardSettings: View {
    let account: AccountStore
    @State private var holdKey = HoldKey.current
    @State private var recording = false
    static let languages: [(String, String)] = [("", "Auto"), ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"),
                                                ("hi", "Hindi"), ("ru", "Russian"), ("pt", "Portuguese"), ("ja", "Japanese"),
                                                ("it", "Italian"), ("nl", "Dutch")]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Fo web: Hold to talk, then Dictation language.
            HStack(alignment: .top, spacing: 16) {
                SettingsHeading(title: "Hold to talk", detail: "Hold this key in any chat to dictate, and let go to stop.")
                Spacer()
                Text(holdKey?.label ?? "Off")
                    .font(.inter(13, .medium)).foregroundStyle(FoColors.muted)
                    .padding(.horizontal, 6).frame(height: 22)
                    .background(FoColors.field, in: RoundedRectangle(cornerRadius: 6))
                    .padding(.top, 9)
                PillButton(title: "Change") { recording = true }
            }
            Divider().padding(.top, 8).padding(.bottom, 32)
            HStack(alignment: .top, spacing: 16) {
                SettingsHeading(title: "Dictation language", detail: "Auto picks up English, Spanish, French, German, Hindi, Russian, Portuguese, Japanese, Italian and Dutch, even mixed. Pick a language to dictate in anything else.")
                Spacer()
                FoSelect(selection: Binding(get: { account.dictationLanguage },
                                            set: { value in Task { await account.setDictationLanguage(value) } }),
                         options: Self.languages)
                .frame(width: 200)
            }
            Divider().padding(.top, 8).padding(.bottom, 32)
            VStack(alignment: .leading, spacing: 10) {
                SettingsHeading(title: "Shortcuts", detail: "Fo on your Mac.")
                shortcut("Quick Compose from any app", "⌃⌥Space")
                shortcut("New chat", "⇧⌘O")
                shortcut("Chat history", "⇧⌘K")
                shortcut("Toggle sidebar", "⌘B")
                shortcut("Refresh", "⌘R")
                shortcut("Send", "↩")
                shortcut("New line", "⇧↩")
            }
        }
        .task { await account.loadKeyboard() }
        .sheet(isPresented: $recording) { HoldKeyRecorder { holdKey = HoldKey.current } }
    }

    private func shortcut(_ title: String, _ keys: String) -> some View {
        HStack {
            Text(title).font(.inter(15))
            Spacer()
            Text(keys).font(.inter(14, .medium)).padding(.horizontal, 10).frame(height: 28)
                .background(FoColors.field, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
