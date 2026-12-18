import ILCore
import SwiftUI

/// Wires a simulated server, the paging cache and the edit controller together for the spike demo.
@MainActor
@Observable
public final class GridSpikeModel {
    public let server: SimulatedListServer
    public let cache: PagedRowCache
    public let editor: GridEditController
    public var sort: GridSort?
    public var search = ""
    public var onlyOpen = false
    public var conflict: GridEditConflict?
    public var message: String?
    public var selection = IndexSet()

    public init(rowCount: Int = 50_000, latency: ClosedRange<Double> = 0.030...0.080) {
        server = SimulatedListServer(rowCount: rowCount, latency: latency)
        cache = PagedRowCache(fetcher: server)
        editor = GridEditController(cache: cache, writer: server)
        editor.onConflict = { [weak self] in self?.conflict = $0 }
        editor.onError = { [weak self] in self?.message = $0 }
        cache.start()
    }

    public var fields: [GridField] { server.fields }

    func applyQuery() {
        let filter: JSONValue? = onlyOpen ? ["all": [["field": "done", "op": "neq", "value": true]]] : nil
        cache.setQuery(GridQuery(filter: filter, sort: sort, search: search.isEmpty ? nil : search))
    }

    var actions: DataGridActions {
        DataGridActions(
            commit: { [weak self] row, key, value in
                guard let self else { return }
                Task { await self.editor.commit(rowIndex: row, key: key, value: value) }
            },
            move: { [weak self] rows, direction in
                guard let self else { return }
                Task {
                    for row in (direction == .up ? rows : rows.reversed()) { await self.editor.move(rowIndex: row, direction) }
                }
            },
            paste: { [weak self] plan in
                guard let self else { return }
                guard plan.isValid else {
                    self.message = plan.errors.first.map { "Line \($0.line + 1), \($0.fieldKey): \($0.message)" } ?? "Some rows aren't loaded yet."
                    return
                }
                Task {
                    let result = await self.editor.apply(plan)
                    self.message = "Pasted: \(result.saved) updated, \(result.created) added, \(result.conflicts.count) conflicts."
                }
            },
            sortChanged: { [weak self] sort in
                self?.sort = sort
                self?.applyQuery()
            },
            selectionChanged: { [weak self] in self?.selection = $0 }
        )
    }

    /// Demo: someone else edits the selected row's title so the next local edit conflicts.
    func simulateRemoteEdit() {
        guard let index = selection.first, let row = cache.row(at: index) else { return }
        Task {
            await server.simulateRemoteEdit(rowID: row.id, key: "title", value: .string("Changed elsewhere"))
            message = "Row \(index + 1) changed on the server; edit its Title to see a conflict."
        }
    }

    func resolve(_ choice: GridConflictChoice) {
        guard let conflict else { return }
        self.conflict = nil
        Task { await editor.resolve(conflict, choices: Dictionary(uniqueKeysWithValues: conflict.conflicts.map { ($0.key, choice) })) }
    }
}

/// Spike S-2 demo window content: 50,000 simulated rows, server-side paging, sort, filter and editing.
/// Not wired into the app shell; open it from a `#Preview` or the `ILGridBench --demo` executable.
public struct GridSpikeDemoView: View {
    @State private var model: GridSpikeModel

    public init(model: GridSpikeModel = GridSpikeModel()) {
        _model = State(initialValue: model)
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search", text: $model.search).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                    .onSubmit { model.applyQuery() }
                Toggle("Not done only", isOn: $model.onlyOpen).onChange(of: model.onlyOpen) { model.applyQuery() }
                Spacer()
                Button("Simulate remote edit") { model.simulateRemoteEdit() }.disabled(model.selection.isEmpty)
            }
            .padding(8)
            DataGridView(dataSource: model.cache, fields: model.fields, sort: model.sort, actions: model.actions)
            Divider()
            HStack(spacing: 12) {
                Text("\(model.cache.rowCount.formatted())\(model.cache.isCountExact ? "" : "+") rows")
                Text("\(model.cache.cachedPageCount) pages cached · \(model.cache.inflightCount) loading")
                Text("\(model.cache.requestsIssued) requests · \(model.cache.requestsCancelled) cancelled")
                if let trip = model.editor.lastRoundTrip {
                    Text("last save \(Int(trip / .milliseconds(1))) ms")
                }
                Spacer()
                if let message = model.message { Text(message).lineLimit(1) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .sheet(item: $model.conflict) { conflict in
            VStack(alignment: .leading, spacing: 12) {
                Text("Resolve edit conflict").font(.headline)
                ForEach(conflict.conflicts, id: \.key) { item in
                    Grid(alignment: .leading) {
                        SwiftUI.GridRow { Text(item.key).bold(); Text("") }
                        SwiftUI.GridRow { Text("Mine"); Text(item.mine?.jsonString() ?? "—") }
                        SwiftUI.GridRow { Text("Theirs"); Text(item.theirs?.jsonString() ?? "—") }
                    }
                }
                HStack {
                    Button("Take theirs") { model.resolve(.takeTheirs) }
                    Button("Keep mine") { model.resolve(.keepMine) }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(minWidth: 360)
        }
    }
}

#Preview("50,000 rows") {
    GridSpikeDemoView().frame(width: 1100, height: 700)
}
