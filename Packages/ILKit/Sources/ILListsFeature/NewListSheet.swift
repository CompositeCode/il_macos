import ILCore
import ILDesign
import SwiftUI

/// **New list** (SPECIFICATION.md 8.2): Build fields, From a template, Describe it (AI), and GitHub issues
/// (8.9), with the common Title / Description / Visibility / Folder / Parent list.
public struct NewListSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let onCreated: (ListItem) -> Void

    enum Tab: String, CaseIterable, Identifiable {
        case build = "Build fields", template = "From a template", ai = "Describe it (AI)", github = "GitHub issues"
        var id: String { rawValue }
    }

    @State private var tab: Tab = .build
    @State private var title = ""
    @State private var description = ""
    @State private var visibility = "private"
    @State private var folderID: String?
    @State private var parentListID: String?
    @State private var drafts: [FieldDraft] = [FieldDraft(label: "Name")]
    @State private var exampleRows: [[String: JSONValue]] = []
    @State private var folders: [ListFolderItem] = []
    @State private var lists: [ListItem] = []
    @State private var templates: [ListTemplateItem] = []
    @State private var template: ListTemplateItem?
    @State private var action = ActionState()
    // AI
    @State private var topic = ""
    @State private var streaming = ""
    @State private var aiRunning = false
    @State private var aiStatus: AIService.Status?
    @State private var aiError: ILError?
    // GitHub
    @State private var githubConnected: Bool?
    @State private var orgs: [String] = []
    /// `nil`: the person's own repositories.
    @State private var org: String?
    @State private var repos: [GitHubRepoItem] = []
    @State private var repo: String?
    @State private var loadingRepos = false
    @State private var githubError: String?

    /// - Parameters:
    ///   - folderID: the folder to create in (the overview's current folder).
    ///   - parentListID: set for **Add child list**.
    public init(folderID: String? = nil, parentListID: String? = nil, onCreated: @escaping (ListItem) -> Void) {
        _folderID = State(initialValue: folderID)
        _parentListID = State(initialValue: parentListID)
        self.onCreated = onCreated
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(parentListID == nil ? "New List" : "New Child List").font(.title3.bold())
                Spacer()
                Picker("Start from", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 470)
                .accessibilityIdentifier("new-list-tab")
            }
            .padding()
            Divider()
            if let error = action.error { ErrorBanner(error).padding(.horizontal).padding(.top, 8) }
            if let limit = planLimitMessage {
                Label(limit, systemImage: "lock").font(.callout).foregroundStyle(.orange).padding(.horizontal).padding(.top, 8)
                    .accessibilityIdentifier("new-list-limit")
            }
            HSplitView {
                common.frame(minWidth: 260, idealWidth: 280, maxWidth: 320)
                tabContent.frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create List") { Task { await create() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
                    .accessibilityIdentifier("new-list-create")
            }
            .padding()
        }
        .frame(width: 860, height: 600)
        .task {
            folders = (try? await session.lists.folders()) ?? []
            lists = (try? await session.lists.lists(scope: "mine")) ?? []
            templates = (try? await session.lists.templates()) ?? []
        }
        .accessibilityIdentifier("new-list-sheet")
    }

    private var common: some View {
        Form {
            TextField("Title", text: $title).accessibilityIdentifier("new-list-title")
            TextField("Description", text: $description, axis: .vertical).lineLimit(2...5)
                .accessibilityIdentifier("new-list-description")
            VisibilityPicker(visibility: $visibility)
            Picker("Folder", selection: $folderID) {
                Text("None").tag(String?.none)
                ForEach(folders) { Text($0.name).tag(Optional($0.id)) }
            }
            Picker("Parent list", selection: $parentListID) {
                Text("None").tag(String?.none)
                ForEach(lists) { Text($0.title).tag(Optional($0.id)) }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .build: fieldBuilder
        case .template: templateGallery
        case .ai: aiTab
        case .github: githubTab
        }
    }

    // MARK: Build fields

    private var fieldBuilder: some View {
        VStack(alignment: .leading, spacing: 0) {
            List {
                ForEach($drafts) { $draft in
                    let index = drafts.firstIndex { $0.id == draft.id } ?? 0
                    HStack(alignment: .firstTextBaseline) {
                        TextField("Field label", text: $draft.label).frame(minWidth: 140)
                            .accessibilityIdentifier("new-field-label-\(index)")
                        Picker("Type", selection: $draft.type) {
                            ForEach(FieldItem.types, id: \.self) { Text(FieldItem.typeNames[$0] ?? $0).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 130)
                        .accessibilityIdentifier("new-field-type-\(index)")
                        .onChange(of: draft.type) { _, type in
                            if ["select", "multiselect"].contains(type), draft.options.isEmpty {
                                draft.options = [.init(value: "option_1", label: "Option 1"), .init(value: "option_2", label: "Option 2")]
                            }
                            if type == "priority", draft.options.isEmpty { draft.options = FieldEditing.priorityDefaults }
                        }
                        Toggle("Required", isOn: $draft.required).toggleStyle(.checkbox)
                        Text(draft.key).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button(role: .destructive) { drafts.removeAll { $0.id == draft.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove field")
                    }
                    if draft.hasOptions {
                        TextField("Options, comma-separated", text: Binding(
                            get: { draft.options.map(\.label).joined(separator: ", ") },
                            set: { text in
                                draft.options = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                                    .map { FieldItem.Option(value: FieldItem.key(for: $0), label: $0) }
                            }))
                            .font(.caption)
                            .padding(.leading, 8)
                    }
                }
                .onMove { drafts.move(fromOffsets: $0, toOffset: $1) }
            }
            if let problem = fieldProblems.first {
                Text(problem).font(.caption).foregroundStyle(.red).padding(.horizontal)
            }
            if !exampleRows.isEmpty {
                Text("\(exampleRows.count) example row\(exampleRows.count == 1 ? "" : "s") will be added.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal)
            }
            HStack {
                Button { drafts.append(FieldDraft(label: "Field \(drafts.count + 1)")) } label: { Label("Add Field", systemImage: "plus") }
                    .disabled(drafts.count >= FieldDraft.maxFields)
                    .accessibilityIdentifier("new-list-add-field")
                if !exampleRows.isEmpty { Button("Remove example rows") { exampleRows = [] } }
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }

    private var fieldProblems: [String] {
        guard tab == .build || tab == .ai else { return [] }
        if drafts.isEmpty { return ["Add at least one field."] }
        var problems: [String] = []
        for draft in drafts {
            let others = drafts.filter { $0.id != draft.id }
            problems += draft.problems(otherKeys: Set(others.map(\.key)), otherFieldKeys: Set(others.map(\.key)))
        }
        return problems
    }

    // MARK: From a template

    private var templateGallery: some View {
        HStack(spacing: 0) {
            List(selection: Binding(get: { template?.id }, set: { id in template = templates.first { $0.id == id } })) {
                ForEach(templates) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.name)
                            Text(item.scope == "personal" ? "Mine" : "InterlinedList").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if item.powered { Text("AI").font(.caption2.bold()).padding(3).background(.purple.opacity(0.2), in: Capsule()) }
                    }
                    .tag(item.id)
                    .accessibilityIdentifier("template-\(item.name)")
                }
            }
            .frame(width: 220)
            Divider()
            if let template {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(template.name).font(.headline)
                        if let text = template.description { Text(text).foregroundStyle(.secondary) }
                        Text("Fields").font(.subheadline.bold())
                        ForEach(template.fields) { field in
                            HStack { Text(field.label); Text(field.typeName).foregroundStyle(.secondary); if field.required { Text("required").font(.caption) } }
                        }
                        if !template.sampleRows.isEmpty {
                            Text("Example rows").font(.subheadline.bold())
                            ForEach(Array(template.sampleRows.prefix(5).enumerated()), id: \.offset) { _, row in
                                Text(template.fields.map { FieldEditing.display(row[$0.key], $0) }.filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption)
                            }
                        }
                        HStack {
                            Button("Customize Fields…") {
                                drafts = template.fields.map { var draft = FieldDraft($0); draft.savedKey = nil; draft.keyEdited = true; return draft }
                                exampleRows = template.sampleRows
                                if title.isEmpty { title = template.name }
                                self.template = nil
                                tab = .build
                            }
                            Button("Adapt with AI…") { tab = .ai }.disabled(!session.can(\.useAi))
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                PlaceholderView("Choose a Template", systemImage: "square.grid.2x2")
            }
        }
    }

    // MARK: Describe it (AI)

    private var aiTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !session.can(\.useAi) {
                Label("Describe it uses AI, part of the Standard plan.", systemImage: "sparkles").font(.headline)
                Text("Upgrade to Standard to have fields suggested from a description. You can still build fields yourself or start from a template.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                Text("What do you want to track?").font(.headline)
                TextField("For example: books I'm reading, with author, status and rating", text: $topic, axis: .vertical)
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("ai-topic")
                HStack {
                    Button(template.map { "Adapt “\($0.name)”" } ?? "Suggest Fields") { Task { await suggest() } }
                        .disabled(topic.trimmingCharacters(in: .whitespaces).isEmpty || aiRunning || aiStatus?.enabled == false)
                        .accessibilityIdentifier("ai-suggest")
                    if aiRunning { ProgressView().controlSize(.small) }
                    Spacer()
                    if let remaining = aiStatus?.remainingToday {
                        Text("\(remaining) AI action\(remaining == 1 ? "" : "s") left today").font(.caption).foregroundStyle(.secondary)
                            .accessibilityIdentifier("ai-remaining")
                    }
                }
                if aiStatus?.enabled == false {
                    Text(aiStatus?.reason == "budget_paused" ? "AI is paused for the rest of the month." : "AI isn't available right now.")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let aiError { Text(aiError.message).font(.caption).foregroundStyle(.red) }
                if !streaming.isEmpty {
                    ScrollView { Text(streaming).font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 120)
                        .padding(6)
                        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                }
                Text("Suggestions fill the field builder; review them before creating the list.").font(.caption).foregroundStyle(.secondary)
                Divider()
                fieldBuilder
            }
        }
        .padding()
        .task { aiStatus = try? await session.ai.status() }
    }

    private func suggest() async {
        aiRunning = true
        aiError = nil
        streaming = ""
        defer { aiRunning = false }
        var input: [String: JSONValue] = ["topic": .string(topic)]
        if let template { input["list"] = template.raw }
        do {
            for try await update in session.ai.preview(feature: "generate_list", input: .object(input)) {
                switch update {
                case .started: break
                case .delta(let text): streaming = text
                case .done(let output): apply(output)
                }
            }
            aiStatus = try? await session.ai.status()
        } catch {
            aiError = ILError.from(error)
        }
    }

    /// `AiOutputGenerateList`: `{title, description, fields, rows}`; fills empty Title/Description.
    func apply(_ output: JSONValue) {
        let fields = (output["fields"]?.arrayValue ?? []).map { FieldItem($0) }
        if !fields.isEmpty {
            drafts = fields.map { field in
                var draft = FieldDraft(field)
                draft.savedKey = nil
                draft.keyEdited = true
                return draft
            }
        }
        exampleRows = (output["rows"]?.arrayValue ?? []).compactMap(\.objectValue).prefix(5).map { $0 }
        if title.isEmpty, let text = output["title"]?.stringValue { title = text }
        if description.isEmpty, let text = output["description"]?.stringValue { description = text }
    }

    // MARK: GitHub

    private var githubTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mirror a repository's issues").font(.headline)
            Text("The list uses a fixed set of issue fields and refreshes from GitHub. Deleting a row closes its issue; restoring it reopens it.")
                .font(.caption).foregroundStyle(.secondary)
            switch githubConnected {
            case nil:
                ProgressView()
            case false?:
                Text("Connect a GitHub account on the website first. Integrations are managed there.")
                Link("Connect GitHub on the website…", destination: URL(string: "https://interlinedlist.com/settings/integrations")!)
                    .accessibilityIdentifier("github-connect")
            case true?:
                Picker("Organization", selection: $org) {
                    Text("Your repositories").tag(String?.none)
                    if !orgs.isEmpty { Divider() }
                    ForEach(orgs, id: \.self) { Text($0).tag(Optional($0)) }
                }
                .accessibilityIdentifier("github-org")
                HStack {
                    Picker("Repository", selection: $repo) {
                        Text("Choose a repository").tag(String?.none)
                        ForEach(repos.filter(\.hasIssues)) { Text($0.fullName + ($0.isPrivate ? " (private)" : "")).tag(Optional($0.fullName)) }
                    }
                    .disabled(loadingRepos)
                    .accessibilityIdentifier("github-repo")
                    if loadingRepos { ProgressView().controlSize(.small) }
                }
                if !loadingRepos, githubError == nil, repos.allSatisfy({ !$0.hasIssues }) {
                    Text(org.map { "No repositories in \($0) have issues turned on." } ?? "None of your repositories have issues turned on.")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("github-no-repos")
                }
                if let githubError { Text(githubError).font(.caption).foregroundStyle(.red) }
            }
            Spacer()
        }
        .padding()
        .task {
            guard githubConnected == nil else { return }
            let connected = (try? await session.integrations.list())?.contains { $0.platform == "github" } ?? false
            githubConnected = connected
            guard connected else { return }
            do { orgs = try await session.lists.repositoryOrgs() } catch { githubError = ILError.from(error).message }
            await loadRepos()
        }
        .onChange(of: org) { _, _ in Task { await loadRepos() } }
        .onChange(of: repo) { _, new in
            // Name the list after the repository unless the person typed a title.
            if let name = new.flatMap({ full in repos.first { $0.fullName == full }?.name }), title.isEmpty || repos.contains(where: { $0.name == title }) {
                title = name
            }
        }
    }

    /// Repositories of the chosen organisation (or the person's own) (`GET /v1/integrations/github/repos?org=`).
    private func loadRepos() async {
        loadingRepos = true
        defer { loadingRepos = false }
        let requested = org
        do {
            let loaded = try await session.lists.repositories(org: requested)
            guard requested == org else { return }
            repos = loaded
            if let repo, !loaded.contains(where: { $0.fullName == repo }) { self.repo = nil }
            githubError = nil
        } catch {
            githubError = ILError.from(error).message
        }
    }

    // MARK: Create

    private var planLimitMessage: String? {
        guard tab != .github || githubConnected == true else { return nil }
        guard let plan = session.plan, plan.plan == .free, plan.usage.lists >= plan.freeLimits.lists else { return nil }
        return "The Free plan includes \(plan.freeLimits.lists) list\(plan.freeLimits.lists == 1 ? "" : "s"). Upgrade to Standard to create more."
    }

    private var canCreate: Bool {
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty, !action.isRunning, planLimitMessage == nil, session.can(\.createList) else { return false }
        switch tab {
        case .template: return template != nil
        case .github: return repo != nil
        case .build, .ai: return fieldProblems.isEmpty
        }
    }

    private func create() async {
        await action.run {
            let list: ListItem
            switch tab {
            case .template:
                list = try await session.lists.create(title: title, description: description, visibility: visibility, folderID: folderID,
                                                      parentListID: parentListID, fields: [], templateID: template?.id)
            case .github:
                guard let repo = repos.first(where: { $0.fullName == self.repo }) else { return }
                list = try await session.lists.createRepositoryList(title: title, owner: repo.owner, repo: repo.name, visibility: visibility, folderID: folderID)
            case .build, .ai:
                let keys = Set(drafts.map(\.key))
                list = try await session.lists.create(
                    title: title, description: description, visibility: visibility, folderID: folderID, parentListID: parentListID,
                    fields: drafts.enumerated().map { $1.json(displayOrder: $0) },
                    rows: exampleRows.map { JSONValue.object($0.filter { keys.contains($0.key) }) })
            }
            onCreated(list)
            dismiss()
        }
    }
}
