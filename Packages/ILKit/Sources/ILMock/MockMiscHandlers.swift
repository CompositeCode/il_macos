import Foundation
import ILCore

/// Media, AI, integrations and split-preview state for the mock API.
final class MockMiscStore: @unchecked Sendable {
    struct Media { var id: String; var owner: String; var kind: String; var purpose: String; var status = "pending"; var alt: String? }
    struct Generation { var id: String; var owner: String; var feature: String; var output: JSONValue; var status = "done" }
    var media: [String: Media] = [:]
    var generations: [String: Generation] = [:]
    var integrations: [String: [JSONValue]] = [:]
}

extension MockInterlinedList {
    /// Routes for media, AI, integrations and split preview. Runs under `state.lock`.
    func handleMisc(_ call: MockCall, me: String) -> MockReply? {
        switch call.operationID {
        case "postMediaUploads":
            let id = state.ids.next("md")
            let type = call.string("content_type") ?? "image/png"
            let kind = type.hasPrefix("video/") ? "video" : (type.hasPrefix("image/") ? "image" : "file")
            misc.media[id] = .init(id: id, owner: me, kind: kind, purpose: call.string("purpose") ?? "message")
            return .created([
                "media_id": .string(id), "expires_at": state.iso(state.now.addingTimeInterval(900)),
                "upload": ["url": .string("https://mock-uploads.invalid/raw/\(id)"), "fields": ["key": .string("raw/\(id)")]],
            ])
        case "getMediaId":
            guard let id = call.segment(after: "media"), let item = misc.media[id] else { return .notFound }
            return .ok(mediaJSON(item))
        case "patchMediaId":
            guard let id = call.segment(after: "media"), misc.media[id] != nil else { return .notFound }
            misc.media[id]?.alt = call.string("alt_text")
            return .ok(mediaJSON(misc.media[id]!))
        case "getIntegrations":
            return .ok(["data": .array(misc.integrations[me] ?? defaultIntegrations(me))])
        case "postMessagesSplitPreview":
            let content = call.string("content") ?? ""
            let ids = call.body?["account_ids"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let accounts = (misc.integrations[me] ?? defaultIntegrations(me)).filter { ids.contains($0["id"]?.stringValue ?? "") }
            let targets: [JSONValue] = accounts.map { account in
                let limit = account["char_limit"]?.intValue ?? 500
                let parts = Self.split(content, limit: limit)
                return ["account_id": account["id"] ?? nil, "platform": account["platform"] ?? "mastodon",
                        "limit": .number(Double(limit)), "length": .number(Double(content.count)),
                        "part_count": .number(Double(parts.count)), "parts": .array(parts.map(JSONValue.string))]
            }
            return .ok(["targets": .array(targets)])
        case "getAiStatus":
            let standard = state.users[me]?.plan == "standard"
            var status: [String: JSONValue] = ["enabled": .bool(standard),
                                               "features": ["compose_assist", "suggest_tags", "alt_text", "generate_list", "generate_document", "schedule_series", "convert"]]
            if standard { status["remaining_today"] = 50 } else {
                status["reason"] = "plan_required"
                status["upgrade_url"] = "https://interlinedlist.com/upgrade"
            }
            return .ok(.object(status))
        case "postAiPreview":
            guard state.users[me]?.plan == "standard" else { return .error(403, "plan_required", "AI is a Standard feature.") }
            let feature = call.string("feature") ?? ""
            let text = call.body?["input"]?.stringValue ?? call.body?["input"]?["text"]?.stringValue ?? ""
            let action = call.body?["options"]?["action"]?.stringValue ?? call.body?["options"]?["kind"]?.stringValue ?? "rewrite"
            let topic = call.body?["input"]?["topic"]?.stringValue ?? call.body?["input"]?["prompt"]?.stringValue ?? text
            let output = Self.aiOutput(feature: feature, action: action, text: feature == "schedule_series" || feature == "generate_document" ? topic : text)
            let id = state.ids.next("gen")
            misc.generations[id] = .init(id: id, owner: me, feature: feature, output: output)
            var reply = MockReply(status: 202, body: ["generation_id": .string(id), "channel": "user"])
            if let preview = output.stringValue {
                let half = preview.index(preview.startIndex, offsetBy: preview.count / 2)
                reply = reply.with(event: "ai.delta", data: ["generation_id": .string(id), "seq": 0, "text": .string(String(preview[..<half]))])
                    .with(event: "ai.delta", data: ["generation_id": .string(id), "seq": 1, "text": .string(String(preview[half...]))])
            }
            return reply.with(event: "ai.done", data: ["generation_id": .string(id), "feature": .string(feature), "output": output])
        case "postAiConfirm":
            guard let id = call.string("generation_id"), let generation = misc.generations[id], generation.owner == me else {
                return .error(404, "not_found", "That preview has expired.")
            }
            guard generation.status == "done" else { return .error(409, "invalid_state", "That preview was already applied.") }
            let output = call.body?["edits"] ?? generation.output
            var applied: [String: JSONValue] = ["generation_id": .string(id)]
            switch generation.feature {
            case "schedule_series":
                if let parts = output["parts"]?.arrayValue?.compactMap(\.stringValue) {
                    var ids: [JSONValue] = []
                    for (offset, part) in parts.enumerated() {
                        let message = state.post(by: me, part)
                        if let index = state.index(of: message) {
                            state.messages[index].status = "scheduled"
                            state.messages[index].scheduledAt = state.now.addingTimeInterval(Double(35 + offset * 7) * 60)
                            state.messages[index].publishedAt = nil
                        }
                        ids.append(.string(message))
                    }
                    applied["scheduled_message_ids"] = .array(ids)
                } else if let articles = output["articles"]?.arrayValue {
                    let folder = addFolder(owner: me, name: "Article series", parent: nil)
                    applied["folder_id"] = .string(folder)
                    applied["document_ids"] = .array(articles.map {
                        .string(addDocument(owner: me, title: $0["title"]?.stringValue ?? "Article", folder: folder,
                                            markdown: $0["outline"]?.stringValue ?? ""))
                    })
                }
            case "generate_document":
                let title = output["title"]?.stringValue ?? "Powered document"
                applied["document_id"] = .string(addDocument(owner: me, title: title, folder: nil, markdown: output["markdown"]?.stringValue ?? ""))
            case "compose_assist":
                applied["draft_message_ids"] = .array((output["parts"]?.arrayValue ?? []).compactMap(\.stringValue).map { part in
                    let draft = state.post(by: me, part)
                    if let index = state.index(of: draft) { state.messages[index].status = "draft"; state.messages[index].publishedAt = nil }
                    return .string(draft)
                })
            default:
                break
            }
            misc.generations[id]?.status = "applied"
            return MockReply(status: 202, body: ["generation_id": .string(id), "status": "applying"])
                .with(event: "ai.applied", data: .object(applied))
        case "getAiGenerationsId":
            guard let id = call.segment(after: "generations"), let generation = misc.generations[id] else { return .notFound }
            return .ok(["generation_id": .string(id), "feature": .string(generation.feature), "status": .string(generation.status),
                        "output": generation.output, "created_at": state.iso(state.now)])
        default:
            return nil
        }
    }

    private func mediaJSON(_ item: MockMiscStore.Media) -> JSONValue {
        let ready = item.status == "ready"
        return [
            "id": .string(item.id), "kind": .string(item.kind), "status": .string(item.status), "purpose": .string(item.purpose),
            "url": ready ? .string("https://mock-media.invalid/\(item.id)") : nil,
            "preview_url": ready ? .string("https://mock-media.invalid/\(item.id)/preview") : nil,
            "alt_text": .optional(item.alt), "is_private": false, "mime": nil, "bytes": nil, "width": nil, "height": nil,
            "duration_seconds": nil, "blurhash": nil, "variants": nil, "created_at": state.iso(state.now),
        ]
    }

    private func defaultIntegrations(_ me: String) -> [JSONValue] {
        guard state.users[me]?.handle == "ada" else { return [] }
        func account(_ id: String, _ platform: String, _ handle: String, limit: Int, isDefault: Bool) -> JSONValue {
            ["id": .string(id), "platform": .string(platform), "handle": .string(handle), "display": .string(handle),
             "health": "ok", "is_default": .bool(isDefault), "char_limit": .number(Double(limit)), "scopes": [],
             "avatar_url": nil, "created_at": nil, "instance_host": nil, "last_verified_at": nil, "token_expires_at": nil]
        }
        return [account("sa_0000000000000000000000000M", "mastodon", "@ada@hachyderm.io", limit: 500, isDefault: true),
                account("sa_0000000000000000000000000B", "bluesky", "ada.bsky.social", limit: 300, isDefault: false),
                account("sa_0000000000000000000000000G", "github", "ada-lovelace", limit: 0, isDefault: false)]
    }

    private func hasGitHub(_ me: String) -> Bool {
        (misc.integrations[me] ?? defaultIntegrations(me)).contains { $0["platform"]?.stringValue == "github" }
    }

    /// GitHub organisations and repositories for Ada's connected account (`GitHubOrg`, `GitHubRepo`).
    static let gitHubOrgs: [(login: String, repos: [(name: String, isPrivate: Bool, hasIssues: Bool)])] = [
        ("analytical-society", [("minutes", false, true), ("website", false, false), ("engine-notes", true, true)]),
        ("difference-engine-co", [("blueprints", true, true)]),
    ]
    static let gitHubPersonalRepos: [(name: String, isPrivate: Bool, hasIssues: Bool)] = [("notes", false, true), ("poetical-science", true, true)]

    /// GitHub picker routes. Runs under `state.lock`.
    func handleGitHub(_ call: MockCall, me: String) -> MockReply? {
        switch call.operationID {
        case "getIntegrationsGithubOrgs":
            guard hasGitHub(me) else { return .error(409, "account_not_configured", "Connect a GitHub account first.") }
            return .ok(["data": .array(Self.gitHubOrgs.map { ["login": .string($0.login), "avatar_url": nil] })])
        case "getIntegrationsGithubRepos":
            guard hasGitHub(me) else { return .error(409, "account_not_configured", "Connect a GitHub account first.") }
            let owner = call.query["org"] ?? "ada-lovelace"
            let repos = call.query["org"].map { org in Self.gitHubOrgs.first { $0.login == org }?.repos ?? [] } ?? Self.gitHubPersonalRepos
            return .ok(["data": .array(repos.map { repo in
                ["owner": .string(owner), "name": .string(repo.name), "full_name": .string("\(owner)/\(repo.name)"),
                 "private": .bool(repo.isPrivate), "has_issues": .bool(repo.hasIssues)]
            })])
        default:
            return nil
        }
    }

    static func split(_ text: String, limit: Int) -> [String] {
        guard text.count > limit else { return [text] }
        var parts: [String] = []
        var current = ""
        for word in text.split(separator: " ") {
            if current.count + word.count + 1 > limit - 6, !current.isEmpty {
                parts.append(current)
                current = ""
            }
            current += (current.isEmpty ? "" : " ") + word
        }
        if !current.isEmpty { parts.append(current) }
        return parts.enumerated().map { "\($0.element) \($0.offset + 1)/\(parts.count)" }
    }

    /// Deterministic stand-ins for the AI features.
    static func aiOutput(feature: String, action: String, text: String) -> JSONValue {
        switch (feature, action) {
        case ("suggest_tags", _):
            let words = text.lowercased().split { !$0.isLetter }.filter { $0.count > 4 }.prefix(3).map(String.init)
            return ["tags": .array(words.map(JSONValue.string))]
        case ("schedule_series", "articles"), ("schedule_series", "article_series"):
            return ["articles": .array((1...3).map { ["title": .string("\(text) — part \($0)"), "outline": .string("## Outline\n\n- Point one\n- Point two")] })]
        case ("schedule_series", _):
            return ["parts": .array((1...3).map { .string("\(text) (\($0)/3)") })]
        case ("convert", _):
            return ["title": .string("Enhanced: " + (text.isEmpty ? "proposal" : String(text.prefix(40)))),
                    "message": .string("Enhanced message"), "markdown": .string("## Enhanced\n\nAn organised digest.")]
        case ("generate_document", _):
            return ["title": .string(text.isEmpty ? "Powered document" : String(text.prefix(60))), "markdown": .string("# \(text)\n\nA first draft.")]
        case ("compose_assist", "make_thread"):
            return ["parts": .array(split(text, limit: 120).map(JSONValue.string))]
        case ("compose_assist", "tighten"):
            return .string(text.split(separator: " ").prefix(8).joined(separator: " "))
        case ("compose_assist", "expand"):
            return .string(text + " Here is a little more detail to round it out.")
        case ("compose_assist", "fix_grammar"):
            return .string(text.prefix(1).uppercased() + text.dropFirst() + (text.hasSuffix(".") ? "" : "."))
        default:
            return .string("Rewritten: " + text)
        }
    }

    /// The mock's "S3": marks the upload processed and announces `media.ready`.
    func completeUpload(_ url: URL) {
        let id = url.lastPathComponent
        let isFile: Bool = state.lock.withLock {
            misc.media[id]?.status = "ready"
            return misc.media[id]?.kind == "file"
        }
        if !isFile { realtime.emit(channel: "user", type: "media.ready", data: ["id": .string(id)]) }
    }
}
