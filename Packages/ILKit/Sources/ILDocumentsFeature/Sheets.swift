import ILCore
import ILDesign
import SwiftUI
import UniformTypeIdentifiers

/// Indented folder choices from a tree.
func folderChoices(_ tree: DocumentTree?, excluding excluded: Set<String> = []) -> [(folder: DocFolderItem, depth: Int)] {
    guard let tree else { return [] }
    var result: [(DocFolderItem, Int)] = []
    func walk(_ parent: String?, _ depth: Int) {
        for folder in tree.children(of: parent) where !excluded.contains(folder.id) {
            result.append((folder, depth))
            walk(folder.id, depth + 1)
        }
    }
    walk(nil, 0)
    return result
}

/// **Move…** for documents and folders.
struct MoveSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let title: String
    let excludedFolders: Set<String>
    let current: String?
    let move: (String?) async -> Void
    @State private var tree: DocumentTree?
    @State private var selection: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Picker("Folder", selection: $selection) {
                Text("Top level").tag("")
                ForEach(folderChoices(tree, excluding: excludedFolders), id: \.folder.id) { choice in
                    Text(String(repeating: "    ", count: choice.depth) + choice.folder.displayName).tag(choice.folder.id)
                }
            }
            .accessibilityIdentifier("move-folder")
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Move") {
                    Task {
                        await move(selection.isEmpty ? nil : selection)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled((selection.isEmpty ? nil : selection) == current)
                .accessibilityIdentifier("move-confirm")
            }
        }
        .padding()
        .frame(width: 380)
        .task {
            selection = current ?? ""
            tree = try? await session.documents.tree()
        }
    }
}

/// A single name field (new folder, rename folder).
struct NameSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let action: String
    @State var name: String
    let commit: (String) async -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("folder-name")
            Text("\(name.count)/80").font(.caption).foregroundStyle(name.count > 80 ? .red : .secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action) { Task { if await commit(name) { dismiss() } } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!DocumentService.validFolderName(name))
                    .accessibilityIdentifier("folder-name-save")
            }
        }
        .padding()
        .frame(width: 360)
    }
}

/// **New document** (SPECIFICATION.md 7.2): title, folder, visibility, start from blank or a template.
struct NewDocumentSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let folderID: String?
    let created: (DocumentItem) -> Void
    @State private var title = ""
    @State private var folder = ""
    @State private var visibility: DocumentVisibility = .private
    @State private var orgID = ""
    @State private var template = ""
    @State private var templates: [DocumentItem] = []
    @State private var tree: DocumentTree?
    @State private var action = ActionState()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("New Document").font(.title3.bold()).padding([.top, .horizontal])
            Form {
                TextField("Title", text: $title).accessibilityIdentifier("new-doc-title")
                Picker("Folder", selection: $folder) {
                    Text("Top level").tag("")
                    ForEach(folderChoices(tree), id: \.folder.id) { choice in
                        Text(String(repeating: "    ", count: choice.depth) + choice.folder.displayName).tag(choice.folder.id)
                    }
                }
                .accessibilityIdentifier("new-doc-folder")
                Picker("Visibility", selection: $visibility) {
                    ForEach(DocumentVisibility.allCases.filter { $0 != .org || !session.organizations.isEmpty }) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("new-doc-visibility")
                if visibility == .org {
                    Picker("Organization", selection: $orgID) {
                        ForEach(session.organizations, id: \.id) { Text($0.name).tag($0.id) }
                    }
                }
                Picker("Start from", selection: $template) {
                    Text("Blank document").tag("")
                    ForEach(templates) { Text($0.title).tag($0.id) }
                }
                .accessibilityIdentifier("new-doc-template")
                if templates.isEmpty {
                    Button("Add the Default Templates") {
                        Task {
                            await action.run { _ = try await session.documents.seedDefaultTemplates() }
                            await load()
                        }
                    }
                    .accessibilityIdentifier("new-doc-seed-templates")
                }
            }
            .formStyle(.grouped)
            if let error = action.error { ErrorBanner(error).padding(.horizontal) }
            if let denial = limitMessage {
                Text(denial).font(.callout).foregroundStyle(.orange).padding(.horizontal)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { Task { await create() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || action.isRunning || limitMessage != nil)
                    .accessibilityIdentifier("new-doc-create")
            }
            .padding()
        }
        .frame(width: 460)
        .task {
            folder = folderID ?? ""
            orgID = session.organizations.first?.id ?? ""
            await load()
        }
        .accessibilityIdentifier("new-document-sheet")
    }

    /// Limit pre-check (SPECIFICATION.md 3.5): Free plans have a document allowance.
    private var limitMessage: String? {
        if !session.can(\.createDocument) { return "You can't create documents right now." }
        guard let plan = session.plan, plan.plan == .free else { return nil }
        let limit = plan.freeLimits.documents
        return plan.usage.documents >= limit ? "You've used all \(limit) documents on the Free plan. Upgrade to Standard for more." : nil
    }

    private func load() async {
        async let templates = try? session.documents.templates()
        async let tree = try? session.documents.tree()
        self.templates = await templates ?? []
        self.tree = await tree
    }

    private func create() async {
        await action.run {
            let folderID = folder.isEmpty ? nil : folder
            let org = visibility == .org ? orgID : nil
            let document = template.isEmpty
                ? try await session.documents.create(title: title, folderID: folderID, visibility: visibility, orgID: org)
                : try await session.documents.create(fromTemplate: template, title: title, folderID: folderID, visibility: visibility, orgID: org)
            created(document)
            dismiss()
        }
    }
}

/// **Publish** / **Blog post settings** (SPECIFICATION.md 7.12).
struct PublishSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let document: DocumentItem
    let changed: (DocumentItem) -> Void

    @State private var slug = ""
    @State private var excerpt = ""
    @State private var tags = ""
    @State private var schedule = false
    @State private var publishAt = Date.now.addingTimeInterval(3600)
    @State private var heroMediaID: String?
    @State private var heroAlt = ""
    @State private var heroName: String?
    @State private var announce = false
    @State private var announcement = ""
    @State private var crossPost = false
    @State private var accounts: [IntegrationItem] = []
    @State private var action = ActionState()
    @State private var confirmUnpublish = false

    private var isPublished: Bool { document.isPublished }

    private var request: PublishRequest {
        var request = PublishRequest(slug: slug)
        request.excerpt = excerpt
        request.tags = PublishRequest.tags(from: tags)
        request.publishAt = schedule ? publishAt : nil
        request.heroMediaID = heroMediaID
        request.postAnnouncement = announce
        request.announcementText = announcement
        request.syndicationAccountIDs = announce && crossPost ? accounts.filter(\.isCrossPostTarget).map(\.id) : []
        return request
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isPublished ? "Blog Post Settings" : "Publish to Your Blog").font(.title3.bold()).padding([.top, .horizontal])
            Form {
                Section {
                    TextField("Address", text: $slug).accessibilityIdentifier("publish-slug")
                    Text("interlinedlist.com/@\(session.handle)/blog/\(slug.isEmpty ? "…" : slug)")
                        .font(.caption).foregroundStyle(PublishRequest.isValidSlug(slug) ? Color.secondary : Color.red)
                        .accessibilityIdentifier("publish-slug-preview")
                    TextField("Excerpt", text: $excerpt, axis: .vertical).lineLimit(2...4).accessibilityIdentifier("publish-excerpt")
                    Text("\(excerpt.count)/500").font(.caption).foregroundStyle(excerpt.count > 500 ? .red : .secondary)
                    TextField("Tags (comma-separated, up to 10)", text: $tags).accessibilityIdentifier("publish-tags")
                }
                Section {
                    Toggle("Schedule", isOn: $schedule).accessibilityIdentifier("publish-schedule")
                    if schedule {
                        DatePicker("Publish at", selection: $publishAt, in: Date.now...)
                    }
                }
                Section("Hero image") {
                    HStack {
                        Text(heroName ?? (document.blog?.heroURL != nil ? "Current image" : "None")).foregroundStyle(.secondary)
                        Spacer()
                        Button("Choose…") { Task { await chooseHero() } }.accessibilityIdentifier("publish-hero")
                    }
                    if heroMediaID != nil || document.blog?.heroURL != nil {
                        TextField("Alt text", text: $heroAlt).accessibilityIdentifier("publish-hero-alt")
                    }
                }
                Section {
                    Toggle("Post an announcement message", isOn: $announce).accessibilityIdentifier("publish-announce")
                    if announce {
                        TextField("Announcement", text: $announcement, axis: .vertical).lineLimit(2...4)
                        Toggle("Cross-post the announcement to my connected accounts", isOn: $crossPost)
                            .disabled(accounts.filter(\.isCrossPostTarget).isEmpty)
                            .accessibilityIdentifier("publish-crosspost")
                    }
                }
            }
            .formStyle(.grouped)
            if !isPublished {
                Label("Publishing makes this document public.", systemImage: "globe").font(.callout).foregroundStyle(.secondary).padding(.horizontal)
            }
            if let message = request.validationMessage, !slug.isEmpty {
                Text(message).font(.callout).foregroundStyle(.red).padding(.horizontal)
            }
            if !session.can(\.publishBlog) {
                Text("Verify your email address to publish.").font(.callout).foregroundStyle(.orange).padding(.horizontal)
            }
            if let error = action.error { ErrorBanner(error).padding(.horizontal) }
            HStack {
                if isPublished {
                    Button("Unpublish", role: .destructive) { confirmUnpublish = true }.accessibilityIdentifier("publish-unpublish")
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isPublished ? "Update" : (schedule ? "Schedule" : "Publish")) { Task { await publish() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(request.validationMessage != nil || action.isRunning || !session.can(\.publishBlog))
                    .accessibilityIdentifier("publish-confirm")
            }
            .padding()
        }
        .frame(width: 520)
        .confirmationDialog("Unpublish this post?", isPresented: $confirmUnpublish) {
            Button("Unpublish", role: .destructive) {
                Task {
                    await action.run {
                        try await session.documents.unpublish(document.id)
                        changed(try await session.documents.document(document.id))
                        dismiss()
                    }
                }
            }
            .accessibilityIdentifier("publish-unpublish-confirm")
        } message: {
            Text("The post leaves your blog. The document itself stays.")
        }
        .task {
            let blog = document.blog
            slug = blog?.slug ?? document.slug ?? PublishRequest.slug(from: document.title)
            excerpt = blog?.excerpt ?? ""
            tags = blog?.tags.joined(separator: ", ") ?? ""
            heroAlt = blog?.heroAlt ?? ""
            if let at = blog?.publishAt, blog?.isScheduled == true { schedule = true; publishAt = at }
            accounts = (try? await session.integrations.list()) ?? []
        }
        .accessibilityIdentifier("publish-sheet")
    }

    private func chooseHero() async {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        await action.run {
            let data = try Data(contentsOf: url)
            heroMediaID = try await session.media.upload(data, filename: url.lastPathComponent,
                                                         contentType: MediaService.contentType(for: url), purpose: "blog_hero")
            heroName = url.lastPathComponent
        }
    }

    private func publish() async {
        await action.run {
            // The publish body has no alt field; the alt text lives on the hero media item.
            if let heroMediaID, !heroAlt.isEmpty { try await session.media.setAltText(heroMediaID, heroAlt) }
            changed(try await session.documents.publish(document.id, request))
            dismiss()
        }
    }
}

/// **Powered Document** (SPECIFICATION.md 7.11): describe it, review the streamed draft, create it.
struct PoweredDocumentSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let created: () -> Void

    enum Source: String, CaseIterable, Identifiable {
        case article, list = "from_list", document = "from_article", url = "research_url"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .article: "Article"
            case .list: "Derived From List"
            case .document: "Derived From Article"
            case .url: "Research URL"
            }
        }
    }

    @State private var source: Source = .article
    @State private var prompt = ""
    @State private var draft = ""
    @State private var generationID: String?
    @State private var streaming = false
    @State private var action = ActionState()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Powered Document").font(.title3.bold())
            Picker("Source", selection: $source) { ForEach(Source.allCases) { Text($0.title).tag($0) } }
                .accessibilityIdentifier("powered-source")
            TextField(source == .url ? "https://…" : (source == .article ? "Describe the document" : "ID of the list or document"),
                      text: $prompt, axis: .vertical)
                .lineLimit(2...5)
                .accessibilityIdentifier("powered-prompt")
            HStack {
                Button(streaming ? "Writing…" : "Write Draft") { Task { await generate() } }
                    .disabled(prompt.isEmpty || streaming)
                    .accessibilityIdentifier("powered-generate")
                if streaming { ProgressView().controlSize(.small) }
            }
            TextEditor(text: $draft)
                .font(.body.monospaced())
                .frame(minHeight: 220)
                .accessibilityIdentifier("powered-draft")
            Text("Nothing is saved until you create the document. It counts toward your document allowance.")
                .font(.caption).foregroundStyle(.secondary)
            if let error = action.error { ErrorBanner(error) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create Document") {
                    Task {
                        await action.run {
                            guard let generationID else { return }
                            _ = try await session.ai.confirm(generationID: generationID, edits: .string(draft))
                            created()
                            dismiss()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(generationID == nil || streaming || draft.isEmpty)
                .accessibilityIdentifier("powered-create")
            }
        }
        .padding()
        .frame(width: 560)
    }

    private func generate() async {
        streaming = true
        draft = ""
        defer { streaming = false }
        let input: JSONValue = switch source {
        case .article: ["topic": .string(prompt)]
        case .list: ["list_id": .string(prompt)]
        case .document: ["document_id": .string(prompt)]
        case .url: ["url": .string(prompt)]
        }
        await action.run {
            for try await update in session.ai.preview(feature: "generate_document", input: input, options: ["mode": .string(source.rawValue)]) {
                switch update {
                case .started(let id): generationID = id
                case .delta(let text): draft = text
                case .done(let output): draft = output.stringValue ?? output["markdown"]?.stringValue ?? draft
                }
            }
        }
    }
}
