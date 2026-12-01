import FoCore
import SwiftUI

/// Fo web's Discover: Feed (sortable, searchable), Suggestions, My prompts, and Saved. "Try it" starts a chat with the prompt.
struct DiscoverView: View {
    let account: AccountStore
    let store: ChatStore
    let openChat: () -> Void
    @State private var query = ""
    @State private var tab = Tab.feed
    @State private var sort = AccountStore.FeedSort.top
    @State private var searchTask: Task<Void, Never>?

    enum Tab: String, CaseIterable {
        case feed = "Feed", suggestions = "Suggestions", mine = "My prompts", saved = "Saved"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Discover").font(.inter(34))
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(FoColors.muted)
                    TextField("Search prompts and people", text: $query).textFieldStyle(.plain).font(.inter(15))
                        .onSubmit { if tab != .feed { tab = .feed } }
                }
                .padding(.horizontal, 14).frame(height: 40).background(FoColors.field, in: Capsule())
                HStack(spacing: 4) {
                    ForEach(Tab.allCases, id: \.self) { item in
                        Button { tab = item } label: {
                            Text(item.rawValue).font(.inter(15, .medium)).padding(.horizontal, 16).frame(height: 36)
                                .background(tab == item ? FoColors.field : .clear, in: Capsule()).contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    if tab == .feed { sortMenu }
                }
                content
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.top, 60)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .foScrollBar()
        .task {
            await account.loadFeed(query: query, sort: sort)
            await account.loadProfilePage()
            await account.loadSaved()
        }
        .onChange(of: tab) { _, value in
            Task {
                switch value {
                case .saved: await account.loadSaved()
                case .suggestions: await account.refreshHome()
                default: break
                }
            }
        }
        .onChange(of: sort) { _, value in Task { await account.loadFeed(query: query, sort: value) } }
        .onChange(of: query) { _, value in
            if !value.isEmpty, tab != .feed { tab = .feed }
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                await account.loadFeed(query: value, sort: sort)
            }
        }
    }

    /// Fo web's "Sort: Top" pill.
    private var sortMenu: some View {
        Menu {
            Picker("", selection: $sort) {
                ForEach(AccountStore.FeedSort.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Text("Sort:").foregroundStyle(FoColors.muted)
                Text(sort.label)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(FoColors.muted)
            }
            .font(.inter(14)).padding(.horizontal, 12).frame(height: 32)
            .background(FoColors.field, in: Capsule()).contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .suggestions: suggestions
        case .feed: prompts(account.feed, empty: "Nothing here yet.", saving: true)
        case .mine: prompts(account.myPrompts, empty: "You haven't shared any prompts yet.", saving: false)
        case .saved: prompts(account.savedPrompts, empty: "Tap the bookmark on any prompt to save it here.", saving: true)
        }
    }

    private func prompts(_ list: [Fompt], empty: String, saving: Bool) -> some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            if list.isEmpty {
                Text(empty).font(.inter(15)).foregroundStyle(FoColors.muted).padding(.vertical, 30)
            }
            ForEach(list) { prompt in
                PromptCard(prompt: prompt,
                           setSaved: saving ? { value in Task { await account.setSaved(prompt, value) } } : nil) { text in
                    store.startChat(text)
                    openChat()
                }
            }
        }
        .padding(.top, 4)
    }

    // MARK: Suggestions

    /// Fo web's Discover groups (`discover` route): each suggestion's category falls into one section; unknown ones go last.
    private static let groups: [(name: String, slugs: [String])] = [
        ("Orders & bookings", ["booking", "delivery", "groceries", "refunds", "schedule"]),
        ("Messages", ["email-reply", "email-send", "business"]),
        ("Health & care", ["doctor", "haircut", "personal-care", "pets"]),
        ("Travel", ["travel"]),
        ("Money", ["finance", "subscriptions", "insurance", "government"]),
        ("Home & family", ["children", "gift", "events", "home-services"]),
    ]

    @ViewBuilder private var suggestions: some View {
        let all = account.suggestions
        if all.isEmpty {
            Text("No suggestions right now. Fo adds more as it gets to know you.")
                .font(.inter(15)).foregroundStyle(FoColors.muted).padding(.vertical, 30)
        } else {
            let sections = Self.groups.indices.compactMap { index -> (String, [Suggestion])? in
                let items = all.filter { Self.groupIndex($0.category) == index }
                return items.isEmpty ? nil : (Self.groups[index].name, items)
            }
            VStack(alignment: .leading, spacing: 24) {
                ForEach(sections, id: \.0) { name, items in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.inter(14, .medium)).foregroundStyle(FoColors.muted).padding(.bottom, 4)
                        ForEach(items) { item in
                            SuggestionRow(title: item.title, doodle: Self.doodle(item.category)) {
                                store.startChat(item.prompt, suggestionID: item.id)
                                openChat()
                            }
                        }
                    }
                }
            }
            .padding(.top, 12)
        }
    }

    private static func groupIndex(_ category: String) -> Int {
        groups.firstIndex { $0.slugs.contains(category) } ?? groups.count - 1
    }

    private static func doodle(_ category: String) -> String {
        if Doodle.all.contains(category) { return category }
        return Doodle.aliases[category] ?? Doodle.all[0]
    }
}

/// One row in Fo web's Suggestions tab: doodle and title, highlighted on hover.
private struct SuggestionRow: View {
    let title: String
    let doodle: String
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                Doodle(name: doodle, size: 40)
                Text(title).font(.inter(15, .medium)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 56)
            .background(hovering ? FoColors.field : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
    }
}
