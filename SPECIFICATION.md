# InterlinedList for macOS — Application Specification

| | |
|---|---|
| **Project** | `il_macos` — native macOS client for [InterlinedList](https://interlinedlist.com) |
| **Status** | Specification and delivery plan, v5: owner decisions of 2026-11-30, the core team's API contract (deployed 2026-12-06), and the website changes of 2026-12-07/08 (Organizations, Send to…, AI writing features). Development builds first; signing and the installer come after beta. |
| **Date** | 2026-11-30, updated 2026-12-15 |
| **Owner** | Adron Hall (CompositeCode) |
| **Sources** | [interlinedlist.com/help](https://interlinedlist.com/help) (all 20 topics), [interlinedlist.com/developers](https://interlinedlist.com/developers), `https://interlinedlist.com/v1/openapi.json`, and the core team's [new-docs-for-apps.md](https://github.com/CompositeCode/interlinedlist_v2/blob/docs/api-contract-for-native-apps/new-docs-for-apps.md) with the contracts and guides it describes: `openapi.json` (typed responses), `asyncapi.json` (realtime), `doc-schema.json` (collaborative documents) and the Conventions, Errors, Realtime, Collaborative documents, Links and embeds, and Building a native app guides |
| **Companion files** | [`decisions.md`](decisions.md) — decisions made and questions still open · [InterlinedList_API_Feature_Gaps.md](https://github.com/CompositeCode/interlinedlist_v2/blob/main/InterlinedList_API_Feature_Gaps.md) — API documentation gaps for the InterlinedList API/core team |
| **Docs status** | Live in production since 2026-12-06: `/v1/openapi.json` (typed, 244 shared models), `/v1/asyncapi.json`, `/v1/doc-schema.json` and the Developers guides and changelog. The app generates from the production documents; the changelog is checked at the start of each phase. |

---

## 1. Purpose and scope

Build a native macOS application that gives InterlinedList members the same create, read, update and delete capabilities they have on the website for the three core features — **Messages**, **Documents** and **Lists** — plus **Direct messages**, **People** (profiles, following, discovery), the **Notification inbox**, a read-only **Blog** reader and the complete **Settings** area. The app talks only to the public InterlinedList REST API (`https://interlinedlist.com/v1`). It does not scrape the website.

### 1.1 In scope (first release, 1.0)

| Area | Level of support |
|---|---|
| Messages | Full parity: compose, reply, quote, push, dig, bookmark, schedule, drafts, edit (with history), delete, report, cross-post, media, timelines (including the Org tab), threads, tags, multi-select |
| Documents | Full parity: create (blank or template), Markdown editing with toolbar, autosave, folders, trash, templates, versions, comments, sharing, export, publish to blog |
| Lists | Full parity: create (build / template / AI / CSV), fields and schema, rows (grid, form, paste, import), row details/comments/history, conflict resolution, views (Table, Kanban, Calendar, Gallery, Tree), folders, child lists, connections, sharing, watching, GitHub-backed lists, export, templates, duplicate, transfer, delete/restore |
| Send to… | Full parity: send messages, a thread, a tag, lists, rows, a document or a selection to a new list, document or message draft, or **add them to an existing list or document**; copy or live embed; field mapping; tags; Enhance with AI; Undo; drag and drop (Section 12) |
| Organizations | Full parity, subject to `decisions.md` D-24: organizations page with Feed, Lists, Documents, Members and Settings; org visibility and org sharing everywhere; invitations and roles; org LinkedIn page assignments are view-only (Section 10.5) |
| AI (Standard) | Full parity, subject to D-25: list field suggestions, composer writing assistant, message and article series, Powered documents, alt-text suggestions, Enhance with AI in Send to… |
| Direct messages | Full parity: one-to-one and group conversations (≤ 32 people), Markdown, images, replies, reactions, typing and Seen, edit (15 min), delete for me / trash / restore, rename, mute, leave, report |
| People | Full parity: profiles and their tabs, follow / request / unfollow, follow requests, followers / following / mutuals, Who to follow, Explore, people search, mute, block, report |
| Notifications | Full parity: inbox with every category, read / unread / archive, mark all read, unread badge, macOS banners via push |
| Blog | **Read only.** Official InterlinedList blog and members' blogs; index, tag pages, post reader |
| Settings | Full parity: Profile, Account, Subscription, Preferences, Notifications, Privacy & Safety, Developer, Data. **Integrations is view-only** in the app: connected accounts are listed (they drive cross-post targets and GitHub-backed lists), but connecting and managing them happens on the website (Section 13.7). |
| Authentication | Sign up, sign in, two-factor, recovery codes, email verification, password reset, multiple accounts on this device |

### 1.2 Out of scope (1.0)

- **Connecting, reconnecting, verifying or disconnecting cross-posting and integration accounts** (Mastodon, Bluesky, LinkedIn, X, GitHub). All of these are managed on the website so there is one place to manage them; the app links there (Section 13.7).
- Writing or editing blog posts in a blog-specific UI. Publishing a document as a blog post is a document action and stays in Documents (Section 7.12).
- Admin and moderator tools (`/v1/admin/*`). See `decisions.md`.
- Homebrew cask or any distribution other than the two channels in Section 16 (Developer ID `.pkg`, with `.dmg` as the fallback, and the Mac App Store).

### 1.3 Goals

1. Feel like a Mac app, not a wrapped web page: sidebar navigation, toolbars, menus, keyboard shortcuts, multiple windows, drag and drop, Services, Quick Look, native text editing, system light/dark appearance.
2. Never lose user work: autosave, offline drafts, conflict handling that mirrors the server's own rules (If-Match, `409 conflicts[]`, sync conflicts).
3. Respect every server-side limit and plan rule and surface them before the user hits them, using `/v1/limits`, `/v1/me/plan` and `/v1/me/capabilities` rather than hard-coded numbers.
4. When the app is distributed (after beta), offer **two channels** from one codebase: a Developer ID–signed, notarized `.pkg` downloaded from interlinedlist.com (a `.dmg` if the `.pkg` proves troublesome), and the **Mac App Store**. Either way, uninstalling is dragging the app to the Trash. Until then the app is built and run from source (or installed from TestFlight, D-28).

### 1.4 Non-goals

- No embedded `WKWebView` for core features. Flows the service runs on the web (billing portal, checkout, managing connected accounts) open in the user's default browser, not in an embedded web view.
- No background daemons, launch agents, privileged helpers, kernel or system extensions.

---

## 2. Platform and technology

| Decision | Choice | Rationale |
|---|---|---|
| Minimum OS | macOS 15 Sequoia | Modern SwiftUI (`Table`, `Inspector`, `NavigationSplitView`, `@Observable`, SwiftData) without excluding most current Macs. |
| Architectures | Universal (arm64 + x86_64) | Intel Macs still run Sequoia. |
| Language | Swift 6, strict concurrency | Data-race safety for a heavily async networking app. |
| UI | SwiftUI first; AppKit via `NSViewRepresentable` for the Markdown editor (`NSTextView` / TextKit 2) and the high-volume list data grid (`NSTableView`) | SwiftUI `Table` is fine for views up to a few thousand rows; list rows go up to 50,000 and need cell-level editing, arrow-key navigation, Alt+↑/↓ row moves and paste. |
| Networking | `URLSession` + `async/await`; `URLSessionWebSocketTask` for realtime (AWS AppSync Events WebSocket protocol, Section 3.3) | No third-party HTTP or AWS SDK needed; the Realtime guide confirms any WebSocket library works. |
| API client | Requests **and responses** generated from `openapi.json` with **swift-openapi-generator** (Apple), using the stable `operationId`s and the shared models in `components.schemas`, wrapped by a hand-written `ILClient` facade. Decoding ignores unknown fields, since additive changes are allowed within `/v1`. | The contract now declares every client-facing operation's success response, its error responses (401, 403, 409, 422, 428, 429) and its headers, and the core team's CI checks the schemas against real responses. The facade adds auth, refresh, idempotency keys, ETags, pagination and error mapping. The contract is vendored into `ILAPI` and re-synced from production at the start of each phase (CI fails if operations or events the app uses change). |
| Local cache | SwiftData (one store per signed-in account) | Offline reading, fast launch, drafts that survive a crash. |
| Secrets | Keychain (`kSecClassGenericPassword`, access group = app's own) | Device access and refresh tokens never touch disk in plain text or `UserDefaults`. |
| Collaborative editing | **Recommended (D-22):** live co-editing from the first release through the y-crdt (Yrs) Swift bindings, building the y-prosemirror tree described by `/v1/doc-schema.json`, with Markdown writes only for new documents. De-risked by spike S-1 in Phase 0. | The server stores documents as Yjs (`XmlFragment 'default'`, v1 update encoding). Markdown writes can overwrite live web edits (A-9) and documents now carry live embeds, so editing through Yjs is the only path that can't lose other people's work (7.3). |
| Markdown rendering (read) | swift-markdown (Apple) → `AttributedString`, with a small HTML-free renderer | Messages, blog posts, bios and comments are lightweight Markdown. |
| Packages | Swift Package Manager only | No CocoaPods/Carthage. |
| Updates | Sparkle 2 in the **Developer ID build only** (Phase 9), EdDSA-signed appcast on interlinedlist.com; the App Store build updates through the App Store and contains no Sparkle code (`DIRECT_DISTRIBUTION` compile flag) | Keeps auto-update for the direct channel; Sparkle installs nothing outside the app bundle, so Trash-uninstall still works. |

### 2.1 Identifiers

| Item | Value (confirmed) |
|---|---|
| Product name | InterlinedList |
| Bundle ID | `com.interlinedlist.macos` (decided, D-21). Both distribution channels use the same bundle ID. |
| URL scheme | `interlinedlist://` (reserved; `interlinedlist://oauth/{provider}` is the standard `return_to` if account linking ever moves into the app). In-app navigation from notifications, pushes and pasted links uses the object's `route` or its `https://interlinedlist.com` URL, matched against the Links guide's URL patterns (Section 4.4). |
| Universal links | `https://interlinedlist.com/…` links opened in the app (Phase 9; needs the site to serve `apple-app-site-association`, core team issue #549, Section 17.6 A-3) |
| Keychain service | `com.interlinedlist.macos.auth` |
| API `client_kind` | `macos` |
| API `device_label` | `"InterlinedList for Mac on <Computer Name>"`, truncated to 80 chars (accepted but not stored or shown by the server yet; Sessions shows devices by `client_kind`) |

---

## 3. Application architecture

```
┌──────────────────────────────────────────────────────────────────┐
│  App (SwiftUI App, scenes, menus, commands, Settings scene)       │
├──────────────────────────────────────────────────────────────────┤
│  Feature modules                                                  │
│   Messages │ Documents │ Lists │ CreateFrom │ DMs │ People      │
│   Notifications │ Blog │ Settings │ Auth                          │
│   (Views + @Observable view models, one module per feature)        │
├──────────────────────────────────────────────────────────────────┤
│  Domain services                                                  │
│   MessageService  DocumentService  ListService  MediaService       │
│   SharingService  ExportImportService  AIService  CapabilityStore  │
│   ConversationService  PeopleService  NotificationService          │
├───────────────────────────┬──────────────────────────────────────┤
│  ILClient (API facade)     │  Realtime (WebSocket, channels)       │
│  generated OpenAPI client  │  ticket → subscribe → event stream    │
├───────────────────────────┴──────────────────────────────────────┤
│  Persistence: SwiftData cache (per account) │ Keychain │ Outbox    │
└──────────────────────────────────────────────────────────────────┘
```

### 3.1 Swift package layout

```
il_macos/
  InterlinedList.xcodeproj
  App/                       # @main, scenes, menus, AppDelegate bridge, assets, Info.plist, entitlements
  Packages/
    ILAPI/                   # vendored openapi.json, asyncapi.json, doc-schema.json; swift-openapi-generator plugin (requests and responses)
    ILCore/                  # ILClient facade, auth, token refresh, errors, pagination, idempotency, realtime
    ILPersistence/           # SwiftData models, cache policies, outbox
    ILAI/                    # AI service: preview, streaming, generations fallback, confirm, quota
    ILDesign/                # shared components: Markdown renderer, avatar, badges, limit meters, share sheet
    Features/
      ILMessages/
      ILDocuments/
      ILLists/
      ILSendTo/
      ILOrganizations/
      ILDirectMessages/
      ILPeople/
      ILNotifications/
      ILBlog/
      ILSettings/
      ILAuth/
  Packaging/                 # added in Phase 8: pkg scripts, distribution.xml, component plist, notarization
  Tests/                     # unit, snapshot, UI tests
  SPECIFICATION.md
  decisions.md
```

Each feature module depends on `ILCore`, `ILPersistence`, `ILAI` and `ILDesign`, never on another feature module; Send to… reaches messages, lists and documents through `AppRouter` and protocol-based object loaders, not by importing their modules. Cross-feature navigation (for example, a message that links to a list) goes through an `AppRouter` value type in the App target.

### 3.2 API client rules (`ILCore`)

All requests go through `ILClient`, which enforces:

| Concern | Rule |
|---|---|
| Base URL | `https://interlinedlist.com` (servers entry in the OpenAPI doc); overridable in a hidden debug setting for staging. |
| Auth header | `Authorization: Bearer <access token>`. |
| Token refresh | Access tokens (`ilt_…`) last 30 days (`expires_at`); refresh tokens (`ilr_…`) work **once**; refreshing can continue for 90 days from the original sign-in, then the person signs in again. Refresh a day before `expires_at` and on `401 unauthenticated`. Exactly one refresh runs per account at a time (actor-isolated), and the new pair is written to the Keychain **before** it is used, because refreshing ends the old access token immediately. If a refresh itself returns `401 unauthenticated`, first check whether another task already stored a newer pair; only then ask the person to sign in. Cached data is kept until the person signs out. |
| Idempotency | Send a UUID `Idempotency-Key` on every `POST` that might be retried; it's required on `POST /v1/messages`, `rows:batch`, DM send and `POST /v1/exports`. Keys are remembered for 24 hours, so **reuse the same key on any retry** of the same user action. |
| Concurrency control | ETags are weak (`W/"{version}"`). Send `If-Match` with the row ETag on row PATCHes, the list schema ETag (`W/"{schema_version}"`) on field writes, and the document `version` ETag on `PUT /documents/{id}/content` (required there; missing → `428`). A stale `If-Match` returns `409 version_conflict` with details: rows give `details.conflicts[]` (`{key, base, mine, theirs}`) and `details.current`; documents give `details.current_version`. |
| Errors | Decode the `{error: {code, message, details}}` envelope into `ILError`, driven by the Errors guide's code catalogue. `message` is English and safe to show. Validation errors carry `details.fields`, mapped back to the offending control or cell. Key handling: `401 unauthenticated` → refresh; `401 subscription_required` → access has ended, sign that account out; `401 platform_session_required` (account endpoints only) → ask the person to sign in again while everything else keeps working (SubstratalApps ends that session after 30 days unused or 90 days in all); `403 plan_required` → upgrade prompt, never sign out; `403 reauthentication_required` → step-up; `409 version_conflict` → conflict UI; `409 media_not_ready` → wait for the media; `429` → back off by `Retry-After`. |
| Pagination | Collections are `{data, page: {next_cursor, has_more, total?}}` with `limit` ≤ 100 and an opaque `cursor` (exceptions are listed in the Conventions guide; document sync uses `next_since`). Only send cursors the server returned. Exposed to view models as `AsyncSequence` pages. |
| Step-up | Operations marked `x-step-up` (creating API tokens or webhooks, adding another two-factor method, deleting the account) answer `403 reauthentication_required`. Ask for a **two-factor code, recovery code or passkey** (there is no password step-up), call `POST /v1/auth/reauthenticate` with exactly one of `{code}`, `{recovery_code}` or `{passkey}` (a WebAuthn assertion via `ASAuthorizationPlatformPublicKeyCredentialProvider`), which opens a 10-minute window, and replay the request once. An account without two-factor gets `409 mfa_not_enabled`: explain that the action needs two-factor and offer **Set up authenticator app**. 5 failures in 15 minutes → `429 too_many_attempts`. |
| Rate limits | Per-minute classes (read 300, write 60, media 10, search 30, report 10, auth 10, doc 1,200), marked per operation by `x-rate-class`. Honour `RateLimit-*` headers and `Retry-After` on 429; debounce search and autocomplete. |
| User-Agent | `InterlinedList-macOS/<version> (<build>; macOS <version>)`. |
| Offline | Reads fall back to cache with a "Offline — showing saved copy" banner. Writes that are safe to defer (drafts, document content, row edits) go to the **Outbox** (3.4); everything else shows an inline error with Retry. |
| Logging | `os.Logger` subsystem `com.compositecode.interlinedlist`; never log tokens, passwords, message bodies or document content. |

### 3.3 Realtime

InterlinedList pushes live updates over **AWS AppSync Events**. The contract is `/v1/asyncapi.json` and the Realtime guide; the app implements it directly over `URLSessionWebSocketTask` behind a `RealtimeTransport` protocol (one socket per signed-in account, shared by every window).

1. **Ticket.** `POST /v1/realtime/ticket {channels}` with up to 50 `list/{id}`, `doc/{id}` and `dm/{id}` channels: the union of what's open in all windows. The answer `{ticket, connect_ticket, endpoint, http_endpoint, channels, publish, expires_at, expires_in}` always includes `user/{usr}`, `feed/{usr}` and `msg/*`. Compare `channels` with what was asked for, because channels you can't see are dropped silently. Tickets last 60 s: schedule refreshes from `expires_in` on a monotonic clock, not `expires_at`.
2. **Connect.** Open `endpoint` (never hard-coded; `rt.interlinedlist.com` isn't configured yet) with the subprotocols `aws-appsync-event-ws` and `header-<base64url {"host": <http_endpoint host>, "Authorization": connect_ticket}>`, send `connection_init`, wait for `connection_ack`, and treat a missing `ka` keep-alive within `connectionTimeoutMs` as a dead socket.
3. **Subscribe.** `{type: "subscribe", id, channel, authorization: {host, Authorization: ticket}}`, using `{ns}/{id}/*` to get a list's, document's or DM's sub-channels. Channel names on the wire replace `_` with `-`. A `subscribe_error` means the ticket doesn't cover the channel: fetch a ticket that does, never retry in a loop.
4. **Refresh** the ticket 20 s before expiry without reconnecting; on network or 5xx failure retry in ~10 s; a refusal (`401`, `403 standing_suspended`) ends realtime like `session.revoked`.
5. **Reconnect** with backoff from 0.5 s doubling to 30 s with jitter, and stop after a few failed handshakes. Close and reconnect at once after **sleep/wake** and **network changes** (`NWPathMonitor`), without waiting for the keep-alive timeout.
6. **Events are hints.** Parse the `event` JSON string to `{type, id?, data?}`, ignore unknown types, and re-fetch over REST: `notification.created`, `notification.unread_count`, `dm.unread_count`, `session.revoked`, `access.lapsed`, `capabilities.changed`, `devices.changed`, `media.ready`/`media.failed`, `syndication.updated`, `export.ready`, `import.done`, `link_preview.ready`, `ai.delta`/`ai.done`/`ai.error`/`ai.applied` (on `user`); `timeline.new` (on `feed`); `reply.created`, `counts.updated`, `message.external_counts`, `message.link_card` (on `msg/{id}`); `dm.message.created/updated/deleted`, `dm.reaction`, `dm.read`, `dm.typing` (on `dm/{id}`); `row.created/updated/deleted/moved`, `schema.changed`, `view.changed`, `list.synced`/`list.sync_failed`, `presence` (on `list/{id}`); `doc.update`, `doc.version_created`, `awareness` (on `doc/{id}`).
7. **Catch up** over REST after every connect and reconnect and when the app becomes active: `GET /v1/timeline/updates?since=`, DM `?after=` plus `GET /v1/dm/conversations/{id}` for read receipts, the rows (and schema/views) on screen, document metadata, unread counts. There's no replay on the socket.
8. **Client publish** only to `dm/{id}/typing` (at most one every 3 s while typing), `list/{id}/presence` (heartbeat every 20 s, on focus change at most every 2 s, and `left: true` on close) and, from Phase 9, `doc/{id}/awareness` (≤ 1 a second). The shared budget is 120 publishes a minute per user across all devices, so a `PublishThrottle` enforces it; own publishes are ignored on receipt.
9. **`session.revoked {reason, scope}`:** for `scope: "all"` close the socket, don't reconnect and leave the signed-in UI (a lapse → plan screen, suspension or ban → reload `GET /v1/me` to show the standing banner, anything else → sign-in). For `scope: "devices"` the Mac app signs that account out.

Polling is only a fallback while the socket is down and the window is frontmost: an open DM thread every 10 s, doubling to 60 s while nothing new arrives. Personal access tokens can't open realtime; the app always uses device tokens.


### 3.4 Outbox

A persisted queue (SwiftData) of pending mutations with their idempotency keys and ETags. It drains in order per resource when connectivity returns. A mutation that comes back as a conflict is moved to a **Conflicts** list surfaced in the affected window (document, row) rather than being retried blindly.

### 3.5 Capabilities and limits

`CapabilityStore` loads at sign-in and re-reads on `capabilities.changed` and `access.lapsed` realtime events, when the app becomes active, and after any plan-related action. Limits are never hard-coded:

- `GET /v1/me/capabilities` → `can` (every action key, `true` when allowed) and `denials` (the reason for each denied action), plus `access`, `plan`, `standing`, `email_verified` and `limits`. Buttons are enabled from `can` and their tooltips explain `denials`.
- `GET /v1/me/plan` → plan, Free limits, current usage (lists owned 1, documents owned 5, scheduled messages 2 on Free) and `upgrade_url`
- `GET /v1/limits` → fair-use limits and accepted media formats (the only source of truth for formats)
- `GET /v1/ai/status` → AI availability, which features are live and remaining daily quota

Every create action checks `CapabilityStore` **before** opening its sheet. If the user is at a limit, the sheet opens in an explanatory state with an **Upgrade** button (Section 13.3) instead of failing at submit, matching the website's "says so before you start" behaviour. A `403 plan_required` from any request shows the same upgrade prompt; it never signs the person out.

Standing banners: `restricted` (read-only: every create/edit control disabled with tooltip), `suspended`, `banned` — a persistent banner at the top of the main window explains the state.

Unverified email: posting, replying, pushing, quoting, commenting and publishing are disabled with an inline **Verify email** prompt that offers **Resend verification email**.

---

## 4. Information architecture and windows

### 4.1 Main window

`NavigationSplitView` with three columns where it helps (sidebar → collection → detail).

**Sidebar**

```
[Account switcher: avatar · display name · @handle  ▾]

MESSAGES
  Home            (Following · Everything · Mine · Followers as a segmented control)
  Drafts
  Scheduled
  Bookmarks
  Tags I follow

DOCUMENTS
  My documents
  Shared with me
  Templates (_templates)
  Trash
  ▸ Folder tree…

LISTS
  My lists
  Shared with me
  Watching
  Deleted
  ▸ Folder tree…

DIRECT MESSAGES            (unread badge)
  Inbox
  Trash

PEOPLE
  Explore
  Who to follow
  Follow requests          (badge when waiting)

ORGANIZATIONS              (shown when the person belongs to one; invitations badge)

NOTIFICATIONS              (unread badge)

BLOG
  InterlinedList blog
  My blog
```

Settings is not in the sidebar; it opens in its own window (⌘,) per macOS convention.

**Toolbar (context-sensitive):** New (message/document/list depending on section), Search (⌘F scoped to the current section; ⌥⌘F global via `GET /v1/search`), Send to…, Share, Inspector toggle, Notifications bell with unread count (popover of the latest 20, **Show all**), account standing / offline indicator.

### 4.2 Additional windows

| Window | Opened by | Notes |
|---|---|---|
| Composer | ⌘N in Messages, Reply, Quote ("Push & Comment") | Floating panel option; multiple composers allowed. |
| Document editor | Double-click a document | One window per document; tabs allowed (`NSWindow.tabbingMode = .preferred`). |
| List window | Double-click a list | One window per list; tabs allowed. |
| Row detail | Open a row | Sheet in the list window, or its own window with ⌥ double-click. |
| Thread | Open a message | Message detail with nested replies. |
| Conversation | Double-click a conversation, or **Message** on a profile | One window per conversation; tabs allowed. |
| Profile | Click an avatar or @handle | Window with the person's tabs. |
| Organization | Sidebar ▸ Organizations | Feed, Lists, Documents, Members, Settings (admins). |
| Blog post reader | Open a post | Reader-style window. |
| Settings | ⌘, | Sidebar-style settings window (Section 13). |

State restoration: open windows, selected sidebar item, scroll positions and the last timeline tab (if *Remember the last tab I open* is on) are restored at launch.

### 4.3 Menus and keyboard shortcuts

| Menu | Items (shortcut) |
|---|---|
| File | New Message ⌘N · New Conversation ⌃⌘N · New Document ⇧⌘N · New List ⌥⌘N · New Folder ⇧⌘F · Import… ⇧⌘I · Export… ⇧⌘E · Print / PDF ⌘P · Close ⌘W |
| Edit | Undo/Redo · Cut/Copy/Paste · Paste as Rows (in lists) · Find ⌘F · Find Everywhere ⌥⌘F |
| Format (documents) | Heading 1–3 ⌘1–⌘3 · Bold ⌘B · Italic ⌘I · Strikethrough ⇧⌘X · Inline code ⌘E · Link ⌘K · Quote ⌘' · Bulleted ⇧⌘8 · Numbered ⇧⌘7 · Task list ⇧⌘9 · Code block ⌥⌘C · Horizontal rule · Insert table · Insert image |
| Message | Send to… (`s`) · Post ⌘↩ · Reply ⌘R · Dig ⌘D · Push ⇧⌘R · Push & Comment · Bookmark ⌘⇧B · Copy Link · Copy Embed Code · Edit · Delete ⌘⌫ · Report… |
| Conversation | Send ↩ (⇧↩ new line) · Reply to Message · React… · Edit Message · Delete for Me · Rename Group · Mute / Unmute · Leave Conversation · Report… |
| List | Add Row ⌘↩ · Fields… ⌥⌘L · New View · Move Row Up/Down ⌥↑/⌥↓ · Refresh from GitHub · Share… · Watch |
| View | Timeline tabs ⌘1–⌘4 (Messages) · List view kinds · Show Inspector ⌥⌘I · Show Sidebar ⌃⌘S |
| Window | standard + Merge All Windows |
| Help | InterlinedList Help (opens `https://interlinedlist.com/help`) · Fair-use limits · Uninstalling InterlinedList · Report a problem |

All shortcuts are listed in a Keyboard Shortcuts help sheet and honour the system "Full Keyboard Access" setting.

### 4.4 Link routing

`AppRouter` maps InterlinedList URLs and `route` values (carried by messages and notifications) to windows, using the Links guide's patterns: `/@{handle}` and `/u/{handle}` → profile; `/@{handle}/m/{id}` → thread; `/@{handle}/lists/{slug}` and `/lists/{id}` → list window; `/@{handle}/docs/{slug}` and `/docs/{id}` → document; `/@{handle}/blog/{slug}` → blog reader; `/tags/{tag}` → tag page; `/messages/{conversationId}` → conversation; `/s/{token}` → share link (`GET /v1/shared/{token}`); `/invites/{token}` → invite; `/verify-email?token=` → email verification; `/reset-password?token=` → password reset. **File ▸ Open Link…** (⇧⌘O) and pasting a link into the sidebar search accept any of these; anything unrecognised opens in the browser. InterlinedList's own emails link directly (no click tracking), so the same patterns apply to links copied from email.

---

## 5. Authentication and accounts

InterlinedList accounts are SubstratalApps accounts; the IL API proxies the identity endpoints. The app uses **device sign-in** (Building a native app guide): a 30-day access token renewed with single-use refresh tokens for up to 90 days from sign-in (Section 3.2).

### 5.1 Flows

| Flow | API | UI |
|---|---|---|
| Sign in | `POST /v1/auth/login {email, password, client_kind: "macos", device_label}` → 200 with one of: **signed in** `{access: "active", token, refresh_token, token_type, expires_at, needs_handle, me}`; **two-factor needed** `{mfa_required: true, mfa_ticket, methods, expires_in}`; **no access** `{access: "none", reason, help_url}` | Welcome window with email/password, **Forgot your password?**, **Create account**. No access → explanation with a button that opens `help_url`. |
| Two-factor | `POST /v1/auth/mfa/verify {mfa_ticket, code}` or `{mfa_ticket, recovery_code}` → the signed-in result | 6-digit code field (auto-advance, paste support), **Use a recovery code instead**, and a countdown from `expires_in` after which the person starts again. |
| Sign up | `POST /v1/auth/signup {email, password, display_name, accepted_terms_version, client_kind, device_label}` → 201, signed in as with login, plus `status: "verification_sent"` | Form with live password-length validation and the terms checkbox; then handle claim and email verification. |
| Terms acceptance | Sign-up sends `accepted_terms_version` (required since 2026-12-07); afterwards, whenever `me.needs_terms_acceptance` is `true`, `POST /v1/me/terms {accepted_terms_version}` | Sign-up shows links to the Terms of Service and EULA with an unticked **I agree** checkbox. After any sign-in or `GET /v1/me` refresh with `needs_terms_acceptance`, the same screen appears **before anything else** and the account stays locked until it's accepted. |
| Claim handle | `GET /v1/handles/{handle}/availability`, `PUT /v1/me/handle` | Shown whenever `needs_handle` is `true`; posting stays disabled until a handle is set. Live availability check, 3–30 of `[A-Za-z0-9_]`. |
| Verify email | `POST /v1/auth/email/verify`, `POST /v1/auth/email/verify/resend` | Banner until verified. A pasted `https://interlinedlist.com/verify-email?token=…` link is handled in-app (Section 4.4); universal links come later (A-3). |
| Forgot password | `POST /v1/auth/password/forgot` (always 202), `POST /v1/auth/password/reset` | Email entry → confirmation copy that does not reveal whether the account exists. A pasted `/reset-password?token=…` link opens the reset form. |
| Refresh | `POST /v1/auth/refresh {refresh_token}` → new pair | Silent; rules in Section 3.2. |
| Sign out | `POST /v1/auth/logout`, or `{all_sessions: true}` | Account menu → **Sign Out** / **Sign Out of All Devices** (ends every native device session, not the website). Clears that account's tokens and cache. |
| Access check | `GET /v1/auth/access`, `GET /v1/me` | At launch and when the app becomes active, to catch lapsed access or a changed standing before the first request fails. |
| Org invitation | `POST /v1/auth/invitations/accept` | Handled when an invitation link is opened. |

Signing in with GitHub, Mastodon, Bluesky, LinkedIn or X is not offered (the service doesn't support it).

### 5.2 Multiple accounts

Up to **5 accounts on this device**, matching the website. Each account has its own device-token pair in the Keychain and its own SwiftData store, and every request uses that account's own token. Only the active account keeps a realtime socket; the others refresh their unread counts every 5 minutes. Account switcher in the sidebar header and in the `Window` menu (⌃⌘1–⌃⌘5). **Add account** runs the sign-in flow without signing out the current one.

---

## 6. Messages

### 6.1 Timelines (`GET /v1/timeline?tab=…`)

- Tabs: **Following**, **Everything**, **Mine**, **Followers**. Default tab and "remember last tab" come from Preferences.
- Page size from *Messages per page*; keyset pagination with infinite scroll.
- "N new messages" pill fed by `timeline.new` hints on `feed/{usr}`, confirmed with `GET /v1/timeline/updates?since=`; clicking it scrolls to top and loads the new messages. Messages on screen subscribe to `msg/{id}` for reply counts, digs, link cards and cross-post engagement.
- Replies hidden unless *Show replies in timeline* is on.
- Each message cell: avatar, display name, @handle, relative time (absolute on hover), visibility glyph, content warning (collapsed with **Show**), rendered Markdown with auto-linked URLs, @mentions and #tags, media grid (≤ 8 images or 1 video, alt text exposed to VoiceOver and as a hover badge), link preview cards (respecting *Show link previews*), quote embed (`subject` is one level deep; a deleted original arrives as `{id, deleted: true}`), push attribution ("@x pushed"), **edited** badge, cross-post status badges, counts (replies, digs, pushes), action bar. On the timeline, `replies_preview` shows the first replies inline.
- Deleted originals of pushes/quotes show the "deleted" placeholder.
- Media respects *Autoplay videos and GIFs* and *Reduced motion* (and the system Reduce Motion setting).
- Media URLs: use `url`, `preview_url` or a `variants` entry from the media object. Private media URLs are signed for 1 hour, so the app re-reads the object instead of caching URLs; `POST /v1/media/cookies` returns CloudFront cookie values in its body for private media requests.

### 6.2 Composer

| Element | Behaviour | API |
|---|---|---|
| Text | Lightweight Markdown, live highlighting. `/list` and `/doc` suggest your lists or documents and insert the link (shown as a card); pasting a link to a message, list or document keeps the link on Enter. @ triggers person suggestions; # triggers tag autocomplete. | `GET /v1/search?type=people`, `GET /v1/tags/autocomplete` |
| Counter | Shows length / limit (user's *Max message length*, default 666, 100–5,000). When cross-post targets are selected, it also shows the tightest network limit and the "auto-threads as N parts" preview per network from `POST /v1/messages:split-preview {content, account_ids}` (debounced 500 ms), the same splitting the server uses. | `/v1/me/settings`, `/v1/integrations`, `POST /v1/messages:split-preview` |
| Media | Image button / drag-drop / paste: up to 8 images (jpg, png, gif, webp, heic/heif → JPEG; 20 MB each) **or** 1 video (mp4, m4v, mov, webm; ≤ 100 MB, ≤ 3 min), formats from `GET /v1/limits`. Alt text per item (≤ 1,500 chars). Upload progress, cancel, reorder. Status `pending → processing → ready` (or `failed` / `quarantined`) tracked from `media.ready` / `media.failed`; **Post** waits for every item to be ready (`409 media_not_ready` otherwise). | `POST /v1/media/uploads {content_type, bytes, purpose: "message"}` → `{media_id, upload: {url, fields}, expires_at}` (15 min) → multipart POST to `upload.url`, fields first and file last; no completion call → `PATCH /v1/media/{id}` (alt) |
| AI alt text | **Suggest alt text** (Standard only; Free shows the Standard badge). Uses the media endpoint, not `POST /v1/ai/preview`, which fails for alt text. | `POST /v1/media/{id}/alt-text:suggest` → `ai.done` |
| Visibility | Public / Followers / Only me, plus **Organization: {name}** for each organization in `GET /v1/me/capabilities` `orgs` (sends `visibility: "org"` and `org_id`; org posts are never cross-posted, pushed or quoted, and replies stay in the org). Default from Preferences; in an org feed the composer defaults to that org. | |
| Options ▸ Extra tags | Comma-separated, up to 10 tags per message, for tags with spaces. | `tags[]` |
| Options ▸ Schedule | Date and time in the user's time zone (from Settings, shown explicitly). Button becomes **Schedule**. Blocked for replies. Slot usage shown (2 Free / 500 Standard). | `POST /v1/messages` with `scheduled_at`, or `POST /v1/me/drafts/{id}/publish {scheduled_at}` |
| Options ▸ Content warning | ≤ 200 chars. | `content_warning` |
| Options ▸ Cross-post to | Checkboxes per connected account, initialised from default targets; LinkedIn targets (profile / company pages). Disabled for non-public visibility, with explanation. With no connected accounts, shows **Connect accounts on the website…** (opens `https://interlinedlist.com/settings/integrations`). | `/v1/integrations`, `/v1/integrations/linkedin/targets`; `syndication.targets[]` on the message |
| Post | ⌘↩. Sends an `Idempotency-Key`. The 201 response has one `pending` `syndication[]` entry per target, updated live by `syndication.updated` (an `error_code` of `in_progress` is treated as pending). Rate limits (30/h, 300/day) surface as clear 429 messages. | `POST /v1/messages` |
| Drafts | Autosave every 2 s of idle typing and on window close, locally first, then server. | `POST /v1/me/drafts`, `PATCH /v1/me/drafts/{id}` |
| AI writing assistant | Pen button once the draft has a couple of words: **Rewrite**, **Tighten to fit** (to the tightest cross-post limit), **Expand**, **Fix grammar** → **Replace draft** / **Use in draft**; **Split into thread** → numbered parts; **Suggest tags** → **Add tags**. Standard only; streamed results. | `POST /v1/ai/preview {feature: "compose_assist", options.action: rewrite|tighten|expand|fix_grammar|make_thread}`, `{feature: "suggest_tags"}` |
| Message / Article series | With ≥ 10 words: **Message Series** proposes messages scheduled a few minutes apart (cross-posted to the selected accounts); **Article Series** proposes a folder of documents. Review and edit, then confirm. Standard only; counts toward scheduled-message and document limits. | `POST /v1/ai/preview {feature: "schedule_series"}` → `POST /v1/ai/confirm` |

Reply mode (`kind: reply`, `parent_id`) and quote mode (`kind: quote`, `subject_id`, shows the quoted message; public only) reuse the same composer.

### 6.3 Drafts (`/v1/me/drafts`)

List with preview and last-edited time. Open → composer. **Publish**, **Schedule…**, **Delete** (with confirmation). Drafts don't count toward plan limits.

### 6.4 Scheduled (`GET /v1/me/scheduled`)

Grouped by day in the user's time zone. Per item: **Change time…**, **Change cross-post accounts…** (`PATCH /v1/messages/{id}`), **Publish now** (`POST /v1/messages/{id}/publish-now`), **Cancel** → returns to Drafts (`POST /v1/messages/{id}/unschedule`). Slot meter at the top. Optional calendar presentation (Phase 9).

### 6.5 Message actions

| Action | Who | API |
|---|---|---|
| I Dig! / undo | Anyone who can see it | `PUT` / `DELETE /v1/messages/{id}/dig` |
| See who dug | Author only | `GET /v1/messages/{id}/diggers` |
| Push / Unpush | Public messages | `POST` / `DELETE /v1/messages/{id}/push` |
| Push & Comment | Public messages | composer in quote mode |
| Reply | | composer in reply mode |
| Bookmark / remove | | `PUT` / `DELETE /v1/me/bookmarks/{messageId}` |
| Copy link | | `/@handle/m/…` |
| Copy embed code | Public messages | the website's snippet from the Links guide: a `<blockquote class="interlinedlist-embed" data-id=… cite=…>` plus `<script async src="https://interlinedlist.com/embed/widgets.js">` |
| Share… | | macOS share sheet (`NSSharingServicePicker`) with the link |
| Send to… (also `s` with a message focused, and the selection bar for several messages) | | Section 12 |
| Edit | Author | Section 6.6 |
| Delete | Author | Section 6.7 |
| Report… | Others' messages | `POST /v1/messages/{id}/report` — reasons Spam, Harassment, Misinformation, Inappropriate, Illegal, Other + optional details; re-reporting updates the earlier report |
| Mute / Block / Report @handle | Others | Section 10.4 |
| Retry cross-post | Author, failed network badge | `POST /v1/messages/{id}/syndication/{jobId}/retry` |
| Refresh external counts | Author | `POST /v1/messages/{id}/external-counts/refresh` (max every 10 min; button disabled with countdown) |
| Refresh link previews | Author | `POST /v1/messages/{id}/link-previews/refresh` |

### 6.6 Editing

- Edit sheet for text, content warning and visibility (`PATCH /v1/messages/{id}`).
- Visibility picker only offers narrower options than the current one (Public → Followers → Only me).
- If cross-posted, a checklist offers to also edit copies on networks that support editing (Mastodon, LinkedIn); Bluesky and X are shown as "can't be edited — delete and repost" with explanation.
- **Edited** badge opens the edit history (`GET /v1/messages/{id}/edits`) as a timeline of versions with diffs.
- Scheduled messages can be edited freely before they post.

### 6.7 Deleting

**Rule:** deleting a message on InterlinedList also deletes every cross-posted copy of it. There is no "keep the copies" option.

Confirmation sheet: "Delete removes the message now and purges it after 30 days. Replies stay under a deleted placeholder. The copies on <Mastodon, Bluesky, …> will be deleted too." The list of networks comes from the message's syndication jobs. `DELETE /v1/messages/{id}`.

Copies that fail to delete are listed under Messages ▸ Cross-post issues (`GET /v1/me/syndication/failed-deletes`) with **Retry** (`POST /v1/messages/{id}/syndication/{jobId}/retry`, which on a deleted message retries only the remote delete).

### 6.8 Threads

`GET /v1/messages/{id}/thread` → ancestors, the message, replies as a tree to depth 6; **Continue thread →** opens the deeper subtree in place. `GET /v1/messages/{id}/replies` pages direct replies oldest first. Collapsible branches; keyboard navigation (↑/↓ between messages, ←/→ collapse/expand).

### 6.9 Bookmarks, tags, search

- Bookmarks: `GET /v1/me/bookmarks`. Bookmark folders exist in the API but aren't a user feature, so they aren't offered.
- Tag page: `GET /v1/tags/{tag}/messages`, **Follow / Unfollow** (`PUT`/`DELETE /v1/me/tag-follows/{tag}`), followed tags list in sidebar, trending tags (`GET /v1/tags/trending?window=`).
- Search: `GET /v1/search?type=messages|people|tags|lists|documents`. Only `type=messages` pages and supports operators (`from:@handle`, `#tag`, `has:media`, `before:`/`after:`, `"phrase"`); the operator help popover appears only on the Messages tab, and other tabs show a single page of best matches.

### 6.10 People from messages

Every avatar, display name and @handle opens the person's profile (Section 10.1). Follow, mute, block and report are available from a message's More actions (…) menu as well as from the profile.

### 6.11 Cross-post status and engagement

- Per-message syndication panel (`GET /v1/messages/{id}/syndication`) with status per network and **Retry**.
- Messages ▸ Cross-post issues: recent failures (`GET /v1/me/syndication/failures?days=`) and failed deletes.
- Optional engagement summary in the Mine tab header (`GET /v1/me/engagement?window=day|week|month`).

---

## 7. Documents

### 7.1 Browser

Three-column layout: folder tree → document list → preview/inspector.

- Scopes: **My documents**, **Shared with me**, **Watching**, **Trash** (`GET /v1/documents?scope=…&folder_id=&q=`); full tree from `GET /v1/documents/tree`.
- **Search documents** by title and content (`q=`).
- Columns: title, folder, visibility, owner, my role, last edited, size, Blog badge if published.
- Drag documents between folders (Move…), drag Markdown files in from Finder (creates documents via import), drag a document out to Finder (exports `.md`).
- Quick Look preview of the rendered Markdown with spacebar.
- Free plan meter: "3 of 5 documents" (templates and shared documents excluded; blog posts included).

### 7.2 Creating

**New document** sheet: Title, Folder, Visibility (Private / Anyone with the link / Public), **Start from** (Blank document or a template from `GET /v1/documents/templates`), **Create**.

- Blank → `POST /v1/documents`
- Template → `POST /v1/documents/from-template`
- Limit pre-check (Section 3.5).

### 7.3 Editor

Native editor built on `NSTextView` + TextKit 2 that stores **Markdown as the source of truth** and shows formatting as you write (headings sized, emphasis styled, syntax characters dimmed, task-list checkboxes clickable, tables rendered as aligned grids, code blocks monospaced with optional syntax colouring, images rendered inline).

- **Toolbar:** headings, bold, italic, strikethrough, inline code, link, quote, bulleted list, numbered list, task list, code block, horizontal rule, table, insert image, undo, redo — all also in the Format menu with the shortcuts in 4.3.
- **Images:** paste, drag in, or **Insert image** → upload with `purpose: "document"` (Section 6.2 media flow) → inserts `![alt](url)` with an alt text prompt. Document images are stored as URLs in the Markdown.
- **Embeds:** documents can contain live embeds (the `ilEmbed` node: `{url, label}`, written in Markdown as `[label](url "il-embed")` on its own line) of messages, lists and documents. The editor renders each as a live card (fetched through the link router's object loaders), lets the person open, move or delete it, and inserts new ones by `/message`, `/list`, `/doc` or `/embed` at the start of a line, by dropping a message, row or list onto the document, or by pasting a link and choosing **Embed** (Enter), **Insert content** or **Keep link**.
- **Send to…:** **Send to…** on the toolbar, and a **Send to…** bubble over a text selection (**Send selection…**), open Section 12 with the document or selection as the source.
- **Autosave, no Save button.** Status beside the title: **Saving…**, **Saved**, **Not saved** (with a reason and Retry), **Not yet saved** (offline: changes are kept on this Mac and sent when the connection is back). Debounce 1 s of idle typing, flush on window close / app quit / sleep. With the Yjs editor, every unsent update is also written to an outbox in the app's container (per account and document) before it's posted, so edits survive quit and crash and are sent the next time the document opens; closing a window while offline with unsent changes asks first.
- **Size guard:** 2 MB of Markdown (the `PUT /content` limit); warn at 90 %.
- **Writing mode** toggle (hide toolbars, centred column), **Show Markdown source** toggle (plain-text view of the same buffer).
- Standard macOS text services: spelling and grammar, Writing Tools, dictation, Look Up, Services menu, Find & Replace.

**Save path — recommended: live co-editing (Yjs) from the first release (`decisions.md` D-22).** Two facts found after D-2 was decided make the Markdown path unsafe as the main way to edit: `PUT /content` can overwrite edits made live on the website (A-9), and documents now hold live embeds and other structures that only round-trip through Markdown if the conversion preserves them (A-18). The Collaborative documents guide and `/v1/doc-schema.json` document everything co-editing needs, so:

1. **Open:** `GET /v1/documents/{id}` (metadata, `my_role`, `schema_version`) and `GET /v1/documents/{id}/state` (one binary Yjs v1 update; its `ETag`/`X-Doc-Watermark` is the watermark) into a y-crdt (Yrs) `Y.Doc` whose root is the y-prosemirror `XmlFragment 'default'`, with the nodes and marks of `/v1/doc-schema.json` (including `ilEmbed`). Subscribe to `doc/{id}/*`.
2. **Edit:** a two-way binding between the TextKit 2 buffer and the Yjs tree (`DocumentModelBridge`, the riskiest component in the app; see Phase 0 spike S-1). Local changes are batched every 250 ms into binary v1 updates and sent with `POST /v1/documents/{id}/updates` (≤ 256 KB → `{watermark, prev_watermark}`); offline updates queue in the Outbox and merge on reconnect.
3. **Others' edits:** apply `doc.update {update, watermark, prev_watermark, actor}`; if `prev_watermark` is ahead of the local watermark, reload `/state` (Yjs merges it). Catch up with `/state` after every reconnect.
4. **Awareness:** publish `{user: {name, color}, cursor?: {anchor, head}}` (Yjs relative positions) to `doc/{id}/awareness` at most once a second; render remote cursors and selections in each collaborator's colour with name flags.
5. **Schema check:** if the server's `schema_version` differs from the one the app was built for, the document opens **read-only** with "This document uses newer formatting — update the app to edit it". It doesn't fall back to Markdown writes, which could drop what the app doesn't understand.

**Markdown writes** (`PUT /v1/documents/{id}/content` with the document `version` ETag in `If-Match`, required; `409 version_conflict` → merge sheet) are used only where nothing live can be lost: setting the first content of a brand-new document, and **Restore** flows that the server already versions. If D-22 is decided the other way (keep D-2), the Markdown path becomes the main save path with the live-edit guard: stop autosaving on any `doc.update` from another actor, re-read, and merge before the next `PUT`.


### 7.4 Comments

Inspector pane **Comments**: list threads (`GET /v1/documents/{id}/comments?include_resolved=`), **Show resolved** toggle. Select text then **Add Comment** (⌥⌘M) quotes the passage: the comment `anchor` is `{quote}`, a text snapshot of up to 500 characters that edits never reposition. **Reply**, **Edit my comment**, **Delete** (author or manager), **Resolve** / **Reopen** (`POST …/comments/{cid}/resolve {resolved}`). @mentions with suggestions. The editor highlights the first exact match of each open comment's quote (none if the text has since changed, in which case the comment shows its quote as stale); clicking a highlight focuses its thread.

### 7.5 Versions

Inspector pane **Versions**: automatic and named snapshots (`GET /v1/documents/{id}/versions`). **Version name** + **Save** creates a named version (`POST …/versions`). `doc.version_created` refreshes the list live. **View** opens a read-only window with a diff against current (`GET …/versions/{vid}`). **Restore this version** (`POST …/versions/{vid}/restore`) with confirmation explaining it is applied as a new change.

### 7.6 Folders

- **New folder** (names ≤ 80 chars, nested), **Rename**, **Move**, **Delete** (documents move to the parent) — `/v1/doc-folders`.
- Folder buttons on hover/context menu: add subfolder, rename, share (7.8), export (zip of Markdown, `POST /v1/doc-folders/{id}/export` → job → save panel), delete.

### 7.7 Templates

`_templates` folder shown as **Templates** in the sidebar. **Add the default templates** (`POST /v1/documents/templates/seed-defaults`, idempotent) seeds Recipe, Meeting Notes, Release Notes, Decision Record, Retrospective, etc. Templates are edited like any document.

### 7.8 Visibility and sharing (shared component, also used by Lists and folders)

Share sheet backed by `GET /v1/{documents|lists|doc-folders|list-folders}/{id}/access`:

- **Visibility:** Private / Anyone with the link / Public (public docs live at `/@handle/docs/…`). Manager+ only (`PATCH /v1/documents/{id}`).
- **People:** invite by handle (`POST …/grants`) or email (`POST …/invites`); change role (`PATCH …/grants/{grantId}`), revoke (`DELETE …/grants/{grantId}`), revoke invite. Roles: Viewer, Commenter, Editor, Manager (can share up to their own role — the picker hides higher roles).
- **Links:** create a viewer / commenter / editor link with expiry (Never, 1 day, 7 days, 30 days) and optional password (`POST …/links`). The token is shown **once**: copy button plus a warning. **Revoke** (`DELETE …/links/{linkId}`).
- **Watch / Stop watching** (`PUT`/`DELETE …/watch`).
- Leaving something shared with me: revoke own grant.
- Opening `interlinedlist.com/s/<token>`–style links in-app: `GET /v1/shared/{token}` (with `X-Share-Password` prompt) and **Add to my account** (`POST /v1/shared/{token}/claim`); email invites via `GET /v1/invites/{token}` + `POST …/accept`.

### 7.9 Moving, renaming, deleting, trash

- Rename and change slug (manager+): `PATCH /v1/documents/{id}`.
- **Move…** to a folder.
- **Delete** (owner; soft) → Trash. Trash view with **Restore** (`POST /v1/documents/{id}/restore`, counts as creating for Free limits) and an explanation of retention.

### 7.10 Export and print

- **Export** → Markdown or HTML (`GET /v1/documents/{id}/export?format=md|html`) via `NSSavePanel`.
- **Print / PDF** → native print of the rendered document (`NSPrintOperation`, which includes Save as PDF), plus server PDF export (`format=pdf` → `202 {export_id}`, followed with `export.ready` or `GET /v1/exports/{id}`) as an alternative. Folder exports offer Markdown zip, HTML or PDF through the API (the website offers only the zip).

### 7.11 Powered documents and article series (AI, Standard)

**Powered Document** in Documents writes a new document from a description (**Article**), one of your lists (**Derived From List**), one of your documents (**Derived From Article**) or a web page (**Research URL**): `POST /v1/ai/preview {feature: "generate_document"}` → review and edit the streamed draft → **Create document** (`POST /v1/ai/confirm`). Nothing is saved before then, and it counts toward the Free document limit. Article series are started from the composer (Section 6.2).

### 7.12 Publish to blog (document action)

Publishing is a **document** capability on the website, so it lives in the document window and the Blog tab stays read-only (decided, see `decisions.md` D-3). Owner only, verified email required.

**Publish** sheet: Address (slug, `^[a-z0-9][a-z0-9-]{0,119}$`, live preview of `/@handle/blog/<slug>`), Excerpt (≤ 500), Tags (≤ 10, comma-separated), Publish at (empty = now; date/time picker in user's time zone), Hero image + alt text (upload with `purpose: "blog_hero"`), **Post an announcement message**, **Cross-post the announcement to my connected accounts** → **Publish** / **Schedule** (`POST /v1/documents/{id}/publish`). **Cross-post the announcement to my connected accounts** sends `announce.syndication` in the same shape as a message's `syndication` (fixed by #574). `announce` is omitted entirely unless **Post an announcement message** is ticked.

On a published document the button reads **Blog post** and opens **Blog post settings** (same fields, **Update**) and **Unpublish** (`DELETE /v1/documents/{id}/publish`). Warning that publishing makes the document public.

### 7.13 Sync with the desktop file system (later, optional)

The API exposes delta sync built for desktop clients (`GET`/`POST /v1/documents/sync`). A later phase can mirror a chosen folder of documents as `.md` files in a user-selected directory (security-scoped bookmark), handling per-document conflicts exactly as the server returns them. Not required for v1.

---

## 8. Lists

### 8.1 Lists overview

- Filters: **My lists**, **Shared with me**, **Watching**, **Deleted**, **All** (`GET /v1/lists?scope=…&folder_id=&q=`).
- Presentations: **Cards**, **Data grid**, **Tree** (parent/child hierarchy), **Entity diagram** (lists and connections drawn as a graph from `GET /v1/lists/graph`, pan/zoom, click to open).
- Folder tree in the sidebar: create, rename/move, delete (`?contents=keep` moves lists up to the parent); names ≤ 80 chars and unique within parent.
- **Import CSV** button on the overview creates a new list from a `.csv`/`.tsv` (Section 8.10).
- Free plan meter ("1 of 1 lists").

### 8.2 Creating a list

**New list** sheet with three tabs:

1. **Build fields** — field builder (8.4).
2. **From a template** — gallery from `GET /v1/list-templates` (global + mine), "AI / Powered" badges, preview of fields and example rows.
3. **Describe it (AI)** — "What do you want to track?" + **Suggest fields** (or **Adapt "<template>"** if a template was picked first). `POST /v1/ai/preview` → `202 {generation_id, channel}`; `ai.delta {generation_id, seq, text}` events stream into the field builder in `seq` order until `ai.done` (or `ai.error`); fills Title/Description if empty. Previews are kept 24 h for confirm. Shows remaining daily AI actions (50/day; preview and confirm each count) and the monthly-budget pause state from `GET /v1/ai/status`. Standard badge and upgrade explainer on Free. Results stream over realtime; while realtime is down the app polls `GET /v1/ai/generations/{generation_id}` for the final result (no streaming).

Common fields: **Title**, **Description**, **Visibility** (Private / Anyone with the link / Public), **Folder**, **Parent list**. **Create list** → `POST /v1/lists` (fields, template, initial rows). For Describe it, the edited preview's fields and example rows go to `POST /v1/lists` too: confirming a `generate_list` preview creates nothing (A-35).

### 8.3 List window

```
┌ Toolbar: [View picker ▾] [+ Add row] [Filter] [Sort] [Group] [Hide fields] [Fields…] [Share] [Watch] [⋯ More list actions] ┐
│ Breadcrumbs: Parent list › This list                                                                                       │
│ ┌────────────────────────────── active view ───────────────────────────────┐ ┌ Inspector: Details | Comments | History ┐ │
│ │                                                                           │ │                                          │ │
│ └───────────────────────────────────────────────────────────────────────────┘ └──────────────────────────────────────────┘ │
│ Status bar: N rows · filtered M · live collaborators avatars · last synced                                                   │
└────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
```

`GET /v1/lists/{id}?expand=fields,views,owner,my_role` drives which controls are enabled per role (Viewer < Commenter < Editor < Manager < Owner).

**More list actions:** Settings… (title, description, folder, parent, visibility — `PATCH /v1/lists/{id}`; the API's `collaborative` flag has no effect yet and isn't shown), Add child list, Connect lists…, Duplicate… (`POST …/duplicate`), Save as template… (`POST …/save-as-template`, fields + up to 10 sample rows), Send to…, Export…, Transfer ownership… (`POST …/transfer`; previous owner keeps Manager), Delete list… (owner; soft, 30 days).

### 8.4 Fields window (manager+)

Sheet listing fields with drag-to-reorder (`PUT /v1/lists/{id}/fields:order`), **Add field** (`POST …/fields`, `If-Match` schema version), edit (`PATCH …/fields/{key}`), **Archive** (`DELETE …/fields/{key}`), archived section at the bottom with **Restore** (data kept 30 days).

Per-field editor:

| Property | Control |
|---|---|
| Label | Text (≤ 120) |
| Key | Auto-derived from label on creation (`^[a-z][a-z0-9_]{0,62}$`), editable only before first save, then read-only with explanation |
| Type | Picker: Text, Long text, Markdown, Number, Currency (+ 3-letter code), Checkbox, Date, Date & time, Email, URL, Phone, Single select, Multi select, Priority, Rating, Duration, Location, Person, Link to row (+ target list), Image, File |
| Options | For select / multiselect / priority: value, label, colour; reorderable; Priority defaults Low/Medium/High/Urgent |
| Required, Hidden | Toggles |
| Placeholder, Help text | Text |
| Default | Fixed value, or dynamic `now` / `today` / `current_user` |
| Validation | min/max, integer, min_length/max_length, pattern (regex validated locally), multiple + max_selections, list_id |
| Show this field when… | Visual rule builder for `{all|any: [...]}` groups with nesting; operators eq, neq, in, nin, gt, gte, lt, lte, contains, not_contains, empty, not_empty; field references limited to the same list |

**Type change safety:** changing a type first calls `PATCH …/fields/{key}?dry_run=true` (**Check rows**) and shows how many and which rows won't fit before the user confirms. Stored data is not rewritten. Schema limit 200 fields; unique keys enforced in UI. A **View JSON schema** disclosure shows the raw schema for power users (read-only).

### 8.5 Rows

| Capability | Implementation | API |
|---|---|---|
| Load | Server-side filter/sort per view, paged; virtualised `NSTableView`, handles 50,000 rows. `filter` is the same `RuleGroup` JSON as field visibility and view filters (≤ 8 levels deep); `sort` is a single key `<field>:asc|desc` (or `position`, `created_at`, `updated_at`). | `GET /v1/lists/{id}/rows?view_id=&filter=&sort=` |
| Inline edit | Click/Return to edit a cell, Tab/arrow keys move, Esc cancels; type-specific editors (date picker, select popover, rating stars, person picker, row picker, image/file upload, location map pin). Value shapes: location `{lat, lng, label?}`, person `u_…` (array when `validation.multiple`), link-to-row `r_…`, image/file `md_…`. | `PATCH …/rows/{rowId}` `{changes, expect}` + `If-Match` (row ETag) |
| Add row | ⌘↩ or **Add row** opens a form honouring required, hidden, defaults, help text and visibility rules; **Add another** checkbox. A row added below the selection is created, then moved with `PUT …/position`, because `after_id` on create is ignored. | `POST …/rows`, `PUT …/rows/{rowId}/position` |
| Move row | ⌥↑/⌥↓ or drag (fractional index) | `PUT …/rows/{rowId}/position {after_id|before_id}` |
| Paste | Paste TSV from Numbers/Excel/Sheets: fills selected cells, extra lines become new rows (≤ 500 per batch, all-or-nothing validation), single Undo restores | `POST …/rows:batch` (Idempotency-Key) |
| Delete | Single or multi-select delete (≤ 500, all-or-nothing), undo via restore | `DELETE …/rows/{rowId}`, `POST …/rows:batch-delete`, `POST …/rows/{rowId}/restore` |
| Details | Inspector: all fields as a form | `GET …/rows/{rowId}` |
| Comments | Thread with @mentions; edit/delete own; manager can delete any | `GET/POST/PATCH/DELETE …/rows/{rowId}/comments` |
| History | Versions with who/when/what changed; **Restore** a version | `GET …/history`, `POST …/history/{version}/restore` |
| Conflicts | A stale `If-Match` still succeeds when every changed key is unchanged on the server or matches `expect`. Otherwise `409 version_conflict` returns `details.conflicts[]` (`{key, base, mine, theirs}`) and `details.current`: the **Resolve edit conflict** sheet shows each field with Keep mine / Take theirs / Merge (text fields show a merged editor). | |
| Live updates | `row.created/updated/deleted/moved` on `list/{id}` → re-fetch rows whose `version` is newer than the local copy (bulk writes send `{row_ids, count}`); `schema.changed` / `view.changed` re-fetch fields or views; `list.synced` / `list.sync_failed` for GitHub lists. **Presence:** the app publishes `presence {row_id, field}` to `list/{id}/presence` (heartbeat 20 s) and shows other people's avatars on the cells they're editing. | realtime |
| Contributors | Status bar popover | `GET …/contributors` |
| Send to… | Select rows and choose **Send to…**, use a row's send button, press `s` with a row focused, or drag rows by their grip onto a document or another list (Section 12). Pasting a spreadsheet table with a header row goes through the same field mapping. | `POST /v1/materialize*` |

Validation (required, types, regex, min/max, conditional visibility) runs locally before submission using the schema, and server errors are mapped back to the offending cell.

### 8.6 Views

Kinds: **Table**, **Kanban** (group by a select/priority/person field; drag cards between columns updates the field), **Calendar** (by a date/datetime field; month/week; drag to reschedule), **Gallery** (cards with an image field as cover), **Tree** (hierarchy via a link-to-row field).

Each view stores filters (same rule-group builder as visibility rules), a sort (one field and direction, as the API sorts by a single key), hidden fields and grouping, using the published `View`/`ViewConfig` models with every config key treated as optional.

- Personal by default; **Share with everyone** (manager+).
- **Fork to personal view** (`POST …/views/{viewId}/fork`).
- **Make my default** / **Make default for everyone** (`PUT …/views/prefs`, view update). `views/prefs` can't clear a value yet, so there's no "no default" option; choosing another view replaces it.
- Create / rename / delete (`POST`/`PATCH`/`DELETE …/views`).

### 8.7 Organizing

- Folders (8.1).
- Child lists: parent picker in Settings…; **Add child list**; breadcrumbs.
- Connections: **Connect lists** draws a labelled link (`POST /v1/list-connections`), remove (`DELETE`), shown in the Entity diagram. Link-to-row fields also appear as edges.

### 8.8 Sharing, publishing, watching

Shared share sheet (7.8) with list roles (Viewer, Commenter, Editor — adds/edits rows and keeps personal views, Manager — fields and shared views, shares up to own role). Folder sharing applies to lists within. Public lists: link to `/@handle/lists/…` and its RSS feed (copy buttons). **Watch** / **Stop watching**.

### 8.9 GitHub-backed lists

Created from New list when a GitHub account is connected (connected on the website; if none is, New list shows **Connect GitHub on the website…**): pick org/repo (`GET /v1/integrations/github/orgs`, `/repos`), fixed field set. **Refresh from GitHub** (`POST /v1/lists/{id}/sync`). Deleting a row closes the issue; restoring reopens it (warn in the confirmation). Label and assignee pickers use `/labels` and `/assignees`.

### 8.10 Import and export

- **Import CSV/TSV into this list:** upload the file (`purpose: "import"`; plain-file uploads never get `media.ready`, so poll `GET /v1/media/{id}`) → column-to-field mapping sheet (auto-match by label) → validation preview of all rows → all-or-nothing `POST /v1/lists/{id}/import` with the mapping → follow the job (`import.done` or `GET /v1/imports/{id}`, `queued|running|done|failed`). Only lists the person owns can be imported into (the API refuses others).
- **Import CSV as new list:** same mapping sheet; the app creates the list with the mapped fields (`POST /v1/lists`) and then imports with `POST /v1/lists/{id}/import`. It doesn't use the generic `POST /v1/imports` for CSV, because that drops `options.mapping`.
- **Export:** CSV, JSON (includes schema) or Markdown (`GET /v1/lists/{id}/export?format=`; large lists answer `202 {export_id}`, followed with `export.ready` or `GET /v1/exports/{id}`, then download).

### 8.11 Delete and restore

Delete list (owner) → Deleted filter → **Restore** (`POST /v1/lists/{id}/restore`, counts toward Free limit, checked first).

---

## 9. Direct messages

Private conversations, one-to-one or groups of up to 32 people. They never appear in a timeline. Requires a verified email to send.

### 9.1 Conversation list (`GET /v1/dm/conversations?folder=inbox|trash`)

- Sidebar ▸ Direct messages ▸ **Inbox** and **Trash**. Unread badge in the sidebar and on the Dock icon (`GET /v1/dm/unread-count`).
- Rows: participants' avatars (stacked for groups), group name or participant names, last message preview, time, unread dot, muted glyph.
- Search conversations by participant or group name (client-side over loaded conversations).

### 9.2 Starting a conversation

**New message** (⌃⌘N, or **Message** on a profile):

1. Search people (`GET /v1/dm/recipients?q=`). Only people you can message appear, based on their *Who can message you* setting and blocks.
2. Pick one person → **Start conversation**, or several → **Start group** with an optional group name (`POST /v1/dm/conversations`).
3. Starting a one-to-one conversation with someone you already talk to opens the existing conversation (the server de-duplicates).

From a profile, the **Message** button is enabled only when `GET /v1/dm/eligibility/{userId}` allows it; otherwise its tooltip explains why.

### 9.3 Conversation window

| Element | Behaviour | API |
|---|---|---|
| Messages | Newest at the bottom; scroll up to load older (`?cursor=`, only cursors the server returned); new arrivals from `dm.message.created/updated/deleted` on `dm/{id}`, fetched with `?after=`. Grouped by sender and day. Attachment URLs are signed once and expire after an hour, so older images that fail to load show a placeholder with **Reload conversation** (A-15). | `GET /v1/dm/conversations/{id}/messages` |
| Composer | Markdown, ≤ 10,000 chars with counter; ↩ sends, ⇧↩ adds a line. Up to 8 images by button, paste or drag (uploads with `purpose: "dm"`). | `POST …/messages` (Idempotency-Key) |
| Reply | **Reply** on a message quotes it above the composer. | `reply_to_id` |
| Reactions | Emoji picker (and the macOS Character Viewer) on hover or right-click; click a reaction to toggle yours. Live via `dm.reaction` (`added` true or false). | `PUT` / `DELETE /v1/dm/messages/{id}/reactions/{emoji}` |
| Typing | "@x is typing…" under the last message for 6 s after each `dm.typing` event. While the person types, the app publishes `dm.typing` to `dm/{id}/typing` at most once every 3 s. | realtime `dm/{id}/typing` |
| Seen | **Seen** under your latest message once everyone else has read it, updated live by `dm.read` and on catch-up from `GET /v1/dm/conversations/{id}`. | realtime `dm.read`, conversation read state |
| Read state | Opening or scrolling marks read up to the newest visible message. | `POST /v1/dm/conversations/{id}/read` |
| Edit | **Edit message** on your own messages for 15 minutes after sending; menu item disappears after that with a countdown tooltip. | `PATCH /v1/dm/messages/{id}` |
| Delete for me | Moves the message to your Trash; others keep their copy. | `DELETE /v1/dm/messages/{id}` |
| Trash | **Trash** tab lists your deleted messages (kept 30 days) with **Restore message**. | `GET /v1/dm/messages/deleted`, `POST /v1/dm/messages/{id}/restore` |

> **Delete for everyone:** the core team confirms `DELETE /v1/dm/messages/{id}?for=everyone` (sender only, within 15 minutes) is a supported API feature. The help pages don't describe it, so whether the Mac app offers it is `decisions.md` D-23. If offered, it sits next to **Edit message** with the same 15-minute countdown.

### 9.4 Conversation options

Menu at the top of the conversation (and the Conversation menu):

- **Rename** (groups) — `PATCH /v1/dm/conversations/{id}` title.
- **Mute** / **Unmute** — same endpoint.
- **Report…** — reasons Spam, Harassment or bullying, Hateful conduct, Illegal content, Something else, plus optional details; the sheet explains that reporting lets moderators read the conversation and that staff access is audited (`POST /v1/dm/conversations/{id}/report`).
- **Leave conversation** — confirmation, then `POST /v1/dm/conversations/{id}/leave` (moves it to Trash).
- Participant list with links to profiles.

### 9.5 Notifications

New direct messages update the unread badges (`dm.unread_count`) and show a macOS banner (a local banner while the app runs; remote push from Phase 8). DM banners use a notification category with an inline **Reply** action (`UNTextInputNotificationAction`) that sends through the same API. Muted conversations don't notify.

---

## 10. People

### 10.1 Profiles (`GET /v1/users/{idOrHandle}`)

Profile window (or sheet from a message): header image, avatar, display name, @handle, pronouns, location, bio (Markdown), up to 4 links, pinned items, counts of posts, followers and following, **Follows you** badge. Private accounts are redacted for non-followers.

Tabs:

| Tab | API |
|---|---|
| Posts / Replies / Media / Dug | `GET /v1/users/{id}/messages?kind=posts|replies|media|dug` |
| Followers / Following / Mutuals | `GET /v1/users/{id}/followers`, `/following`, `/mutuals` (honour privacy) |
| Lists | `GET /v1/users/{id}/lists` |
| Documents | `GET /v1/users/{id}/documents` |
| Blog | `GET /v1/users/{id}/blog` (opens in the read-only reader, Section 14) |

On your own profile, **Edit profile** opens Settings → Profile.

### 10.2 Following

- **Follow** → **Following** for public accounts; **Request to follow** → **Requested** for private ones (`POST /v1/users/{id}/follow` returns `accepted` or `pending`).
- Clicking again unfollows or withdraws the request (`DELETE /v1/users/{id}/follow`).
- **Follow requests** (sidebar, with badge from `GET /v1/me/follow-requests/count`): **Incoming** with **Approve** / **Reject** (`POST /v1/me/follow-requests/{usr}/approve|reject`) and **Outgoing** with **Withdraw** (`GET /v1/me/follow-requests?direction=`).
- **Remove follower** on your own followers list (`DELETE /v1/me/followers/{id}`).
- Following hashtags is in Messages (Section 6.9).

### 10.3 Finding people

- **Explore**: new people, trending tags and featured content (`GET /v1/explore`, `GET /v1/tags/trending`).
- **Who to follow**: suggested accounts with inline Follow buttons (`GET /v1/users/suggestions`).
- **Search ▸ People** tab matches handles and display names (`GET /v1/search?type=people`).

### 10.4 Mute, block, report

From a profile's More actions (…) menu, or a message's:

- **Mute** with an optional duration (`PUT /v1/me/mutes/{id}`), **Unmute** (`DELETE`). Explains that it's one-way and silent.
- **Block** (`PUT /v1/me/blocks/{id}`) with a confirmation explaining that it works both ways, removes follows in both directions, and that unblocking doesn't restore them. **Unblock** (`DELETE`).
- **Report @handle…** (`POST /v1/users/{id}/report`) with reason and details; reporting again updates the earlier report. The sheet notes that reporting doesn't block or mute.

Management lists for blocks, mutes and muted words live in Settings → Privacy & Safety (Section 13.6).

### 10.5 Organizations (subject to `decisions.md` D-24)

SubstratalApps Organizations (switched on 2026-12-07): a group of people sharing a feed, lists and documents. They work on Free and Standard; what a member posts still belongs to them and counts toward their own limits. `GET /v1/me/capabilities` returns `orgs: [{id, name, role}]`, and every org control appears only when it isn't empty; `orgs.changed` on the user channel refreshes it.

| Capability | API |
|---|---|
| **Organizations** in the account menu and sidebar: my organizations and pending invitations (**Accept** / **Decline**) | `GET /v1/orgs`, `POST /v1/orgs/{orgId}/members/me/accept` |
| **New organization** (name) → you become admin. Not available to people who signed in through the SubstratalApps sign-in page: show **Manage organizations in SubstratalApps** instead | `POST /v1/orgs` |
| Organization window with **Feed** (org posts, newest first, with a composer that posts to the org), **Lists**, **Documents**, **Members** and, for admins, **Settings** (rename, description) | `GET /v1/orgs/{orgId}`, `/feed`, `/lists`, `/documents`, `PATCH /v1/orgs/{orgId}` |
| Members: list with roles; admins **Invite someone** (email + Member/Admin), change roles, remove; anyone **Leave organization** (warned first if the org pays for their Standard). The last admin can't leave or step down (`last_org_admin`) | `GET`/`POST /v1/orgs/{orgId}/members`, `PATCH`/`DELETE …/members/{usr}` |
| Home ▸ **Org** tab: the feeds of your organizations, with an organization picker. Org posts also appear in Following (`timeline.new` carries `org_id`) | `GET /v1/orgs/{orgId}/feed` |
| Org visibility on messages, drafts, scheduled messages, lists and documents (**Organization: {name}**), and **All members of {name}** as a principal in the share sheet (7.8), up to your own role | `visibility: "org"` + `org_id`; grants with `principal_type: "org"` |
| Subscription coverage on the Settings tab (read-only; billing is in SubstratalApps) | `GET /v1/orgs/{orgId}/subscription` |
| LinkedIn pages: assigned pages appear in the composer's cross-post choices. **Connecting the org's LinkedIn, syncing pages and assigning them are website-only** (decision D-6) | `GET /v1/integrations/linkedin/targets` |

Errors to handle: `org_not_found`, `not_org_member`, `org_id_required`, `org_message_not_shareable`, `org_suspended`, `last_org_admin`, `already_member`. Notification categories `org.membership` and `org.message` (grouped) route to the organization window.

---

## 11. Notifications

### 11.1 Inbox (`GET /v1/notifications?state=&category=`)

- Sidebar ▸ **Notifications**, toolbar bell popover (latest 20) and Dock badge, all fed by `GET /v1/notifications/unread-count`.
- Filters: **All**, **Unread**, **Mentions**, **Follows**, **Messages & threads**, **Lists & documents**, **Account**; or by single category.
- Grouped rows for digs and pushes ("@a, @b and 3 others dug your message").
- Each row shows the actor, the action, the hydrated IL object (message excerpt, list row, document title) and time. Clicking marks it read and opens its `route` through the link router (Section 4.4): message → thread, row comment → list window with the row selected, document comment → document with the comment focused, follow request → Follow requests, share → the shared item, account standing → Settings → Account, report status → a read-only report summary.
- Actions: **Mark as read / unread**, **Archive** (`PATCH /v1/notifications/{id}`), **Mark all as read** (`POST /v1/notifications/mark-read {before}`), multi-select mark read (`{ids[]}`).

### 11.2 macOS notifications

- **Live updates:** `notification.created` (show a banner, refresh the list) and `notification.unread_count` (badge) on the user channel.
- Banners carry the notification's `route` and open it through the link router. DM banners support inline reply.
- **Remote push (Phase 8):** register with `POST /v1/me/devices {platform: "macos", provider: "apns", token, environment, app_id}` and read `user_id`, `notification_id`, `object_type`, `object_id` and `route` from the payload, so a Mac signed in to several accounts routes it to the right one. The registration body, the payload keys and APNs delivery are still being finished by the core team (#543, #548; Section 17.6 A-2). Until then, and in every development and beta build, the app notifies from the realtime connection while it runs.

---

## 12. Send to…

**Send to…** (formerly Create from…) moves what the person already has to where they need it, with an editable preview first. It's one sheet with one engine (`POST /v1/materialize/preview` → edit → `POST /v1/materialize`), so it's built once and opened from everywhere.

**Sources and entry points**

| Source | Where |
|---|---|
| One or more messages, a thread, a tag's recent messages | Message ▸ More actions ▸ **Send to…**; the selection bar after selecting several messages (⌘-click, ⇧-click); `s` with a message focused; tag page |
| Lists | List header **Send to…**; select lists in the overview |
| Rows | Select rows ▸ **Send to…**; a row's send button; the row inspector; `s` with a row focused |
| A document or a selection | Document toolbar **Send to…**; the **Send to…** bubble over a selection, or **Send selection…** |

**Choosing the target**

- **Recent:** lists and documents the person last edited and can edit. **Search** finds others; pasting a list or document link selects it.
- **New:** a list, a document, a message draft, or a list and a document at once.
- **Insert as:** **Copy** (content) or **Live embed** (`options.insert_as: "embed"`: embeds in a document, a card link in a message; rows always carry a link).
- **Position** (adding to a document): at the end, after one of its headings (`into.headings`), or at the cursor when started from that document's editor. Appending goes through the co-editing path, so open editors merge it, and the server saves a "Before Send to" version first.
- **Field mapping** (adding to a list): source fields → target fields, defaulting by key, label, synonym and type; the preview follows changes.
- **Options** by target: layout (table / sections / bullets) for a list → document, group by (none / day / author / tag) for messages → document, **As a thread** for a message (one box per part).
- **Tags** carried from the source: on for new items, off when adding to an existing one (≤ 10).

**Preview** — edit the title, fields (rename, retype, show/hide, remove, **Add column**), rows (first 50 editable, the rest included as is), the Markdown, or the message draft. Values that don't fit their type block **Send** and are highlighted (`422 validation_failed` with `rows.<i>.<key>` is mapped to cells).

**Enhance with AI** (Standard): a ✨ switch that rewrites the same preview (typed fields from messages, rows fitted to a list, an organised article or digest, an announcement or thread) through `POST /v1/ai/preview {feature: "convert"}`; the result is committed by passing `ai_generation_id` to `POST /v1/materialize`. Turning it off restores the original preview. Free shows the Standard badge.

**After sending** — a toast says where it went with **Open** and **Undo**; Undo calls `DELETE /v1/materialize/{op_id}` within 10 minutes. A new message is a draft (one per part for a thread). New lists and documents count toward Free limits (pre-checked); adding to existing items creates nothing and works at the limit. Appending to a document depends on the server's `doc_append` switch: if it answers `422 not_available`, the Position step explains that adding to documents isn't available yet.

**Other ways in** — drag a message (by its handle), rows (by their grip) or selected document text onto a list or document in the sidebar to open Send to… with that target, into a document to embed, onto a list to add rows, or into the composer to attach a link. Everything that can be dropped can also be done with the sheet.

---


## 13. Settings (separate window, ⌘,)

Sidebar-style settings window with the same nine sections as the website, in the same order. All changes save immediately (no Apply button) except where a form needs confirmation; failures roll the control back and show an inline error.

### 13.1 Profile (`PATCH /v1/me/profile`, `PUT /v1/me/handle`)

- Display name: belongs to the SubstratalApps account; shown with **Edit in your SubstratalApps account**, which opens it in the browser (every SubstratalApps app shows the change).
- Avatar (stored in SubstratalApps; PNG, JPEG or WebP, ≤ 2 MB and ≤ 2048 × 2048, checked before upload). People who signed in with **Continue with SubstratalApps** on the web are sent to their SubstratalApps account instead. **Change avatar** from file, drag-drop, camera (Continuity Camera), or URL (`POST /v1/me/avatar/uploads` → upload → `…/complete`, `POST /v1/me/avatar/from-url`), **Remove** (`DELETE /v1/me/avatar`). Crop sheet.
- Header image: **Upload header** (`POST /v1/me/header/uploads`) and **Remove header**.
- Bio: Markdown, ≤ 500 chars, live preview and counter.
- Links: up to 4 (label + URL).
- Pronouns, Location.
- Pinned items: up to 3 messages, lists or documents (picker searching own content).
- Handle: availability check; shows "You can change it again on <date>" from `handle_change_available_at` on `GET /v1/me` (null when a change is allowed now); explains the 90-day redirect.
- **View my profile on the web** link.

### 13.2 Account

- **Email:** current + pending (`GET /v1/me/email`), verified badge, **Change email** (`POST /v1/me/email`), **Resend verification email**.
- **Password:** current + new (12–128), confirm (`POST /v1/me/password`).
- **Two-factor authentication:** status from `mfa_enabled` on `GET /v1/me`. **Set up authenticator app** (`POST /v1/me/mfa/totp`; step-up applies only when adding a second method) → QR code (and copyable secret) → enter code → **Confirm** (`…/confirm`) → **10 recovery codes** shown once with Copy, Save as text file and Print, and an "I have saved these" checkbox before closing. **Turn off** with code or recovery code (`…/disable`).
- **Sessions:** `GET /v1/me/sessions` returns SubstratalApps sessions (`data`) and InterlinedList device sign-ins (`il_devices`: `client_kind`, `device_label`, `created_at`, `expires_at`), listed with this Mac marked; **Sign out** per session, **Sign out all others** (`POST /v1/me/sessions/revoke-all`).
- **Accounts on this device:** up to 5, **Switch**, **Add account**, **Remove from this Mac**.
- Account endpoints (password, two-factor, email, sessions, subscription, deletion, devices) refuse personal access tokens and answer `401 platform_session_required` when this device's SubstratalApps session has ended; the section then shows **Sign in again to change account settings** while the rest of the app keeps working.
- **Push devices:** list/remove (`/v1/me/devices`), refreshed on `devices.changed`; this Mac registers itself when push is enabled (Phase 8, 13.5).
- **Account standing** display.
- **Delete account** (danger zone): explanation (profile removed now, permanently deleted after 7 days, content purged within 30 days, does not cancel Standard) and a link to Data export first → type handle to confirm → two-factor step-up (an account without two-factor is asked to set it up first) → `POST /v1/me/deletion`; while pending, **Cancel deletion** (`DELETE /v1/me/deletion`). The core team listed in-app deletion as broken on 2026-12-05 (A-8); Phase 0 contract tests check it, and if it still fails these buttons open the website's account page instead.

### 13.3 Subscription (`GET /v1/me/plan`, `GET /v1/me/subscription`)

- Current plan (Free / Standard), source (self or organization).
- Usage meters for each Free limit (lists owned, documents owned, scheduled messages) and AI allowance on Standard.
- Free: **Upgrade** opens `upgrade_url` from `GET /v1/me/plan` in the default browser (native apps don't take payment). When the app becomes active again it re-reads `GET /v1/me/plan`; plan changes apply to the device token on its next request.
- Standard: renewal or end date, **Manage billing** → `POST /v1/me/subscription/portal` → open in browser.
- `capabilities.changed` and `access.lapsed` events refresh the plan and capabilities live.

### 13.4 Preferences (`GET`/`PATCH /v1/me/settings`)

`GET /v1/me/settings` returns `{resolved, overrides, global, projected}`; every per-app key is typed (`AppSettings`, with its default) and theme, language and time zone are `GlobalSettings`. The app reads `resolved` and writes changed keys with `PATCH`.

| Setting | Control |
|---|---|
| Appearance | **Mode** (light / dark / system) is a SubstratalApps account setting (`global`), shown with **Edit in your SubstratalApps account** as on the web; the app follows it, or macOS when it's System. The website's colour themes and **feed density** are InterlinedList preferences: see D-26 for how the Mac app treats them. |
| Time zone | Shown with **Edit in your SubstratalApps account**, like the website (a `global` setting shared across SubstratalApps apps). The app uses it for all scheduling. |
| Language | Shown with **Edit in your SubstratalApps account** (a `global` setting). 1.0 ships English; strings are catalogued for later. |
| Default message visibility | Public / Followers / Only me |
| Messages per page | Stepper/picker |
| Max message length | 100–5,000, default 666 (`message_soft_limit`) |
| Default timeline | Following / Everything / Mine / Followers |
| Remember the last tab I open | Toggle |
| Show replies in timeline | Toggle |
| Default cross-posting targets | Checkboxes of the accounts already connected on the website; they start checked only when a message is public. LinkedIn page targets are chosen on the website. |
| Show link previews | Toggle |
| Autoplay videos and GIFs | Toggle (also forced off when macOS Reduce Motion is on, with note) |
| Reduced motion | Toggle |

### 13.5 Notifications (`GET`/`PUT /v1/me/notification-preferences`)

- Grid: every category from the `NotificationCategory` enumeration (labels and defaults come from the API, so new categories appear automatically) × channels **In-app**, **Push**, **Email** (Immediately / Daily digest / Off). `PUT` replaces the whole matrix and omitted categories reset to defaults, so the app always sends every category. **Restore defaults** button.
- **Push notifications on this Mac** (Phase 8; shown disabled with an explanation in beta builds): toggle → request `UNUserNotificationCenter` authorisation → register APNs token (`POST /v1/me/devices`). Unregister on toggle off or sign-out.
- **Pause push notifications** for 1 h / 8 h / 24 h / until tomorrow (settings key `push_paused_until`).
- **Quiet hours** start/end (settings key `notification_quiet_hours`).
- **Daily digest time** (settings key `digest_hour`).

> Remote push needs the Push Notifications entitlement with a Developer ID provisioning profile (Section 15.3), so it arrives in Phase 8 with signing, and the core team's APNs work (#543, #548; A-2). During development and beta the app notifies from the realtime connection while it runs. The inbox itself is Section 11.

### 13.6 Privacy & Safety (`PATCH /v1/me/settings` + safety endpoints)

- **Private account** toggle (`is_private`) with explanation (existing followers stay; per-message visibility is unchanged).
- **Who can message you:** People who follow each other / Anyone I follow / Anyone (`dm_policy`).
- **Who can mention you:** Anyone / People I follow / Nobody (`mention_policy`).
- **Suggest my account to others and show me in people search** (`discoverable`).
- **Ask search engines not to index my profile** (`noindex`).
- **Blocked accounts** list with **Unblock** (`GET /v1/me/blocks`, `DELETE …/{id}`) — note that unblocking doesn't restore follows.
- **Muted accounts** list with **Unmute** and remaining duration (`GET /v1/me/mutes`).
- **Muted words and hashtags:** add word/phrase/#tag, duration (24 hours / 7 days / 30 days / Forever), **Whole word**; list with remove (`/v1/me/muted-words`).
- **Follow requests** (when private): incoming/outgoing lists with Approve/Reject; **Remove follower**.

### 13.7 Integrations (`GET /v1/integrations`)

**Decision:** cross-posting and integration accounts (Mastodon, Bluesky, LinkedIn, X and GitHub) are connected and managed **only on the website**, so there is one consistent place to manage them. The Mac app doesn't connect, reconnect, verify, relabel, set defaults on or disconnect accounts, and it doesn't use the `/v1/integrations/{provider}/link*` endpoints.

What this section shows:

- A read-only list of connected accounts (`GET /v1/integrations`): provider, account name, label, health status and whether it's a default.
- A health badge per account from its `health` (`ok`, `expiring_soon`, `needs_reconnect`, `revoked`), with a warning for anything but `ok`, matching the "Connected account needs attention" notification. (The API now supports linking GitHub, LinkedIn and Mastodon from a native app, and Bluesky/X linking is tracked as #539, but by decision D-6 all account management stays on the website.)
- **Manage connected accounts on the website…**, which opens `https://interlinedlist.com` Settings → Integrations in the default browser. When the app becomes active again it refreshes the list.
- A note that these accounts are used only for cross-posting and GitHub-backed lists, never for signing in.

The app still **uses** connected accounts: the composer's Cross-post to options (6.2), cross-post status and Retry (6.11), default cross-posting targets in Preferences (13.4), and choosing a repository for a GitHub-backed list (8.9).

### 13.8 Developer

- **API tokens** (`/v1/me/tokens`): list (name, scopes, last used, expires), **Create token** (two-factor step-up; accounts without two-factor are asked to set it up first) with name, scope checkboxes, expiry 30/90/365 days, and a **For a sync app or CLI** preset (`documents:read`, `documents:write`, name suggestion "Document sync on <Mac name>"). New token shown **once** (`ilp_…`) with Copy and a warning. **Revoke**. Limit 20.
- **Webhooks** (`/v1/me/webhooks`, up to 5): add (two-factor step-up; URL, events — e.g. `message.*`, `list.row.*`), signing secret shown once, edit, pause/resume, delete, **Send test**, **Rotate secret**, **Delivery history** (30 days) with request/response detail and **Redeliver**.
- **Usage** (`GET /v1/me/usage?since=&until=&group_by=token|route`): charts of API calls by token and by route, AI and storage usage (Swift Charts).
- Link to the API reference.

### 13.9 Data

- **Export** (`POST /v1/exports`, Idempotency-Key): What to include (Messages, Lists (schema), List rows, Documents, Follows, Bookmarks, Blog posts) — with per-kind counts from `GET /v1/exports/counts`; Format (CSV / JSON / Markdown — Markdown disables Follows and Bookmarks with explanation); Scope (Mine / Shared with me / Everything); **Also include my SubstratalApps account data**; **Start export**. Recent exports list (`GET /v1/exports`) with status, kept 7 days; **Get link** (each `GET /v1/exports/{id}` mints a fresh 24-hour URL; status `queued|running|ready|failed`, or `export.ready` live) → download with `URLSession` to a save-panel location, progress in the window and in the Dock tile. Local notification when ready.
- **Import** (upload with `purpose: "import"`, then poll `GET /v1/media/{id}` because import uploads never get `media.ready`): zip of Markdown → documents, Mastodon archive (`.zip`, `.tar.gz`, `.tgz`) → messages (private by default) and Bluesky repository (`.car`) → messages via `POST /v1/imports`; **CSV/TSV → new list** uses the list import flow in 8.10, because `POST /v1/imports` drops the column mapping. Jobs report `queued|running|done|failed` via `import.done` or `GET /v1/imports/{id}`, with a "created what fits / skipped N" summary for Free limits.

---

## 14. Blog (read-only)

Purpose: reading, not writing. No create, edit or delete in this tab.

| Screen | API |
|---|---|
| **InterlinedList blog** index (title, hero, excerpt, date, tags, author) | `GET /v1/blog` |
| Official post reader | `GET /v1/blog/{slug}` |
| **My blog** index (my published and scheduled posts, read-only; "Edit in Documents" opens the source document) | `GET /v1/users/{me}/blog` |
| Any member's blog (from a profile or a link) | `GET /v1/users/{id}/blog`, `GET /v1/users/{handle}/blog/{slug}` |
| Tag pages | Official blog filtered by tag; member blogs by `GET /v1/users/{id}/blog?tag=` |

Reader view: comfortable measure, rendered Markdown with images, hero image + alt text, author byline linking to profile, published date, tags, **Open on the web**, **Copy link**, **Share…**, **Copy RSS / Atom feed URL** (`/@handle/blog/rss.xml`, `?format=atom`). Text size controls (⌘+ / ⌘−). Respects light/dark.

Subscribing to a blog by email (`POST /v1/blog/subscribe`) is offered as one **Subscribe by email…** button (double opt-in by email). It doesn't create or edit blog content, so it fits the read-only brief; `decisions.md` D-11 tracks whether to keep it.

---

## 15. Security, privacy and entitlements

### 15.1 App Sandbox (required for the Mac App Store; used for both channels)

| Entitlement | Why |
|---|---|
| `com.apple.security.app-sandbox` | Defence in depth; also keeps all app data in one container. |
| `com.apple.security.network.client` | REST API, WebSocket, S3/CloudFront media. |
| `com.apple.security.files.user-selected.read-write` | Import, export, attachments, save panels. |
| `com.apple.security.files.downloads.read-write` | Saving export archives to Downloads by default. |
| `com.apple.security.files.bookmarks.app-scope` | Later: document folder sync (7.13). |
| `com.apple.security.device.camera` | Optional: Continuity Camera avatar capture. |
| `com.apple.developer.aps-environment` (`production`) | Push notifications. Added in Phase 8, since it requires a Developer ID provisioning profile. |
| `keychain-access-groups` | Own group only. |

No `network.server`, no temporary exceptions, no Apple Events automation.

### 15.2 Data handling

- Tokens in Keychain; cache in the sandbox container (`~/Library/Containers/com.compositecode.interlinedlist/`).
- Cache is encrypted at rest by FileVault/APFS; additionally, document and DM-adjacent content is never written to logs or crash reports.
- Sign-out deletes that account's cache store and Keychain item.
- No third-party analytics or crash SDKs in 1.0. Crash reports via Apple's standard mechanism only.
- Privacy manifest (`PrivacyInfo.xcprivacy`) declaring required-reason APIs (e.g. `UserDefaults`, file timestamps) — good practice outside the App Store too.

### 15.3 Code signing

**Development and beta (Phases 0–7):** Xcode builds use **Sign to Run Locally** (ad-hoc), with App Sandbox and Hardened Runtime switched on from the start so nothing changes in behaviour when real signing arrives. Remote push isn't available in these builds. If D-28 brings TestFlight forward, beta builds are also signed for the App Store channel and distributed through TestFlight.

**Distribution (Phase 8):** one Xcode project, two release configurations.

| | `Release-Direct` (Developer ID) | `Release-AppStore` |
|---|---|---|
| App certificate | Developer ID Application | Apple Distribution |
| Package certificate | Developer ID Installer (`.pkg`); none for `.dmg` | Mac Installer Distribution (upload package) |
| Provisioning profile | Developer ID (push, associated domains) | Mac App Store distribution |
| Notarization | `notarytool` + `stapler` | Done by App Store processing |
| Compile flags | `DIRECT_DISTRIBUTION` (Sparkle, website upgrade link) | `APP_STORE` (no Sparkle; purchasing per D-27) |
| Entitlements | Identical sandbox entitlements; `aps-environment` = production | Same |

Both configurations use the same bundle ID, team and APNs key, so one push setup serves both channels (core team #548).

### 15.4 What the Apple Developer account must provide

| Item | Notes | Secret? | Where it lives |
|---|---|---|---|
| Team ID and membership type (Organization with D-U-N-S recommended, so the seller is a company name) | Same team as the iOS app (D-9) | No | `project.yml`, `decisions.md` |
| Account Holder access | Only the Account Holder can create Developer ID certificates | — | — |
| Free Apps agreement (Paid Apps + tax + banking only if D-27 chooses in-app purchase) | Required for any App Store listing | No | App Store Connect |
| Explicit App ID `com.interlinedlist.macos` with **Push Notifications** and **Associated Domains** | Registered once, used by both channels | No | Developer portal |
| Certificates: Apple Development, Developer ID Application, Developer ID Installer, Apple Distribution, Mac Installer Distribution | Private keys stay in a Mac Keychain; CI gets exported `.p12` files | **Yes** (`.p12` + password) | GitHub Actions secrets |
| APNs auth key (`.p8`) and Key ID | One key for macOS and iOS | **Yes** | InterlinedList core team (#548), never this repo |
| App Store Connect API key (`.p8`), Key ID, Issuer ID (Developer or App Manager role) | Notarization, uploads, TestFlight from CI | **Yes** | GitHub Actions secrets |
| Provisioning profiles: Mac Development (with each dev Mac's provisioning UDID), Developer ID, Mac App Store | Push and associated domains need a profile even outside the store | No (but keep out of git) | CI secrets / local Xcode |
| App Store Connect app record | Name, SKU, bundle ID, category (Social Networking), price (free), privacy policy and support URLs, App Privacy answers, age rating, export compliance (`ITSAppUsesNonExemptEncryption = NO`: HTTPS only), screenshots, description, review notes and demo account (#546) | No | App Store Connect |

---

## 16. Distribution: Developer ID (`.pkg`, or `.dmg`) and the Mac App Store

> **Not part of the build phases.** This section describes Phase 8, which starts once the app has run well in beta. There are two channels from the same code and bundle ID: the **Developer ID** download published on [interlinedlist.com](https://interlinedlist.com) (page and timing: D-20), packaged as a `.pkg` (16.1–16.2) with a `.dmg` as the fallback (16.5), and the **Mac App Store** (16.6). Until Phase 8 there is no signing, notarization or packaging work, except TestFlight if D-28 brings it forward.

### 16.1 Build pipeline

```bash
# 1. Archive and export a Developer ID–signed app
xcodebuild -scheme InterlinedList -configuration Release \
  -archivePath build/InterlinedList.xcarchive archive
xcodebuild -exportArchive -archivePath build/InterlinedList.xcarchive \
  -exportOptionsPlist Packaging/ExportOptions.plist -exportPath build/export

# 2. Component package: installs only the .app into /Applications, not relocatable
pkgbuild --component build/export/InterlinedList.app \
  --install-location /Applications \
  --component-plist Packaging/component.plist \
  --identifier com.compositecode.interlinedlist.pkg \
  --version "$VERSION" build/InterlinedList-component.pkg

# 3. Product archive with a Distribution file (title, licence, welcome, min OS check)
productbuild --distribution Packaging/distribution.xml \
  --resources Packaging/resources --package-path build \
  --sign "Developer ID Installer: <Team Name> (<TEAMID>)" \
  build/InterlinedList-$VERSION.pkg

# 4. Notarize and staple
xcrun notarytool submit build/InterlinedList-$VERSION.pkg \
  --keychain-profile "il-notary" --wait
xcrun stapler staple build/InterlinedList-$VERSION.pkg
spctl --assess --type install -vv build/InterlinedList-$VERSION.pkg
```

`component.plist` sets `BundleIsRelocatable = false` (so the installer always writes to `/Applications`, not to a stale copy elsewhere), `BundleIsVersionChecked = true`, `BundleOverwriteAction = upgrade`.

`distribution.xml`: `<allowed-os-versions><os-version min="15.0"/></allowed-os-versions>`, `hostArchitectures="arm64,x86_64"`, `customize="never"`, `domains enable_localSystem="true"`.

### 16.2 Installer rules that keep Trash uninstall working

1. **No `preinstall` / `postinstall` scripts.** Nothing is written outside `/Applications/InterlinedList.app`.
2. No LaunchAgents, LaunchDaemons, login items (`SMAppService`), privileged helpers, system extensions, kernel extensions, fonts, or shared frameworks outside the bundle.
3. Everything the app needs — Sparkle, Swift packages, resources — is embedded inside the `.app`.
4. The `interlinedlist://` URL scheme is declared in `Info.plist`, so Launch Services registers and forgets it with the bundle.

**Uninstall:** drag `InterlinedList.app` from Applications to the Trash. The app stops running and no component remains active.

What macOS itself leaves behind (standard for every Mac app, harmless, and documented in the README):

- The sandbox container `~/Library/Containers/com.compositecode.interlinedlist/` (cache, preferences).
- Keychain items for signed-in accounts.
- The installer receipt in `/var/db/receipts/com.compositecode.interlinedlist.pkg.*` (removable with `pkgutil --forget com.compositecode.interlinedlist.pkg`).

The app's **Settings → Account** offers **Sign out of all accounts and erase local data** for users who want a clean slate before trashing the app. A **Help ▸ Uninstall InterlinedList** page explains the above.

### 16.3 Versioning and updates

- Semantic version `MAJOR.MINOR.PATCH` in `CFBundleShortVersionString`; monotonically increasing build number in `CFBundleVersion`, shared by both channels (App Store Connect requires it to increase with every upload).
- During beta, versions are git tags on `CompositeCode/il_macos` (`v0.x.y-beta.n`) so testers can check out and build a known version.
- From Phase 8, the notarized `.pkg` (or `.dmg`) and its SHA-256 are published on interlinedlist.com, and the same version is submitted to the Mac App Store.
- Phase 9: Sparkle 2 appcast for the Developer ID channel, hosted alongside the download; the App Store channel updates through the App Store.

### 16.4 CI (GitHub Actions, macOS runner)

- On every push and PR, from Phase 0: generate the project (`xcodegen`), unsigned build, unit tests, end-to-end UI tests against the in-process mock API (18), OpenAPI drift check against production.
- From Phase 8, on tag `v*` (non-beta): two jobs from one commit. **Direct:** archive `Release-Direct`, sign, `pkgbuild`/`productbuild` (or `create-dmg`), notarize, staple, stage for interlinedlist.com. **App Store:** archive `Release-AppStore`, export with `method: app-store-connect`, upload with the App Store Connect API key, and submit to TestFlight. Signing identities and API keys live in GitHub encrypted secrets and a temporary keychain.

### 16.5 `.dmg` fallback for the Developer ID channel

If the `.pkg` causes trouble (installer prompts, Gatekeeper friction, admin-rights requirements on managed Macs), switch the direct download to a `.dmg`. Nothing else in the app changes.

- `hdiutil create -volname InterlinedList -srcfolder <staging> -format UDZO` (or `create-dmg` for a background image), with `InterlinedList.app` and an `Applications` symlink so people drag to install.
- Sign the `.dmg` with the **Developer ID Application** certificate, notarize it with `notarytool`, staple it.
- Uninstall is unchanged: drag the app to the Trash. A `.dmg` leaves no installer receipt, so it's slightly cleaner than the `.pkg`.
- Switching costs one CI step; it's recorded in `decisions.md` D-16.

### 16.6 Mac App Store channel

- **Build:** `Release-AppStore` configuration, same sandbox entitlements, no Sparkle, `APP_STORE` compile flag. Uploaded as a signed installer package produced by Xcode's export (not the Developer ID `.pkg`).
- **TestFlight for Mac:** every App Store upload can go to internal and external testers, which also gives beta testers a way to install without building from source (D-28).
- **App Review requirements** the plan must meet before the first submission:
  - In-app account deletion (guideline 5.1.1(v)): Section 13.2; known issue A-8 must be fixed.
  - User-generated content (1.2): terms/EULA acceptance (5.1), report, block and mute (10.4, 9.4), a published moderation contact (core team #550, done).
  - Purchasing Standard (3.1.1): the App Store build can't send people to the website to buy a digital subscription outside storefronts that allow it. D-27 chooses between in-app purchase (reusing the core team's App Store subscription work, #551–#554) and hiding the upgrade path in the App Store build.
  - Demo account with Standard and sample content for the reviewer (#546).
  - Privacy: App Privacy answers matching Section 15.2; privacy policy URL.
  - No Sign in with Apple requirement: the app offers no third-party sign-in (guideline 4.8).
- **Listing:** name, subtitle, description, keywords, Mac screenshots, category, age rating (user-generated content), support and marketing URLs.

---

## 17. Delivery plan

The work runs in three stages: **build** (Phases 0–6), **beta** (Phase 7), then **sign, package and distribute** (Phase 8, which is 1.0). Phases 0–7 produce development builds from source only: no Apple signing, notarization or installer. Every phase ends with CI green and a tagged build that the team can check out, run and use against production.

### 17.1 How the order was chosen

1. **Foundations before features.** Every feature needs the generated client, device-token auth, realtime, the cache, capabilities and the link router. Build them once, properly, in Phase 0.
2. **Prove the risky parts first, in parallel with the foundations.** Two pieces could force a redesign if they don't work: binding the native text editor to the Yjs document model (Documents) and a 50,000-row editable grid (Lists). Both get a time-boxed spike in Phase 0, so their answers arrive before the phases that depend on them.
3. **Build each shared component before its first consumer, then reuse it.** The table in 17.3 says where each one is built. No feature builds a private copy of something another feature needs.
4. **Usable as early as possible.** After Phase 1 the team can use the app daily for messages, people and notifications, which is when dogfooding and bug reports start.
5. **Cross-feature work comes after the features it connects.** Send to…, embeds of lists in documents, AI series and Organizations' feeds touch Messages, Documents and Lists, so their full versions come in Phase 5. Org-aware visibility and sharing controls are built into each feature from the start, so nothing is retrofitted.
6. **Settings that features depend on come early; the rest come last.** Preferences and Privacy & Safety shape how messaging behaves, so they arrive with Messages. Account, Subscription, Developer and Data are self-contained and come in Phase 6.
7. **Server-side dependencies are scheduled where they're needed** (17.5), so nothing waits on the core team before it has to.

### 17.2 Phases

| Phase | Scope | Depends on | Exit criteria |
|---|---|---|---|
| **0 — Foundations and spikes** | Xcode project and packages; client generated from production `openapi.json` and `asyncapi.json`; `ILClient` (device-token auth and refresh rules, error catalogue, idempotency, ETags, pagination, rate limits, step-up); Keychain; SwiftData cache; Outbox; CapabilityStore and SettingsStore (read); `RealtimeTransport` over AppSync Events (ticket refresh, reconnect, sleep/wake, catch-up, `session.revoked`); link router and window shells; design basics (Markdown renderer, avatar, badges, limit meter, empty/error states); sign-in, two-factor, **sign-up with terms acceptance**, terms gate, handle, verify email, forgot password; multiple accounts; unsigned CI. **Spikes:** S-1 Yjs ↔ TextKit 2 bridge, S-2 50,000-row grid (17.4). | D-21 (bundle ID) | Builds from a fresh clone, signs in with 2FA, passes the terms gate, holds a realtime connection through sleep/wake and receives `notification.created`; spike reports written and D-22 decided; CI green |
| **1 — Messages, People and Notifications** | Section 6 (timelines incl. the Org tab when the person has organizations, composer with media / alt text / tags / CW / schedule / cross-post targets / split preview / org visibility / AI writing assistant, drafts, scheduled, threads, every message action, edit and history, delete, report, bookmarks, tags, search); Section 10.1–10.4 (profiles, follow and requests, Explore, Who to follow, mute, block, report); Section 11 (inbox, filters, banners while running, routing to whatever exists so far, the rest opening in the browser until it lands); Settings → **Preferences** and **Privacy & Safety** (13.4, 13.6). Shared: media pipeline, AI service, object cards. | 0 | Section 19 checklists for Messages, People and Notifications pass against production; the team switches to the app for daily messaging |
| **2 — Direct messages** | Section 9: conversation list, new conversation and eligibility, conversation window with media, replies, reactions, typing and Seen, edit within 15 minutes, delete for me, trash and restore, rename, mute, leave, report; DM banners with inline reply. | 1 (media, people, realtime) | Section 19 DM checklist |
| **3 — Documents and Blog** | Section 7 with the save path that D-22 chooses (recommended: Yjs co-editing from S-1), embeds (rendered and inserted), comments, versions, folders, templates, sharing and links (shared share sheet, org-aware), trash, export and print (shared job runner), publish / update / unpublish as a blog post, Powered documents; Section 14 Blog reader. | 0 (S-1), 1 (object cards, AI service) | Section 19 Documents and Blog checklists; no data loss when the Mac and the website edit the same document at once, offline and online |
| **4 — Lists** | Section 8: overview modes, create (build / template / AI / CSV), fields and RuleGroup builder, grid at 50,000 rows (from S-2), form, paste, import and export, row details / comments / history, conflict resolution and presence, all five view kinds, folders, child lists, connections, sharing, watching, GitHub-backed lists, templates, duplicate, transfer, delete and restore. | 0 (S-2), 3 (share sheet, job runner) | Section 19 Lists checklist; a 50,000-row list scrolls at 60 fps on an M1 and edits round-trip in < 300 ms p95 on broadband |
| **5 — Send to…, AI series, Organizations** | Section 12 in full (all sources and targets, add to existing, copy or live embed, field mapping, Enhance with AI, Undo, drag and drop, slash commands and paste-to-embed in documents); Message and Article series (6.2); Section 10.5 Organizations window, members, invitations, Org feed (if D-24 is yes). | 1, 3, 4 | Section 19 checklists for Send to…, AI and Organizations |
| **6 — Settings and completion** | The rest of Section 13: Profile, Account (email, password, 2FA, sessions, accounts on this device, push devices, delete account), Subscription and upgrade, Notifications matrix, Integrations (view-only), Developer (tokens, webhooks, usage), Data (export, import); Help menu; full accessibility and keyboard pass; Section 19 complete. | 1–5 | Every Section 19 checklist passes; **feature-complete beta** tagged `v0.9.0-beta.1` |
| **7 — Beta operation** | The team uses the app daily against production, built from source. Fix bugs, tune performance, VoiceOver and keyboard-only audit, polish menus and shortcuts, check memory and energy use, follow the developer changelog. Issues tracked in this repo. | 6 | The owner judges the beta stable for daily use; no open data-loss or crash bugs; accessibility audit passes |
| **8 — Sign, package and distribute (1.0)** | Apple account setup (15.4); both release configurations; remote push (#548); Developer ID channel: notarization, the `.pkg` installer (or `.dmg`, 16.5), Trash-uninstall verification on a clean Mac, publishing on interlinedlist.com; App Store channel: app record, App Review requirements (16.6), purchasing per D-27, TestFlight, submission; release CI jobs. | 7, D-9, D-20, D-27 | A notarized download from interlinedlist.com installs on a clean Mac, runs, receives a push while closed, and uninstalls by dragging to the Trash; the same version is approved on the Mac App Store; **1.0 released** |
| **9 — After 1.0** | Sparkle auto-updates, universal links (#549), Quick Look and Services, opt-in Spotlight indexing of own documents and lists, localisation, and anything D-22/D-24/D-25 defer. | 8 | Update 1.0 → 1.x via Sparkle keeps Trash uninstall working |
| **Later** | Desktop folder sync for documents (7.13), widgets, Shortcuts / App Intents ("Post a message", "Add row to list"). | — | — |

Phases 2 and 3 can run in parallel once Phase 1's shared components exist: DMs don't touch Documents. **After spike S-1 (2026-12-17):** Phase 3 is split. Everything in Documents except the editing engine (browser, folders, templates, sharing, comments, versions, export, publishing, and the Markdown editor with the live-edit guard) is built now; the Yjs editing engine follows Lists, starting with a two-week gate on the TextKit 2 bridge and tables (D-22). The yrs library is built by `scripts/build-yrs.sh` (Rust) and should become a release asset with a checksum before beta.

### 17.3 Shared components and where they're built

| Component | Built in | First consumer | Later consumers |
|---|---|---|---|
| Generated client, `ILClient`, auth, errors, pagination, idempotency | 0 | sign-in | everything |
| `RealtimeTransport`, catch-up, `PublishThrottle` | 0 | notifications | timeline, DMs, documents, lists, AI |
| CapabilityStore / SettingsStore, upgrade prompt | 0 | sign-in, gating | every create action |
| Link router and object loaders (`route` → window) | 0 | notifications | pasted links, embeds, Send to… |
| Markdown renderer (read) | 0 | messages | DMs, comments, bios, blog, previews |
| Media pipeline (presigned upload, status, alt text) | 1 | composer | DMs, documents, list cells, avatar/header, imports |
| AI service (preview, `ai.delta` streaming, `GET /v1/ai/generations/{id}` fallback, confirm, quota) | 1 | composer writing assistant | list fields, Powered documents, series, Enhance with AI |
| Object cards (message / list / document) | 1 | composer link cards | document embeds, Send to…, notifications |
| Visibility picker (incl. org) | 1 | composer | lists, documents, folders |
| Share sheet (grants, links, invites, org principals) | 3 | documents | lists, folders |
| Job runner (export / import, `export.ready`, download) | 3 | document export | lists, folders, Settings → Data |
| Yjs document model bridge | 0 (S-1) → 3 | document editor | Send to… appends (server-side), embeds |
| Data grid | 0 (S-2) → 4 | lists | Send to… preview rows |
| RuleGroup builder | 4 | field visibility rules | view filters, row filter |
| Send to… engine | 5 | messages, rows, documents | drag and drop, paste-to-embed |

### 17.4 Spikes (Phase 0, time-boxed to one week each)

| Spike | Question | Done when | Decides |
|---|---|---|---|
| **S-1 Yjs ↔ TextKit 2** | Can the y-crdt (Yrs) Swift bindings load `/state`, map the y-prosemirror `XmlFragment` (every node and mark in `doc-schema.json`, including tables, task lists and `ilEmbed`) to an editable TextKit 2 buffer, and send and apply updates without divergence against the website editor? | A Mac and the website co-edit one test document for 10 minutes (typing, lists, tables, embeds) and end identical; round-trip of every node type | D-22; Phase 3 vs 4 order |
| **S-2 Data grid** | Does `NSTableView` with server-side paging, filter and sort stay at 60 fps with 50,000 rows and cell editors, keyboard navigation and paste? | Measured on an M1 and an Intel Mac | Grid architecture for Phase 4 |

### 17.5 Risks

| Risk | Mitigation |
|---|---|
| The Yjs bridge is harder than planned (S-1) | Spike first; if it slips, run Lists before Documents; worst case, D-22's fallback (Markdown path with the live-edit guard) for 1.0. |
| Website features keep moving (Send to…, Organizations and the AI features arrived after this spec was first written) | Read the developer changelog and the help pages at the start of every phase and update Section 19 before building. |
| `PUT /content` can overwrite live web edits (A-9) | Yjs path (7.3); Markdown writes only where nothing live exists. |
| Remote push for a Developer ID Mac app (#548) | Realtime notifications while the app runs until Phase 8. |
| No designated test accounts (#546) | The owner's accounts for read-mostly contract tests until it lands; clean up what tests create. |
| Grid performance at 50,000 rows | Spike S-2; server-side filter/sort and paging; performance tests in CI on Apple silicon. |

### 17.6 Open API dependencies

The core team's [new-docs-for-apps.md](https://github.com/CompositeCode/interlinedlist_v2/blob/main/new-docs-for-apps.md) and its follow-up work (deployed 2026-12-06 and 2026-12-07) closed most of what il_macos needed. Status as of 2026-12-15:

| ID | Dependency | Core team ref | Status | Needed by |
|---|---|---|---|---|
| A-1 | Contract and guides in production | #563 | **Done** | — |
| A-2 | Push: device contract and payload (#543, **done**); APNs credential and delivery to a Developer ID Mac app (#548, open; needs D-21 and D-9) | #543, #548 | Partly done | Phase 8 |
| A-3 | Universal links (`apple-app-site-association`) | #549 | Open | Phase 9 |
| A-4 | Test accounts for client development | #546 | Open | Phase 0 (workaround available) |
| A-5 | Cross-post split preview `POST /v1/messages:split-preview` | #542 | **Done** | — |
| A-6 | `mfa_enabled`, `handle_change_available_at` on `GET /v1/me` | #535 | **Done** | — |
| A-7 | `?tag=` on member blog listings | #545 | **Done** | — |
| A-8 | In-app account deletion (`/v1/me/deletion` forwarded to a missing path) | known issue | Unverified: check in Phase 0 contract tests | Phase 6 |
| A-9 | `PUT /content` doesn't see live Yjs edits | known issue | Unverified; avoided by the Yjs path | Phase 3 |
| A-10 | Blog `announce` typed as the message syndication object | #574 | **Done** | — |
| A-11 | Header image attach and removal | #533 | **Done** | — |
| A-12 | Quiet hours enforced | #534 | **Done** | — |
| A-13 | `POST /v1/imports` mapping; import into lists you don't own | known issue | Unverified | Phase 4 |
| A-14 | `after_id` on row create; clearing `views/prefs` | known issue | Unverified | Phase 4 |
| A-15 | DM attachment URL expiry; malformed DM cursor → 500 | known issue | Unverified | Phase 2 |
| A-16 | Refresh-token edge cases (#532 documented the race outcome) | #532 | Mostly documented; verify | Phase 0 |
| A-17 | Typed proxied bodies; `device_label` stored and shown | #531, #532 | **Done** | — |
| A-18 | Does the Markdown conversion keep `ilEmbed` (`[label](url "il-embed")`)? `doc-schema.json` doesn't list it as kept or lossy | — (new) | Ask the core team | Phase 3 |
| A-19 | `doc_append` switch for Send to… into documents | server switch | Ask whether it's on | Phase 5 |
| A-20 | A public way to read the current Terms of Service version before sign-up (sign-up requires `accepted_terms_version`; `GET /v1/me` needs a session). The app ships the version in effect at build time and relies on `needs_terms_acceptance` afterwards | — (new, found in Phase 0) | Open | Phase 0 (workaround in place) |
| A-21 | DM report reasons: `POST /v1/dm/conversations/{id}/report` reuses the message reasons (spam, harassment, misinformation, inappropriate, illegal, other), but the help lists Spam, Harassment or bullying, Hateful conduct, Illegal content, Something else. The app maps "Hateful conduct" to `inappropriate` | — (new, found in Phase 2) | Open | Phase 2 (mapped) |
| A-22 | No `GET /v1/dm/messages/{id}`: `dm.message.updated`, `dm.message.deleted` and `dm.reaction` carry only an ID, so an edit to an older message refreshes only when it scrolls back into the loaded page | — (new, found in Phase 2) | Open | Phase 2 |
| A-23 | Member blog listings (`GET /v1/users/{id}/blog`) return `DocumentMeta` without `author`; the app fills it from the person requested | — (found in Phase 6) | Worked around | — |
| A-24 | `GET /v1/documents/{id}/export` documents only `text/markdown`, but `format=html` returns `text/html` | — (found in Phase 3) | Worked around (response relabelled in `ContractShimMiddleware`) | — |
| A-25 | `POST /v1/documents/{id}/publish` has no field for the hero image's alt text; the app sets it with `PATCH /v1/media/{id}` first | — (found in Phase 3) | Worked around | — |
| A-26 | Some request fields can't be expressed through the generated client: share-link `expires_at` (an `anyOf` of an enum and null), comment `anchor`, and an explicit `null` `folder_id` / `parent_id` to move to the top level. Simplifying these schemas would remove the app's body-patch shim | — (found in Phase 3) | Worked around (`withBodyPatch`) | — |
| A-27 | `page.total` on `GET /v1/lists/{id}/rows` is capped at 10,000, so a 50,000-row grid can't size its scroller up front (the grid grows its count as pages load) | — (found in spike S-2) | Open | Phase 4 |
| A-28 | Jumping to an arbitrary row needs offset paging; confirm deep offsets with filter and sort perform well server-side | — (found in spike S-2) | Ask the core team | Phase 4 |
| A-29 | No batch row update: pasting over existing rows is one PATCH per row (about 3 s for 200 rows, not all-or-nothing, no single Undo). A `rows:batch-update` would fix all three | — (found in spike S-2) | Open | Phase 4 |
| A-30 | `offset` on `GET /v1/lists/{id}/rows` is capped at 10,000 too, so rows past 10,000 are reachable only by walking cursors forward from the nearest one seen (one request per 100 rows). The grid does this (`ListRowsClient`); a scroller jump to row 40,000 of a cold 50,000-row list costs ~300 requests | — (found in Phase 4) | Open (worked around) | Phase 4 |
| A-31 | The generated types drop a field's `visibility` and a view's `config.filter` (both an anyOf with null) in requests **and** responses. The app sends them with `withBodyPatch` and reads them from the raw response (`withRawResponse` in `ContractShimMiddleware`) | — (found in Phase 4; extends A-26) | Worked around | — |
| A-32 | `PATCH /v1/lists/{id}/views/{viewId}` can't change `scope`, so **Share with everyone** on a personal view creates a shared copy and deletes the personal one (the view ID changes) | — (found in Phase 4) | Worked around | — |
| A-33 | The `presence` message in `asyncapi.json` is flat (`usr`, `name`, `row_id`, `field`, `left` beside `type`), but client publishes go out as `{type, data}`. Confirm the publish shape and whether the relay adds `usr`/`name`. The AppSync transport now accepts flat events (the whole event becomes `data`) | — (found in Phase 4) | Ask the core team | Phase 4 |
| A-34 | Undoing a multi-row delete is one `POST …/rows/{rowId}/restore` per row (up to 500). A `rows:batch-restore` would make it one all-or-nothing request | — (found in Phase 4) | Open | Phase 4 |
| A-35 | 8.2 says Describe it confirms with `POST /v1/ai/confirm`, but for `generate_list` the contract says confirming creates nothing (`AiEditsGenerateList` is only the Markdown template). The app creates the list with `POST /v1/lists` from the edited preview | — (found in Phase 4) | Spec follows the contract | — |
| A-36 | Does the website run prosemirror-tables `fixTables` on remote changes? If so, native clients padding ragged tables on receipt would double the padding | — (D-22 gate) | Ask the core team | Phase 3 editor |
| A-37 | Awareness `user.color`: always hex? Is there a canonical per-user colour, and what's the exact awareness event shape under `doc/{id}`? | — (D-22 gate) | Ask the core team | Phase 3 editor |
| A-38 | yrs C library has no `mergeUpdates`, so each Mac update batch carries the whole delete set. Acceptable, or fork to add `ymerge_updates_v1`? | — (D-22 gate) | Ask the core team | Phase 3 editor |
| A-39 | Limits of the `doc` rate class (the Mac sends at most 4 update posts per second per open document) | — (D-22 gate) | Ask the core team | Phase 3 editor |
| A-40 | Will additive schema changes bump `schema_version`? Every bump makes documents read-only in installed Mac apps until they update | — (D-22 gate) | Ask the core team | Phase 3 editor |
| A-41 | `ViewConfig` has no key for a calendar's range (month or week), and view writes accept only the listed keys, so the choice can't be saved to the view. The app remembers it per view on the Mac (a `calendar_range: "month"\|"week"` key would share it) | — (found in Phase 4) | Open (worked around) | Phase 4 |
| A-42 | No group counts for grouped rows: `GET /v1/lists/{id}/rows` returns no per-group totals, so a grouped table's headers count the rows loaded so far ("12+" until a group's last row has loaded), and collapsing a group still pages through its rows. A `group_by` parameter answering `{value, count, offset}` per group would give exact counts up front and let the grid skip collapsed groups by offset | — (found in Phase 4) | Open (worked around) | Phase 4 |
| A-43 | No batch person lookup: showing names in person cells takes one `GET /v1/users/{id}` per distinct person (cached per window). `GET /v1/users?ids=` (or row responses expanding person values) would make it one request | — (found in Phase 4) | Open (worked around) | Phase 4 |
| A-44 | No way to read rows by ID: showing a link-to-row cell's title takes one `GET /v1/lists/{id}/rows/{rowId}` per linked row (and a fetch of the target list's fields to find its title field); the `filter` can't match a row ID. `ids=` on the rows endpoint, or row responses expanding `list_ref` titles, would fix it | — (found in Phase 4) | Open (worked around) | Phase 4 |
| A-45 | The person picker can only search everyone (`GET /v1/search?type=people`, at least one character) or suggest people you follow; there's no "people on this list" (collaborators and members) suggestion. Confirm whether a person field may hold anyone, or only people with access to the list | — (found in Phase 4) | Ask the core team | Phase 4 |
| A-46 | `POST /v1/lists` `source` (GitHub-backed lists) can't be expressed through the generated client either (its `type` is a `const`), so it's sent with `withBodyPatch` only (extends A-26) | — (found in Phase 4) | Worked around | — |
| A-47 | Send to… into a document can only append at the `end` or `after_heading` (matched by heading text, so the first of two equal headings wins). A message, row or list dropped between two paragraphs therefore lands after the heading above the drop point, not where it was dropped. An `into.position` of `{kind: "at", relative_position}` (a Yjs relative position, as awareness cursors use) would put it exactly there | — (found in Phase 3 editor) | Open (worked around: the heading above the drop) | Phase 3 editor |
| A-48 | The website's list of code block languages (the ids its highlighter knows) isn't in the contract: `codeBlock.language` is a free string. The Mac's language picker offers lowlight's `common` set and shows any other value as is. Publishing the list (or a `languages` key in `doc-schema.json`) would keep both pickers the same | — (found in Phase 3 editor) | Ask the core team | Phase 3 editor |
| — | Client-side, not an API gap: swift-openapi-generator percent-encodes the `If-Match` header (`W/"3"` → `W%2F%223%22`), which would make every document save fail; `ContractShimMiddleware` decodes it | — | Fixed in the app | — |

Also now available but not used by decision: native linking for Bluesky, X, GitHub, LinkedIn and Mastodon (#539; D-6 keeps account management on the website). `GET /v1/ai/generations/{id}` (#537) is used as the AI fallback when realtime is down.

### 17.7 Implementation status (2026-12-18)

| Phase | Status | Tests |
|---|---|---|
| 0 Foundations | Built: generated client (vendored contract, `$defs` preprocessing), auth with single-flight refresh, error mapping, lenient ISO 8601 dates, AppSync Events realtime, accounts (up to 5), terms gate, link router, in-process mock API, app target, CI | Package flow tests; auth UI tests |
| 1 Messages, People, Notifications | Built: timelines incl. Org tab, composer (media, alt text, cross-post targets with split preview, AI writing assistant, schedule, CW, extra tags, org visibility, threads), message actions, threads, drafts, scheduled, bookmarks, tags, search, profiles, follow requests, Explore, inbox, Preferences, Privacy & Safety | Flow tests; UI tests written |
| 2 Direct messages | Built, including up to 8 images per message | Flow tests; UI tests written |
| 3 Documents and Blog | Built: Blog reader; document browser, folders, templates, comments, versions, share sheet, job runner, export/print, publishing, Powered documents. **The document window edits through Yjs (D-22, decided 2026-12-18)** with `ILDocEditor` when the yrs library is built in and the server's `schema_version` matches; otherwise the Markdown editor with the live-edit guard (read-only on a schema mismatch). Editor: TextKit 2 bridge, tables, sync, awareness, toolbar state and Format menu, links, Markdown shortcuts, rich and plain paste, copy, live embed cards, slash commands, paste-a-link, Send to… bubble, comment highlights, table arrow keys, block dragging, images with alt text, Writing Tools structure, VoiceOver for markers, scoped remote updates. Second editor pass (2026-12-18): tables to production (merged cells and column widths as prosemirror-tables stores them, column resizing, cell selection with copy, cut, delete and paste of cells, Find and Replace inside cells, lazy cell editors, row/column/merge/split/header context menu and hover buttons, ragged-table padding on the next local change per A-36), a persistent outbox (unsent updates survive quit and crash, replayed and deduped by state vector, **Not yet saved** offline, a warning on close), code block language picker, ordered-list start numbers, bridge hardening, drops of messages, rows and lists onto an open document or a document in the browser (Send to… with the document chosen), and CI for the yrs xcframework, the editor tests, a fuzz run and the JS replay. Open (about 6 engineer-weeks, `docs/spikes/D-22-gate.md` section 9.6): the D-22 conditions (manual input-method pass, 10-minute website co-edit, core-team answer on table padding), yffi fork only if A-38 says so, remote carets in cells, selection from body text into a table, off-main initial render, embeds and images polish, the accessibility pass, running the UI tests | Flow tests; ILDocModel and ILDocEditor tests (UI tests updated for the Yjs editor, tables, code language, list start and drops) |
| 4 Lists | Built: overview (scopes, folders, cards / data grid / tree / entity diagram, Import CSV as a new list, Free-plan meter, restore), list window (views incl. kanban/calendar/gallery/tree, add-row form, filter/sort/group/hide, Fields sheet with Check rows and visibility rules, share, watch, more actions, inspector, Resolve edit conflict, presence, live updates), live grid client over ILGrid. The S-2 post-fling slowdown was App Nap in the benchmark, not the grid. Wired into the sidebar and list windows; Send to… from lists and selected rows. Grouped tables show collapsible, floating group header rows (value and count, derived from loaded pages with one header per group across pages; selection and arrow keys skip them; the server sort stays on the group field). Calendar has a Month/Week switch (week: day columns by time of day, all-day lane for date fields, drag to reschedule to a day and time; remembered per view on the Mac, A-41). Person and row pickers for person and link-to-row fields in the grid, Add row form and inspector, with names instead of IDs in cells, cards, kanban columns and group headers (A-43, A-44). GitHub organisation picker in New list. Open: Intel measurement, VoiceOver pass | Flow tests; ILGrid tests incl. keyboard smoke and grouping; ILListsFeature tests incl. calendar week and references; UI tests written |
| 5 Send to…, AI series, Organizations | Built: Send to… (all sources and targets, copy or live embed, mapping, position, Enhance with AI, Undo) from messages, threads, tags, documents, selections, lists and rows; drag and drop: messages (by the avatar), table rows (sideways drag; vertical drags still extend the selection) and lists (overview cards, tree and table) onto a list card or tree row in the overview, a recent list or document in the sidebar, or an open list window start Send to… with that destination (`SendDragItem`, `SendToSheet(source:destination:)`); Message and Article Series; Organizations. In the document editor: slash commands, paste-to-embed and the Send to… bubble. Not yet: drops onto documents in the Documents browser or an open document, selected document text as a drag source, drops into the composer | Flow tests; UI tests written |
| 6 Settings | Built: all nine sections, step-up | Flow tests; UI tests written |
| Also built | Shared-link and invite handling in the app, File ▸ Open Link…, macOS banners while running, reconnect banner | — |
| Next | The D-22 conditions in the editor’s first two weeks (manual input-method pass, 10-minute website co-edit over real AppSync, A-36 table padding), then the remaining editor work (about 6 engineer-weeks); enable and run the UI tests; then Phase 7 beta (needs D-9) | — |

UI tests compile but haven't run on the development Mac yet: macOS needs Developer Mode and Automation Mode enabled once (README).

Open questions and pending decisions are tracked in [`decisions.md`](decisions.md). The core team's consolidated gap list is [InterlinedList_API_Feature_Gaps.md](https://github.com/CompositeCode/interlinedlist_v2/blob/main/InterlinedList_API_Feature_Gaps.md).

---


## 18. Testing and quality

- **Unit tests:** `ILClient` (refresh races, idempotency key reuse, If-Match, error mapping), schema validation and visibility-rule evaluation (table-driven from the help page's operator table), Markdown toolbar transforms, CSV/TSV paste parsing, limit pre-checks.
- **Contract tests:** decode recorded responses into the generated types for every endpoint the app uses; a nightly job against a test account on production (read-mostly operations within the `read` rate class, plus create-then-delete of own content), using the core team's test accounts once #546 lands. CI also diffs the vendored `openapi.json` and `asyncapi.json` against production and fails on changes to operations or events the app uses.
- **Realtime tests:** a scripted AppSync Events test double covering connect, ticket refresh at 40 s, `subscribe_error`, keep-alive timeout, sleep/wake reconnect, catch-up and `session.revoked`.
- **End-to-end tests (XCUITest), written with each feature as it's built:** the UI-test target launches the real app with `-ILMockAPI` (or `IL_API_MODE=mock`). The app then swaps its HTTP transport for **`MockInterlinedList`**, an in-process fake of the InterlinedList API (`ILMock` package) that keeps state for a session: accounts, two-factor, terms, messages, people, notifications, DMs, documents, lists and so on, answering with the same JSON shapes and error envelopes as production. Each feature phase adds its endpoints to the fake and its flows to the suite: sign-in + 2FA + terms gate, compose / edit / delete a message, reply, dig, push, bookmark, follow / unfollow, start a DM and send / edit / delete, open a notification to its target, create / edit / delete a document, create a list → add field → add rows → change type with Check rows → delete / restore, and so on. The same suite can run against production with `IL_API_MODE=live` and a test account (#546) for smoke tests.
- **Package tests:** each Swift package has unit tests (`swift test`) that run without the app: client, auth, decoding, router, view models against the mock.
- **Snapshot tests:** key views in light/dark, Free/Standard, restricted standing, unverified email.
- **Performance:** 50k-row list load and scroll, 2 MB document open and typing latency (< 16 ms per keystroke), timeline with 1,000 messages.
- **Accessibility:** VoiceOver labels for every control and media alt text, full keyboard operation, Dynamic Type–style text size scaling, Increase Contrast, Reduce Motion.
- **Packaging tests (Phase 8):** on a clean macOS 15 VM: install the `.pkg` (or open the `.dmg` and drag), launch, sign in, quit, drag to Trash, confirm no running processes, no LaunchAgents, nothing under `/Library` or `~/Library/LaunchAgents`. App Store channel: install from TestFlight, then the same uninstall check.

---

## 19. Parity checklist (source of truth for "done")

A feature is complete when every website capability below exists in the app. Each row maps to the help page it came from. Re-read the help pages and the developer changelog at the start of each phase and update this section first: the website added Organizations, Send to… and the AI writing features between v1 and v5 of this spec.

**Messages** — compose with Markdown, links, @mentions, #tags, extra tags (≤ 10), images (≤ 8) or video (1) with alt text, visibility (Public/Followers/Only me, and Organization when the person belongs to one), length counter with per-user limit and per-network limit, auto-thread preview (when #542 ships), schedule, content warning, cross-post targets, drafts (autosave, edit, publish, delete), scheduled (change time, change targets, publish now, cancel → draft), timeline tabs (Following/Everything/Mine/Followers), show-replies preference, follow hashtag, reply, nested threads (6 levels + continue), dig/undo, push/unpush, push & comment, bookmark, copy link, copy embed code, edit (text/CW/visibility narrowing) with edited badge and history, edit cross-posted copies where supported, delete (always deletes cross-posted copies) with failed-delete retry, report (6 reasons + details, re-report updates), posting rate limits, multi-select and Send to…, AI writing assistant (rewrite, tighten, expand, fix grammar, split into thread, suggest tags), Message Series.

**Documents** — tabs My documents/Shared with me/Trash, search title+content, new document (title, folder, visibility, start from blank/template), Free limit 5, WYSIWYG Markdown with full toolbar + undo/redo, images by paste/drag/insert, autosave with Saving/Saved/Not saved, real-time co-editing with cursors (Phase 9, after 1.0), comments (quote selection, reply, resolve/reopen, show resolved), versions (automatic, named, view, restore), folders (new, nested, ≤ 80 chars, move, rename, share, export zip, delete), trash + restore, `_templates` + add default templates, visibility (Private/Link/Public), share by handle/email with Viewer/Commenter/Editor/Manager, share links with expiry and password, folder sharing, export Markdown/HTML, print/PDF, publish/update/unpublish as blog post (with announcement and its cross-post), Send to… from a document or selection, live embeds (render, insert by slash command, drop or paste), Powered documents (Article, Derived From List, Derived From Article, Research URL), Article Series.

**Lists** — filters My/Shared/Watching/Deleted/All, overview as Cards/Data grid/Tree/Entity diagram, new list via Build fields/From a template/Describe it (AI), title/description/visibility/folder/parent, import CSV, Free limit 1, fields (add/edit/reorder/archive/restore; label, type, required, hidden, placeholder, help text, default, validation, conditional visibility), non-destructive type change with Check rows, 21 field types, rows by cell editing/arrow keys/Alt+↑↓/form with Add another/paste TSV with undo/CSV import all-or-nothing, row details/comments with @mentions/history with restore, edit conflict resolution (mine/theirs/merge), live changes, views Table/Kanban/Calendar/Gallery/Tree with filters/sort/hidden fields/grouping, shared vs personal views, fork, my default/default for everyone, folders (≤ 80 chars, unique, delete moves up), child lists with breadcrumbs, connections, settings, duplicate, save as template, transfer ownership, delete/restore, share roles + links + revoke + folder sharing, public page + RSS, watch, GitHub-backed lists with refresh, export CSV/JSON/Markdown, 50,000-row limit, 200-field limit.

**Direct messages** — inbox and trash, unread badge, new message limited to people you can message, one-to-one (de-duplicated) and group (≤ 32, optional name), Markdown ≤ 10,000 chars, up to 8 images, reply to a message, emoji reactions, typing and Seen, edit within 15 minutes, delete for me, restore from trash (30 days), rename group, mute/unmute, report with 5 reasons, leave.

**People** — profile with header, avatar, bio, links, pronouns, location, pinned items, counts, Follows you badge, tabs for posts/followers/following/lists/documents/blog; follow, request to follow, unfollow, withdraw request; approve/reject follow requests; remove follower; Explore; Who to follow; people search; mute, block, unblock, report.

**Notifications** — inbox with every category, unread count, filters, open target, mark read/unread, archive, mark all read, macOS banners and deep links.

**Send to…** — sources: messages (one or several), a thread, a tag, lists, rows, a document, a selection; targets: new list, document, message draft (or thread), list and document, or an existing list or document; insert as copy or live embed; position after a heading or at the cursor; field mapping; tags; editable preview; Enhance with AI (Standard); Undo; drag and drop; paste a link to embed; slash commands.

**Organizations** (if D-24) — organizations page, create, rename and describe, invite by email with Member/Admin role, accept or decline, change roles, remove, leave (last admin protected), Feed / Lists / Documents / Members / Settings tabs, Org timeline tab, org visibility on messages, lists and documents, share with all members of an organization, assigned LinkedIn pages as cross-post targets, org notifications.

**Blog (read-only)** — official blog index and posts, member blog index and posts, tag filtering, RSS/Atom links.

**Settings** — Profile (display name and avatar via SubstratalApps, header with removal, bio ≤ 500, 4 links, pronouns, location, 3 pinned items, handle with 30-day rule), Account (email, password, 2FA with recovery codes, sessions, accounts on this device ≤ 5, delete/cancel deletion — via the website until A-8 is fixed), Subscription (plan, usage, upgrade, manage billing), Preferences (appearance mode, themes and feed density per D-26, time zone and language via SubstratalApps, default visibility, messages per page, max length, default timeline, remember tab, show replies, default cross-post targets, link previews, autoplay, reduced motion), Notifications (category × in-app/push/email grid, email immediate/digest/off, push on this device, pause, quiet hours, digest time), Privacy & Safety (private account, who can message, who can mention, discoverability, noindex, blocked, muted, muted words with duration and whole word), Integrations (view-only list with health, plus a link to manage accounts on the website), Developer (tokens with scopes and expiry ≤ 20, webhooks ≤ 5 with deliveries and redeliver, usage), Data (export with content/format/scope, recent exports, import CSV/Markdown zip/Mastodon/Bluesky).
