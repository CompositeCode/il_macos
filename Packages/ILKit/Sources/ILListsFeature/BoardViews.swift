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
    /// Formats a value (names for person and link-to-row IDs).
    var display: (JSONValue?, FieldItem) -> String = { FieldEditing.display($0, $1) }
    var cover: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let cover { CoverImage(mediaID: cover) }
            Text(title.map { display(row.data[$0.key], $0) }?.nonEmpty ?? "Untitled")
                .fontWeight(.medium)
                .lineLimit(2)
            ForEach(fields.filter { $0.key != title?.key && !RuleEvaluator.isEmpty(row.data[$0.key]) }.prefix(3)) { field in
                HStack(spacing: 4) {
                    Text(field.label).foregroundStyle(.secondary)
                    Text(display(row.data[field.key], field)).lineLimit(1)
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
            result = values.sorted().map { Column(value: $0, label: model.display(.string($0), field)) }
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
                        RowCard(row: row, fields: model.visibleFields, title: titleField(model), isSelected: selection == row.id,
                                display: model.display)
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

/// Calendar (SPECIFICATION.md 8.6): rows by a date or date-time field, a month or a week at a time. Month shows
/// days; Week shows seven day columns with date-times placed by time of day and date fields in an all-day
/// lane. Drag a row to another day (or time) to reschedule it. Month/Week is remembered per view on this Mac.
struct CalendarMonthView: View {
    let model: ListWindowModel
    @Binding var selection: String?
    let onConflict: (RowEditConflict) -> Void
    var store = CalendarRangeStore()
    @State private var anchor = Date()
    @State private var range: CalendarRange = .month

    private var calendar: Calendar { Calendar.current }
    static let hourHeight: Double = 40

    var body: some View {
        if let key = model.currentView?.dateField, let field = model.fields.first(where: { $0.key == key }) {
            VStack(spacing: 6) {
                header(field)
                switch range {
                case .month: monthGrid(field)
                case .week: weekGrid(field)
                }
            }
            .padding(.top, 8)
            .accessibilityIdentifier("calendar-view")
            .task(id: model.currentViewID) { range = store.range(listID: model.listID, viewID: model.currentViewID) }
        } else {
            PlaceholderView("Choose a Date Field", systemImage: "calendar", message: "The calendar places rows by a date or date & time field.")
        }
    }

    private func header(_ field: FieldItem) -> some View {
        HStack {
            Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel(range == .month ? "Previous month" : "Previous week")
                .accessibilityIdentifier("calendar-previous")
            Text(title).font(.title3.bold()).frame(minWidth: 200)
                .accessibilityIdentifier("calendar-month")
            Button { shift(1) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel(range == .month ? "Next month" : "Next week")
                .accessibilityIdentifier("calendar-next")
            Button("Today") { anchor = Date() }
            Spacer()
            let undated = model.boardRows.filter { FieldValueEditor.decodeDate($0.data[field.key], field.type) == nil }.count
            if undated > 0 { Text("\(undated) without a date").font(.caption).foregroundStyle(.secondary) }
            Picker("Show", selection: Binding(get: { range }, set: { new in
                range = new
                store.set(new, listID: model.listID, viewID: model.currentViewID)
            })) {
                ForEach(CalendarRange.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("calendar-range")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal)
    }

    private var title: String {
        switch range {
        case .month:
            return anchor.formatted(.dateTime.month(.wide).year())
        case .week:
            let days = CalendarWeekLayout.days(containing: anchor, calendar: calendar)
            guard let first = days.first, let last = days.last else { return "" }
            return "\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day().year()))"
        }
    }

    private func shift(_ step: Int) {
        anchor = calendar.date(byAdding: range == .month ? .month : .weekOfYear, value: step, to: anchor) ?? anchor
    }

    private func reschedule(_ ids: [String], field: FieldItem, to day: Date, minutes: Int?) -> Bool {
        guard model.list?.canEditRows == true else { return false }
        for id in ids {
            guard let row = model.boardRows.first(where: { $0.id == id }) else { continue }
            let value = CalendarWeekLayout.rescheduled(row, field: field, to: day, minutes: minutes, calendar: calendar)
            guard value != row.data[field.key] else { continue }
            Task { if let conflict = await model.update(row, changes: [field.key: value]) { onConflict(conflict) } }
        }
        return true
    }

    private func title(of row: RowItem) -> String {
        titleField(model).map { model.display(row.data[$0.key], $0) }?.nonEmpty ?? "Untitled"
    }

    private func chip(_ row: RowItem) -> some View {
        Text(title(of: row))
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 3).fill(selection == row.id ? Color.accentColor.opacity(0.35) : Color.accentColor.opacity(0.15)))
            .onTapGesture { selection = row.id }
            .draggable(row.id)
            .accessibilityIdentifier("calendar-row-\(row.id)")
    }

    private var weekdaySymbols: [String] {
        let symbols = calendar.shortWeekdaySymbols
        return Array(symbols[(calendar.firstWeekday - 1)...] + symbols[..<(calendar.firstWeekday - 1)])
    }

    // MARK: Month

    private func monthGrid(_ field: FieldItem) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(weekdaySymbols, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity) }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                ForEach(monthDays(), id: \.self) { date in dayCell(date, field: field) }
            }
            .padding(.horizontal, 6)
            Spacer(minLength: 0)
        }
        .accessibilityIdentifier("calendar-month-grid")
    }

    /// Whole weeks covering the month.
    private func monthDays() -> [Date] {
        guard let interval = calendar.dateInterval(of: .month, for: anchor),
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
        let inMonth = calendar.isDate(date, equalTo: anchor, toGranularity: .month)
        return VStack(alignment: .leading, spacing: 2) {
            Text(date.formatted(.dateTime.day()))
                .font(.caption)
                .foregroundStyle(calendar.isDateInToday(date) ? Color.accentColor : (inMonth ? .primary : .secondary))
            ForEach(rows.prefix(4)) { row in chip(row) }
            if rows.count > 4 { Text("+\(rows.count - 4) more").font(.caption2).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
        }
        .padding(3)
        .frame(minHeight: 76, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Rectangle().fill(inMonth ? Color.secondary.opacity(0.05) : Color.clear))
        // Keep the time of day when rescheduling a date-time.
        .dropDestination(for: String.self) { ids, _ in reschedule(ids, field: field, to: date, minutes: nil) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
    }

    // MARK: Week

    private func weekGrid(_ field: FieldItem) -> some View {
        let days = CalendarWeekLayout.days(containing: anchor, calendar: calendar)
        let layout = CalendarWeekLayout(rows: model.boardRows, field: field, days: days, calendar: calendar)
        let rowsByID = Dictionary(model.boardRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let gutter: CGFloat = 44
        return VStack(spacing: 0) {
            // Day headings.
            HStack(spacing: 0) {
                Color.clear.frame(width: gutter)
                ForEach(Array(days.enumerated()), id: \.offset) { _, date in
                    Text(date.formatted(.dateTime.weekday(.abbreviated).day()))
                        .font(.caption.weight(calendar.isDateInToday(date) ? .bold : .regular))
                        .foregroundStyle(calendar.isDateInToday(date) ? Color.accentColor : .secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 2)
            // All-day lane (date fields; a date-time dropped here keeps its time of day).
            HStack(alignment: .top, spacing: 1) {
                Text("all-day").font(.caption2).foregroundStyle(.secondary).frame(width: gutter, alignment: .trailing).padding(.trailing, 4)
                ForEach(Array(days.enumerated()), id: \.offset) { index, date in
                    VStack(spacing: 2) {
                        ForEach((layout.allDay[index] ?? []).prefix(3), id: \.self) { id in
                            if let row = rowsByID[id] { chip(row) }
                        }
                        if (layout.allDay[index]?.count ?? 0) > 3 {
                            Text("+\((layout.allDay[index]?.count ?? 0) - 3) more").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(2)
                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .top)
                    .background(Rectangle().fill(Color.secondary.opacity(0.06)))
                    .dropDestination(for: String.self) { ids, _ in reschedule(ids, field: field, to: date, minutes: nil) }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("All day, \(date.formatted(date: .complete, time: .omitted))")
                    .accessibilityIdentifier("calendar-allday-\(index)")
                }
            }
            .padding(.horizontal, 6)
            Divider()
            // Time grid.
            ScrollViewReader { proxy in
                ScrollView {
                    HStack(alignment: .top, spacing: 1) {
                        VStack(spacing: 0) {
                            ForEach(0..<24, id: \.self) { hour in
                                Text(hourLabel(hour)).font(.caption2).foregroundStyle(.secondary)
                                    .frame(width: gutter - 4, height: Self.hourHeight, alignment: .topTrailing)
                                    .id(hour)
                            }
                        }
                        .padding(.trailing, 4)
                        ForEach(Array(days.enumerated()), id: \.offset) { index, date in
                            dayColumn(date, index: index, field: field, items: layout.timed.filter { $0.day == index }, rows: rowsByID)
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .onAppear { proxy.scrollTo(8, anchor: .top) }
            }
        }
        .accessibilityIdentifier("calendar-week-grid")
    }

    private func hourLabel(_ hour: Int) -> String {
        let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: anchor) ?? anchor
        return date.formatted(.dateTime.hour())
    }

    private func dayColumn(_ date: Date, index: Int, field: FieldItem, items: [CalendarWeekLayout.Timed], rows: [String: RowItem]) -> some View {
        let height = Self.hourHeight * 24
        return GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    ForEach(0..<24, id: \.self) { _ in
                        Rectangle().fill(Color.clear).frame(height: Self.hourHeight)
                            .overlay(alignment: .top) { Divider() }
                    }
                }
                ForEach(items) { item in
                    if let row = rows[item.rowID] {
                        let width = geometry.size.width / CGFloat(item.columns)
                        timedBlock(row, minutes: item.minutes)
                            .frame(width: max(width - 2, 10), height: Self.hourHeight * Double(CalendarWeekLayout.blockMinutes) / 60 - 1)
                            .offset(x: width * CGFloat(item.column), y: Self.hourHeight * Double(item.minutes) / 60)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        .background(Rectangle().fill(calendar.isDateInToday(date) ? Color.accentColor.opacity(0.04) : Color.secondary.opacity(0.03)))
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { ids, location in
            // Date fields dropped in the time grid just take the day.
            reschedule(ids, field: field, to: date,
                       minutes: field.type == "datetime" ? CalendarWeekLayout.minutes(atY: location.y, hourHeight: Self.hourHeight) : nil)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
        .accessibilityIdentifier("calendar-day-\(index)")
    }

    private func timedBlock(_ row: RowItem, minutes: Int) -> some View {
        let time = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: anchor) ?? anchor
        return VStack(alignment: .leading, spacing: 0) {
            Text(time.formatted(date: .omitted, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
            Text(title(of: row)).font(.caption).lineLimit(1)
        }
        .padding(.horizontal, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 3).fill(selection == row.id ? Color.accentColor.opacity(0.4) : Color.accentColor.opacity(0.2)))
        .overlay(alignment: .leading) { Rectangle().fill(Color.accentColor).frame(width: 2) }
        .onTapGesture { selection = row.id }
        .draggable(row.id)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("calendar-row-\(row.id)")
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
                            display: model.display, cover: model.currentView?.coverField.flatMap { key in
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
                    Text(titleField(model).map { model.display(node.row.data[$0.key], $0) }?.nonEmpty ?? "Untitled")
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
