import ILCore
import ILDesign
import SwiftUI

/// The IDs held by a person or link-to-row value (one ID, or an array when `validation.multiple`).
enum ReferenceValue {
    static func ids(_ value: JSONValue?) -> [String] {
        value?.arrayValue?.compactMap(\.stringValue) ?? value?.stringValue.map { [$0] } ?? []
    }

    static func value(_ ids: [String], multiple: Bool) -> JSONValue? {
        guard let first = ids.first else { return nil }
        return multiple ? .array(ids.map(JSONValue.string)) : .string(first)
    }

    /// Choosing an item: replaces the value (single) or toggles it in the array (multiple).
    static func choosing(_ id: String, in value: JSONValue?, multiple: Bool) -> JSONValue? {
        guard multiple else { return .string(id) }
        var ids = ids(value)
        if let index = ids.firstIndex(of: id) { ids.remove(at: index) } else { ids.append(id) }
        return Self.value(ids, multiple: true)
    }
}

/// Search people for a person field (SPECIFICATION.md 8.5): **Current person** first, then search results
/// (or the people you follow before anything is typed), with avatars. Supports `validation.multiple`.
struct PersonPicker: View {
    let resolver: ReferenceResolver
    let multiple: Bool
    @Binding var value: JSONValue?
    /// Called after a single choice (the popover closes) or **Done**.
    var onDone: (() -> Void)?

    @State private var query = ""
    @State private var results: [PersonRef] = []
    @State private var error: String?
    @State private var searching = false

    var body: some View {
        let selected = ReferenceValue.ids(value)
        VStack(alignment: .leading, spacing: 8) {
            if multiple, !selected.isEmpty {
                ChipsRow(items: selected.map { id in (id, resolver.person(id)?.name ?? id, resolver.people[id]?.avatarURL) }) { id in
                    value = ReferenceValue.choosing(id, in: value, multiple: true)
                }
            }
            TextField("Search people", text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("person-picker-search")
            List {
                personRow(resolver.me, subtitle: "Current person", selected: selected.contains(resolver.me.id))
                    .accessibilityIdentifier("person-picker-me")
                if searching { ProgressView().controlSize(.small) }
                ForEach(results.filter { $0.id != resolver.me.id }) { person in
                    personRow(person, subtitle: "@\(person.handle)", selected: selected.contains(person.id))
                        .accessibilityIdentifier("person-picker-\(person.handle)")
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
            .listStyle(.plain)
            .frame(minHeight: 180)
            HStack {
                if !selected.isEmpty {
                    Button("Clear") { value = nil; if !multiple { onDone?() } }
                        .accessibilityIdentifier("person-picker-clear")
                }
                Spacer()
                if multiple, let onDone { Button("Done", action: onDone).keyboardShortcut(.defaultAction) }
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(width: 300, height: 340)
        .task(id: query) { await search() }
        .accessibilityIdentifier("person-picker")
    }

    private func personRow(_ person: PersonRef, subtitle: String, selected: Bool) -> some View {
        Button {
            resolver.remember(person)
            value = ReferenceValue.choosing(person.id, in: value, multiple: multiple)
            if !multiple { onDone?() }
        } label: {
            HStack {
                AvatarView(name: person.name, size: 22, url: person.avatarURL)
                VStack(alignment: .leading, spacing: 0) {
                    Text(person.name)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func search() async {
        if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            let trimmed = query.trimmingCharacters(in: .whitespaces)
            results = trimmed.isEmpty ? try await resolver.lookup.suggestedPeople() : try await resolver.lookup.searchPeople(trimmed)
            results.forEach(resolver.remember)
            error = nil
        } catch {
            if !Task.isCancelled { self.error = ILError.from(error).message }
        }
    }
}

/// Search rows of the target list (`validation.list_id`) for a link-to-row field, by the target list's title
/// field (SPECIFICATION.md 8.5). Supports `validation.multiple`.
struct RowPicker: View {
    let resolver: ReferenceResolver
    let listID: String
    let multiple: Bool
    @Binding var value: JSONValue?
    var onDone: (() -> Void)?

    @State private var query = ""
    @State private var results: [RowRef] = []
    @State private var error: String?
    @State private var searching = false

    var body: some View {
        let selected = ReferenceValue.ids(value)
        VStack(alignment: .leading, spacing: 8) {
            if multiple, !selected.isEmpty {
                ChipsRow(items: selected.map { id in (id, resolver.rowTitle(id, listID: listID) ?? id, nil) }) { id in
                    value = ReferenceValue.choosing(id, in: value, multiple: true)
                }
            }
            TextField("Search rows", text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("row-picker-search")
            List {
                if searching { ProgressView().controlSize(.small) }
                if !searching, results.isEmpty, error == nil { Text("No matching rows.").foregroundStyle(.secondary) }
                ForEach(results) { row in
                    Button {
                        resolver.remember(row, listID: listID)
                        value = ReferenceValue.choosing(row.id, in: value, multiple: multiple)
                        if !multiple { onDone?() }
                    } label: {
                        HStack {
                            Image(systemName: "link").foregroundStyle(.secondary)
                            Text(row.title).lineLimit(1)
                            Spacer()
                            if selected.contains(row.id) { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("row-picker-\(row.title)")
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
            .listStyle(.plain)
            .frame(minHeight: 180)
            HStack {
                if !selected.isEmpty {
                    Button("Clear") { value = nil; if !multiple { onDone?() } }
                        .accessibilityIdentifier("row-picker-clear")
                }
                Spacer()
                if multiple, let onDone { Button("Done", action: onDone).keyboardShortcut(.defaultAction) }
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(width: 320, height: 340)
        .task(id: query) { await search() }
        .accessibilityIdentifier("row-picker")
    }

    private func search() async {
        if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            results = try await resolver.lookup.searchRows(listID: listID, query: query.trimmingCharacters(in: .whitespaces), limit: 50)
            for row in results { resolver.remember(row, listID: listID) }
            error = nil
        } catch {
            if !Task.isCancelled { self.error = ILError.from(error).message }
        }
    }
}

/// Removable chips for the chosen people or rows.
private struct ChipsRow: View {
    let items: [(id: String, title: String, avatar: URL?)]
    let remove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(items, id: \.id) { item in
                    HStack(spacing: 3) {
                        Text(item.title).lineLimit(1)
                        Button { remove(item.id) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(item.title)")
                    }
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                }
            }
        }
    }
}

/// The form control for person and link-to-row fields (Add row form, inspector): the chosen names with
/// avatars, and **Choose…** to open the picker.
struct ReferenceFieldControl: View {
    @Environment(Session.self) private var session
    @Environment(ReferenceResolver.self) private var shared: ReferenceResolver?
    let field: FieldItem
    @Binding var value: JSONValue?
    @State private var local: ReferenceResolver?
    @State private var picking = false

    var body: some View {
        let resolver = shared ?? local
        HStack(spacing: 6) {
            if let resolver {
                let ids = ReferenceValue.ids(value)
                if ids.isEmpty {
                    Text(field.type == "user" ? "No one" : "No row").foregroundStyle(.secondary)
                } else {
                    ForEach(ids.prefix(4), id: \.self) { id in
                        if field.type == "user" {
                            let person = resolver.person(id)
                            HStack(spacing: 3) {
                                AvatarView(name: person?.name ?? "?", size: 16, url: person?.avatarURL)
                                Text(person?.name ?? id).lineLimit(1)
                            }
                        } else {
                            Label(listID.flatMap { resolver.rowTitle(id, listID: $0) } ?? id, systemImage: "link").lineLimit(1)
                        }
                    }
                    if ids.count > 4 { Text("+\(ids.count - 4)").foregroundStyle(.secondary) }
                }
                Spacer()
                Button("Choose…") { picking = true }
                    .disabled(field.type == "list_ref" && listID == nil)
                    .help(field.type == "list_ref" && listID == nil ? "This field has no target list." : "")
                    .accessibilityIdentifier("reference-choose-\(field.key)")
                    .popover(isPresented: $picking, arrowEdge: .bottom) {
                        if field.type == "user" {
                            PersonPicker(resolver: resolver, multiple: field.isMultiple, value: $value) { picking = false }
                        } else if let listID {
                            RowPicker(resolver: resolver, listID: listID, multiple: field.isMultiple, value: $value) { picking = false }
                        }
                    }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(field.label)
        .task { if shared == nil, local == nil { local = ReferenceResolver(session: session) } }
    }

    private var listID: String? { field.validation?["list_id"]?.stringValue }
}
