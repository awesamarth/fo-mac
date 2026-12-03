import AppKit
import FoCore
import SwiftUI

struct UserPicture: View {
    let url: URL?
    let name: String
    var size: CGFloat = 28

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Text(name.prefix(1).uppercased())
                .font(.inter(size * 0.42, .semibold))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(FoColors.field)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// Fo web's account menu (sidebar footer).
struct ProfileMenu: View {
    let account: AccountStore
    let open: (WorkspacePage) -> Void
    let feedback: () -> Void
    let signOut: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button { go(.profile) } label: {
                HStack(spacing: 10) {
                    UserPicture(url: account.profile?.pictureURL, name: account.profile?.name ?? "", size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(account.profile?.email ?? "").font(.inter(14, .medium)).lineLimit(1).truncationMode(.tail)
                        Text(account.profile?.name ?? "").font(.inter(13)).foregroundStyle(FoColors.muted).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .medium)).foregroundStyle(FoColors.muted)
                }
                .padding(8)
                .background(FoColors.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.bottom, 6)
            Divider().padding(.bottom, 4)
            item("Profile", "person.crop.circle") { go(.profile) }
            item("Settings", "gearshape") { go(.settings(.general)) }
            item("Connections", "powerplug") { go(.settings(.connections)) }
            item("Leave feedback", "exclamationmark.bubble") { dismiss(); feedback() }
            if let signOut {
                Divider().padding(.vertical, 4)
                item("Log Out", "rectangle.portrait.and.arrow.right") { dismiss(); signOut() }
            }
        }
        .padding(8)
        .frame(width: 290)
        .foregroundStyle(FoColors.text)
    }

    private func go(_ page: WorkspacePage) { dismiss(); open(page) }

    private func item(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 14)).frame(width: 18)
                Text(title).font(.inter(14))
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverRowStyle())
    }
}

/// Fo web's /u/<tag> page for the signed-in user.
struct ProfilePageView: View {
    let account: AccountStore
    let store: ChatStore
    let edit: () -> Void
    @State private var tab = "Story"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 20) {
                    UserPicture(url: account.profile?.pictureURL, name: account.profile?.name ?? "", size: 100)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(account.profile?.name ?? "").font(.inter(34))
                        Text(subtitle).font(.inter(16)).foregroundStyle(FoColors.muted)
                    }
                    Spacer()
                    pill("Edit profile", action: edit)
                }
                links.padding(.top, 20)
                HStack(spacing: 24) {
                    count(account.following, "following")
                    count(account.followers, "followers")
                }
                .padding(.top, 18)
                HStack {
                    Text("Fo impact").font(.inter(16)).foregroundStyle(FoColors.muted)
                    Spacer()
                    Text("Updated nightly").font(.inter(13)).foregroundStyle(FoColors.muted)
                }
                .padding(.top, 48)
                HStack(spacing: 16) {
                    impactCard("clock", "Hours saved", account.impact.map { String(format: "%.1fh", $0.hoursSaved) } ?? "—",
                               "Calls, browsing and app work")
                    impactCard("checkmark.circle", "Tasks done", account.impact.map { "\($0.tasksDone)" } ?? "—", "Since joining")
                }
                .padding(.top, 14)
                HStack(spacing: 4) {
                    tabButton("Story", nil)
                    tabButton("Prompts", account.promptCount)
                    tabButton("Fo Friends", account.following)
                }
                .padding(.top, 40)
                Group {
                    switch tab {
                    case "Prompts":
                        if account.myPrompts.isEmpty { emptyCard("No prompts yet.") }
                        else { ForEach(account.myPrompts) { PromptCard(prompt: $0) { store.startChat($0) } } }
                    case "Fo Friends":
                        emptyCard("No Fo friends yet.")
                    default:
                        foTypeCard
                    }
                }
                .padding(.top, 16)
            }
            .frame(maxWidth: 900, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.top, 70)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .foScrollBar()
        .task { await account.loadProfilePage() }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let tag = account.profile?.foTag, !tag.isEmpty { parts.append("@" + tag) }
        if !account.joinedMonth.isEmpty { parts.append("Joined " + account.joinedMonth) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var links: some View {
        let p = account.profile
        HStack(spacing: 10) {
            if let x = p?.xHandle, !x.isEmpty { chip("𝕏", "@" + x, url: "https://x.com/\(x)") }
            if let li = p?.linkedinHandle, !li.isEmpty { chip("in", li, url: "https://www.linkedin.com/in/\(li)") }
            if let site = p?.websiteURL, !site.isEmpty {
                chip("globe", site.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/")), url: site.hasPrefix("http") ? site : "https://" + site)
            }
        }
    }

    private func chip(_ icon: String, _ label: String, url: String) -> some View {
        Link(destination: URL(string: url) ?? URL(string: "https://wajo.ai")!) {
            HStack(spacing: 6) {
                if icon == "globe" { Image(systemName: "globe").font(.system(size: 13)) }
                else { Text(icon).font(.inter(13, .bold)) }
                Text(label).font(.inter(15))
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(FoColors.field, in: Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(FoColors.text.opacity(0.85))
    }

    private func count(_ value: Int, _ label: String) -> some View {
        (Text("\(value) ").font(.inter(16, .semibold)) + Text(label).font(.inter(16)).foregroundStyle(FoColors.muted))
    }

    private func impactCard(_ icon: String, _ title: String, _ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.inter(15)).foregroundStyle(FoColors.muted)
            Text(value).font(.inter(36, .semibold))
            Text(caption).font(.inter(14)).foregroundStyle(FoColors.muted)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FoColors.field, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func tabButton(_ title: String, _ count: Int?) -> some View {
        Button { tab = title } label: {
            HStack(spacing: 6) {
                Text(title)
                if let count { Text("\(count)").foregroundStyle(FoColors.muted) }
            }
            .font(.inter(15, .medium))
            .padding(.horizontal, 18)
            .frame(height: 40)
            .background(tab == title ? FoColors.field : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var foTypeCard: some View {
        if let type = account.foType {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(account.profile?.name ?? "Your")’s Fo type").font(.inter(14)).foregroundStyle(FoColors.muted)
                Text(type.name).font(.inter(28, .semibold))
                Text("\(type.subtitle) · “\(type.catchphrase)”").font(.inter(15)).foregroundStyle(FoColors.muted)
                if let guess = type.guessName { Text("You guessed \(guess)").font(.inter(14)).foregroundStyle(FoColors.muted) }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FoColors.field, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        } else {
            HStack(spacing: 16) {
                FoAvatar(size: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Fo has you figured out").font(.inter(17, .semibold))
                    Text("Guess your type, then see if Fo agrees.").font(.inter(15)).foregroundStyle(FoColors.muted)
                }
                Spacer()
                // Guess first, then Fo reveals (Android `FoTypeRevealBody(guess)`), all in the app.
                Menu {
                    Section("Your guess") {
                        ForEach(FoTypeInfo.allKeys, id: \.self) { key in
                            Button(FoTypeInfo.displayName(key)) { Task { await account.revealFoType(guess: key) } }
                        }
                    }
                    Button("Just show me") { Task { await account.revealFoType(guess: nil) } }
                } label: {
                    Text("See your Fo type")
                        .font(.inter(15, .medium))
                        .padding(.horizontal, 18).frame(height: 40)
                        .background(FoColors.text, in: Capsule()).foregroundStyle(FoColors.canvas)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            .padding(24)
            .background(FoColors.field, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }

    private func emptyCard(_ text: String) -> some View {
        Text(text).font(.inter(15)).foregroundStyle(FoColors.muted)
            .frame(maxWidth: .infinity).padding(.vertical, 40)
            .background(FoColors.field, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func pill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.inter(15, .medium)).padding(.horizontal, 20).frame(height: 42)
                .background(FoColors.field, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A Discover prompt card (Fo web's feed item).
struct PromptCard: View {
    let prompt: Fompt
    var setSaved: ((Bool) -> Void)? = nil
    let tryIt: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Self.cover(prompt.id).frame(height: 160)
                .overlay(alignment: .topTrailing) {
                    if let setSaved {
                        // Fo web's bookmark: a dark round button on the cover.
                        Button { setSaved(!prompt.saved) } label: {
                            Image(systemName: prompt.saved ? "bookmark.fill" : "bookmark")
                                .font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
                                .frame(width: 34, height: 34).background(Color.black.opacity(0.85), in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(14)
                        .help(prompt.saved ? "Remove from Saved" : "Save")
                        .accessibilityLabel(prompt.saved ? "Remove \(prompt.title) from Saved" : "Save \(prompt.title)")
                    }
                }
            VStack(alignment: .leading, spacing: 8) {
                Text(prompt.title).font(.inter(16, .semibold)).lineLimit(1)
                Text(prompt.prompt.replacingOccurrences(of: "\n", with: " ")).font(.inter(14)).foregroundStyle(FoColors.muted)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    UserPicture(url: prompt.ownerPicture, name: prompt.ownerName, size: 26)
                    Text(prompt.ownerName).font(.inter(14)).foregroundStyle(FoColors.muted)
                    if prompt.ownerOG {
                        Text("OG").font(.inter(11, .semibold)).padding(.horizontal, 6).frame(height: 18)
                            .background(FoColors.muted.opacity(0.35), in: Capsule())
                    }
                    Label("\(prompt.uses)", systemImage: "arrow.2.squarepath").font(.inter(13)).foregroundStyle(FoColors.muted)
                    Label("\(prompt.views)", systemImage: "eye").font(.inter(13)).foregroundStyle(FoColors.muted)
                    Spacer()
                    Button { tryIt(prompt.prompt) } label: {
                        Text("Try it").font(.inter(13, .medium)).padding(.horizontal, 12).frame(height: 28)
                            .background(FoColors.field, in: Capsule()).contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
            }
            .padding(16)
        }
        .background(FoColors.card)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FoColors.line, lineWidth: 1))
    }

    /// Soft gradient cover, stable per prompt (Fo web uses generated gradients).
    static func cover(_ seed: String) -> some View {
        var hash: UInt64 = 1469598103934665603
        for byte in seed.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        func hue(_ shift: Int) -> Color {
            Color(hue: Double((hash >> UInt64(shift)) % 360) / 360, saturation: 0.35, brightness: 0.9)
        }
        return LinearGradient(colors: [hue(0), hue(13), hue(29)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Fo web's "Fo details" side panel.
struct FoPanel: View {
    let account: AccountStore
    let store: ChatStore
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 13)).frame(width: 28, height: 28) }
                    .buttonStyle(.plain).foregroundStyle(FoColors.muted).accessibilityLabel("Close profile")
            }
            VStack(spacing: 8) {
                FoAvatar(size: 72)
                Text("Fo").font(.inter(20, .semibold))
                Text("Your personal assistant").font(.inter(14)).foregroundStyle(FoColors.muted)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 20)
            VStack(spacing: 0) {
                if let email = account.foEmail { reach("Email", email) }
                if let phone = account.foPhone {
                    Divider()
                    reach("Phone", Self.formatPhone(phone))
                }
            }
            .background(FoColors.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text("Made by Fo").font(.inter(14, .semibold)).padding(.top, 24).padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 2) {
                    if account.madeByFo.isEmpty {
                        Text("Calls and files Fo makes show up here.").font(.inter(13)).foregroundStyle(FoColors.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(account.madeByFo) { item in
                        HStack(spacing: 10) {
                            Image(systemName: item.title == "Outbound Call" ? "phone.arrow.up.right" : item.detail == "Page" ? "doc.richtext" : "doc.text")
                                .font(.system(size: 13)).frame(width: 32, height: 32)
                                .background(FoColors.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).font(.inter(14, .medium)).lineLimit(1)
                                Text([item.detail, item.date?.formatted(date: .abbreviated, time: .omitted)].compactMap { $0 }
                                        .joined(separator: " · "))
                                    .font(.inter(12)).foregroundStyle(FoColors.muted).lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onTapGesture { if case .page(let page) = item.card { NSWorkspace.shared.open(page.url) } }
                    }
                }
            }
            .foScrollBar()
        }
        .padding(16)
        .frame(width: 340)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(FoColors.canvas)
        .task { await account.loadFoPanel(recentSessions: store.conversations.map(\.id)) }
    }

    private func reach(_ label: String, _ value: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.inter(12)).foregroundStyle(FoColors.muted)
                Text(value).font(.inter(14)).textSelection(.enabled)
            }
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value.filter { !" ()-".contains($0) || label == "Email" }, forType: .string)
            } label: { Image(systemName: "doc.on.doc").font(.system(size: 13)) }
                .buttonStyle(.plain).foregroundStyle(FoColors.muted).help("Copy").accessibilityLabel("Copy \(label.lowercased())")
        }
        .padding(12)
    }

    static func formatPhone(_ e164: String) -> String {
        let digits = e164.filter(\.isNumber)
        guard e164.hasPrefix("+1"), digits.count == 11 else { return e164 }
        let d = Array(digits.dropFirst())
        return "+1 (\(String(d[0..<3]))) \(String(d[3..<6]))-\(String(d[6..<10]))"
    }
}

struct FeedbackSheet: View {
    let account: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var idea = false
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Leave feedback").font(.inter(18, .semibold))
            Picker("", selection: $idea) {
                Text("Problem").tag(false)
                Text("Idea").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            TextEditor(text: $text).font(.inter(14)).frame(height: 140).scrollContentBackground(.hidden)
                .padding(8).background(FoColors.field, in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(sending ? "Sending…" : "Send") {
                    sending = true
                    Task {
                        if await account.sendFeedback(text, idea: idea) { dismiss() }
                        sending = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 440)
    }
}
