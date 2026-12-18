import ILCore
import ILDesign
import SwiftUI

/// The lists graph (`GET /v1/lists/graph`) laid out for drawing.
struct ListGraphLayout {
    struct Node: Identifiable, Hashable {
        var id: String
        var title: String
        var rowCount: Int
        var fieldCount: Int
        var source: String
        var position: CGPoint
    }

    struct Edge: Identifiable, Hashable {
        var id: String
        var from: String
        var to: String
        var label: String?
        var kind: String
    }

    var nodes: [Node]
    var edges: [Edge]
    var size: CGSize

    static let nodeSize = CGSize(width: 180, height: 64)

    /// Columns by depth along parent links (roots first); connections and list_ref edges don't affect layout.
    init(_ graph: JSONValue) {
        let rawNodes = graph["nodes"]?.arrayValue ?? []
        edges = (graph["edges"]?.arrayValue ?? []).map {
            Edge(id: $0["id"]?.stringValue ?? UUID().uuidString, from: $0["from"]?.stringValue ?? "", to: $0["to"]?.stringValue ?? "",
                 label: $0["label"]?.stringValue, kind: $0["kind"]?.stringValue ?? "connection")
        }
        let ids = Set(rawNodes.compactMap { $0["id"]?.stringValue })
        var parent: [String: String] = [:]
        for node in rawNodes {
            if let id = node["id"]?.stringValue, let p = node["parent_list_id"]?.stringValue, ids.contains(p) { parent[id] = p }
        }
        func depth(_ id: String) -> Int {
            var depth = 0
            var current = id
            var seen: Set<String> = [id]
            while let next = parent[current], !seen.contains(next), depth < 32 { depth += 1; seen.insert(next); current = next }
            return depth
        }
        var columns: [Int: Int] = [:]
        let gap = CGSize(width: 90, height: 34)
        nodes = rawNodes.sorted { ($0["title"]?.stringValue ?? "") < ($1["title"]?.stringValue ?? "") }.map { raw in
            let id = raw["id"]?.stringValue ?? ""
            let column = depth(id)
            let row = columns[column, default: 0]
            columns[column] = row + 1
            return Node(id: id, title: raw["title"]?.stringValue ?? "", rowCount: raw["row_count"]?.intValue ?? 0,
                        fieldCount: raw["fields"]?.arrayValue?.count ?? 0, source: raw["source"]?.stringValue ?? "local",
                        position: CGPoint(x: 40 + CGFloat(column) * (Self.nodeSize.width + gap.width) + Self.nodeSize.width / 2,
                                          y: 40 + CGFloat(row) * (Self.nodeSize.height + gap.height) + Self.nodeSize.height / 2))
        }
        let width = (columns.keys.max() ?? 0) + 1, height = columns.values.max() ?? 1
        size = CGSize(width: 80 + CGFloat(width) * (Self.nodeSize.width + gap.width), height: 80 + CGFloat(height) * (Self.nodeSize.height + gap.height))
    }
}

/// **Entity diagram** (SPECIFICATION.md 8.1): lists and their connections, parent links and link-to-row fields
/// as a graph, with pan and zoom; click a list to open it.
struct EntityDiagramView: View {
    let graph: JSONValue
    let open: (String) -> Void
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    var body: some View {
        let layout = ListGraphLayout(graph)
        ZStack(alignment: .topTrailing) {
            GeometryReader { _ in
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        let positions = Dictionary(uniqueKeysWithValues: layout.nodes.map { ($0.id, $0.position) })
                        for edge in layout.edges {
                            guard let from = positions[edge.from], let to = positions[edge.to] else { continue }
                            var path = Path()
                            path.move(to: from)
                            let mid = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
                            path.addQuadCurve(to: to, control: CGPoint(x: mid.x, y: mid.y - (edge.kind == "connection" ? 30 : 0)))
                            let color: Color = edge.kind == "parent" ? .secondary : (edge.kind == "list_ref" ? .purple : .accentColor)
                            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: edge.kind == "list_ref" ? [4, 3] : []))
                            if let label = edge.label, !label.isEmpty {
                                context.draw(Text(label).font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: mid.x, y: mid.y - 22))
                            }
                        }
                    }
                    .frame(width: layout.size.width, height: layout.size.height)
                    ForEach(layout.nodes) { node in
                        Button { open(node.id) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Image(systemName: node.source == "github" ? "chevron.left.forwardslash.chevron.right" : "list.bullet.rectangle")
                                    Text(node.title).fontWeight(.medium).lineLimit(1)
                                }
                                Text("\(node.rowCount) rows · \(node.fieldCount) fields").font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(8)
                            .frame(width: ListGraphLayout.nodeSize.width, height: ListGraphLayout.nodeSize.height, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.4)))
                        }
                        .buttonStyle(.plain)
                        .position(node.position)
                        .accessibilityIdentifier("diagram-node-\(node.title)")
                    }
                }
                .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
                .scaleEffect(zoom, anchor: .topLeading)
                .offset(offset)
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture().onChanged { value in
                offset = CGSize(width: baseOffset.width + value.translation.width, height: baseOffset.height + value.translation.height)
            }.onEnded { _ in baseOffset = offset })
            .simultaneousGesture(MagnifyGesture().onChanged { value in
                zoom = min(max(baseZoom * value.magnification, 0.3), 3)
            }.onEnded { _ in baseZoom = zoom })
            HStack(spacing: 4) {
                Button { setZoom(zoom / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }.accessibilityLabel("Zoom out")
                Button { setZoom(1); offset = .zero; baseOffset = .zero } label: { Text("\(Int(zoom * 100))%").monospacedDigit() }
                    .accessibilityLabel("Reset zoom")
                Button { setZoom(zoom * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }.accessibilityLabel("Zoom in")
            }
            .controlSize(.small)
            .padding(8)
            if layout.nodes.isEmpty {
                PlaceholderView("No Lists Yet", systemImage: "point.3.connected.trianglepath.dotted").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("entity-diagram")
    }

    private func setZoom(_ value: CGFloat) {
        zoom = min(max(value, 0.3), 3)
        baseZoom = zoom
    }
}
