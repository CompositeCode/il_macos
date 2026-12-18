import AppKit
import ILCore
import ILDesign
import SwiftUI
import UniformTypeIdentifiers

/// Cross-post targets with the server's split preview (6.2; D-6 accounts are managed on the web).
@MainActor
@Observable
final class CrossPostModel {
    var accounts: [IntegrationItem] = []
    var selected: Set<String> = []
    var splits: [SplitTarget] = []

    func load(session: Session) async {
        accounts = ((try? await session.integrations.list()) ?? []).filter(\.isCrossPostTarget)
        let defaults = Set(session.settings?.resolved.defaultSyndicationTargets ?? [])
        selected = Set(accounts.filter { defaults.contains($0.id) || ($0.isDefault && defaults.isEmpty) }.map(\.id))
    }

    func refreshSplit(content: String, session: Session) async {
        guard !selected.isEmpty, !content.isEmpty else { splits = []; return }
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled else { return }
        splits = (try? await session.integrations.splitPreview(content: content, accountIDs: Array(selected))) ?? []
    }

    var tightestLimit: Int? { accounts.filter { selected.contains($0.id) }.compactMap(\.charLimit).min() }
}

struct CrossPostSection: View {
    @Bindable var model: CrossPostModel
    let isPublic: Bool
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Cross-post to").font(.subheadline.weight(.semibold))
            if !isPublic {
                Text("Only public messages are cross-posted.").font(.caption).foregroundStyle(.secondary)
            } else if model.accounts.isEmpty {
                Button("Connect accounts on the website…") { openURL(URL(string: "https://interlinedlist.com/settings/integrations")!) }
                    .buttonStyle(.link)
            } else {
                ForEach(model.accounts) { account in
                    let split = model.splits.first { $0.accountID == account.id }
                    Toggle(isOn: Binding(
                        get: { model.selected.contains(account.id) },
                        set: { on in if on { model.selected.insert(account.id) } else { model.selected.remove(account.id) } }
                    )) {
                        HStack {
                            Text(account.title)
                            if account.health != "ok" { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help("Needs attention on the website") }
                            if let split, split.partCount > 1 {
                                Text("auto-threads as \(split.partCount) parts").font(.caption).foregroundStyle(.secondary)
                                    .accessibilityIdentifier("split-\(account.platform)")
                            }
                        }
                    }
                    .accessibilityIdentifier("crosspost-\(account.platform)")
                }
            }
        }
    }
}

/// The pen button: Rewrite, Tighten to fit, Expand, Fix grammar, Split into thread, Suggest tags (D-25).
struct WritingAssistantMenu: View {
    @Environment(Session.self) private var session
    @Binding var content: String
    @Binding var extraTags: String
    let tightestLimit: Int?
    let onThread: ([String]) -> Void
    @State private var proposal: Proposal?
    @State private var running = false
    @State private var error: ILError?

    struct Proposal: Identifiable {
        let id = UUID()
        var title: String
        var text: String = ""
        var parts: [String] = []
        var tags: [String] = []
        var done = false
    }

    private var enoughWords: Bool { content.split(whereSeparator: \.isWhitespace).count >= 2 }

    var body: some View {
        Menu {
            Button("Rewrite") { run("Rewrite", feature: "compose_assist", action: "rewrite") }
            Button("Tighten to Fit") { run("Tighten to fit", feature: "compose_assist", action: "tighten") }
            Button("Expand") { run("Expand", feature: "compose_assist", action: "expand") }
            Button("Fix Grammar") { run("Fix grammar", feature: "compose_assist", action: "fix_grammar") }
            Divider()
            Button("Split into Thread") { run("Split into thread", feature: "compose_assist", action: "make_thread") }
            Button("Suggest Tags") { run("Suggest tags", feature: "suggest_tags", action: nil) }
        } label: {
            Label(session.can(\.useAi) ? "Writing assistant" : "Writing assistant (Standard)", systemImage: "pencil.and.sparkles")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!session.can(\.useAi) || !enoughWords || running)
        .help(session.can(\.useAi) ? "AI writing assistant" : "AI is a Standard feature")
        .accessibilityIdentifier("writing-assistant")
        .sheet(item: $proposal) { proposal in review(proposal) }
    }

    private func review(_ value: Proposal) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(value.title).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if !value.parts.isEmpty {
                        ForEach(Array(value.parts.enumerated()), id: \.offset) { index, part in
                            Text("\(index + 1). \(part)").frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else if !value.tags.isEmpty {
                        Text(value.tags.map { "#\($0)" }.joined(separator: " "))
                    } else {
                        Text(value.text.isEmpty ? "Thinking…" : value.text).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(minHeight: 120)
            .accessibilityIdentifier("assistant-proposal")
            if let error { ErrorBanner(error) }
            HStack {
                Button("Cancel", role: .cancel) { proposal = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if !value.tags.isEmpty {
                    Button("Add Tags") {
                        let existing = extraTags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                        extraTags = (existing + value.tags).filter { !$0.isEmpty }.joined(separator: ", ")
                        proposal = nil
                    }
                    .accessibilityIdentifier("assistant-add-tags")
                } else if !value.parts.isEmpty {
                    Button("Use Thread") { onThread(value.parts); proposal = nil }
                } else {
                    Button("Use in Draft") { content += "\n\n" + value.text; proposal = nil }
                    Button("Replace Draft") { content = value.text; proposal = nil }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("assistant-replace")
                }
            }
            .disabled(!value.done)
        }
        .padding(16)
        .frame(width: 480)
    }

    private func run(_ title: String, feature: String, action: String?) {
        error = nil
        proposal = Proposal(title: title)
        running = true
        var input: [String: JSONValue] = ["text": .string(content)]
        if action == "tighten", let limit = tightestLimit { input["char_limit"] = .number(Double(limit)) }
        let options: [String: JSONValue] = action.map { ["action": .string($0)] } ?? [:]
        Task {
            defer { running = false }
            do {
                for try await update in session.ai.preview(feature: feature, input: .object(input), options: options) {
                    switch update {
                    case .delta(let text): proposal?.text = text
                    case .done(let output):
                        if let text = output.stringValue { proposal?.text = text }
                        proposal?.parts = output["parts"]?.arrayValue?.compactMap(\.stringValue) ?? []
                        proposal?.tags = output["tags"]?.arrayValue?.compactMap(\.stringValue) ?? []
                        proposal?.done = true
                    case .started: break
                    }
                }
            } catch {
                self.error = ILError.from(error)
                proposal?.done = true
            }
        }
    }
}

extension View {
    /// Accepts dropped image and video files.
    func onDropFiles(_ perform: @escaping ([URL]) -> Void) -> some View {
        onDrop(of: [.fileURL], isTargeted: nil) { providers in
            Task {
                var urls: [URL] = []
                for provider in providers {
                    if let url = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data,
                       let fileURL = URL(dataRepresentation: url, relativeTo: nil) {
                        urls.append(fileURL)
                    }
                }
                await MainActor.run { perform(urls) }
            }
            return true
        }
    }
}
