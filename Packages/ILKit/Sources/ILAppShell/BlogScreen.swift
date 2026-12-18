import ILCore
import ILDesign
import SwiftUI

/// The read-only Blog tab: the official blog, my blog, and any member's blog (SPECIFICATION.md 14).
struct BlogScreen: View {
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    let mine: Bool
    let open: (String) -> Void
    @State private var posts: [BlogService.Post] = []
    @State private var tag: String?
    @State private var selected: BlogService.Post?
    @State private var body_ = ""
    @State private var error: ILError?
    @State private var subscribeEmail = ""
    @State private var subscribing = false

    var body: some View {
        HSplitView {
            List(posts, selection: Binding(get: { selected?.id }, set: { id in selected = posts.first { $0.id == id } })) { post in
                VStack(alignment: .leading, spacing: 4) {
                    Text(post.title).font(.headline)
                    if let excerpt = post.excerpt { Text(excerpt).lineLimit(2).foregroundStyle(.secondary) }
                    HStack {
                        Text(post.authorName).font(.caption)
                        if let date = post.publishedAt { Text(date, style: .date).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .tag(post.id)
                .accessibilityIdentifier("blog-post-\(post.slug)")
            }
            .frame(minWidth: 240, idealWidth: 300)
            .overlay { if posts.isEmpty && error == nil { PlaceholderView("No posts yet", systemImage: "newspaper") } }
            ScrollView {
                if let selected {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(selected.title).font(.largeTitle.bold())
                        HStack {
                            Text("By \(selected.authorName) @\(selected.authorHandle)")
                            if let date = selected.publishedAt { Text(date, style: .date) }
                        }
                        .foregroundStyle(.secondary)
                        if !selected.tags.isEmpty {
                            HStack { ForEach(selected.tags, id: \.self) { tag in Button("#\(tag)") { self.tag = tag }.buttonStyle(.link) } }
                        }
                        Divider()
                        MarkdownDocumentView(body_) { url in open(url.absoluteString) }
                            .accessibilityIdentifier("blog-reader")
                    }
                    .padding(24)
                    .frame(maxWidth: 720, alignment: .leading)
                } else {
                    PlaceholderView("Choose a post", systemImage: "newspaper")
                }
            }
        }
        .navigationTitle(mine ? "My Blog" : "InterlinedList Blog")
        .toolbar {
            if let tag { Button("#\(tag) ✕") { self.tag = nil } }
            if let selected {
                Button("Open on the Web") { openURL(URL(string: "https://interlinedlist.com\(selected.route)")!) }
                Button("Copy RSS Feed URL") {
                    let feed = mine || !selected.authorHandle.isEmpty && selected.authorHandle != "interlinedlist"
                        ? "https://interlinedlist.com/@\(selected.authorHandle)/blog/rss.xml" : "https://interlinedlist.com/blog/rss.xml"
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(feed, forType: .string)
                }
                Button("Subscribe by Email…") { subscribing = true }
            }
        }
        .alert("Subscribe by email", isPresented: $subscribing) {
            TextField("Email", text: $subscribeEmail)
            Button("Subscribe") {
                let blog = selected?.authorHandle == "interlinedlist" ? "official" : (selected?.authorHandle ?? "official")
                Task { try? await session.blog.subscribe(blog: blog, email: subscribeEmail) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll get an email to confirm.")
        }
        .task(id: tag) { await load() }
        .task(id: selected?.id) { await loadBody() }
    }

    private func load() async {
        do {
            posts = mine
                ? try await session.blog.member(id: session.id, handle: session.handle, displayName: session.me.displayName, tag: tag)
                : try await session.blog.official(tag: tag)
            if selected == nil { selected = posts.first }
            error = nil
        } catch {
            self.error = ILError.from(error)
        }
    }

    private func loadBody() async {
        guard let selected else { return }
        do {
            body_ = mine ? try await session.blog.memberPost(handle: selected.authorHandle, slug: selected.slug).1
                         : try await session.blog.officialPost(selected.slug).1
        } catch {
            body_ = ""
            self.error = ILError.from(error)
        }
    }
}
