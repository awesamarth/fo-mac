import AppKit
import FoCore
import SwiftUI

/// Wajo's doodle illustrations, rendered from the web sprite in light and dark variants.
struct Doodle: View {
    let name: String
    var size: CGFloat = 48
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let file = "doodle-\(name)-\(scheme == .dark ? "dark" : "light")"
        Group {
            if let url = Bundle.main.url(forResource: file, withExtension: "png"), let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// Fo web's `welcome.doodles`: each card gets its category's doodle, or the next unused one in its preference list.
    static func assign(_ categories: [String]) -> [String] {
        var taken = Set<String>()
        return categories.map { category in
            let key = all.contains(category) ? category : aliases[category]
            let pick = (key.flatMap { preferences[$0] } ?? all).first { !taken.contains($0) } ?? all.first { !taken.contains($0) } ?? all[0]
            taken.insert(pick)
            return pick
        }
    }

    static let all = ["booking", "business", "children", "delivery", "doctor", "email-reply", "email-send", "events", "finance",
                      "gift", "government", "groceries", "haircut", "home-services", "insurance", "personal-care", "pets",
                      "refunds", "schedule", "subscriptions", "travel"]
    static let aliases = ["dining": "delivery", "scheduling": "booking", "meeting": "business",
                          "communication": "email-reply", "admin": "government"]
    static let preferences: [String: [String]] = [
        "booking": ["booking", "delivery", "groceries", "events", "travel", "business"],
        "business": ["business", "subscriptions", "government", "finance", "email-send", "refunds"],
        "children": ["children", "events", "gift", "pets", "personal-care", "booking"],
        "delivery": ["delivery", "groceries", "booking", "refunds", "home-services", "travel"],
        "doctor": ["doctor", "personal-care", "insurance", "booking", "haircut", "children"],
        "email-reply": ["email-reply", "email-send", "business", "subscriptions", "government", "refunds"],
        "email-send": ["email-send", "email-reply", "business", "subscriptions", "government", "booking"],
        "events": ["events", "gift", "children", "booking", "groceries", "travel"],
        "finance": ["finance", "subscriptions", "refunds", "insurance", "government", "business"],
        "gift": ["gift", "events", "children", "groceries", "delivery", "personal-care"],
        "government": ["government", "insurance", "finance", "business", "subscriptions", "refunds"],
        "groceries": ["groceries", "delivery", "booking", "gift", "home-services", "events"],
        "haircut": ["haircut", "personal-care", "booking", "doctor", "children", "events"],
        "home-services": ["home-services", "delivery", "insurance", "government", "business", "groceries"],
        "insurance": ["insurance", "government", "finance", "doctor", "home-services", "refunds"],
        "personal-care": ["personal-care", "haircut", "doctor", "children", "pets", "events"],
        "pets": ["pets", "personal-care", "children", "doctor", "home-services", "gift"],
        "refunds": ["refunds", "delivery", "finance", "subscriptions", "groceries", "business"],
        "schedule": ["schedule", "booking", "events", "business", "email-reply", "subscriptions"],
        "subscriptions": ["subscriptions", "finance", "business", "government", "refunds", "insurance"],
        "travel": ["travel", "booking", "events", "delivery", "business", "gift"],
    ]
}

/// Fo web's new-chat page: greeting, composer, three suggestions, and the Your tasks tabs.
struct HomeView: View {
    let store: ChatStore
    let account: AccountStore?
    var onVoice: (() -> Void)?
    var onDictate: (() -> Void)?
    @State private var tab: Tab = .input
    @State private var shown: [String] = []

    enum Tab: String, CaseIterable { case input = "Need your input", radar = "On radar", activity = "Last Activity" }

    private static let tryItPrompt = "Every morning at 9 AM, text my friend and me a joke about rockets."
    private static let radarExamples = ["Dispute this parking ticket, and if it fails, just pay it",
                                        "When a family birthday lands on my calendar, send me gift options",
                                        "Watch for a Yosemite campsite opening and book it"]

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Spacer(minLength: 0).frame(height: 150)
                FoAvatar(size: 76)
                greeting.padding(.top, 14).padding(.bottom, 18)
                ComposerView(store: store, onVoice: onVoice, onDictate: onDictate)
                if !visibleSuggestions.isEmpty {
                    suggestionRow.padding(.top, 18)
                }
                Spacer(minLength: 0).frame(height: 160)
                tasks
            }
            .frame(maxWidth: 720)
            .padding(.horizontal, 16)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .foScrollBar()
        .onChange(of: account?.suggestions.map(\.id) ?? []) { _, ids in
            shown = Array(shown.filter(ids.contains).prefix(3))
            for id in ids where shown.count < 3 && !shown.contains(id) { shown.append(id) }
        }
        .onAppear {
            if shown.isEmpty { shown = Array((account?.suggestions ?? []).prefix(3).map(\.id)) }
        }
    }

    private var greeting: some View {
        let hour = Calendar.current.component(.hour, from: .now)
        let part = (5..<12).contains(hour) ? "Good morning" : (12..<18).contains(hour) ? "Good afternoon" : "Good evening"
        let name = account?.profile?.greetingName ?? ""
        return (Text(part + (name.isEmpty ? "." : ", ")).foregroundStyle(FoColors.muted)
                + Text(name.isEmpty ? "" : name + ".").foregroundStyle(FoColors.text).fontWeight(.medium))
            .font(.inter(20))
            .accessibilityAddTraits(.isHeader)
    }

    private var visibleSuggestions: [Suggestion] {
        let all = account?.suggestions ?? []
        let picked = shown.compactMap { id in all.first { $0.id == id } }
        return picked.isEmpty ? Array(all.prefix(3)) : picked
    }

    private var suggestionRow: some View {
        let items = visibleSuggestions
        let doodles = Doodle.assign(items.map(\.category))
        return HStack(spacing: 12) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                SuggestionCard(title: item.title, doodle: doodles[index],
                               canSwap: (account?.suggestions.count ?? 0) > shown.count) {
                    store.startChat(item.prompt, suggestionID: item.id)
                } swap: {
                    swap(item.id)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggestions")
    }

    private func swap(_ id: String) {
        guard let all = account?.suggestions, let index = shown.firstIndex(of: id),
              let next = all.first(where: { !shown.contains($0.id) }) else { return }
        withAnimation(.spring(duration: 0.35)) { shown[index] = next.id }
    }

    // MARK: Your tasks

    private var tasks: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                ForEach(Tab.allCases, id: \.self) { item in
                    Button { withAnimation(.easeOut(duration: 0.15)) { tab = item } } label: {
                        HStack(spacing: 6) {
                            Text(item.rawValue).foregroundStyle(FoColors.text)
                            if let count = count(item), count > 0 {
                                Text(count < 1000 ? "\(count)" : "\(count / 1000)k+").foregroundStyle(FoColors.muted)
                            }
                        }
                        .font(.inter(14, .medium))
                        .padding(.horizontal, 16)
                        .frame(height: 34)
                        .background(tab == item ? FoColors.field : .clear, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab == item ? .isSelected : [])
                }
            }
            switch tab {
            case .input:
                if let items = account?.needsYou, !items.isEmpty { list(items) }
                else {
                    empty(icon: "questionmark.circle", title: "Nothing needs you right now.",
                          hint: "When an agent gets stuck on something only you can answer, it waits for you here.")
                }
            case .radar:
                empty(icon: "calendar.badge.clock", title: "Your agent's schedule is empty.",
                      hint: "Just tell it what to do and when, in a normal chat. It puts the rest on its own schedule.",
                      examples: Self.radarExamples)
            case .activity:
                if let items = account?.activity, !items.isEmpty { list(items) }
                else {
                    empty(icon: "checkmark.circle", title: "Nothing finished yet.",
                          hint: "What your agents get done shows up here, in their own words.")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Your tasks")
    }

    private func count(_ tab: Tab) -> Int? {
        switch tab {
        case .input: account?.needsYou.count
        case .radar: 0
        case .activity: account?.activity.count
        }
    }

    private func list(_ items: [HomeItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Rectangle().fill(FoColors.line).frame(height: 1) }
                Button { if let id = item.sessionID { store.select(id) } } label: {
                    HStack(spacing: 14) {
                        Image(systemName: icon(item.status))
                            .font(.system(size: 14))
                            .frame(width: 48, height: 48)
                            .background(FoColors.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.inter(15, .medium)).lineLimit(1)
                            Text(item.detail { $0.formatted(.dateTime.month(.abbreviated).day().hour().minute()) })
                                .font(.inter(14)).foregroundStyle(FoColors.muted).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HoverRowStyle())
                .disabled(item.sessionID == nil)
            }
        }
    }

    private func icon(_ status: HomeItem.Status) -> String {
        switch status {
        case .needsYou: "questionmark.circle"
        case .scheduled: "calendar.badge.clock"
        case .working: "circle.dotted"
        case .done: "checkmark.circle"
        case .didntFinish: "xmark.circle"
        }
    }

    private func empty(icon: String, title: String, hint: String, examples: [String] = []) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 20)).foregroundStyle(FoColors.muted).padding(.bottom, 4)
            Text(title).font(.inter(15, .medium))
            Text(hint).font(.inter(15)).foregroundStyle(FoColors.muted).multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            if !examples.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(examples, id: \.self) { example in
                        Text("“\(example)”").font(.inter(14)).foregroundStyle(FoColors.muted)
                    }
                }
                .padding(.top, 4)
                Button { prefill(Self.tryItPrompt) } label: {
                    Text("Try it out").font(.inter(14, .medium)).padding(.horizontal, 16).frame(height: 34)
                        .background(FoColors.field, in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 24)
        .background(FoColors.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(FoColors.line, lineWidth: 1))
    }

    private func prefill(_ text: String) {
        var draft = store.draft
        draft.text = text
        store.draft = draft
    }
}

private struct SuggestionCard: View {
    let title: String
    let doodle: String
    let canSwap: Bool
    let select: () -> Void
    let swap: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 0) {
                Doodle(name: doodle, size: 48)
                Spacer(minLength: 12)
                Text(title)
                    .font(.inter(14, .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(20)
            .frame(maxWidth: .infinity, minHeight: 140, maxHeight: 140, alignment: .topLeading)
            .background(hovering ? FoColors.field : FoColors.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if hovering && canSwap {
                Button(action: swap) {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 12))
                        .frame(width: 26, height: 26).background(FoColors.canvas.opacity(0.7), in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(FoColors.muted)
                .padding(10)
                .help("Show another")
                .accessibilityLabel("Show another: \(title)")
            }
        }
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
    }
}

struct HoverRowStyle: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(hovering || configuration.isPressed ? FoColors.rowHover : .clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onHover { hovering = $0 }
    }
}
