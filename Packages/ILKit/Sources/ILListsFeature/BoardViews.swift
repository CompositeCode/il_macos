import ILCore
import ILDesign
import SwiftUI

/// The first text-like field, used as a card title.
@MainActor
private func titleField(_ model: ListWindowModel) -> FieldItem? {
    model.visibleFields.first { ["text", "textarea", "email", "url"].contains($0.type) } ?? model.visibleFields.first
}

/// A compact card: title plus up to three other visible values.
private struct RowCard: View {
    let row: RowItem
    let fields: [FieldItem]
    let title: FieldItem?
    let isSelected: Bool
    var cover: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let cover { CoverImage(mediaID: cover) }
            Text(title.map { FieldEditing.display(row.data[$0.key], $0) }?.nonEmpty ?? "Untitled")
                .fontWeight(.medium)
                .lineLimit(2)
            ForEach(fields.filter { $0.key != title?.key && !RuleEvaluator.isEmpty(row.data[$0.key]) }.prefix(3)) { field in
                HStack(spacing: 4) {
                    Text(field.label).foregroundStyle(.secondary)
                    Text(FieldEditing.display(row.data[field.key], field)).lineLimit(1)
                }
                .font(.caption)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: isSelected ? 2 : 1))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// An image field's media as a cover (`GET /v1/media/{id}` → preview URL).
private struct CoverImage: View {
    @Environment(Session.self) private var session
    let mediaID: String
    @State private var url: URL?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let url {
                AsyncImage(url: url) { image in image.resizable().scaledToFill() } placeholder: { ProgressView() }
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(height: 110)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .task(id: mediaID) {
            let item = try? await session.media.status(mediaID)
            url = (item?.previewURL ?? item?.url).flatMap(URL.init(string:))
        }
    }
}

// MARK: - Kanban

/// Kanban (SPECIFICATION.md 8.6): columns are the options of a select/priority/person field; dragging a card
/// to another column updates that field.
struct KanbanBoard: View {
    let model: ListWindowModel
    @Binding var selection: String?
    let onConflict: (RowEditConflict) -> Void
    @State private var targeted: String?

    var body: some View {
        if let key = model.currentView?.kanbanField, let field = model.fields.first(where: { $0.key == key }) {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(columns(field), id: \.value) { column in
                        columnView(column, field: field)
                    }
                }
                .padding()
            }
            .accessibilityIdentifier("kanban-board")
        } else {
            PlaceholderView("Choose a Column Field", systemImage: "rectangle.split.3x1",
                            message: "Kanban columns come from a single select, priority or person field.")
        }
    }

    private struct Column { var value: String; var label: String }

    private func columns(_ field: FieldItem) -> [Column] {
        var result: [Column]
        if field.hasOptions || field.type == "priority" {
            result = FieldEditing.options(for: field).map { Column(value: $0.value, label: $0.label) }
        } else {
            let values = Set(model.boardRows.compactMap { $0.data[field.key]?.stringValue })
            result = values.sorted().map { Column(value: $0, label: $0) }
        }
        result.append(Column(value: "", label: "No \(field.label)"))
        return result
    }

    private func columnView(_ column: Column, field: FieldItem) -> some View {
        let rows = model.boardRows.filter { ($0.data[field.key]?.stringValue ?? "") == column.value }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(column.label).font(.headline)
                Text("\(rows.count)").foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(rows) { row in
                        RowCard(row: row, fields: model.visibleFields, title: titleField(model), isSelected: selection == row.id)
                            .onTapGesture { selection = row.id }
                            .draggable(row.id)
                            .accessibilityIdentifier("kanban-card-\(row.id)")
                    }
                }
            }
        }
        .padding(8)
        .frame(width: 240)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 8).fill(targeted == column.value ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06)))
        .dropDestination(for: String.self) { ids, _ in
            guard model.list?.canEditRows == true else { return false }
            for id in ids {
                guard let row = model.boardRows.first(where: { $0.id == id }), (row.data[field.key]?.stringValue ?? "") != column.value else { continue }
                Task {
                    if let conflict = await model.update(row, changes: [field.key: column.value.isEmpty ? .null : .string(column.value)]) {
                        onConflict(conflict)
                    }
                }
            }
            return true
        } isTargeted: { targeted = $0 ? column.value : (targeted == column.value ? nil : targeted) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("kanban-column-\(column.value.isEmpty ? "none" : column.value)")
    }
}

// MARK: - Calendar

/// Calendar (SPECIFICATION.md 8.6): a month of rows by a date or date-time field; drag a row to another day
/// to reschedule it.
struct CalendarMonthView: View {
    let model: ListWindowModel
    @Binding var selection: String?
    let onConflict: (RowEditConflict) -> Void
    @State private var month = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()

    private var calendar: Calendar { Calendar.current }

    var body: some View {
        if let key = model.currentView?.dateField, let field = model.fields.first(where: { $0.key == key }) {
            VStack(spacing: 6) {
                HStack {
                    Button { shift(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous month")
                    Text(month.formatted(.dateTime.month(.wide).year())).font(.title3.bold()).frame(minWidth: 180)
                        .accessibilityIdentifier("calendar-month")
                    Button { shift(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel("Next month")
                    Button("Today") { month = calendar.dateInterval(of: .month, for: Date())?.start ?? Date() }
                    Spacer()
                    let undated = model.boardRows.filter { day(of: $0, field) == nil }.count
                    if undated > 0 { Text("\(undated) without a date").font(.caption).foregroundStyle(.secondary) }
                }
                .buttonStyle(.borderless)
                .padding(.horizontal)
                let symbols = calendar.shortWeekdaySymbols
                let ordered = Array(symbols[(calendar.firstWeekday - 1)...] + symbols[..<(calendar.firstWeekday - 1)])
                HStack(spacing: 0) {
                    ForEach(ordered, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity) }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                    ForEach(days(), id: \.self) { date in dayCell(date, field: field) }
                }
                .padding(.horizontal, 6)
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .accessibilityIdentifier("calendar-view")
        } else {
            PlaceholderView("Choose a Date Field", systemImage: "calendar", message: "The calendar places rows by a date or date & time field.")
        }
    }

    private func shift(_ months: Int) {
        month = calendar.date(byAdding: .month, value: months, to: month) ?? month
    }

    /// Whole weeks covering the month.
    private func days() -> [Date] {
        guard let interval = calendar.dateInterval(of: .month, for: month),
              let start = calendar.dateInterval(of: .weekOfMonth, for: interval.start)?.start,
              let lastWeek = calendar.dateInterval(of: .weekOfMonth, for: interval.end.addingTimeInterval(-1)) else { return [] }
        var days: [Date] = []
        var day = start
        while day < lastWeek.end {
            days.append(day)
            day = calendar.date(byAdding: .day, value: 1, to: day) ?? lastWeek.end
        }
        return days
    }

    private func day(of row: RowItem, _ field: FieldItem) -> Date? {
        FieldValueEditor.decodeDate(row.data[field.key], field.type).map { calendar.startOfDay(for: $0) }
    }

    private func dayCell(_ date: Date, field: FieldItem) -> some View {
        let rows = model.boardRows.filter { day(of: $0, field) == date }
        let inMonth = calendar.isDate(date, equalTo: month, toGranularity: .month)
        return VStack(alignment: .leading, spacing: 2) {
            Text(date.formatted(.dateTime.day()))
                .font(.caption)
                .foregroundStyle(calendar.isDateInToday(date) ? Color.accentColor : (inMonth ? .primary : .secondary))
            ForEach(rows.prefix(4)) { row in
                Text(titleField(model).map { FieldEditing.display(row.data[$0.key], $0) }?.nonEmpty ?? "Untitled")
                    .font(.caption)
                    .lineLimit(1)
                    .padding(.horizontal, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 3).fill(selection == row.id ? Color.accentColor.opacity(0.35) : Color.accentColor.opacity(0.15)))
                    .onTapGesture { selection = row.id }
                    .draggable(row.id)
                    .accessibilityIdentifier("calendar-row-\(row.id)")
            }
            if rows.count > 4 { Text("+\(rows.count - 4) more").font(.caption2).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
        }
        .padding(3)
        .frame(minHeight: 76, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Rectangle().fill(inMonth ? Color.secondary.opacity(0.05) : Color.clear))
        .dropDestination(for: String.self) { ids, _ in
            guard model.list?.canEditRows == true else { return false }
            for id in ids {
                guard let row = model.boardRows.first(where: { $0.id == id }) else { continue }
                var value = FieldValueEditor.encodeDate(date, field.type)
                // Keep the time of day when rescheduling a date-time.
                if field.type == "datetime", let old = FieldValueEditor.decodeDate(row.data[field.key], field.type) {
                    let time = calendar.dateComponents([.hour, .minute, .second], from: old)
                    if let moved = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: time.second ?? 0, of: date) {
                        value = FieldValueEditor.encodeDate(moved, field.type)
                    }
                }
                Task { if let conflict = await model.update(row, changes: [field.key: value]) { onConflict(conflict) } }
            }
            return true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
    }
}

// MARK: - Gallery

/// Gallery (SPECIFICATION.md 8.6): cards with an image field as the cover.
struct GalleryGrid: View {
    let model: ListWindowModel
    @Binding var selection: String?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 12)], spacing: 12) {
                ForEach(model.boardRows) { row in
                    RowCard(row: row, fields: model.visibleFields, title: titleField(model), isSelected: selection == row.id,
                            cover: model.currentView?.coverField.flatMap { key in
                                (row.data[key]?.arrayValue?.first ?? row.data[key])?.stringValue
                            })
                        .onTapGesture { selection = row.id }
                        .accessibilityIdentifier("gallery-card-\(row.id)")
                }
            }
            .padding()
            if model.boardRows.isEmpty { Text("No rows").foregroundStyle(.secondary).padding() }
        }
        .accessibilityIdentifier("gallery-view")
    }
}

// MARK: - Tree

/// Tree (SPECIFICATION.md 8.6): rows nested by a link-to-row field pointing at the parent row.
struct RowTreeView: View {
    let model: ListWindowModel
    @Binding var selection: String?

    struct Node: Identifiable {
        var id: String { row.id }
        var row: RowItem
        var children: [Node]?
    }

    var body: some View {
        if let key = model.currentView?.parentField {
            List(selection: $selection) {
                OutlineGroup(Self.build(model.boardRows, parentKey: key), children: \.children) { node in
                    Text(titleField(model).map { FieldEditing.display(node.row.data[$0.key], $0) }?.nonEmpty ?? "Untitled")
                        .tag(node.id)
                        .accessibilityIdentifier("tree-row-\(node.id)")
                }
            }
            .accessibilityIdentifier("tree-view")
        } else {
            PlaceholderView("Choose a Parent Link", systemImage: "list.bullet.indent",
                            message: "A tree nests rows by a link-to-row field pointing at each row's parent.")
        }
    }

    /// Roots are rows without a parent in this set; cycles are cut where they'd repeat a row.
    static func build(_ rows: [RowItem], parentKey: String) -> [Node] {
        let ids = Set(rows.map(\.id))
        func parent(_ row: RowItem) -> String? {
            let value = row.data[parentKey]
            let id = (value?.arrayValue?.first ?? value)?.stringValue
            return id.flatMap { ids.contains($0) && $0 != row.id ? $0 : nil }
        }
        let byParent = Dictionary(grouping: rows, by: { parent($0) ?? "" })
        func nodes(under parentID: String, seen: Set<String>) -> [Node] {
            (byParent[parentID] ?? []).filter { !seen.contains($0.id) }.map { row in
                let kids = nodes(under: row.id, seen: seen.union([row.id]))
                return Node(row: row, children: kids.isEmpty ? nil : kids)
            }
        }
        var roots = nodes(under: "", seen: [])
        // Rows caught in a cycle never reach a root: show them at the top level.
        var placed = Set<String>()
        func collect(_ list: [Node]) { for node in list { placed.insert(node.id); collect(node.children ?? []) } }
        collect(roots)
        roots += rows.filter { !placed.contains($0.id) }.map { Node(row: $0, children: nil) }
        return roots
    }
}
