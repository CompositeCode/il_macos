# InterlinedList for macOS — Application Specification

| | |
|---|---|
| **Project** | `il_macos` — native macOS client for [InterlinedList](https://interlinedlist.com) |
| **Status** | Specification and delivery plan, v3 (incorporates owner decisions of 2026-11-30). Development builds first; signing and the installer come after beta. |
| **Date** | 2026-11-30 |
| **Owner** | Adron Hall (CompositeCode) |
| **Sources** | [interlinedlist.com/help](https://interlinedlist.com/help) (all 20 topics), [interlinedlist.com/developers](https://interlinedlist.com/developers), and the public OpenAPI 3.1 document at `https://interlinedlist.com/v1/openapi.json` (API 1.0.0) |
| **Companion files** | [`decisions.md`](decisions.md) — decisions made and questions still open · [`gaps-in-api-docs.md`](gaps-in-api-docs.md) — API documentation gaps for the InterlinedList API/core team |

---

## 1. Purpose and scope

Build a native macOS application that gives InterlinedList members the same create, read, update and delete capabilities they have on the website for the three core features — **Messages**, **Documents** and **Lists** — plus **Direct messages**, **People** (profiles, following, discovery), the **Notification inbox**, a read-only **Blog** reader and the complete **Settings** area. The app talks only to the public InterlinedList REST API (`https://interlinedlist.com/v1`). It does not scrape the website.

### 1.1 In scope (first release, 1.0)

| Area | Level of support |
|---|---|
| Messages | Full parity: compose, reply, quote, push, dig, bookmark, schedule, drafts, edit (with history), delete, report, cross-post, media, timelines, threads, tags |
| Documents | Full parity: create (blank or template), Markdown editing with toolbar, autosave, folders, trash, templates, versions, comments, sharing, export, publish to blog |
| Lists | Full parity: create (build / template / AI / CSV), fields and schema, rows (grid, form, paste, import), row details/comments/history, conflict resolution, views (Table, Kanban, Calendar, Gallery, Tree), folders, child lists, connections, sharing, watching, GitHub-backed lists, export, templates, duplicate, transfer, delete/restore |
| Create from… | Full parity across messages, lists, documents and selections |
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
- Mac App Store, TestFlight, Homebrew cask or any distribution other than a signed `.pkg`.

### 1.3 Goals

1. Feel like a Mac app, not a wrapped web page: sidebar navigation, toolbars, menus, keyboard shortcuts, multiple windows, drag and drop, Services, Quick Look, native text editing, system light/dark appearance.
2. Never lose user work: autosave, offline drafts, conflict handling that mirrors the server's own rules (If-Match, `409 conflicts[]`, sync conflicts).
3. Respect every server-side limit and plan rule and surface them before the user hits them, using `/v1/limits`, `/v1/me/plan` and `/v1/me/capabilities` rather than hard-coded numbers.
4. When the app is distributed (after beta), install with a standard `.pkg` downloaded from interlinedlist.com; uninstall by dragging the app to the Trash. Until then the app is built and run from source.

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
| Networking | `URLSession` + `async/await`; `URLSessionWebSocketTask` for realtime | No third-party HTTP dependency needed. |
| API client | Request types and operations generated from `openapi.json` with **swift-openapi-generator** (Apple), wrapped by a hand-written `ILClient` facade. Response models are hand-written `Codable` types in `ILAPI/Models` until the API publishes response schemas. | The generator keeps request shapes in sync with the server; the facade adds auth, idempotency keys, ETag/If-Match, pagination and error mapping. Only 7 of 329 non-admin operations document their success response today (`gaps-in-api-docs.md`, G-2), so response models are written from recorded fixtures and swapped for generated ones as schemas appear. |
| Local cache | SwiftData (one store per signed-in account) | Offline reading, fast launch, drafts that survive a crash. |
| Secrets | Keychain (`kSecClassGenericPassword`, access group = app's own) | Device access and refresh tokens never touch disk in plain text or `UserDefaults`. |
| Collaborative editing | **First release:** non-collaborative writes via `PUT /v1/documents/{id}/content` + If-Match. **Phase 7:** Yjs interop via the y-crdt (Yrs) Swift bindings against `GET /state` and `POST /updates` | The server stores documents as Yjs. Shipping live co-editing first would block the whole Documents feature on CRDT work; the first-release path is safe because the server merges Markdown writes into the Yjs doc. |
| Markdown rendering (read) | swift-markdown (Apple) → `AttributedString`, with a small HTML-free renderer | Messages, blog posts, bios and comments are lightweight Markdown. |
| Packages | Swift Package Manager only | No CocoaPods/Carthage. |
| Updates | Sparkle 2 (Phase 7, after the installer exists), EdDSA-signed appcast, updates delivered as notarized, signed `.pkg` or app archive | Keeps auto-update without the App Store; Sparkle installs nothing outside the app bundle, so Trash-uninstall still works. |

### 2.1 Identifiers

| Item | Value (confirmed) |
|---|---|
| Product name | InterlinedList |
| Bundle ID | `com.compositecode.interlinedlist` |
| URL scheme | `interlinedlist://` (used for push and notification deep links, checkout return and pasted share links) |
| Universal links | `https://interlinedlist.com/@handle/…` opened in-app when possible (Phase 7; requires the site's `apple-app-site-association`, `gaps-in-api-docs.md` G-9) |
| Keychain service | `com.compositecode.interlinedlist.auth` |
| API `client_kind` | `macos` |
| API `device_label` | `"InterlinedList for Mac on <Computer Name>"`, truncated to 80 chars |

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
    ILAPI/                   # openapi.json + swift-openapi-generator plugin; generated request types; hand-written response Models/
    ILCore/                  # ILClient facade, auth, token refresh, errors, pagination, idempotency, realtime
    ILPersistence/           # SwiftData models, cache policies, outbox
    ILDesign/                # shared components: Markdown renderer, avatar, badges, limit meters, share sheet
    Features/
      ILMessages/
      ILDocuments/
      ILLists/
      ILCreateFrom/
      ILDirectMessages/
      ILPeople/
      ILNotifications/
      ILBlog/
      ILSettings/
      ILAuth/
  Packaging/                 # added in Phase 6: pkg scripts, distribution.xml, component plist, notarization
  Tests/                     # unit, snapshot, UI tests
  SPECIFICATION.md
  decisions.md
  gaps-in-api-docs.md
```

Each feature module depends on `ILCore`, `ILPersistence` and `ILDesign`, never on another feature module. Cross-feature navigation (for example, a message that links to a list) goes through an `AppRouter` value type in the App target.

### 3.2 API client rules (`ILCore`)

All requests go through `ILClient`, which enforces:

| Concern | Rule |
|---|---|
| Base URL | `https://interlinedlist.com` (servers entry in the OpenAPI doc); overridable in a hidden debug setting for staging. |
| Auth header | `Authorization: Bearer <access token>`. |
| Token refresh | On `401`, call `POST /v1/auth/refresh` once with the stored refresh token, store the rotated pair, retry the request. A single in-flight refresh is shared by all callers (actor-isolated). If refresh fails, drop to the sign-in screen for that account without wiping cached data. |
| Idempotency | Generate a UUID `Idempotency-Key` for every endpoint that requires one (`POST /v1/messages`, `rows:batch`, DM send, `POST /v1/exports`, `POST /v1/subscribe/checkout`) and **reuse the same key on retry** of the same user action. |
| Concurrency control | Store `ETag`s. Send `If-Match` on `PATCH /lists/{id}/rows/{rowId}`, `POST /lists/{id}/fields` (schema version), `PUT /documents/{id}/content`. |
| Errors | Decode the shared `{error: {code, message, details}}` envelope into `ILError`. Map well-known codes to UI: `handle_taken`, `scope_missing`, `rate_limited` (429; honour `Retry-After`), limit errors (offer Upgrade), standing errors (show banner), `email_unverified`. |
| Pagination | Cursor/keyset everywhere; expose `AsyncSequence` pages to view models. |
| Step-up | Endpoints marked *step-up* (TOTP enrol, token creation, deletion, some email/password changes) may answer with a re-auth requirement; present a password sheet, call `POST /v1/auth/reauthenticate`, retry. |
| Offline | Reads fall back to cache with a "Offline — showing saved copy" banner. Writes that are safe to defer (drafts, document content, row edits) go to the **Outbox** (3.4); everything else shows an inline error with Retry. |
| Logging | `os.Logger` subsystem `com.compositecode.interlinedlist`; never log tokens, passwords, message bodies or document content. |

### 3.3 Realtime

1. `POST /v1/realtime/ticket` with the channels the current windows need (≤ 50), e.g. the user channel, `/doc/{id}` for open documents, and open DM conversations.
2. Open a WebSocket to the realtime endpoint (address and protocol to be supplied by the core team); renew the ticket before expiry and on reconnect (exponential back-off, max 60 s).
3. Route events to services: `message.created/updated/deleted`, `list.row.created/updated/deleted`, document updates, `ai.delta` / `ai.done`, `link_preview.ready`, new notifications and unread counts, DM messages, reactions, typing and read receipts.
4. When realtime is down **or not yet available**, poll the cheapest endpoints every 60 s while the relevant window is visible (every 10 s for an open DM conversation): `/v1/timeline/updates`, `/v1/notifications/unread-count`, `/v1/dm/unread-count`, `/v1/dm/conversations/{id}/messages?after=`, list rows, document metadata (ETag).

> **Dependency:** the OpenAPI document names the ticket endpoint but not the socket address, protocol, channel names, event payloads or ticket lifetime. This is logged as **G-1** in [`gaps-in-api-docs.md`](gaps-in-api-docs.md) for the core team. The app is built against a `RealtimeTransport` protocol with a polling implementation first, so nothing in the first release is blocked; the WebSocket implementation drops in when G-1 is answered. Typing indicators and live Seen receipts in DMs depend on it.

### 3.4 Outbox

A persisted queue (SwiftData) of pending mutations with their idempotency keys and ETags. It drains in order per resource when connectivity returns. A mutation that comes back as a conflict is moved to a **Conflicts** list surfaced in the affected window (document, row) rather than being retried blindly.

### 3.5 Capabilities and limits

`CapabilityStore` loads at sign-in and refreshes every 5 minutes and after any plan-related action:

- `GET /v1/me/capabilities` → `access`, `plan`, `standing`, `email_verified`, `limits`, `can.*`
- `GET /v1/me/plan` → Free limits and current usage (lists owned 1, documents owned 5, scheduled messages 2 on Free)
- `GET /v1/limits` → fair-use limits and accepted media formats (the only source of truth for formats)
- `GET /v1/ai/status` → AI availability and remaining daily quota

Every create action checks `CapabilityStore` **before** opening its sheet. If the user is at a limit, the sheet opens in an explanatory state with an **Upgrade** button (Section 13.3) instead of failing at submit, matching the website's "says so before you start" behaviour.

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

NOTIFICATIONS              (unread badge)

BLOG
  InterlinedList blog
  My blog
```

Settings is not in the sidebar; it opens in its own window (⌘,) per macOS convention.

**Toolbar (context-sensitive):** New (message/document/list depending on section), Search (⌘F scoped to the current section; ⌥⌘F global via `GET /v1/search`), Create from…, Share, Inspector toggle, Notifications bell with unread count (popover of the latest 20, **Show all**), account standing / offline indicator.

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
| Blog post reader | Open a post | Reader-style window. |
| Settings | ⌘, | Sidebar-style settings window (Section 13). |

State restoration: open windows, selected sidebar item, scroll positions and the last timeline tab (if *Remember the last tab I open* is on) are restored at launch.

### 4.3 Menus and keyboard shortcuts

| Menu | Items (shortcut) |
|---|---|
| File | New Message ⌘N · New Conversation ⌃⌘N · New Document ⇧⌘N · New List ⌥⌘N · New Folder ⇧⌘F · Import… ⇧⌘I · Export… ⇧⌘E · Print / PDF ⌘P · Close ⌘W |
| Edit | Undo/Redo · Cut/Copy/Paste · Paste as Rows (in lists) · Find ⌘F · Find Everywhere ⌥⌘F |
| Format (documents) | Heading 1–3 ⌘1–⌘3 · Bold ⌘B · Italic ⌘I · Strikethrough ⇧⌘X · Inline code ⌘E · Link ⌘K · Quote ⌘' · Bulleted ⇧⌘8 · Numbered ⇧⌘7 · Task list ⇧⌘9 · Code block ⌥⌘C · Horizontal rule · Insert table · Insert image |
| Message | Post ⌘↩ · Reply ⌘R · Dig ⌘D · Push ⇧⌘R · Push & Comment · Bookmark ⌘⇧B · Copy Link · Copy Embed Code · Edit · Delete ⌘⌫ · Report… |
| Conversation | Send ↩ (⇧↩ new line) · Reply to Message · React… · Edit Message · Delete for Me · Rename Group · Mute / Unmute · Leave Conversation · Report… |
| List | Add Row ⌘↩ · Fields… ⌥⌘L · New View · Move Row Up/Down ⌥↑/⌥↓ · Refresh from GitHub · Share… · Watch |
| View | Timeline tabs ⌘1–⌘4 (Messages) · List view kinds · Show Inspector ⌥⌘I · Show Sidebar ⌃⌘S |
| Window | standard + Merge All Windows |
| Help | InterlinedList Help (opens `https://interlinedlist.com/help`) · Fair-use limits · Uninstalling InterlinedList · Report a problem |

All shortcuts are listed in a Keyboard Shortcuts help sheet and honour the system "Full Keyboard Access" setting.

---

## 5. Authentication and accounts

InterlinedList accounts are SubstratalApps accounts; the IL API proxies the identity endpoints. The app uses **device sign-in**, which lasts 30 days and renews itself while used (per *Document sync & the CLI*).

### 5.1 Flows

| Flow | API | UI |
|---|---|---|
| Sign in | `POST /v1/auth/login {email, password, client_kind: "macos", device_label}` → device token pair **or** an MFA challenge (`mfa_ticket`) | Welcome window with email/password, **Forgot your password?**, **Create account**. |
| Two-factor | `POST /v1/auth/mfa/verify {mfa_ticket, code \| recovery_code, client_kind}` | 6-digit code field (auto-advance, paste support) and **Use a recovery code instead**. |
| Sign up | `POST /v1/auth/signup` (email, password 12–128 chars, display name) → `verification_sent` + device tokens | Form with live password-length validation; then handle claim. |
| Claim handle | `GET /v1/handles/{handle}/availability`, `PUT /v1/me/handle` | Live availability check, 3–30 of `[A-Za-z0-9_]`. |
| Verify email | `POST /v1/auth/email/verify`, `POST /v1/auth/email/verify/resend` | Banner until verified; verification links (`interlinedlist://verify?...` or web) handled if the server supports deep links, otherwise web. |
| Forgot password | `POST /v1/auth/password/forgot` (always 202), `POST /v1/auth/password/reset` | Email entry → confirmation copy that does not reveal whether the account exists. |
| Refresh | `POST /v1/auth/refresh` | Silent. |
| Sign out | `POST /v1/auth/logout` (this device, or all of mine) | Account menu → Sign Out / Sign Out of All Devices. Clears tokens and that account's cache. |
| Access check | `GET /v1/auth/access` | At launch, to detect lapsed access before first paint. |
| Org invitation | `POST /v1/auth/invitations/accept` | Handled when an invitation link is opened. |

Signing in with GitHub, Mastodon, Bluesky, LinkedIn or X is not offered (the service doesn't support it).

### 5.2 Multiple accounts

Up to **5 accounts on this device**, matching the website. Each account has its own Keychain item, SwiftData store and realtime connection (only the active account's socket is open; others poll unread counts every 5 minutes). Account switcher in the sidebar header and in the `Window` menu (⌃⌘1–⌃⌘5). **Add account** runs the sign-in flow without signing out the current one.

---

## 6. Messages

### 6.1 Timelines (`GET /v1/timeline?tab=…`)

- Tabs: **Following**, **Everything**, **Mine**, **Followers**. Default tab and "remember last tab" come from Preferences.
- Page size from *Messages per page*; keyset pagination with infinite scroll.
- "N new messages" pill fed by realtime (`message.created`) or `GET /v1/timeline/updates`; clicking it scrolls to top and inserts.
- Replies hidden unless *Show replies in timeline* is on.
- Each message cell: avatar, display name, @handle, relative time (absolute on hover), visibility glyph, content warning (collapsed with **Show**), rendered Markdown with auto-linked URLs, @mentions and #tags, media grid (≤ 8 images or 1 video, alt text exposed to VoiceOver and as a hover badge), link preview cards (respecting *Show link previews*), quote embed, push attribution ("@x pushed"), **edited** badge, cross-post status badges, counts (replies, digs, pushes), action bar.
- Deleted originals of pushes/quotes show the "deleted" placeholder.
- Media respects *Autoplay videos and GIFs* and *Reduced motion* (and the system Reduce Motion setting).
- Private media: fetch CloudFront signed cookies via `POST /v1/media/cookies` and attach them to media requests; refresh hourly.

### 6.2 Composer

| Element | Behaviour | API |
|---|---|---|
| Text | Lightweight Markdown, live highlighting. @ triggers person suggestions; # triggers tag autocomplete. | `GET /v1/search?type=people`, `GET /v1/tags/autocomplete` |
| Counter | Shows length / limit (user's *Max message length*, default 666, 100–5,000). When cross-post targets are selected, also shows the tightest network limit (Mastodon instance limit, Bluesky 300, LinkedIn 3,000, X 280) and an "auto-threads as N parts" preview. | `/v1/me/settings`, `/v1/integrations` |
| Media | Image button / drag-drop / paste: up to 8 images (jpg, png, gif, webp, heic/heif → JPEG; 20 MB each) **or** 1 video (mp4, m4v, mov, webm; ≤ 100 MB, ≤ 3 min). Alt text per item (≤ 1,500 chars), required-by-nag. Upload progress, cancel, reorder. Processing status polled until variants are ready. | `POST /v1/media/uploads` (presigned S3 POST) → `GET /v1/media/{id}` → `PATCH /v1/media/{id}` (alt) |
| AI alt text | **Suggest alt text** (Standard only; Free shows the Standard badge). | `POST /v1/media/{id}/alt-text:suggest` → `ai.done` |
| Visibility | Public / Followers / Only me; default from Preferences. | |
| Options ▸ Extra tags | Comma-separated, up to 10 tags per message, for tags with spaces. | `tags[]` |
| Options ▸ Schedule | Date and time in the user's time zone (from Settings, shown explicitly). Button becomes **Schedule**. Blocked for replies. Slot usage shown (2 Free / 500 Standard). | `POST /v1/messages` with schedule, or `POST /v1/me/drafts/{id}/publish` |
| Options ▸ Content warning | ≤ 200 chars. | `content_warning` |
| Options ▸ Cross-post to | Checkboxes per connected account, initialised from default targets; LinkedIn targets (profile / company pages). Disabled for non-public visibility, with explanation. With no connected accounts, shows **Connect accounts on the website…** (opens Settings → Integrations on interlinedlist.com). | `/v1/integrations`, `/v1/integrations/linkedin/targets` |
| Post | ⌘↩. Generates `Idempotency-Key`. On 201, shows per-network syndication status. Respects posting rate (30/h, 300/day) by surfacing 429s clearly. | `POST /v1/messages` |
| Drafts | Autosave every 2 s of idle typing and on window close, locally first, then server. | `POST /v1/me/drafts`, `PATCH /v1/me/drafts/{id}` |

Reply mode (`kind: reply`, `parent_id`) and quote mode (`kind: quote`, `subject_id`, shows the quoted message; public only) reuse the same composer.

### 6.3 Drafts (`/v1/me/drafts`)

List with preview and last-edited time. Open → composer. **Publish**, **Schedule…**, **Delete** (with confirmation). Drafts don't count toward plan limits.

### 6.4 Scheduled (`GET /v1/me/scheduled`)

Grouped by day in the user's time zone. Per item: **Change time…**, **Change cross-post accounts…** (`PATCH /v1/messages/{id}`), **Publish now** (`POST /v1/messages/{id}/publish-now`), **Cancel** → returns to Drafts (`POST /v1/messages/{id}/unschedule`). Slot meter at the top. Optional calendar presentation (Phase 7).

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
| Copy embed code | Public messages | builds the website's embed snippet |
| Share… | | macOS share sheet (`NSSharingServicePicker`) with the link |
| Create list from message / Create from… | | Section 12 |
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

- Bookmarks: `GET /v1/me/bookmarks` (with folders if returned).
- Tag page: `GET /v1/tags/{tag}/messages`, **Follow / Unfollow** (`PUT`/`DELETE /v1/me/tag-follows/{tag}`), followed tags list in sidebar, trending tags (`GET /v1/tags/trending?window=`).
- Search: `GET /v1/search?type=messages|people|tags|lists|documents` with operator support (`from:@handle`, etc.) passed through verbatim.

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
- **Images:** paste, drag in, or **Insert image** → `POST /v1/media/uploads` with `purpose: "document"` → inserts Markdown image syntax with alt text prompt.
- **Autosave, no Save button.** Status beside the title: **Saving…**, **Saved**, **Not saved** (with a reason and Retry). Debounce 1 s of idle typing, flush on window close / app quit / sleep.
- **Size guard:** 2 MB of Markdown; warn at 90 %.
- **Writing mode** toggle (hide toolbars, centred column), **Show Markdown source** toggle (plain-text view of the same buffer).
- Standard macOS text services: spelling and grammar, Writing Tools, dictation, Look Up, Services menu, Find & Replace.

**First-release save path:** `GET /v1/documents/{id}` (metadata + Markdown + ETag) → `PUT /v1/documents/{id}/content {markdown}` with `If-Match`. On `412`/`409`, fetch the server copy and show a side-by-side merge sheet (Keep mine / Take theirs / Merge manually). A changed ETag (from realtime, or from polling the document's metadata every 60 s while the window is open) triggers a "This document was changed by @x — Reload" bar when the user has no unsaved changes, and the merge sheet when they do.

**Phase 7 live collaboration (after the first release):** load `GET /v1/documents/{id}/state` (binary Yjs), bind the TextKit buffer to a Y.Text via y-crdt, send `POST /v1/documents/{id}/updates` batches (≤ 256 KB), subscribe to `/doc/{id}` for others' updates and awareness (remote cursors and selections coloured per collaborator with name flags). Offline edits merge when reconnected, as on the web.

### 7.4 Comments

Inspector pane **Comments**: list threads (`GET /v1/documents/{id}/comments?include_resolved=`), **Show resolved** toggle. Select text then **Add Comment** (⌥⌘M) quotes the passage. **Reply**, **Edit my comment**, **Delete** (author or manager), **Resolve** / **Reopen** (`POST …/comments/{cid}/resolve {resolved}`). @mentions with suggestions. Commented passages highlighted in the editor; clicking a highlight focuses its thread.

### 7.5 Versions

Inspector pane **Versions**: automatic and named snapshots (`GET /v1/documents/{id}/versions`). **Version name** + **Save** creates a named version (`POST …/versions`). **View** opens a read-only window with a diff against current (`GET …/versions/{vid}`). **Restore this version** (`POST …/versions/{vid}/restore`) with confirmation explaining it is applied as a new change.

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
- **Print / PDF** → native print of the rendered document (`NSPrintOperation`, which includes Save as PDF), plus server PDF export (`format=pdf`, an export job) as an alternative.

### 7.11 Create from…

In the editor toolbar and Edit menu; uses the current selection if there is one (Section 12).

### 7.12 Publish to blog (document action)

Publishing is a **document** capability on the website, so it lives in the document window and the Blog tab stays read-only (decided, see `decisions.md` D-3). Owner only, verified email required.

**Publish** sheet: Address (slug, `^[a-z0-9][a-z0-9-]{0,119}$`, live preview of `/@handle/blog/<slug>`), Excerpt (≤ 500), Tags (≤ 10, comma-separated), Publish at (empty = now; date/time picker in user's time zone), Hero image + alt text, **Post an announcement message**, **Cross-post the announcement to my connected accounts** → **Publish** / **Schedule** (`POST /v1/documents/{id}/publish`).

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
3. **Describe it (AI)** — "What do you want to track?" + **Suggest fields** (or **Adapt "<template>"** if a template was picked first). `POST /v1/ai/preview`, streamed `ai.delta`/`ai.done` into the field builder; fills Title/Description if empty. Shows remaining daily AI actions (50/day) and monthly-budget pause state. Standard badge and upgrade explainer on Free.

Common fields: **Title**, **Description**, **Visibility** (Private / Anyone with the link / Public), **Folder**, **Parent list**. **Create list** → `POST /v1/lists` (fields, template, initial rows) or `POST /v1/ai/confirm` for an AI preview.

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

**More list actions:** Settings… (title, description, folder, parent, visibility, collaborative — `PATCH /v1/lists/{id}`), Add child list, Connect lists…, Duplicate… (`POST …/duplicate`), Save as template… (`POST …/save-as-template`, fields + up to 10 sample rows), Create from…, Export…, Transfer ownership… (`POST …/transfer`; previous owner keeps Manager), Delete list… (owner; soft, 30 days).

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
| Load | Server-side filter/sort per view, paged; virtualised `NSTableView`, handles 50,000 rows | `GET /v1/lists/{id}/rows?view_id=&filter=&sort=` |
| Inline edit | Click/Return to edit a cell, Tab/arrow keys move, Esc cancels; type-specific editors (date picker, select popover, rating stars, person picker, row picker, image/file upload, location map pin) | `PATCH …/rows/{rowId}` `{changes, expect}` + `If-Match` |
| Add row | ⌘↩ or **Add row** opens a form honouring required, hidden, defaults, help text and visibility rules; **Add another** checkbox | `POST …/rows` |
| Move row | ⌥↑/⌥↓ or drag (fractional index) | `PUT …/rows/{rowId}/position {after_id|before_id}` |
| Paste | Paste TSV from Numbers/Excel/Sheets: fills selected cells, extra lines become new rows (≤ 500 per batch, all-or-nothing validation), single Undo restores | `POST …/rows:batch` (Idempotency-Key) |
| Delete | Single or multi-select delete (≤ 500, all-or-nothing), undo via restore | `DELETE …/rows/{rowId}`, `POST …/rows:batch-delete`, `POST …/rows/{rowId}/restore` |
| Details | Inspector: all fields as a form | `GET …/rows/{rowId}` |
| Comments | Thread with @mentions; edit/delete own; manager can delete any | `GET/POST/PATCH/DELETE …/rows/{rowId}/comments` |
| History | Versions with who/when/what changed; **Restore** a version | `GET …/history`, `POST …/history/{version}/restore` |
| Conflicts | On `409 {conflicts[]}`, **Resolve edit conflict** sheet per field: Keep mine / Take theirs / Merge (text fields show a merged editor) | |
| Live updates | `list.row.*` events update rows in place; cells being edited by someone else show their avatar | realtime |
| Contributors | Status bar popover | `GET …/contributors` |

Validation (required, types, regex, min/max, conditional visibility) runs locally before submission using the schema, and server errors are mapped back to the offending cell.

### 8.6 Views

Kinds: **Table**, **Kanban** (group by a select/priority/person field; drag cards between columns updates the field), **Calendar** (by a date/datetime field; month/week; drag to reschedule), **Gallery** (cards with an image field as cover), **Tree** (hierarchy via a link-to-row field).

Each view stores filters (same rule-group builder as visibility rules), sorting, hidden fields and grouping.

- Personal by default; **Share with everyone** (manager+).
- **Fork to personal view** (`POST …/views/{viewId}/fork`).
- **Make my default** / **Make default for everyone** (`PUT …/views/prefs`, view update).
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

- **Import CSV/TSV into this list:** file picker → column-to-field mapping sheet (auto-match by label) → validation preview of all rows → all-or-nothing (`POST /v1/lists/{id}/import` → job status).
- **Import CSV as new list:** same mapping, but creates fields (Settings → Data import flow, Section 13.9).
- **Export:** CSV, JSON (includes schema) or Markdown (`GET /v1/lists/{id}/export?format=`; large lists become a job, then download).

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
| Messages | Newest at the bottom; scroll up to load older (`?cursor=`); new arrivals appended (`?after=` or realtime). Grouped by sender and day. | `GET /v1/dm/conversations/{id}/messages` |
| Composer | Markdown, ≤ 10,000 chars with counter; ↩ sends, ⇧↩ adds a line. Up to 8 images by button, paste or drag (uploads with `purpose: "dm"`). | `POST …/messages` (Idempotency-Key) |
| Reply | **Reply** on a message quotes it above the composer. | `reply_to_id` |
| Reactions | Emoji picker (and the macOS Character Viewer) on hover or right-click; click a reaction to toggle yours. | `PUT` / `DELETE /v1/dm/messages/{id}/reactions/{emoji}` |
| Typing | "@x is typing…" under the last message. | realtime (G-1) |
| Seen | **Seen** under your latest message once everyone else has read it. | realtime (G-1), read state |
| Read state | Opening or scrolling marks read up to the newest visible message. | `POST /v1/dm/conversations/{id}/read` |
| Edit | **Edit message** on your own messages for 15 minutes after sending; menu item disappears after that with a countdown tooltip. | `PATCH /v1/dm/messages/{id}` |
| Delete for me | Moves the message to your Trash; others keep their copy. | `DELETE /v1/dm/messages/{id}` |
| Trash | **Trash** tab lists your deleted messages (kept 30 days) with **Restore message**. | `GET /v1/dm/messages/deleted`, `POST /v1/dm/messages/{id}/restore` |

> The API also accepts `?for=everyone` from the sender within 15 minutes. The help pages don't describe it, so the app doesn't offer it until the core team confirms it's a supported user feature (`gaps-in-api-docs.md` G-6).

### 9.4 Conversation options

Menu at the top of the conversation (and the Conversation menu):

- **Rename** (groups) — `PATCH /v1/dm/conversations/{id}` title.
- **Mute** / **Unmute** — same endpoint.
- **Report…** — reasons Spam, Harassment or bullying, Hateful conduct, Illegal content, Something else, plus optional details; the sheet explains that reporting lets moderators read the conversation and that staff access is audited (`POST /v1/dm/conversations/{id}/report`).
- **Leave conversation** — confirmation, then `POST /v1/dm/conversations/{id}/leave` (moves it to Trash).
- Participant list with links to profiles.

### 9.5 Notifications

New direct messages update the unread badges and, when push is on, show a macOS banner with an inline **Reply** action (`UNTextInputNotificationAction`) that sends through the same API. Muted conversations don't notify.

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

---

## 11. Notifications

### 11.1 Inbox (`GET /v1/notifications?state=&category=`)

- Sidebar ▸ **Notifications**, toolbar bell popover (latest 20) and Dock badge, all fed by `GET /v1/notifications/unread-count`.
- Filters: **All**, **Unread**, **Mentions**, **Follows**, **Messages & threads**, **Lists & documents**, **Account**; or by single category.
- Grouped rows for digs and pushes ("@a, @b and 3 others dug your message").
- Each row shows the actor, the action, the hydrated IL object (message excerpt, list row, document title) and time. Clicking marks it read and opens the object in the right window: message → thread, row comment → list window with the row selected, document comment → document with the comment focused, follow request → Follow requests, share → the shared item, account standing → Settings → Account, report status → a read-only report summary.
- Actions: **Mark as read / unread**, **Archive** (`PATCH /v1/notifications/{id}`), **Mark all as read** (`POST /v1/notifications/mark-read {before}`), multi-select mark read (`{ids[]}`).

### 11.2 macOS notifications

- With push on (Settings → Notifications), the Mac registers its APNs token (`POST /v1/me/devices`) and shows banners according to the user's channel matrix, pause and quiet hours, which the server applies.
- Banners deep-link with `interlinedlist://` URLs to the same destinations as the inbox. DM banners support inline reply.
- Until Phase 6 (development and beta builds aren't Developer ID–signed), and whenever push isn't available (G-7), the app shows local banners for new unread notifications it finds while running.

---

## 12. Create from…

A single sheet reachable from: message ▸ More actions ▸ **Create list from message**; list ▸ More list actions ▸ **Create from…**; document editor ▸ **Create from…** (uses the selection if present).

1. **Choose result:** A list · A document · A list and a document · A message (saved as a draft).
2. **Preview** (`POST /v1/materialize/preview`) — nothing is created yet.
3. **Edit the preview:** title; for lists rename/retype/show-hide/remove fields and **Add column**, edit cells (first 50 rows editable, rest included as-is); Markdown editor for document/message text. Values that don't fit their type block **Create** and are highlighted. **Back** returns to step 1.
4. **Create** (`POST /v1/materialize`). New list or document opens immediately (list opens if both); a message lands in Drafts and offers **Open in composer**.

Limit pre-check applies. Mapping rules (from the help page) are shown as a hint under each result choice.

---

## 13. Settings (separate window, ⌘,)

Sidebar-style settings window with the same nine sections as the website, in the same order. All changes save immediately (no Apply button) except where a form needs confirmation; failures roll the control back and show an inline error.

### 13.1 Profile (`PATCH /v1/me/profile`, `PUT /v1/me/handle`)

- Display name (writes through to SubstratalApps).
- Avatar: **Change avatar** from file, drag-drop, camera (Continuity Camera), or URL (`POST /v1/me/avatar/uploads` → upload → `…/complete`, `POST /v1/me/avatar/from-url`), **Remove** (`DELETE /v1/me/avatar`). Crop sheet.
- Header image: **Upload header** (`POST /v1/me/header/uploads`).
- Bio: Markdown, ≤ 500 chars, live preview and counter.
- Links: up to 4 (label + URL).
- Pronouns, Location.
- Pinned items: up to 3 messages, lists or documents (picker searching own content).
- Handle: availability check; shows "You can change it again on <date>" (once per 30 days; 429 mapped); explains redirect for 90 days.
- **View my profile on the web** link.

### 13.2 Account

- **Email:** current + pending (`GET /v1/me/email`), verified badge, **Change email** (`POST /v1/me/email`), **Resend verification email**.
- **Password:** current + new (12–128), confirm (`POST /v1/me/password`).
- **Two-factor authentication:** **Set up authenticator app** (`POST /v1/me/mfa/totp`, step-up) → QR code (and copyable secret) → enter code → **Confirm** (`…/confirm`) → **10 recovery codes** shown once with Copy, Save as text file and Print, and a "I have saved these" checkbox before closing. **Turn off** with code or recovery code (`…/disable`).
- **Sessions:** list (`GET /v1/me/sessions`) with device, client kind, location/IP if provided, last active, current-device marker; **Sign out** per session, **Sign out all others** (`POST /v1/me/sessions/revoke-all`).
- **Accounts on this device:** up to 5, **Switch**, **Add account**, **Remove from this Mac**.
- **Push devices:** list/remove (`/v1/me/devices`) — this Mac registers itself when push is enabled (13.5).
- **Account standing** display.
- **Delete account** (danger zone): type handle to confirm, password step-up, explanation (profile removed now, permanently deleted after 7 days, content purged within 30 days, does not cancel Standard) → `POST /v1/me/deletion`. While pending, **Cancel deletion** (`DELETE /v1/me/deletion`). Link to Data export first.

### 13.3 Subscription (`GET /v1/me/plan`, `GET /v1/me/subscription`)

- Current plan (Free / Standard), source (self or organization).
- Usage meters for each Free limit (lists owned, documents owned, scheduled messages) and AI allowance on Standard.
- Free: **Upgrade** → `GET /v1/subscribe/prices` (monthly/yearly) → `POST /v1/subscribe/checkout` (Idempotency-Key) → open checkout URL in the default browser → on return (`interlinedlist://subscribe/return`) `POST /v1/subscribe/confirm` → refresh capabilities.
- Standard: renewal or end date, **Manage billing** → `POST /v1/me/subscription/portal` → open in browser.
- Plan changes reflect immediately after confirm; others within 5 minutes (CapabilityStore refresh).

### 13.4 Preferences (`GET`/`PATCH /v1/me/settings`)

| Setting | Control |
|---|---|
| Theme | Light / Dark / System — applied to the app's `NSApp.appearance`; System follows macOS |
| Time zone | Searchable picker, default = Mac's zone with a "Use Mac's time zone" button |
| Language | Picker (app UI localisation follows; 1.0 ships English, strings catalogued for later) |
| Default message visibility | Public / Followers / Only me |
| Messages per page | Stepper/picker |
| Max message length | 100–5,000, default 666 (`message_soft_limit`) |
| Default timeline | Following / Everything / Mine / Followers |
| Remember the last tab I open | Toggle |
| Show replies in timeline | Toggle |
| Default cross-posting targets | Checkboxes of the accounts already connected on the website (a preference, not account management). LinkedIn page targets are chosen on the website. |
| Show link previews | Toggle |
| Autoplay videos and GIFs | Toggle (also forced off when macOS Reduce Motion is on, with note) |
| Reduced motion | Toggle |

### 13.5 Notifications (`GET`/`PUT /v1/me/notification-preferences`)

- Grid: every category (New follower, Follow request, Follow request approved, Reply, Mention, Digs, Pushes, Scheduled message published, Cross-post failed, Connected account needs attention, Something was shared with you, Share invitation, List row comment or mention, Document comment or mention, Mention in a list row, Mention in a document, Watched items changed, Direct message, Report status update, Account standing change) × channels **In-app**, **Push**, **Email** (Immediately / Daily digest / Off). Defaults match the help table; a **Restore defaults** button.
- **Push notifications on this Mac** (Phase 6; shown disabled with an explanation in beta builds): toggle → request `UNUserNotificationCenter` authorisation → register APNs token (`POST /v1/me/devices`). Unregister on toggle off or sign-out.
- **Pause push notifications** for 1 h / 8 h / 24 h / until tomorrow.
- **Quiet hours** start/end.
- **Daily digest time**.

> Banners while the app is in the background need the Push Notifications entitlement with a Developer ID provisioning profile (Section 15.3), so remote push arrives in Phase 6 with signing. During development and beta the app shows local banners while it's running. Remote push also needs server support for macOS APNs tokens (`gaps-in-api-docs.md` G-7). The inbox itself is Section 11.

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
- A health warning on any account that needs attention, matching the "Connected account needs attention" notification.
- **Manage connected accounts on the website…**, which opens `https://interlinedlist.com` Settings → Integrations in the default browser. When the app becomes active again it refreshes the list.
- A note that these accounts are used only for cross-posting and GitHub-backed lists, never for signing in.

The app still **uses** connected accounts: the composer's Cross-post to options (6.2), cross-post status and Retry (6.11), default cross-posting targets in Preferences (13.4), and choosing a repository for a GitHub-backed list (8.9).

### 13.8 Developer

- **API tokens** (`/v1/me/tokens`): list (name, scopes, last used, expires), **Create token** (step-up) with name, scope checkboxes, expiry 30/90/365 days, and a **For a sync app or CLI** preset (`documents:read`, `documents:write`, name suggestion "Document sync on <Mac name>"). New token shown **once** (`ilp_…`) with Copy and a warning. **Revoke**. Limit 20.
- **Webhooks** (`/v1/me/webhooks`, up to 5): add (URL, events — e.g. `message.*`, `list.row.*`), signing secret shown once, edit, pause/resume, delete, **Send test**, **Rotate secret**, **Delivery history** (30 days) with request/response detail and **Redeliver**.
- **Usage** (`GET /v1/me/usage?since=&until=&group_by=token|route`): charts of API calls by token and by route, AI and storage usage (Swift Charts).
- Link to the API reference.

### 13.9 Data

- **Export** (`POST /v1/exports`, Idempotency-Key): What to include (Messages, Lists (schema), List rows, Documents, Follows, Bookmarks, Blog posts) — with per-kind counts from `GET /v1/exports/counts`; Format (CSV / JSON / Markdown — Markdown disables Follows and Bookmarks with explanation); Scope (Mine / Shared with me / Everything); **Also include my SubstratalApps account data**; **Start export**. Recent exports list (`GET /v1/exports`) with status, kept 7 days; **Get link** (`GET /v1/exports/{id}`, 24 h URL) → download with `URLSession` to a save-panel location, progress in the window and in the Dock tile. Local notification when ready.
- **Import** (`POST /v1/imports` after media upload with `purpose: "import"`): CSV/TSV → new list; zip of Markdown → documents; Mastodon archive (`.zip`, `.tar.gz`, `.tgz`) → messages (private by default); Bluesky repository (`.car`) → messages. Job status polling (`GET /v1/imports/{id}`) with "created what fits / skipped N" summary for Free limits.

---

## 14. Blog (read-only)

Purpose: reading, not writing. No create, edit or delete in this tab.

| Screen | API |
|---|---|
| **InterlinedList blog** index (title, hero, excerpt, date, tags, author) | `GET /v1/blog` |
| Official post reader | `GET /v1/blog/{slug}` |
| **My blog** index (my published and scheduled posts, read-only; "Edit in Documents" opens the source document) | `GET /v1/users/{me}/blog` |
| Any member's blog (from a profile or a link) | `GET /v1/users/{id}/blog`, `GET /v1/users/{handle}/blog/{slug}` |
| Tag pages | filter by tag from post tags |

Reader view: comfortable measure, rendered Markdown with images, hero image + alt text, author byline linking to profile, published date, tags, **Open on the web**, **Copy link**, **Share…**, **Copy RSS / Atom feed URL** (`/@handle/blog/rss.xml`, `?format=atom`). Text size controls (⌘+ / ⌘−). Respects light/dark.

Subscribing to a blog by email (`POST /v1/blog/subscribe`) is offered as one **Subscribe by email…** button (double opt-in by email). It doesn't create or edit blog content, so it fits the read-only brief; `decisions.md` D-11 tracks whether to keep it.

---

## 15. Security, privacy and entitlements

### 15.1 App Sandbox (enabled, even though we are not on the App Store)

| Entitlement | Why |
|---|---|
| `com.apple.security.app-sandbox` | Defence in depth; also keeps all app data in one container. |
| `com.apple.security.network.client` | REST API, WebSocket, S3/CloudFront media. |
| `com.apple.security.files.user-selected.read-write` | Import, export, attachments, save panels. |
| `com.apple.security.files.downloads.read-write` | Saving export archives to Downloads by default. |
| `com.apple.security.files.bookmarks.app-scope` | Later: document folder sync (7.13). |
| `com.apple.security.device.camera` | Optional: Continuity Camera avatar capture. |
| `com.apple.developer.aps-environment` (`production`) | Push notifications. Added in Phase 6, since it requires a Developer ID provisioning profile. |
| `keychain-access-groups` | Own group only. |

No `network.server`, no temporary exceptions, no Apple Events automation.

### 15.2 Data handling

- Tokens in Keychain; cache in the sandbox container (`~/Library/Containers/com.compositecode.interlinedlist/`).
- Cache is encrypted at rest by FileVault/APFS; additionally, document and DM-adjacent content is never written to logs or crash reports.
- Sign-out deletes that account's cache store and Keychain item.
- No third-party analytics or crash SDKs in 1.0. Crash reports via Apple's standard mechanism only.
- Privacy manifest (`PrivacyInfo.xcprivacy`) declaring required-reason APIs (e.g. `UserDefaults`, file timestamps) — good practice outside the App Store too.

### 15.3 Code signing

**Development and beta (Phases 0–5):** no Apple Developer ID signing. Xcode builds use **Sign to Run Locally** (ad-hoc), with App Sandbox and Hardened Runtime switched on from the start so nothing changes in behaviour when real signing arrives. Each developer and beta tester builds and runs the app from source in Xcode. Remote push isn't available in these builds.

**Distribution (Phase 6):**

- **Developer ID Application** certificate for the `.app`, **Developer ID Installer** certificate for the `.pkg` (team: CompositeCode's Apple Developer account).
- Hardened Runtime on, no exceptions.
- Developer ID provisioning profile embedded (needed for push).

---

## 16. Distribution: `.pkg` installer and Trash uninstall

> **Not part of the beta.** This section describes Phase 6, which starts once the app has run well in beta. The installer will be published on [interlinedlist.com](https://interlinedlist.com); the page and timing aren't decided yet (`decisions.md` D-20). Until then there is no signing, notarization or installer work.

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

- Semantic version `MAJOR.MINOR.PATCH` in `CFBundleShortVersionString`; monotonically increasing build number in `CFBundleVersion`.
- During beta, versions are git tags on `CompositeCode/il_macos` (`v0.x.y-beta.n`) so testers can check out and build a known version.
- From Phase 6, the notarized `.pkg` and its SHA-256 are published on interlinedlist.com (page to be decided).
- Phase 7: Sparkle 2 appcast hosted alongside the installer on interlinedlist.com; updates are EdDSA-signed and notarized.

### 16.4 CI (GitHub Actions, macOS runner)

- On every push and PR, from Phase 0: unsigned build, unit tests, snapshot tests, SwiftLint, OpenAPI drift check (fetch `openapi.json`, diff against the vendored copy, fail with a summary if endpoints used by the app changed).
- From Phase 6, on tag `v*` (non-beta): archive, sign, `pkgbuild`/`productbuild`, notarize, staple, and stage the `.pkg` for publishing on interlinedlist.com. Signing identities and the notary API key live in GitHub encrypted secrets and a temporary keychain.

---

## 17. Delivery plan

The work runs in three stages: **build** the features (Phases 0–4), **run in beta** (Phase 5), then **sign, package and distribute** (Phase 6, which is 1.0). Phases 0–5 produce development builds from source only: no Apple signing, notarization or installer. Every phase ends with CI green and a tagged build that the team can check out and run.

| Phase | Scope | Exit criteria |
|---|---|---|
| **0 — Foundations** | Xcode project and packages, OpenAPI request generation and hand-written response models, `ILClient` (auth, refresh, errors, idempotency, ETags, pagination), Keychain, SwiftData cache, Outbox, CapabilityStore, `RealtimeTransport` with the polling implementation, sign-in / 2FA / sign-up / handle / verify email / forgot password, multiple accounts, main window and Settings window shells, unsigned CI build and tests on GitHub Actions | The app builds from a fresh clone with one Xcode build, runs locally, signs in with 2FA and shows the user's handle; CI is green |
| **1 — Messages and People** | Section 6 (timelines, composer with media/alt text/tags/CW/schedule/cross-post targets, drafts, scheduled, threads, every message action, edit and history, delete with cross-posted copies, report, bookmarks, tags, search) and Section 10 (profiles, follow and requests, Explore, Who to follow, mute, block, report) | Section 19 Messages and People checklists pass against production |
| **2 — Documents** | Section 7: browser, folders, templates, editor with toolbar and autosave (first-release save path), comments, versions, sharing and links, trash, export and print, publish / update / unpublish as a blog post, Create from a document | Section 19 Documents checklist; no data loss in offline and conflict tests |
| **3 — Lists** | Section 8: overview modes, create (build / template / AI / CSV), fields and rule builder, grid editing at 50,000 rows, form, paste, import and export, row details / comments / history, conflict resolution, all five view kinds, folders, child lists, connections, sharing, watching, GitHub-backed lists, templates, duplicate, transfer, delete and restore | Section 19 Lists checklist; a 50,000-row list scrolls at 60 fps on an M1 and edits round-trip in < 300 ms p95 on broadband |
| **4 — Direct messages, Notifications, Create from…, Blog, Settings** | Section 9, Section 11 (inbox and local banners), Section 12, Section 14, and all of Section 13 (Profile → Data, with Integrations view-only) | Section 19 checklists for every area; **feature-complete beta** tagged `v0.9.0-beta.1` |
| **5 — Beta operation** | The team uses the app daily against production, built from source. Fix bugs, tune performance, VoiceOver and keyboard-only audit, polish menus and shortcuts, check memory and battery use, cover new API behaviour as the core team answers `gaps-in-api-docs.md`. Issues tracked in GitHub Issues on this repo. | The owner judges the beta stable for daily use; no open data-loss or crash bugs; accessibility audit passes |
| **6 — Sign, package and distribute (1.0)** | Apple Developer ID signing, Developer ID provisioning profile, remote push notifications (G-7), notarization, the `.pkg` installer (Section 16), Trash-uninstall verification on a clean Mac, release CI job, and publishing the installer on interlinedlist.com | A notarized `.pkg` downloaded from interlinedlist.com installs on a clean Mac, runs, and uninstalls by dragging to the Trash; **1.0 released** |
| **7 — After 1.0** | WebSocket realtime once G-1 is answered (live timeline, typing indicators and live Seen in DMs, live list rows), live document co-editing with cursors (Yjs via y-crdt), Sparkle auto-updates, universal links (G-9), Quick Look and Services, opt-in Spotlight indexing of own documents and lists, localisation | Two Macs co-edit a document with no divergence; update from 1.0 → 1.x via Sparkle keeps Trash uninstall working |
| **Later** | Desktop folder sync for documents (7.13), widgets, Shortcuts / App Intents ("Post a message", "Add row to list") | — |

### 17.1 Risks

| Risk | Mitigation |
|---|---|
| Realtime transport undocumented (G-1) | Polling implementation behind `RealtimeTransport` ships in 1.0; nothing in 1.0 is blocked. DM typing and live Seen wait for G-1. |
| Success responses undocumented for most operations (G-2) | Hand-written response models from recorded fixtures, contract tests against production, and an OpenAPI drift check in CI. |
| y-crdt Swift bindings maturity and matching the web editor's Markdown ↔ Y.Text mapping | Live co-editing is post-1.0; spike it early in Phase 7. The 1.0 save path relies on the server merging Markdown into the Yjs document. |
| macOS push for a Developer ID app (G-7) | Local banners while the app runs through beta; remote push is added with signing in Phase 6. |
| Grid performance at 50,000 rows | `NSTableView` with server-side filter/sort and paged loading; performance tests in CI on Apple silicon. |

Open questions and pending decisions are tracked in [`decisions.md`](decisions.md); API documentation gaps in [`gaps-in-api-docs.md`](gaps-in-api-docs.md).

---

## 18. Testing and quality

- **Unit tests:** `ILClient` (refresh races, idempotency key reuse, If-Match, error mapping), schema validation and visibility-rule evaluation (table-driven from the help page's operator table), Markdown toolbar transforms, CSV/TSV paste parsing, limit pre-checks.
- **Contract tests:** decode recorded fixtures for every endpoint the app uses; nightly job against a test account on production (read-only operations plus create-then-delete of own content).
- **UI tests (XCUITest):** sign-in + 2FA, compose/edit/delete message (including a cross-posted one), follow/unfollow, start a DM / send / edit within 15 min / delete for me / restore, open a notification to its target, create/edit/delete document, create list → add field → add rows → change type with Check rows → delete/restore.
- **Snapshot tests:** key views in light/dark, Free/Standard, restricted standing, unverified email.
- **Performance:** 50k-row list load and scroll, 2 MB document open and typing latency (< 16 ms per keystroke), timeline with 1,000 messages.
- **Accessibility:** VoiceOver labels for every control and media alt text, full keyboard operation, Dynamic Type–style text size scaling, Increase Contrast, Reduce Motion.
- **Packaging test (Phase 6):** on a clean macOS 15 VM — install the `.pkg`, launch, sign in, quit, drag to Trash, confirm no running processes, no LaunchAgents, nothing under `/Library` or `~/Library/LaunchAgents`.

---

## 19. Parity checklist (source of truth for "done")

A feature is complete when every website capability below exists in the app. Each row maps to the help page it came from.

**Messages** — compose with Markdown, links, @mentions, #tags, extra tags (≤ 10), images (≤ 8) or video (1) with alt text, visibility (Public/Followers/Only me), length counter with per-user limit and per-network limit, auto-thread preview, schedule, content warning, cross-post targets, drafts (autosave, edit, publish, delete), scheduled (change time, change targets, publish now, cancel → draft), timeline tabs (Following/Everything/Mine/Followers), show-replies preference, follow hashtag, reply, nested threads (6 levels + continue), dig/undo, push/unpush, push & comment, bookmark, copy link, copy embed code, edit (text/CW/visibility narrowing) with edited badge and history, edit cross-posted copies where supported, delete (always deletes cross-posted copies) with failed-delete retry, report (6 reasons + details, re-report updates), posting rate limits, create list from message.

**Documents** — tabs My documents/Shared with me/Trash, search title+content, new document (title, folder, visibility, start from blank/template), Free limit 5, WYSIWYG Markdown with full toolbar + undo/redo, images by paste/drag/insert, autosave with Saving/Saved/Not saved, real-time co-editing with cursors (Phase 7, after 1.0), comments (quote selection, reply, resolve/reopen, show resolved), versions (automatic, named, view, restore), folders (new, nested, ≤ 80 chars, move, rename, share, export zip, delete), trash + restore, `_templates` + add default templates, visibility (Private/Link/Public), share by handle/email with Viewer/Commenter/Editor/Manager, share links with expiry and password, folder sharing, export Markdown/HTML, print/PDF, publish/update/unpublish as blog post, create from document/selection.

**Lists** — filters My/Shared/Watching/Deleted/All, overview as Cards/Data grid/Tree/Entity diagram, new list via Build fields/From a template/Describe it (AI), title/description/visibility/folder/parent, import CSV, Free limit 1, fields (add/edit/reorder/archive/restore; label, type, required, hidden, placeholder, help text, default, validation, conditional visibility), non-destructive type change with Check rows, 21 field types, rows by cell editing/arrow keys/Alt+↑↓/form with Add another/paste TSV with undo/CSV import all-or-nothing, row details/comments with @mentions/history with restore, edit conflict resolution (mine/theirs/merge), live changes, views Table/Kanban/Calendar/Gallery/Tree with filters/sort/hidden fields/grouping, shared vs personal views, fork, my default/default for everyone, folders (≤ 80 chars, unique, delete moves up), child lists with breadcrumbs, connections, settings, duplicate, save as template, transfer ownership, delete/restore, share roles + links + revoke + folder sharing, public page + RSS, watch, GitHub-backed lists with refresh, export CSV/JSON/Markdown, 50,000-row limit, 200-field limit.

**Direct messages** — inbox and trash, unread badge, new message limited to people you can message, one-to-one (de-duplicated) and group (≤ 32, optional name), Markdown ≤ 10,000 chars, up to 8 images, reply to a message, emoji reactions, typing and Seen (when realtime is available), edit within 15 minutes, delete for me, restore from trash (30 days), rename group, mute/unmute, report with 5 reasons, leave.

**People** — profile with header, avatar, bio, links, pronouns, location, pinned items, counts, Follows you badge, tabs for posts/followers/following/lists/documents/blog; follow, request to follow, unfollow, withdraw request; approve/reject follow requests; remove follower; Explore; Who to follow; people search; mute, block, unblock, report.

**Notifications** — inbox with every category, unread count, filters, open target, mark read/unread, archive, mark all read, macOS banners and deep links.

**Blog (read-only)** — official blog index and posts, member blog index and posts, tag filtering, RSS/Atom links.

**Settings** — Profile (display name, avatar, header, bio ≤ 500, 4 links, pronouns, location, 3 pinned items, handle with 30-day rule), Account (email, password, 2FA with recovery codes, sessions, accounts on this device ≤ 5, delete/cancel deletion), Subscription (plan, usage, upgrade, manage billing), Preferences (theme, time zone, language, default visibility, messages per page, max length, default timeline, remember tab, show replies, default cross-post targets, link previews, autoplay, reduced motion), Notifications (category × in-app/push/email grid, email immediate/digest/off, push on this device, pause, quiet hours, digest time), Privacy & Safety (private account, who can message, who can mention, discoverability, noindex, blocked, muted, muted words with duration and whole word), Integrations (view-only list with health, plus a link to manage accounts on the website), Developer (tokens with scopes and expiry ≤ 20, webhooks ≤ 5 with deliveries and redeliver, usage), Data (export with content/format/scope, recent exports, import CSV/Markdown zip/Mastodon/Bluesky).
