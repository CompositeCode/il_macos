import ILCore
import ILDesign
import ILMessagesFeature
import ILPeopleFeature
import SwiftUI

/// Search across messages, people and tags (SPECIFICATION.md 6.9). Only messages page and take
/// operators (`from:@h`, `#tag`, `has:media`, `before:`/`after:`, `"phrase"`).
struct SearchScreen: View {
    @Environment(Session.self) private var session
    let initialQuery: String
    let navigation: MessageNavigation
    @State private var query = ""
    @State private var scope = "messages"
    @State private var messages = MessageListModel { _ in Page(items: [], nextCursor: nil, hasMore: false) }
    @State private var people: [PersonItem] = []

    var body: some View {
        VStack(spacing: 0) {
            Picker("Search in", selection: $scope) {
                Text("Messages").tag("messages")
                Text("People").tag("people")
            }
            .pickerStyle(.segmented)
            .padding()
            if scope == "messages" {
                Text("Operators: from:@handle  #tag  has:media  before:2026-12-01  after:…  \"exact phrase\"")
                    .font(.caption).foregroundStyle(.secondary)
                MessageListView(model: messages, navigation: navigation, emptyTitle: query.isEmpty ? "Search messages" : "No matches",
                                emptyImage: "magnifyingglass")
            } else {
                List(people) { person in PersonRow(person: person) { navigation.openProfile(person.handle) } }
            }
        }
        .searchable(text: $query, prompt: "Search")
        .navigationTitle("Search")
        .onAppear { query = initialQuery }
        .task(id: "\(scope)|\(query)") {
            guard !query.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let service = session.messages
            let text = query
            if scope == "messages" {
                messages.replaceLoader { _ in Page(items: try await service.search(text), nextCursor: nil, hasMore: false) }
                await messages.reload()
            } else {
                people = (try? await session.people.search(query)) ?? []
            }
        }
    }
}
