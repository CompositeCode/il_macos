import Foundation
import ILCore

/// Account, developer, data, notification-preference and blog state for the mock API.
final class MockAccountStore: @unchecked Sendable {
    struct Token { var id: String; var name: String; var scopes: [String]; var expires: Date }
    struct Hook { var id: String; var url: String; var events: [String]; var status = "active" }
    struct Job { var id: String; var status = "ready"; var created: Date; var isExport: Bool }
    var pendingEmail: [String: String] = [:]
    var totpPending: Set<String> = []
    var stepUpUntil: [String: Date] = [:]
    var deletionScheduled: [String: Date] = [:]
    var tokens: [String: [Token]] = [:]
    var hooks: [String: [Hook]] = [:]
    var jobs: [String: [Job]] = [:]
    var preferences: [String: [String: JSONValue]] = [:]
    var revokedDevices: Set<String> = []
}

extension MockInterlinedList {
    static let notificationCategories = ["social.follow", "social.follow_request", "social.follow_approved", "org.membership",
        "message.reply", "message.mention", "message.dig", "message.push", "message.scheduled_published", "org.message",
        "syndication.failed", "integration.reconnect", "share.granted", "share.invite", "list.row_comment", "doc.comment",
        "list.mention", "doc.mention", "watch.digest", "dm.message", "moderation.report_update", "account.standing"]

    /// Routes for account settings, developer tools, data and blog. Runs under `state.lock`.
    func handleAccount(_ call: MockCall, me: String) -> MockReply? {
        let user = state.users[me]
        switch call.operationID {
        case "postAuthReauthenticate":
            guard let user, user.mfaEnabled else { return .error(409, "mfa_not_enabled", "Turn on two-factor authentication first.") }
            let ok = call.string("code") == user.twoFactorCode || (call.string("recovery_code").map { $0 == user.recoveryCode } ?? false)
            guard ok else { return .error(401, "invalid_code", "That code didn't work.") }
            account.stepUpUntil[me] = Date().addingTimeInterval(600)
            return .ok(["mfa_verified_at": state.iso(Date())])
        case "getMeEmail":
            return .ok(emailJSON(me))
        case "postMeEmail":
            account.pendingEmail[me] = call.string("email")
            return .ok(emailJSON(me))
        case "postAuthEmailVerifyResend":
            return .noContent
        case "postMePassword":
            guard call.string("current_password") == user?.password else { return .error(422, "validation_failed", "Your current password is wrong.") }
            guard let new = call.string("new_password"), (12...128).contains(new.count) else {
                return .error(422, "weak_password", "Use a password of 12 to 128 characters.")
            }
            state.users[me]?.password = new
            return .noContent
        case "postMeMfaTotp":
            if user?.mfaEnabled == true, !hasStepUp(me) { return stepUpRequired(me) }
            account.totpPending.insert(me)
            return .ok(["secret": "JBSWY3DPEHPK3PXP", "otpauth_uri": .string("otpauth://totp/InterlinedList:\(user?.handle ?? "")?secret=JBSWY3DPEHPK3PXP"), "expires_in": 600])
        case "postMeMfaTotpConfirm":
            guard account.totpPending.contains(me), call.string("code") == MockAccounts.twoFactorCode else {
                return .error(422, "invalid_code", "That code didn't work.")
            }
            account.totpPending.remove(me)
            let first = !(user?.mfaEnabled ?? false)
            state.users[me]?.twoFactorCode = MockAccounts.twoFactorCode
            state.users[me]?.recoveryCode = MockAccounts.recoveryCode
            let codes: [JSONValue] = first ? (0..<10).map { .string("CODE-\($0)-XXXX") } : []
            return .ok(["mfa_enabled": true, "recovery_codes": .array(codes)])
        case "postMeMfaTotpDisable":
            let ok = call.string("code") == user?.twoFactorCode || (call.string("recovery_code").map { $0 == user?.recoveryCode } ?? false)
            guard ok else { return .error(422, "invalid_code", "That code didn't work.") }
            state.users[me]?.twoFactorCode = nil
            state.users[me]?.recoveryCode = nil
            return .noContent
        case "getMeSessions":
            let devices: [JSONValue] = state.tokens.filter { $0.value == me }.keys.sorted().enumerated().compactMap { offset, token in
                let id = "dev_\(token.suffix(8))"
                guard !account.revokedDevices.contains(id) else { return nil }
                return ["id": .string(id), "client_kind": "macos", "device_label": .string(offset == 0 ? "InterlinedList for Mac" : "Another Mac"),
                        "created_at": state.iso(state.now), "expires_at": state.iso(state.now.addingTimeInterval(30 * 86400))]
            }
            return .ok(["data": [], "il_devices": .array(devices), "page": ["next_cursor": nil, "has_more": false]])
        case "deleteMeSessionsId":
            if let id = call.segment(after: "sessions") { account.revokedDevices.insert(id) }
            return .noContent
        case "postMeSessionsRevokeAll":
            return .ok(["revoked": 0])
        case "postMeDeletion":
            guard hasStepUp(me) else { return stepUpRequired(me) }
            let when = Date().addingTimeInterval(7 * 86400)
            account.deletionScheduled[me] = when
            return .ok(["status": "scheduled", "user_id": .string(me), "requested_at": state.iso(Date()), "scheduled_for": state.iso(when)])
        case "deleteMeDeletion":
            account.deletionScheduled[me] = nil
            return .noContent
        case "postMeSubscriptionPortal":
            return .created(["url": "https://billing.substratalapps.invalid/portal", "expires_at": state.iso(state.now.addingTimeInterval(600))])
        case "getMeNotificationPreferences":
            return .ok(["matrix": .object(matrix(me))])
        case "putMeNotificationPreferences":
            account.preferences[me] = call.body?["matrix"]?.objectValue ?? [:]
            return .ok(["matrix": .object(matrix(me))])
        case "getMeTokens":
            return .ok(["data": .array((account.tokens[me] ?? []).map(tokenJSON))])
        case "postMeTokens":
            guard hasStepUp(me) else { return stepUpRequired(me) }
            let token = MockAccountStore.Token(id: state.ids.next("tok"), name: call.string("name") ?? "Token",
                                               scopes: call.body?["scopes"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                                               expires: state.now.addingTimeInterval(Double(call.body?["expires_in_days"]?.intValue ?? 90) * 86400))
            account.tokens[me, default: []].append(token)
            guard case .object(var created) = tokenJSON(token) else { return nil }
            created["token"] = .string("ilp_mock_\(token.id)")
            return .created(.object(created))
        case "deleteMeTokensId":
            account.tokens[me]?.removeAll { $0.id == call.segment(after: "tokens") }
            return .noContent
        case "getMeWebhooks":
            return .ok(["data": .array((account.hooks[me] ?? []).map(hookJSON)),
                        "events": .array(DeveloperService.webhookEvents.map(JSONValue.string))])
        case "postMeWebhooks":
            guard hasStepUp(me) else { return stepUpRequired(me) }
            let hook = MockAccountStore.Hook(id: state.ids.next("wh"), url: call.string("url") ?? "",
                                             events: call.body?["events"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            account.hooks[me, default: []].append(hook)
            guard case .object(var created) = hookJSON(hook) else { return nil }
            created["secret"] = "whsec_mock"
            return .created(.object(created))
        case "patchMeWebhooksId":
            if let id = call.segment(after: "webhooks"), let index = account.hooks[me]?.firstIndex(where: { $0.id == id }) {
                if let status = call.string("status") { account.hooks[me]?[index].status = status }
                return .ok(hookJSON(account.hooks[me]![index]))
            }
            return .notFound
        case "deleteMeWebhooksId":
            account.hooks[me]?.removeAll { $0.id == call.segment(after: "webhooks") }
            return .noContent
        case "postMeWebhooksIdTest":
            return MockReply(status: 202, body: ["status": "queued"])
        case "postMeWebhooksIdRotateSecret":
            return .ok(["id": .string(call.segment(after: "webhooks") ?? ""), "secret": "whsec_rotated"])
        case "postExports":
            let job = MockAccountStore.Job(id: state.ids.next("ex"), created: state.now, isExport: true)
            account.jobs[me, default: []].append(job)
            return MockReply(status: 202, body: ["export_id": .string(job.id), "status": "queued"])
                .with(event: "export.ready", data: ["export_id": .string(job.id), "url": .string("https://mock-exports.invalid/\(job.id).zip"),
                                                   "expires_at": state.iso(state.now.addingTimeInterval(86400)), "bytes": 1024])
        case "getExports":
            return .ok(["data": .array((account.jobs[me] ?? []).filter(\.isExport).map(jobJSON))])
        case "getExportsId", "getImportsId":
            let id = call.segment(after: "exports") ?? call.segment(after: "imports")
            guard let job = account.jobs[me]?.first(where: { $0.id == id }) else { return .notFound }
            return .ok(jobJSON(job))
        case "postImports":
            let job = MockAccountStore.Job(id: state.ids.next("im"), status: "done", created: state.now, isExport: false)
            account.jobs[me, default: []].append(job)
            return MockReply(status: 202, body: ["import_id": .string(job.id), "status": "queued"])
                .with(event: "import.done", data: ["import_id": .string(job.id), "status": "done"])
        case "getBlog":
            return .ok(["data": .array([blogPostJSON(official: true)]), "page": ["next_cursor": nil, "has_more": false]])
        case "getUsersIdBlog":
            let owner = call.segment(after: "users").flatMap { state.user(handleOrID: $0) }
            return .ok(["data": .array(owner?.handle == "ada" ? [blogPostJSON(official: false)] : []), "page": ["next_cursor": nil, "has_more": false]])
        case "getBlogSlug":
            return .ok(blogPostJSON(official: true, markdown: true))
        case "getUsersHandleBlogSlug":
            return .ok(blogPostJSON(official: false, markdown: true))
        case "postBlogSubscribe":
            return MockReply(status: 202, body: ["status": "pending"])
        default:
            return nil
        }
    }

    private func hasStepUp(_ me: String) -> Bool { (account.stepUpUntil[me] ?? .distantPast) > Date() }

    private func stepUpRequired(_ me: String) -> MockReply {
        guard state.users[me]?.mfaEnabled == true else {
            return .error(409, "mfa_not_enabled", "This needs two-factor authentication. Turn it on first.")
        }
        return .error(403, "reauthentication_required", "Confirm it's you with a two-factor code.")
    }

    private func emailJSON(_ me: String) -> JSONValue {
        let user = state.users[me]
        return ["email": .optional(user?.email), "email_verified": .bool(user?.emailVerified ?? false),
                "pending_email": .optional(account.pendingEmail[me]), "mfa_enabled": .bool(user?.mfaEnabled ?? false)]
    }

    private func matrix(_ me: String) -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for category in Self.notificationCategories {
            result[category] = account.preferences[me]?[category] ?? ["in_app": true, "push": .bool(category != "watch.digest"),
                                                                       "email": .string(category == "message.reply" ? "digest" : "off")]
        }
        return result
    }

    private func tokenJSON(_ token: MockAccountStore.Token) -> JSONValue {
        ["id": .string(token.id), "name": .string(token.name), "prefix": .string("ilp_\(token.id.suffix(4))"),
         "scopes": .array(token.scopes.map(JSONValue.string)), "created_at": state.iso(state.now),
         "expires_at": state.iso(token.expires), "last_used_at": nil, "revoked_at": nil]
    }

    private func hookJSON(_ hook: MockAccountStore.Hook) -> JSONValue {
        ["id": .string(hook.id), "url": .string(hook.url), "events": .array(hook.events.map(JSONValue.string)),
         "status": .string(hook.status), "failure_count": 0, "created_at": state.iso(state.now), "last_success_at": nil]
    }

    private func jobJSON(_ job: MockAccountStore.Job) -> JSONValue {
        ["id": .string(job.id), "status": .string(job.status), "created_at": state.iso(job.created), "completed_at": state.iso(job.created),
         "download_url": job.isExport ? .string("https://mock-exports.invalid/\(job.id).zip") : nil]
    }

    private func blogPostJSON(official: Bool, markdown: Bool = false) -> JSONValue {
        let ada = state.user(handleOrID: "ada")
        var post: [String: JSONValue] = [
            "id": .string(official ? "d_0OFFICIAL00000000000000000" : "d_0ADABLOG000000000000000000"),
            "title": .string(official ? "Introducing InterlinedList for Mac" : "Notes on the Analytical Engine"),
            "author": ["handle": .string(official ? "interlinedlist" : "ada"), "display_name": .string(official ? "InterlinedList" : "Ada Lovelace"), "avatar_url": nil],
            "blog": ["slug": .string(official ? "mac-app" : "analytical-engine"), "status": "published", "excerpt": "A first look.",
                     "tags": ["news"], "published_at": state.iso(state.now), "official": .bool(official)],
            "content_hash": nil, "created_at": state.iso(state.now), "updated_at": state.iso(state.now), "folder_id": nil,
            "is_template": false, "org_id": nil, "owner_id": .optional(ada?.id), "path": "/", "route": .string(official ? "/blog/mac-app" : "/@ada/blog/analytical-engine"),
            "slug": .string(official ? "mac-app" : "analytical-engine"), "version": 1, "visibility": "public", "word_count": 12,
        ]
        if markdown {
            post["markdown"] = "# Hello\n\nThe **Mac app** is here."
            post["my_role"] = "viewer"
            post["owner_handle"] = .string(official ? "interlinedlist" : "ada")
        }
        return .object(post)
    }
}
