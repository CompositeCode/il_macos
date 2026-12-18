import ILCore
import SwiftUI

/// Send to… (SPECIFICATION.md 12): choose where it goes, edit the preview, send, then Open or Undo.
public struct SendToSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let source: SendSource
    let open: (String) -> Void

    enum Step { case choose, preview, sent }
    @State private var step: Step = .choose
    @State private var destination: SendDestination = .newList
    @State private var options = SendOptions()
    @State private var preview: SendPreview?
    @State private var recentLists: [ListItem] = []
    @State private var recentDocs: [DocumentItem] = []
    @State private var search = ""
    @State private var heading: String?
    @State private var enhance = false
    @State private var aiGeneration: String?
    @State private var original: SendPreview?
    @State private var result: SendResult?
    @State private var action = ActionState()

    @State private var preselectedTitle: String?

    public init(source: SendSource, open: @escaping (String) -> Void = { _ in }) {
        self.source = source
        self.open = open
    }

    /// Opens with a destination already chosen (dropping onto a list or document, SPECIFICATION.md 12).
    public init(source: SendSource, destination: SendDestination, open: @escaping (String) -> Void = { _ in }) {
        self.source = source
        self.open = open
        _destination = State(initialValue: destination)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Send to…").font(.headline)
            switch step {
            case .choose: chooser
            case .preview: previewEditor
            case .sent: sentView
            }
            if let error = action.error { ErrorBanner(error) }
        }
        .padding(16)
        .frame(width: 600, height: 560)
        .accessibilityIdentifier("send-to-sheet")
        .task {
            recentLists = (try? await session.lists.lists()) ?? []
            recentDocs = (try? await session.documents.list(scope: .mine).items) ?? []
            preselectedTitle = await titleOfDestination()
        }
    }

    // MARK: Choose

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New").font(.subheadline.weight(.semibold))
            HStack {
                choice("List", .newList)
                choice("Document", .newDocument)
                choice("Message draft", .newMessage)
                choice("List and document", .newListAndDocument)
            }
            if let preselectedTitle {
                Label("Into “\(preselectedTitle)”", systemImage: destination.target == "list" ? "tablecells" : "doc.richtext")
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("send-to-destination")
            }
            TextField("Search lists and documents, or paste a link", text: $search).accessibilityIdentifier("send-to-search")
            List {
                Section("Lists") {
                    ForEach(recentLists.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || search.contains($0.id) }.prefix(8)) { list in
                        Button(list.title) { destination = .intoList(id: list.id); preselectedTitle = nil }
                            .buttonStyle(.plain)
                            .fontWeight(destination == .intoList(id: list.id) ? .semibold : .regular)
                            .accessibilityIdentifier("send-to-list-\(list.title)")
                    }
                }
                Section("Documents") {
                    ForEach(recentDocs.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || search.contains($0.id) }.prefix(8)) { doc in
                        Button(doc.title) { destination = .intoDocument(id: doc.id, afterHeading: nil); preselectedTitle = nil }
                            .buttonStyle(.plain)
                            .fontWeight(isDoc(doc.id) ? .semibold : .regular)
                            .accessibilityIdentifier("send-to-doc-\(doc.title)")
                    }
                }
            }
            .frame(minHeight: 180)
            optionsView
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Preview") { Task { await loadPreview() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(action.isRunning)
                    .accessibilityIdentifier("send-to-preview")
            }
        }
    }

    /// The chosen list's or document's title, when it isn't among the recent ones shown.
    private func titleOfDestination() async -> String? {
        switch destination {
        case .intoList(let id):
            if let known = recentLists.first(where: { $0.id == id }) { return known.title }
            return try? await session.lists.list(id).title
        case .intoDocument(let id, _):
            if let known = recentDocs.first(where: { $0.id == id }) { return known.title }
            return try? await session.documents.document(id).title
        default:
            return nil
        }
    }

    private func choice(_ title: String, _ value: SendDestination) -> some View {
        Toggle(title, isOn: Binding(get: { destination == value }, set: { if $0 { destination = value; preselectedTitle = nil } }))
            .toggleStyle(.button)
            .accessibilityIdentifier("send-to-new-\(value.target)")
    }

    private func isDoc(_ id: String) -> Bool {
        if case .intoDocument(let current, _) = destination { return current == id }
        return false
    }

    @ViewBuilder private var optionsView: some View {
        HStack {
            if destination.target == "document" || destination == .newMessage {
                Picker("Insert as", selection: $options.insertAsEmbed) {
                    Text("Copy").tag(false)
                    Text("Live embed").tag(true)
                }
                .fixedSize()
            }
            if destination == .newDocument, case .lists = source {
                Picker("Layout", selection: Binding(get: { options.layout ?? "table" }, set: { options.layout = $0 })) {
                    Text("Table").tag("table"); Text("Sections").tag("sections"); Text("Bullets").tag("bullets")
                }
                .fixedSize()
            }
            if destination == .newDocument, case .messages = source {
                Picker("Group by", selection: Binding(get: { options.groupBy ?? "none" }, set: { options.groupBy = $0 })) {
                    Text("None").tag("none"); Text("Day").tag("day"); Text("Author").tag("author"); Text("Tag").tag("tag")
                }
                .fixedSize()
            }
            if destination == .newMessage { Toggle("As a thread", isOn: $options.asThread) }
        }
    }

    // MARK: Preview

    @ViewBuilder private var previewEditor: some View {
        if let binding = Binding($preview) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("Title", text: binding.title).accessibilityIdentifier("send-to-title")
                    if session.can(\.useAi) {
                        Toggle("✨ Enhance with AI", isOn: $enhance).accessibilityIdentifier("send-to-enhance")
                    } else {
                        Text("✨ Enhance with AI (Standard)").foregroundStyle(.secondary)
                    }
                }
                if case .intoDocument(let id, _) = destination, !binding.wrappedValue.headings.isEmpty {
                    Picker("Position", selection: $heading) {
                        Text("At the end").tag(String?.none)
                        ForEach(binding.wrappedValue.headings, id: \.self) { Text("After “\($0)”").tag(String?.some($0)) }
                    }
                    .onChange(of: heading) { _, value in destination = .intoDocument(id: id, afterHeading: value) }
                }
                if !binding.wrappedValue.rows.isEmpty || !binding.wrappedValue.fields.isEmpty { rowsEditor(binding) }
                if destination.target == "document" || destination == .newListAndDocument {
                    TextEditor(text: binding.markdown).font(.body.monospaced()).frame(minHeight: 120)
                        .accessibilityIdentifier("send-to-markdown")
                }
                if destination == .newMessage {
                    if binding.wrappedValue.parts.isEmpty {
                        TextEditor(text: binding.message).frame(minHeight: 120).accessibilityIdentifier("send-to-message")
                    } else {
                        ScrollView {
                            ForEach(binding.wrappedValue.parts.indices, id: \.self) { index in
                                TextField("Part \(index + 1)", text: binding.parts[index], axis: .vertical)
                            }
                        }
                    }
                }
                TextField("Tags (comma-separated)", text: Binding(
                    get: { binding.wrappedValue.tags.joined(separator: ", ") },
                    set: { binding.wrappedValue.tags = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }))
                if binding.wrappedValue.truncated { Text("Only part of the source is included.").font(.caption).foregroundStyle(.secondary) }
                HStack {
                    Button("Back") { step = .choose }
                    Spacer()
                    Button("Send") { Task { await send() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(action.isRunning)
                        .accessibilityIdentifier("send-to-send")
                }
            }
            .onChange(of: enhance) { _, on in Task { await toggleEnhance(on) } }
        }
    }

    private func rowsEditor(_ preview: Binding<SendPreview>) -> some View {
        let fields = preview.wrappedValue.fields
        return VStack(alignment: .leading, spacing: 4) {
            if !preview.wrappedValue.mapping.isEmpty {
                ForEach(preview.wrappedValue.sourceFields) { source in
                    Picker(source.label, selection: Binding(
                        get: { preview.wrappedValue.mapping[source.key] ?? "" },
                        set: { preview.wrappedValue.mapping[source.key] = $0.isEmpty ? nil : $0 })) {
                        Text("Skip").tag("")
                        ForEach(fields) { Text($0.label).tag($0.key) }
                    }
                }
            } else {
                HStack {
                    ForEach(fields.indices, id: \.self) { index in
                        TextField("Field", text: Binding(
                            get: { preview.wrappedValue.fields[index].label },
                            set: { label in
                                preview.wrappedValue.fields[index].label = label
                                if case .object(var raw) = preview.wrappedValue.fields[index].raw {
                                    raw["label"] = .string(label)
                                    preview.wrappedValue.fields[index].raw = .object(raw)
                                }
                            }))
                            .font(.caption.weight(.semibold))
                    }
                }
            }
            ScrollView {
                ForEach(Array(preview.wrappedValue.rows.prefix(50).enumerated()), id: \.offset) { index, row in
                    HStack {
                        ForEach(fields) { field in
                            TextField("", text: Binding(
                                get: { RowItem(["data": .object(row)]).text(field.key) },
                                set: { preview.wrappedValue.rows[index][field.key] = .string($0) }))
                                .font(.caption)
                        }
                    }
                }
            }
            .frame(maxHeight: 160)
            if preview.wrappedValue.rows.count > 50 {
                Text("\(preview.wrappedValue.rows.count - 50) more rows are included as they are.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("send-to-rows")
    }

    // MARK: Sent

    private var sentView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(sentMessage, systemImage: "checkmark.circle.fill").foregroundStyle(.green).accessibilityIdentifier("send-to-done")
            HStack {
                if let route = openRoute { Button("Open") { open(route); dismiss() } }
                Button("Undo") { Task { await undo() } }.accessibilityIdentifier("send-to-undo")
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private var sentMessage: String {
        guard let result else { return "Sent." }
        if !result.appendedRowIDs.isEmpty { return "Added \(result.appendedRowIDs.count) rows." }
        if result.appendedDocumentID != nil { return "Added to the document." }
        if result.listID != nil && result.documentID != nil { return "Created a list and a document." }
        if result.listID != nil { return "Created a list." }
        if result.documentID != nil { return "Created a document." }
        return result.draftMessageIDs.count > 1 ? "Saved \(result.draftMessageIDs.count) drafts." : "Saved a draft message."
    }

    private var openRoute: String? {
        guard let result else { return nil }
        if let id = result.listID ?? (destination.target == "list" ? intoID : nil) { return "/lists/\(id)" }
        if let id = result.documentID ?? result.appendedDocumentID { return "/docs/\(id)" }
        return nil
    }

    private var intoID: String? {
        if case .intoList(let id) = destination { return id }
        return nil
    }

    // MARK: Actions

    private func loadPreview() async {
        await action.run {
            preview = try await session.sendTo.preview(source, to: destination, options: options)
            original = preview
            enhance = false
            aiGeneration = nil
            step = .preview
        }
    }

    private func toggleEnhance(_ on: Bool) async {
        guard on else {
            preview = original
            aiGeneration = nil
            return
        }
        await action.run {
            for try await update in session.enhanceSend(source, to: destination) {
                switch update {
                case .started(let id): aiGeneration = id
                case .done(let output): preview?.apply(output)
                case .delta: break
                }
            }
        }
    }

    private func send() async {
        guard let preview else { return }
        await action.run {
            var opts = options
            opts.mapping = preview.mapping
            result = try await session.sendTo.commit(source, to: destination, options: opts, preview: preview, aiGenerationID: enhance ? aiGeneration : nil)
            step = .sent
        }
    }

    private func undo() async {
        guard let result else { return }
        await action.run {
            try await session.sendTo.undo(result.opID)
            dismiss()
        }
    }
}
