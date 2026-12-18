import ILCore
import ILDesign
import SwiftUI

/// Message Series and Article Series from the composer (SPECIFICATION.md 6.2, D-25).
struct SeriesSheet: View {
    enum Kind: String { case messages, articles }
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let kind: Kind
    let topic: String
    let syndicationAccountIDs: [String]
    let onDone: (String) -> Void
    @State private var generationID: String?
    @State private var parts: [String] = []
    @State private var articles: [(title: String, outline: String)] = []
    @State private var ready = false
    @State private var action = ActionState()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(kind == .messages ? "Message Series" : "Article Series").font(.headline)
            Text(kind == .messages
                 ? "Scheduled as public posts, the first in 30–45 minutes and then every 5–10 minutes, cross-posted to the accounts you chose."
                 : "Creates a folder with one outline document per article.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if !ready { ProgressView("Writing…") }
                    ForEach(parts.indices, id: \.self) { index in
                        TextField("Message \(index + 1)", text: $parts[index], axis: .vertical).lineLimit(2...5)
                    }
                    ForEach(articles.indices, id: \.self) { index in
                        VStack(alignment: .leading) {
                            TextField("Title", text: Binding(get: { articles[index].title }, set: { articles[index].title = $0 })).font(.headline)
                            TextField("Outline", text: Binding(get: { articles[index].outline }, set: { articles[index].outline = $0 }), axis: .vertical)
                                .lineLimit(2...6)
                        }
                    }
                }
            }
            .frame(minHeight: 220)
            .accessibilityIdentifier("series-preview")
            if let error = action.error { ErrorBanner(error) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(kind == .messages ? "Schedule \(parts.count) Messages" : "Create \(articles.count) Documents") { Task { await confirm() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ready || action.isRunning)
                    .accessibilityIdentifier("series-confirm")
            }
        }
        .padding(16)
        .frame(width: 520)
        .task { await preview() }
    }

    private func preview() async {
        await action.run {
            let options: [String: JSONValue] = ["kind": .string(kind.rawValue)]
            for try await update in session.ai.preview(feature: "schedule_series", input: ["topic": .string(topic)], options: options) {
                switch update {
                case .started(let id): generationID = id
                case .done(let output):
                    parts = output["parts"]?.arrayValue?.compactMap(\.stringValue) ?? []
                    articles = (output["articles"]?.arrayValue ?? []).map { ($0["title"]?.stringValue ?? "", $0["outline"]?.stringValue ?? "") }
                    ready = true
                case .delta: break
                }
            }
        }
    }

    private func confirm() async {
        guard let generationID else { return }
        await action.run {
            let edits: JSONValue = kind == .messages
                ? ["parts": .array(parts.map(JSONValue.string))]
                : ["articles": .array(articles.map { ["title": .string($0.title), "outline": .string($0.outline)] })]
            _ = try await session.ai.confirm(generationID: generationID, edits: edits,
                                            syndicationAccountIDs: kind == .messages ? syndicationAccountIDs : [])
            onDone(kind == .messages ? "\(parts.count) messages scheduled." : "\(articles.count) documents created.")
            dismiss()
        }
    }
}
