import Foundation
import ILCore

extension MockInterlinedList {
    /// Dispatches one call. Runs under `state.lock`.
    func handle(_ call: MockCall) -> MockReply {
        switch call.operationID {
        // Public auth
        case "postAuthLogin": return login(call)
        case "postAuthMfaVerify": return verifyMFA(call)
        case "postAuthSignup": return signUp(call)
        case "postAuthRefresh": return refresh(call)
        case "postAuthPasswordForgot": return .ok(["status": "accepted"])
        default: break
        }
        guard let token = call.bearer, let me = state.tokens[token] else { return .unauthenticated }
        switch call.operationID {
        case "postAuthLogout": return logout(call, me: me, token: token)
        case "getMe": return .ok(state.meJSON(me))
        case "getMeCapabilities": return .ok(capabilities(me))
        case "getMePlan": return .ok(plan(me))
        case "getMeSettings": return .ok(settings(me))
        case "patchMeSettings": return patchSettings(call, me: me)
        case "postMeTerms": return acceptTerms(call, me: me)
        case "putMeHandle": return claimHandle(call, me: me)
        case "getHandlesHandleAvailability": return handleAvailability(call)
        case "patchMeProfile": return patchProfile(call, me: me)
        case "postRealtimeTicket": return ticket(call, me: me)

        case "getTimeline": return timeline(call, me: me)
        case "getTimelineUpdates": return timelineUpdates(call, me: me)
        case "postMessages": return compose(call, me: me)
        case "getMessagesId": return getMessage(call, me: me)
        case "patchMessagesId": return editMessage(call, me: me)
        case "deleteMessagesId": return deleteMessage(call, me: me)
        case "getMessagesIdEdits": return edits(call, me: me)
        case "getMessagesIdThread": return thread(call, me: me)
        case "putMessagesIdDig": return dig(call, me: me, on: true)
        case "deleteMessagesIdDig": return dig(call, me: me, on: false)
        case "postMessagesIdPush": return push(call, me: me, on: true)
        case "deleteMessagesIdPush": return push(call, me: me, on: false)
        case "putMeBookmarksMessageId": return bookmark(call, me: me, on: true)
        case "deleteMeBookmarksMessageId": return bookmark(call, me: me, on: false)
        case "getMeBookmarks": return bookmarks(call, me: me)
        case "postMessagesIdReport": return report(call, me: me)
        case "getMeDrafts": return messagesPage(call, me: me) { $0.authorID == me && $0.status == "draft" }
        case "getMeScheduled": return messagesPage(call, me: me) { $0.authorID == me && $0.status == "scheduled" }
        case "postMeDrafts": return saveDraft(call, me: me)
        case "patchMeDraftsId": return updateDraft(call, me: me)
        case "deleteMeDraftsId": return deleteDraft(call, me: me)
        case "postMeDraftsIdPublish": return publishDraft(call, me: me)

        case "getUsersIdOrHandle": return profile(call, me: me)
        case "getUsersIdMessages": return userMessages(call, me: me)
        case "postUsersIdFollow": return follow(call, me: me)
        case "deleteUsersIdFollow": return unfollow(call, me: me)
        case "getUsersSuggestions": return suggestions(me: me)
        case "getUsersIdFollowers": return people(call, me: me) { state.followers(of: $0) }
        case "getUsersIdFollowing": return people(call, me: me) { state.following(of: $0) }
        case "putMeBlocksId": return safety(call, me: me, set: \.blocks, on: true)
        case "deleteMeBlocksId": return safety(call, me: me, set: \.blocks, on: false)
        case "putMeMutesId": return safety(call, me: me, set: \.mutes, on: true)
        case "deleteMeMutesId": return safety(call, me: me, set: \.mutes, on: false)
        case "postUsersIdReport": return .created(["report_id": .string(state.ids.next("rp")), "status": "open"])
        case "getMeFollowRequests": return followRequests(call, me: me)
        case "postMeFollowRequestsUsrApprove": return answerFollowRequest(call, me: me, approve: true)
        case "postMeFollowRequestsUsrReject": return answerFollowRequest(call, me: me, approve: false)
        case "deleteMeFollowersId":
            if let user = call.segment(after: "followers") { state.follows.remove("\(user)>\(me)") }
            return .noContent
        case "getMeFollowRequestsCount":
            return .ok(["incoming": .number(Double(state.followRequests.filter { $0.hasSuffix(">\(me)") }.count)), "outgoing": 0])

        case "getNotifications": return notifications(call, me: me)
        case "getNotificationsUnreadCount": return .ok(["unread": .number(Double(unreadCount(me)))])
        case "patchNotificationsId": return patchNotification(call, me: me)
        case "postNotificationsMarkRead": return markAllRead(me: me)

        case "getSearch": return search(call, me: me)
        case "getTagsTagMessages": return tagMessages(call, me: me)
        case "getMeTagFollows":
            return .ok(["data": .array((state.tagFollows[me] ?? []).sorted().map { ["tag": .string($0), "created_at": state.iso(state.now)] })])
        case "putMeTagFollowsTag", "deleteMeTagFollowsTag":
            let tag = call.segment(after: "tag-follows") ?? ""
            if call.operationID.hasPrefix("put") { state.tagFollows[me, default: []].insert(tag) }
            else { state.tagFollows[me]?.remove(tag) }
            return .noContent
        default:
            // Feature areas keep their routes in their own files (MockDMHandlers.swift, …).
            for table in [handleDirectMessages, handleDocuments, handleLists, handleMisc, handleGitHub, handleAccount, handleOrgs, handleSendTo] {
                if let reply = table(call, me) { return reply }
            }
            return .error(501, "not_implemented", "The mock API doesn't implement \(call.operationID) yet.")
        }
    }

    // MARK: - Auth

    private func issueTokens(for userID: String) -> JSONValue {
        let access = "ilt_\(UUID().uuidString)"
        let refresh = "ilr_\(UUID().uuidString)"
        state.tokens[access] = userID
        state.refreshTokens[refresh] = userID
        return [
            "token": .string(access), "refresh_token": .string(refresh), "token_type": "Bearer",
            "expires_at": state.iso(state.now.addingTimeInterval(30 * 24 * 3600)),
        ]
    }

    private func signedIn(_ userID: String) -> JSONValue {
        guard case .object(var tokens) = issueTokens(for: userID) else { return nil }
        tokens["access"] = "active"
        tokens["needs_handle"] = .bool(state.users[userID]?.needsHandle ?? false)
        tokens["me"] = state.meJSON(userID)
        return .object(tokens)
    }

    private func login(_ call: MockCall) -> MockReply {
        guard let email = call.string("email"), let password = call.string("password"),
              let user = state.users.values.first(where: { $0.email.lowercased() == email.lowercased() }),
              user.password == password else {
            return .error(401, "invalid_credentials", "That email and password don't match.")
        }
        if user.mfaEnabled {
            let ticket = "mfa_\(UUID().uuidString)"
            state.mfaTickets[ticket] = user.id
            return .ok(["mfa_required": true, "mfa_ticket": .string(ticket), "methods": ["totp", "recovery_code"], "expires_in": 300])
        }
        return .ok(signedIn(user.id))
    }

    private func verifyMFA(_ call: MockCall) -> MockReply {
        guard let ticket = call.string("mfa_ticket"), let userID = state.mfaTickets[ticket], let user = state.users[userID] else {
            return .error(401, "mfa_ticket_expired", "That sign-in attempt expired. Start again.")
        }
        let codeOK = call.string("code") == user.twoFactorCode
        let recoveryOK = call.string("recovery_code").map { $0 == user.recoveryCode } ?? false
        guard codeOK || recoveryOK else { return .error(401, "invalid_code", "That code didn't work. Try again.") }
        state.mfaTickets[ticket] = nil
        return .ok(signedIn(userID))
    }

    private func signUp(_ call: MockCall) -> MockReply {
        guard let email = call.string("email"), let password = call.string("password"), let name = call.string("display_name") else {
            return .error(422, "validation_failed", "Fill in every field.")
        }
        guard let terms = call.string("accepted_terms_version"), terms <= state.termsVersion else {
            return .error(422, "validation_failed", "Accept the Terms of Service to continue.")
        }
        guard (12...128).contains(password.count) else {
            return .error(422, "weak_password", "Use a password of 12 to 128 characters.")
        }
        guard !state.users.values.contains(where: { $0.email.lowercased() == email.lowercased() }) else {
            return .error(409, "email_taken", "An account already uses that email.")
        }
        let id = state.addUser(handle: "", name: name, email: email)
        state.users[id]?.password = password
        state.users[id]?.needsHandle = true
        state.users[id]?.emailVerified = false
        state.users[id]?.needsTerms = terms < state.termsVersion
        guard case .object(var result) = signedIn(id) else { return .error(500, "internal", "") }
        result["status"] = "verification_sent"
        return .created(.object(result))
    }

    private func refresh(_ call: MockCall) -> MockReply {
        guard let token = call.string("refresh_token"), let userID = state.refreshTokens.removeValue(forKey: token) else {
            return .unauthenticated
        }
        return .ok(issueTokens(for: userID))
    }

    private func logout(_ call: MockCall, me: String, token: String) -> MockReply {
        if call.body?["all_sessions"]?.boolValue == true {
            state.tokens = state.tokens.filter { $0.value != me }
        } else {
            state.tokens[token] = nil
        }
        return .noContent
    }

    // MARK: - Me

    private func capabilities(_ me: String) -> JSONValue {
        let user = state.users[me]!
        let verified = user.emailVerified
        let actions = ["block_mute", "bookmark", "comment", "create_document", "create_list", "dig", "edit_document",
                       "edit_list", "edit_profile", "export_data", "follow", "manage_tokens", "manage_webhooks",
                       "post_message", "publish_blog", "push", "read_app", "reply", "report", "send_dm", "share",
                       "syndicate", "upload_media", "use_ai"]
        var can: [String: JSONValue] = ["admin_audit": false, "admin_blog": false, "admin_config": false,
                                        "admin_content": false, "admin_users": false, "moderation_act": false,
                                        "moderation_review": false]
        var denials: [String: JSONValue] = [:]
        for action in actions {
            let needsVerified = ["post_message", "reply", "push", "comment", "send_dm", "publish_blog"].contains(action)
            let allowed = action == "use_ai" ? user.plan == "standard" : (!needsVerified || verified)
            can[action] = .bool(allowed)
            if !allowed { denials[action] = .string(action == "use_ai" ? "plan_required" : "email_unverified") }
        }
        let limits: JSONValue = [
            "accounts_per_browser": 5, "ai_actions_per_day": 50, "ai_monthly_budget_usd": 5, "alt_text_max_chars": 1500,
            "api_tokens": 20, "bio_max_chars": 500, "content_warning_max_chars": 200, "dm_edit_window_minutes": 15,
            "dm_images": 8, "dm_length": 10000, "document_max_bytes": 2_097_152, "document_update_batch_max_bytes": 262_144,
            "edit_badge_grace_minutes": 0, "extra_tags_per_message": 10, "folder_depth": 8, "folder_name_max_chars": 80,
            "free_plan": ["documents": 5, "lists": 1, "scheduled_messages": 2], "group_dm_max_participants": 32,
            "handle_change_interval_days": 30, "image_max_bytes": 20_971_520, "images_per_message": 8,
            "media_storage_bytes": 10_737_418_240, "message_length": ["hard_max": 5000, "soft_default": 666, "soft_min": 100],
            "notification_tray": ["default": 20, "max": 50, "min": 5], "outbound_webhooks": 5,
            "page_size": ["default": 30, "max": 100], "pending_scheduled_messages": 500, "pinned_items": 3,
            "posts_per_day": 300, "posts_per_hour": 30, "profile_links": 4, "push_devices": 20, "rows_per_batch": 500,
            "rows_per_list": 50000, "tag_max_chars": 64, "tags_per_resource": 10, "thread_depth": 6,
            "video_max_bytes": 104_857_600, "video_max_seconds": 180, "videos_per_message": 1,
        ]
        return [
            "access": "active", "plan": .string(user.plan), "roles": [], "permissions": [], "standing": "active",
            "email_verified": .bool(verified), "limits": limits, "can": .object(can), "denials": .object(denials),
            "orgs": .array(state.orgMembers.filter { $0.value[me] == "active" }.keys.sorted().map { id in
                ["id": .string(id), "name": .string(state.orgs[id]?.name ?? ""), "role": .string(state.orgRoles[id]?[me] ?? "member")]
            }),
        ]
    }

    private func plan(_ me: String) -> JSONValue {
        let owned = state.messages.filter { $0.authorID == me && $0.status == "scheduled" }.count
        let standard = state.users[me]?.plan == "standard"
        return [
            "plan": standard ? "standard" : "free", "ai": .bool(standard),
            "free_limits": ["documents": 5, "lists": 1, "scheduled_messages": 2],
            "usage": ["documents": 0, "lists": 0, "scheduled_messages": .number(Double(owned))],
            "upgrade_url": standard ? nil : "https://interlinedlist.com/upgrade",
        ]
    }

    private func settings(_ me: String) -> JSONValue {
        let resolved = state.appSettings(me)
        return [
            "resolved": .object(resolved), "overrides": .object(state.settings[me] ?? [:]),
            "global": ["timezone": "America/Los_Angeles", "locale": "en", "theme": "system"],
            "appearance": ["light_theme": "strata-light", "dark_theme": "strata-dark",
                           "density": resolved["density"] ?? "comfortable"],
            "projected": [
                "is_private": .bool(state.users[me]?.isPrivate ?? false),
                "dm_policy": resolved["dm_policy"] ?? "mutuals", "mention_policy": resolved["mention_policy"] ?? "anyone",
                "discoverable": resolved["discoverable"] ?? true, "noindex": resolved["noindex"] ?? false,
                "show_replies_in_timeline": resolved["show_replies_in_timeline"] ?? false,
                "message_soft_limit": resolved["message_soft_limit"] ?? 666,
            ],
        ]
    }

    private func patchSettings(_ call: MockCall, me: String) -> MockReply {
        for (key, value) in call.body?.objectValue ?? [:] {
            state.settings[me, default: [:]][key] = value
            if key == "is_private" || key == "private_account", let flag = value.boolValue { state.users[me]?.isPrivate = flag }
        }
        return .ok(settings(me))
    }

    private func acceptTerms(_ call: MockCall, me: String) -> MockReply {
        guard call.string("accepted_terms_version") == state.termsVersion else {
            return .error(422, "validation_failed", "Accept the current terms.")
        }
        state.users[me]?.needsTerms = false
        return .ok(state.meJSON(me))
    }

    private func claimHandle(_ call: MockCall, me: String) -> MockReply {
        guard let handle = call.string("handle"), handle.range(of: "^[A-Za-z0-9_]{3,30}$", options: .regularExpression) != nil else {
            return .error(422, "validation_failed", "Use 3–30 letters, numbers or underscores.")
        }
        if let owner = state.user(handleOrID: handle), owner.id != me { return .error(409, "handle_taken", "That handle is taken.") }
        state.users[me]?.handle = handle
        state.users[me]?.needsHandle = false
        return .ok(state.meJSON(me))
    }

    private func handleAvailability(_ call: MockCall) -> MockReply {
        let handle = call.segment(after: "handles") ?? ""
        let valid = handle.range(of: "^[A-Za-z0-9_]{3,30}$", options: .regularExpression) != nil
        return .ok(["handle": .string(handle), "available": .bool(valid && state.user(handleOrID: handle) == nil)])
    }

    private func patchProfile(_ call: MockCall, me: String) -> MockReply {
        if let bio = call.body?["bio"] { state.users[me]?.bio = bio.stringValue }
        if let pronouns = call.body?["pronouns"] { state.users[me]?.pronouns = pronouns.stringValue }
        if let location = call.body?["location_label"] { state.users[me]?.location = location.stringValue }
        return .ok(state.meJSON(me))
    }

    private func ticket(_ call: MockCall, me: String) -> MockReply {
        let usr = "usr_\(me.dropFirst(2))"
        return .ok([
            "ticket": "mock", "connect_ticket": "mock", "endpoint": "wss://mock.invalid/event/realtime",
            "http_endpoint": "https://mock.invalid/event", "expires_at": state.iso(state.now.addingTimeInterval(60)),
            "expires_in": 60, "channels": .array([.string("user/\(usr)"), .string("feed/\(usr)"), "msg/*"]), "publish": [],
        ])
    }

    private func unreadCount(_ me: String) -> Int {
        state.notifications.filter { $0.recipientID == me && $0.state == "unread" }.count
    }
}
