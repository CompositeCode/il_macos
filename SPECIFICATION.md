# InterlinedList for macOS — Application Specification

| | |
|---|---|
| **Project** | `il_macos` — native macOS client for [InterlinedList](https://interlinedlist.com) |
| **Status** | Draft v1 specification |
| **Date** | 2026-11-30 |
| **Owner** | Adron Hall (CompositeCode) |
| **Sources** | [interlinedlist.com/help](https://interlinedlist.com/help) (all 20 topics), [interlinedlist.com/developers](https://interlinedlist.com/developers), and the public OpenAPI 3.1 document at `https://interlinedlist.com/v1/openapi.json` (API 1.0.0) |

---

## 1. Purpose and scope

Build a native macOS application that gives InterlinedList members the same create, read, update and delete capabilities they have on the website for the three core features — **Messages**, **Documents** and **Lists** — plus a read-only **Blog** reader and the complete **Settings** area. The app talks only to the public InterlinedList REST API (`https://interlinedlist.com/v1`). It does not scrape the website.

### 1.1 In scope (v1)

| Area | Level of support |
|---|---|
| Messages | Full parity: compose, reply, quote, push, dig, bookmark, schedule, drafts, edit (with history), delete, report, cross-post, media, timelines, threads, tags |
| Documents | Full parity: create (blank or template), Markdown editing with toolbar, autosave, folders, trash, templates, versions, comments, sharing, export, publish to blog |
| Lists | Full parity: create (build / template / AI / CSV), fields and schema, rows (grid, form, paste, import), row details/comments/history, conflict resolution, views (Table, Kanban, Calendar, Gallery, Tree), folders, child lists, connections, sharing, watching, GitHub-backed lists, export, templates, duplicate, transfer, delete/restore |
| Create from… | Full parity across messages, lists, documents and selections |
| Blog | **Read only.** Official InterlinedList blog and members' blogs; index, tag pages, post reader |
| Settings | Full parity: Profile, Account, Subscription, Preferences, Notifications, Privacy & Safety, Integrations, Developer, Data |
| Authentication | Sign up, sign in, two-factor, recovery codes, email verification, password reset, multiple accounts on this device |

### 1.2 Out of scope (v1)

These exist on the website but are not core to this release. The architecture must not preclude them, and Section 14 places them on the roadmap.

- Direct messages (`/v1/dm/*`)
- People browsing, Explore and Who-to-follow as standalone screens (the minimum needed by Messages — opening a profile from a message, following, muting, blocking — **is** in scope, see 6.10)
- The in-app notification inbox (notification **preferences** are in scope under Settings)
- Writing or editing blog posts in a blog-specific UI (publishing a document stays in Documents; see 7.12)
- Admin / moderator tools (`/v1/admin/*`)
- Mac App Store, TestFlight, Homebrew cask or any distribution other than a signed `.pkg`

### 1.3 Goals

1. Feel like a Mac app, not a wrapped web page: sidebar navigation, toolbars, menus, keyboard shortcuts, multiple windows, drag and drop, Services, Quick Look, native text editing, system light/dark appearance.
2. Never lose user work: autosave, offline drafts, conflict handling that mirrors the server's own rules (If-Match, `409 conflicts[]`, sync conflicts).
3. Respect every server-side limit and plan rule and surface them before the user hits them, using `/v1/limits`, `/v1/me/plan` and `/v1/me/capabilities` rather than hard-coded numbers.
4. Install with a standard `.pkg`; uninstall by dragging the app to the Trash.

### 1.4 Non-goals

- No embedded `WKWebView` for core features. A web view is acceptable only for hand-off flows that the API delegates to the browser (billing portal, OAuth for X/Bluesky account linking, checkout) and those open in the user's default browser, not inside the app.
- No background daemons, launch agents, privileged helpers, kernel or system extensions.

---

## 2. Platform and technology

| Decision | Choice | Rationale |
|---|---|---|
| Minimum OS | macOS 15 Sequoia | Modern SwiftUI (`Table`, `Inspector`, `NavigationSplitView`, `@Observable`, SwiftData) without excluding most current Macs. Re-evaluate to macOS 26 if it simplifies the editor work. |
| Architectures | Universal (arm64 + x86_64) | Intel Macs still run Sequoia. |
| Language | Swift 6, strict concurrency | Data-race safety for a heavily async networking app. |
| UI | SwiftUI first; AppKit via `NSViewRepresentable` for the Markdown editor (`NSTextView` / TextKit 2) and the high-volume list data grid (`NSTableView`) | SwiftUI `Table` is fine for views up to a few thousand rows; list rows go up to 50,000 and need cell-level editing, arrow-key navigation, Alt+↑/↓ row moves and paste. |
| Networking | `URLSession` + `async/await`; `URLSessionWebSocketTask` for realtime | No third-party HTTP dependency needed. |
| API client | Generated from `openapi.json` with **swift-openapi-generator** (Apple), wrapped by a hand-written `ILClient` facade | Keeps 298 endpoints in sync with the server; the facade adds auth, idempotency keys, ETag/If-Match, pagination and error mapping. |
| Local cache | SwiftData (one store per signed-in account) | Offline reading, fast launch, drafts that survive a crash. |
| Secrets | Keychain (`kSecClassGenericPassword`, access group = app's own) | Device access and refresh tokens never touch disk in plain text or `UserDefaults`. |
| Collaborative editing | **Phase 1:** non-collaborative writes via `PUT /v1/documents/{id}/content` + If-Match. **Phase 2:** Yjs interop via the y-crdt (Yrs) Swift bindings against `GET /state` and `POST /updates` | The server stores documents as Yjs. Shipping full live co-editing first would block the whole Documents feature on CRDT work; Phase 1 is still safe because the server merges Markdown writes into the Yjs doc. |
| Markdown rendering (read) | swift-markdown (Apple) → `AttributedString`, with a small HTML-free renderer | Messages, blog posts, bios and comments are lightweight Markdown. |
| Packages | Swift Package Manager only | No CocoaPods/Carthage. |
| Updates | Sparkle 2 (Phase 4), EdDSA-signed appcast, updates delivered as notarized, signed `.pkg` or app archive | Keeps auto-update without the App Store; Sparkle installs nothing outside the app bundle, so Trash-uninstall still works. |

### 2.1 Identifiers

| Item | Value (proposed) |
|---|---|
| Product name | InterlinedList |
| Bundle ID | `com.compositecode.interlinedlist` |
| URL scheme | `interlinedlist://` (the API's native account-linking flow already expects it — see 9.7) |
| Universal links | `https://interlinedlist.com/@handle/…` opened in-app when possible (Phase 3; requires the site's `apple-app-site-association`) |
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
│   Messages │ Documents │ Lists │ CreateFrom │ Blog │ Settings │ Auth│
│   (Views + @Observable view models, one module per feature)        │
├──────────────────────────────────────────────────────────────────┤
│  Domain services                                                  │
│   MessageService  DocumentService  ListService  MediaService       │
│   SharingService  ExportImportService  AIService  CapabilityStore  │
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
    ILAPI/                   # openapi.json + swift-openapi-generator plugin; generated types
    ILCore/                  # ILClient facade, auth, token refresh, errors, pagination, idempotency, realtime
    ILPersistence/           # SwiftData models, cache policies, outbox
    ILDesign/                # shared components: Markdown renderer, avatar, badges, limit meters, share sheet
    Features/
      ILMessages/
      ILDocuments/
      ILLists/
      ILCreateFrom/
      ILBlog/
      ILSettings/
      ILAuth/
  Packaging/                 # pkg scripts, distribution.xml, component plist, notarization
  Tests/                     # unit, snapshot, UI tests
  SPECIFICATION.md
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

1. `POST /v1/realtime/ticket` with the channels the current windows need (≤ 50), e.g. the user channel and `/doc/{id}` for open documents.
2. Open a WebSocket to the realtime endpoint returned with the ticket; renew the ticket before expiry and on reconnect (exponential back-off, max 60 s).
3. Route events to services: `message.created/updated/deleted`, `list.row.created/updated/deleted`, document updates, `ai.delta` / `ai.done`, `link_preview.ready`, unread counts.
4. When realtime is down, fall back to polling the cheapest endpoints (`/v1/timeline/updates`, list `rows?since`, document `versions`) every 60 s while the relevant window is visible.

> **Open item:** the OpenAPI document names the ticket endpoint and channels but not the socket URL or frame format. Confirm with the InterlinedList backend before Phase 2 (see Section 15).

### 3.4 Outbox

A persisted queue (SwiftData) of pending mutations with their idempotency keys and ETags. It drains in order per resource when connectivity returns. A mutation that comes back as a conflict is moved to a **Conflicts** list surfaced in the affected window (document, row) rather than being retried blindly.

### 3.5 Capabilities and limits

`CapabilityStore` loads at sign-in and refreshes every 5 minutes and after any plan-related action:

- `GET /v1/me/capabilities` → `access`, `plan`, `standing`, `email_verified`, `limits`, `can.*`
- `GET /v1/me/plan` → Free limits and current usage (lists owned 1, documents owned 5, scheduled messages 2 on Free)
- `GET /v1/limits` → fair-use limits and accepted media formats (the only source of truth for formats)
- `GET /v1/ai/status` → AI availability and remaining daily quota

Every create action checks `CapabilityStore` **before** opening its sheet. If the user is at a limit, the sheet opens in an explanatory state with an **Upgrade** button (Section 10.3) instead of failing at submit, matching the website's "says so before you start" behaviour.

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

BLOG
  InterlinedList blog
  My blog
  Followed authors (Phase 3)
```

Settings is not in the sidebar; it opens in its own window (⌘,) per macOS convention.

**Toolbar (context-sensitive):** New (message/document/list depending on section), Search (⌘F scoped to the current section; ⌥⌘F global via `GET /v1/search`), Create from…, Share, Inspector toggle, account standing / offline indicator.

### 4.2 Additional windows

| Window | Opened by | Notes |
|---|---|---|
| Composer | ⌘N in Messages, Reply, Quote ("Push & Comment") | Floating panel option; multiple composers allowed. |
| Document editor | Double-click a document | One window per document; tabs allowed (`NSWindow.tabbingMode = .preferred`). |
| List window | Double-click a list | One window per list; tabs allowed. |
| Row detail | Open a row | Sheet in the list window, or its own window with ⌥ double-click. |
| Thread | Open a message | Message detail with nested replies. |
| Blog post reader | Open a post | Reader-style window. |
| Settings | ⌘, | Sidebar-style settings window (Section 10). |

State restoration: open windows, selected sidebar item, scroll positions and the last timeline tab (if *Remember the last tab I open* is on) are restored at launch.

### 4.3 Menus and keyboard shortcuts

| Menu | Items (shortcut) |
|---|---|
| File | New Message ⌘N · New Document ⇧⌘N · New List ⌥⌘N · New Folder ⇧⌘F · Import… ⇧⌘I · Export… ⇧⌘E · Print / PDF ⌘P · Close ⌘W |
| Edit | Undo/Redo · Cut/Copy/Paste · Paste as Rows (in lists) · Find ⌘F · Find Everywhere ⌥⌘F |
| Format (documents) | Heading 1–3 ⌘1–⌘3 · Bold ⌘B · Italic ⌘I · Strikethrough ⇧⌘X · Inline code ⌘E · Link ⌘K · Quote ⌘' · Bulleted ⇧⌘8 · Numbered ⇧⌘7 · Task list ⇧⌘9 · Code block ⌥⌘C · Horizontal rule · Insert table · Insert image |
| Message | Post ⌘↩ · Reply ⌘R · Dig ⌘D · Push ⇧⌘R · Push & Comment · Bookmark ⌘⇧B · Copy Link · Copy Embed Code · Edit · Delete ⌘⌫ · Report… |
| List | Add Row ⌘↩ · Fields… ⌥⌘F · New View · Move Row Up/Down ⌥↑/⌥↓ · Refresh from GitHub · Share… · Watch |
| View | Timeline tabs ⌘1–⌘4 (Messages) · List view kinds · Show Inspector ⌥⌘I · Show Sidebar ⌃⌘S |
| Window | standard + Merge All Windows |
| Help | InterlinedList Help (opens `https://interlinedlist.com/help`) · Fair-use limits · Report a problem |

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
| Options ▸ Cross-post to | Checkboxes per connected account, initialised from default targets; LinkedIn targets (profile / company pages). Disabled for non-public visibility, with explanation. | `/v1/integrations`, `/v1/integrations/linkedin/targets` |
| Post | ⌘↩. Generates `Idempotency-Key`. On 201, shows per-network syndication status. Respects posting rate (30/h, 300/day) by surfacing 429s clearly. | `POST /v1/messages` |
| Drafts | Autosave every 2 s of idle typing and on window close, locally first, then server. | `POST /v1/me/drafts`, `PATCH /v1/me/drafts/{id}` |

Reply mode (`kind: reply`, `parent_id`) and quote mode (`kind: quote`, `subject_id`, shows the quoted message; public only) reuse the same composer.

### 6.3 Drafts (`/v1/me/drafts`)

List with preview and last-edited time. Open → composer. **Publish**, **Schedule…**, **Delete** (with confirmation). Drafts don't count toward plan limits.

### 6.4 Scheduled (`GET /v1/me/scheduled`)

Grouped by day in the user's time zone. Per item: **Change time…**, **Change cross-post accounts…** (`PATCH /v1/messages/{id}`), **Publish now** (`POST /v1/messages/{id}/publish-now`), **Cancel** → returns to Drafts (`POST /v1/messages/{id}/unschedule`). Slot meter at the top. Optional calendar presentation (Phase 3).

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
| Create list from message / Create from… | | Section 9 |
| Edit | Author | Section 6.6 |
| Delete | Author | Section 6.7 |
| Report… | Others' messages | `POST /v1/messages/{id}/report` — reasons Spam, Harassment, Misinformation, Inappropriate, Illegal, Other + optional details; re-reporting updates the earlier report |
| Mute / Block / Report @handle | Others | Section 6.10 |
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

Confirmation sheet: "Delete removes the message now and purges it after 30 days. Replies stay under a deleted placeholder." For cross-posted messages, show which networks have copies. `DELETE /v1/messages/{id}`.

> **Discrepancy to resolve:** the help text says the user chooses whether to keep or delete cross-posted copies; the API summary says "cross-posted copies are always deleted too." The app follows the API and shows the networks that will be affected; revisit if the API adds a choice parameter. Copies that fail to delete are listed under Messages ▸ Cross-post issues (`GET /v1/me/syndication/failed-deletes`).

### 6.8 Threads

`GET /v1/messages/{id}/thread` → ancestors, the message, replies as a tree to depth 6; **Continue thread →** opens the deeper subtree in place. `GET /v1/messages/{id}/replies` pages direct replies oldest first. Collapsible branches; keyboard navigation (↑/↓ between messages, ←/→ collapse/expand).

### 6.9 Bookmarks, tags, search

- Bookmarks: `GET /v1/me/bookmarks` (with folders if returned).
- Tag page: `GET /v1/tags/{tag}/messages`, **Follow / Unfollow** (`PUT`/`DELETE /v1/me/tag-follows/{tag}`), followed tags list in sidebar, trending tags (`GET /v1/tags/trending?window=`).
- Search: `GET /v1/search?type=messages|people|tags|lists|documents` with operator support (`from:@handle`, etc.) passed through verbatim.

### 6.10 Minimum people support (needed by Messages)

- Profile sheet from any avatar/handle: `GET /v1/users/{idOrHandle}`, their posts (`GET /v1/users/{id}/messages?kind=posts|replies|media|dug`), counts, **Follows you** badge.
- **Follow / Request to follow / Requested / Following / Unfollow**: `POST`/`DELETE /v1/users/{id}/follow`.
- **Mute** (with optional duration), **Block**, **Report @handle**: `PUT /v1/me/mutes/{id}`, `PUT /v1/me/blocks/{id}`, `POST /v1/users/{id}/report`.
- Incoming follow-request count badge and approve/reject (`/v1/me/follow-requests*`), since private accounts are a Settings feature.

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

**Phase 1 save path:** `GET /v1/documents/{id}` (metadata + Markdown + ETag) → `PUT /v1/documents/{id}/content {markdown}` with `If-Match`. On `412`/`409`, fetch the server copy and show a side-by-side merge sheet (Keep mine / Take theirs / Merge manually). Realtime document events trigger a "This document was changed by @x — Reload" bar when the user has no unsaved changes, and the merge sheet when they do.

**Phase 2 live collaboration:** load `GET /v1/documents/{id}/state` (binary Yjs), bind the TextKit buffer to a Y.Text via y-crdt, send `POST /v1/documents/{id}/updates` batches (≤ 256 KB), subscribe to `/doc/{id}` for others' updates and awareness (remote cursors and selections coloured per collaborator with name flags). Offline edits merge when reconnected, as on the web.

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

In the editor toolbar and Edit menu; uses the current selection if there is one (Section 9).

### 7.12 Publish to blog (document action)

Publishing is a **document** capability on the website, so it lives in the document window, not the Blog tab. Owner only, verified email required.

**Publish** sheet: Address (slug, `^[a-z0-9][a-z0-9-]{0,119}$`, live preview of `/@handle/blog/<slug>`), Excerpt (≤ 500), Tags (≤ 10, comma-separated), Publish at (empty = now; date/time picker in user's time zone), Hero image + alt text, **Post an announcement message**, **Cross-post the announcement to my connected accounts** → **Publish** / **Schedule** (`POST /v1/documents/{id}/publish`).

On a published document the button reads **Blog post** and opens **Blog post settings** (same fields, **Update**) and **Unpublish** (`DELETE /v1/documents/{id}/publish`). Warning that publishing makes the document public.

### 7.13 Sync with the desktop file system (Phase 3, optional)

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

Created from New list when GitHub is connected (Settings → Integrations): pick org/repo (`GET /v1/integrations/github/orgs`, `/repos`), fixed field set. **Refresh from GitHub** (`POST /v1/lists/{id}/sync`). Deleting a row closes the issue; restoring reopens it (warn in the confirmation). Label and assignee pickers use `/labels` and `/assignees`.

### 8.10 Import and export

- **Import CSV/TSV into this list:** file picker → column-to-field mapping sheet (auto-match by label) → validation preview of all rows → all-or-nothing (`POST /v1/lists/{id}/import` → job status).
- **Import CSV as new list:** same mapping, but creates fields (Settings → Data import flow, Section 10.9).
- **Export:** CSV, JSON (includes schema) or Markdown (`GET /v1/lists/{id}/export?format=`; large lists become a job, then download).

### 8.11 Delete and restore

Delete list (owner) → Deleted filter → **Restore** (`POST /v1/lists/{id}/restore`, counts toward Free limit, checked first).

---

## 9. Create from…

A single sheet reachable from: message ▸ More actions ▸ **Create list from message**; list ▸ More list actions ▸ **Create from…**; document editor ▸ **Create from…** (uses the selection if present).

1. **Choose result:** A list · A document · A list and a document · A message (saved as a draft).
2. **Preview** (`POST /v1/materialize/preview`) — nothing is created yet.
3. **Edit the preview:** title; for lists rename/retype/show-hide/remove fields and **Add column**, edit cells (first 50 rows editable, rest included as-is); Markdown editor for document/message text. Values that don't fit their type block **Create** and are highlighted. **Back** returns to step 1.
4. **Create** (`POST /v1/materialize`). New list or document opens immediately (list opens if both); a message lands in Drafts and offers **Open in composer**.

Limit pre-check applies. Mapping rules (from the help page) are shown as a hint under each result choice.

---

## 10. Settings (separate window, ⌘,)

Sidebar-style settings window with the same nine sections as the website, in the same order. All changes save immediately (no Apply button) except where a form needs confirmation; failures roll the control back and show an inline error.

### 10.1 Profile (`PATCH /v1/me/profile`, `PUT /v1/me/handle`)

- Display name (writes through to SubstratalApps).
- Avatar: **Change avatar** from file, drag-drop, camera (Continuity Camera), or URL (`POST /v1/me/avatar/uploads` → upload → `…/complete`, `POST /v1/me/avatar/from-url`), **Remove** (`DELETE /v1/me/avatar`). Crop sheet.
- Header image: **Upload header** (`POST /v1/me/header/uploads`).
- Bio: Markdown, ≤ 500 chars, live preview and counter.
- Links: up to 4 (label + URL).
- Pronouns, Location.
- Pinned items: up to 3 messages, lists or documents (picker searching own content).
- Handle: availability check; shows "You can change it again on <date>" (once per 30 days; 429 mapped); explains redirect for 90 days.
- **View my profile on the web** link.

### 10.2 Account

- **Email:** current + pending (`GET /v1/me/email`), verified badge, **Change email** (`POST /v1/me/email`), **Resend verification email**.
- **Password:** current + new (12–128), confirm (`POST /v1/me/password`).
- **Two-factor authentication:** **Set up authenticator app** (`POST /v1/me/mfa/totp`, step-up) → QR code (and copyable secret) → enter code → **Confirm** (`…/confirm`) → **10 recovery codes** shown once with Copy, Save as text file and Print, and a "I have saved these" checkbox before closing. **Turn off** with code or recovery code (`…/disable`).
- **Sessions:** list (`GET /v1/me/sessions`) with device, client kind, location/IP if provided, last active, current-device marker; **Sign out** per session, **Sign out all others** (`POST /v1/me/sessions/revoke-all`).
- **Accounts on this device:** up to 5, **Switch**, **Add account**, **Remove from this Mac**.
- **Push devices:** list/remove (`/v1/me/devices`) — this Mac registers itself when push is enabled (10.5).
- **Account standing** display.
- **Delete account** (danger zone): type handle to confirm, password step-up, explanation (profile removed now, permanently deleted after 7 days, content purged within 30 days, does not cancel Standard) → `POST /v1/me/deletion`. While pending, **Cancel deletion** (`DELETE /v1/me/deletion`). Link to Data export first.

### 10.3 Subscription (`GET /v1/me/plan`, `GET /v1/me/subscription`)

- Current plan (Free / Standard), source (self or organization).
- Usage meters for each Free limit (lists owned, documents owned, scheduled messages) and AI allowance on Standard.
- Free: **Upgrade** → `GET /v1/subscribe/prices` (monthly/yearly) → `POST /v1/subscribe/checkout` (Idempotency-Key) → open checkout URL in the default browser → on return (`interlinedlist://subscribe/return`) `POST /v1/subscribe/confirm` → refresh capabilities.
- Standard: renewal or end date, **Manage billing** → `POST /v1/me/subscription/portal` → open in browser.
- Plan changes reflect immediately after confirm; others within 5 minutes (CapabilityStore refresh).

### 10.4 Preferences (`GET`/`PATCH /v1/me/settings`)

| Setting | Control |
|---|---|
| Theme | Light / Dark / System — applied to the app's `NSApp.appearance`; System follows macOS |
| Time zone | Searchable picker, default = Mac's zone with a "Use Mac's time zone" button |
| Language | Picker (app UI localisation follows; v1 ships English, strings catalogued for later) |
| Default message visibility | Public / Followers / Only me |
| Messages per page | Stepper/picker |
| Max message length | 100–5,000, default 666 (`message_soft_limit`) |
| Default timeline | Following / Everything / Mine / Followers |
| Remember the last tab I open | Toggle |
| Show replies in timeline | Toggle |
| Default cross-posting targets | Checkboxes of connected accounts (+ LinkedIn default targets, `PUT /v1/integrations/linkedin/defaults`) |
| Show link previews | Toggle |
| Autoplay videos and GIFs | Toggle (also forced off when macOS Reduce Motion is on, with note) |
| Reduced motion | Toggle |

### 10.5 Notifications (`GET`/`PUT /v1/me/notification-preferences`)

- Grid: every category (New follower, Follow request, Follow request approved, Reply, Mention, Digs, Pushes, Scheduled message published, Cross-post failed, Connected account needs attention, Something was shared with you, Share invitation, List row comment or mention, Document comment or mention, Mention in a list row, Mention in a document, Watched items changed, Direct message, Report status update, Account standing change) × channels **In-app**, **Push**, **Email** (Immediately / Daily digest / Off). Defaults match the help table; a **Restore defaults** button.
- **Push notifications on this Mac:** toggle → request `UNUserNotificationCenter` authorisation → register APNs token (`POST /v1/me/devices`). Unregister on toggle off or sign-out.
- **Pause push notifications** for 1 h / 8 h / 24 h / until tomorrow.
- **Quiet hours** start/end.
- **Daily digest time**.

> The Mac app's own notification delivery (banners when the app is in the background) requires the Push Notifications entitlement with a Developer ID provisioning profile (Section 12.3). Showing an in-app inbox is out of scope for v1, but delivered pushes deep-link into the relevant message, document, row or list.

### 10.6 Privacy & Safety (`PATCH /v1/me/settings` + safety endpoints)

- **Private account** toggle (`is_private`) with explanation (existing followers stay; per-message visibility is unchanged).
- **Who can message you:** People who follow each other / Anyone I follow / Anyone (`dm_policy`).
- **Who can mention you:** Anyone / People I follow / Nobody (`mention_policy`).
- **Suggest my account to others and show me in people search** (`discoverable`).
- **Ask search engines not to index my profile** (`noindex`).
- **Blocked accounts** list with **Unblock** (`GET /v1/me/blocks`, `DELETE …/{id}`) — note that unblocking doesn't restore follows.
- **Muted accounts** list with **Unmute** and remaining duration (`GET /v1/me/mutes`).
- **Muted words and hashtags:** add word/phrase/#tag, duration (24 hours / 7 days / 30 days / Forever), **Whole word**; list with remove (`/v1/me/muted-words`).
- **Follow requests** (when private): incoming/outgoing lists with Approve/Reject; **Remove follower**.

### 10.7 Integrations (`GET /v1/integrations`)

For each connected account (Mastodon, Bluesky, LinkedIn, X, GitHub): health status, label, default flag, **Verify** (`POST …/{id}/verify`; X/Bluesky return 202 → poll), **Reconnect**, **Disconnect** (tokens destroyed; confirmation), **Make default** / rename label (`PATCH …/{id}`).

**Connect** flows:

| Provider | Flow |
|---|---|
| GitHub, LinkedIn, Mastodon | Native: `POST /v1/integrations/{provider}/link/start {return_to: "interlinedlist://integrations/callback", instance}` (Mastodon asks for the instance domain first) → open `authorize_url` with `ASWebAuthenticationSession` → receive `code` + `state` → `POST /v1/integrations/{provider}/link {code, state}` within 10 minutes. Requires the session token to carry `messages:write` (device sign-in tokens do). |
| Bluesky, X | Not in the native link API today → open Settings → Integrations on the website in the default browser, then **Refresh** on return. Revisit if the API adds native linking. |
| LinkedIn extras | Targets (profile/company pages), **Sync pages** (`POST /v1/integrations/linkedin/sync-pages`), default targets. |

Note: these accounts are only for cross-posting and lists, never sign-in.

### 10.8 Developer

- **API tokens** (`/v1/me/tokens`): list (name, scopes, last used, expires), **Create token** (step-up) with name, scope checkboxes, expiry 30/90/365 days, and a **For a sync app or CLI** preset (`documents:read`, `documents:write`, name suggestion "Document sync on <Mac name>"). New token shown **once** (`ilp_…`) with Copy and a warning. **Revoke**. Limit 20.
- **Webhooks** (`/v1/me/webhooks`, up to 5): add (URL, events — e.g. `message.*`, `list.row.*`), signing secret shown once, edit, pause/resume, delete, **Send test**, **Rotate secret**, **Delivery history** (30 days) with request/response detail and **Redeliver**.
- **Usage** (`GET /v1/me/usage?since=&until=&group_by=token|route`): charts of API calls by token and by route, AI and storage usage (Swift Charts).
- Link to the API reference.

### 10.9 Data

- **Export** (`POST /v1/exports`, Idempotency-Key): What to include (Messages, Lists (schema), List rows, Documents, Follows, Bookmarks, Blog posts) — with per-kind counts from `GET /v1/exports/counts`; Format (CSV / JSON / Markdown — Markdown disables Follows and Bookmarks with explanation); Scope (Mine / Shared with me / Everything); **Also include my SubstratalApps account data**; **Start export**. Recent exports list (`GET /v1/exports`) with status, kept 7 days; **Get link** (`GET /v1/exports/{id}`, 24 h URL) → download with `URLSession` to a save-panel location, progress in the window and in the Dock tile. Local notification when ready.
- **Import** (`POST /v1/imports` after media upload with `purpose: "import"`): CSV/TSV → new list; zip of Markdown → documents; Mastodon archive (`.zip`, `.tar.gz`, `.tgz`) → messages (private by default); Bluesky repository (`.car`) → messages. Job status polling (`GET /v1/imports/{id}`) with "created what fits / skipped N" summary for Free limits.

---

## 11. Blog (read-only)

Purpose: reading, not writing. No create, edit or delete in this tab.

| Screen | API |
|---|---|
| **InterlinedList blog** index (title, hero, excerpt, date, tags, author) | `GET /v1/blog` |
| Official post reader | `GET /v1/blog/{slug}` |
| **My blog** index (my published and scheduled posts, read-only; "Edit in Documents" opens the source document) | `GET /v1/users/{me}/blog` |
| Any member's blog (from a profile or a link) | `GET /v1/users/{id}/blog`, `GET /v1/users/{handle}/blog/{slug}` |
| Tag pages | filter by tag from post tags |

Reader view: comfortable measure, rendered Markdown with images, hero image + alt text, author byline linking to profile, published date, tags, **Open on the web**, **Copy link**, **Share…**, **Copy RSS / Atom feed URL** (`/@handle/blog/rss.xml`, `?format=atom`). Text size controls (⌘+ / ⌘−). Respects light/dark.

Subscribing to a blog by email (`POST /v1/blog/subscribe`) is a single, optional **Subscribe by email…** button (double opt-in handled by email); it doesn't create or edit content, so it fits the read-only brief. Drop it if read-only should mean strictly no writes.

---

## 12. Security, privacy and entitlements

### 12.1 App Sandbox (enabled, even though we are not on the App Store)

| Entitlement | Why |
|---|---|
| `com.apple.security.app-sandbox` | Defence in depth; also keeps all app data in one container. |
| `com.apple.security.network.client` | REST API, WebSocket, S3/CloudFront media. |
| `com.apple.security.files.user-selected.read-write` | Import, export, attachments, save panels. |
| `com.apple.security.files.downloads.read-write` | Saving export archives to Downloads by default. |
| `com.apple.security.files.bookmarks.app-scope` | Phase 3 document folder sync. |
| `com.apple.security.device.camera` | Optional: Continuity Camera avatar capture. |
| `com.apple.developer.aps-environment` (`production`) | Push notifications (requires a Developer ID provisioning profile). |
| `keychain-access-groups` | Own group only. |

No `network.server`, no temporary exceptions, no Apple Events automation.

### 12.2 Data handling

- Tokens in Keychain; cache in the sandbox container (`~/Library/Containers/com.compositecode.interlinedlist/`).
- Cache is encrypted at rest by FileVault/APFS; additionally, document and DM-adjacent content is never written to logs or crash reports.
- Sign-out deletes that account's cache store and Keychain item.
- No third-party analytics or crash SDKs in v1. Crash reports via Apple's standard mechanism only.
- Privacy manifest (`PrivacyInfo.xcprivacy`) declaring required-reason APIs (e.g. `UserDefaults`, file timestamps) — good practice outside the App Store too.

### 12.3 Code signing

- **Developer ID Application** certificate for the `.app`, **Developer ID Installer** certificate for the `.pkg` (team: CompositeCode's Apple Developer account).
- Hardened Runtime on, no exceptions.
- Developer ID provisioning profile embedded (needed for push).

---

## 13. Distribution: `.pkg` installer and Trash uninstall

### 13.1 Build pipeline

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

### 13.2 Installer rules that keep Trash uninstall working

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

### 13.3 Versioning and updates

- Semantic version `MAJOR.MINOR.PATCH` in `CFBundleShortVersionString`; monotonically increasing build number in `CFBundleVersion`.
- Releases are GitHub Releases on `CompositeCode/il_macos` with the notarized `.pkg` and SHA-256.
- Phase 4: Sparkle 2 appcast hosted on GitHub Pages/Releases; updates are EdDSA-signed and notarized.

### 13.4 CI (GitHub Actions, macOS runner)

- On PR: build, unit tests, snapshot tests, SwiftLint, OpenAPI drift check (fetch `openapi.json`, diff against the vendored copy, fail with a summary if endpoints used by the app changed).
- On tag `v*`: archive, sign, `pkgbuild`/`productbuild`, notarize, staple, upload to the GitHub Release. Signing identities and the notary API key live in GitHub encrypted secrets and a temporary keychain.

---

## 14. Delivery plan

| Phase | Scope | Exit criteria |
|---|---|---|
| **0 — Foundations** | Xcode project, packages, OpenAPI generation, `ILClient` (auth, refresh, errors, idempotency, pagination), Keychain, SwiftData cache, CapabilityStore, sign-in/MFA/sign-up/forgot password, multi-account, main window shell, Settings window shell, signed+notarized `.pkg` from CI | A notarized `.pkg` installs, signs in with 2FA, shows the user's handle, and uninstalls by Trash |
| **1 — Messages** | Timelines, composer (media, alt text, tags, CW, schedule, cross-post, drafts), threads, all message actions, edit/history, delete, report, scheduled, bookmarks, tags, search, minimum people support, realtime timeline | Every action in Section 6 works against production; parity checklist signed off |
| **2 — Documents** | Browser, folders, templates, editor with toolbar and autosave (Phase 1 save path), comments, versions, sharing, trash, export/print, publish to blog | Section 7 parity checklist; no data loss in offline/conflict tests |
| **3 — Lists** | Overview modes, create (build/template/AI/CSV), fields + rule builder, grid editing at 50k rows, form, paste, import/export, row details/comments/history, conflicts, views (all five kinds), folders, children, connections, sharing, watching, GitHub lists, templates, duplicate, transfer, delete/restore | Section 8 parity checklist; 50k-row list scrolls at 60 fps on an M1 and edits round-trip in < 300 ms p95 on broadband |
| **4 — Create from…, Blog, Settings complete** | Section 9, Section 11, all of Section 10 (Profile → Data) | Section 9–11 parity checklists |
| **5 — Live collaboration & polish** | Yjs co-editing with cursors, realtime everywhere, push notifications, Sparkle updates, Quick Look, Services, Spotlight indexing of own documents/lists (Core Spotlight, opt-in), accessibility audit, localisation readiness | VoiceOver audit passes; two Macs co-edit a document with no divergence |
| **Later** | Direct messages, notification inbox, People/Explore, desktop folder sync (7.13), widgets, Shortcuts/App Intents ("Post a message", "Add row to list") | — |

---

## 15. Open questions and risks

| # | Item | Impact | Proposed handling |
|---|---|---|---|
| 1 | Realtime socket URL and frame format are not in the OpenAPI document | Live updates, Yjs collaboration | Ask the InterlinedList backend; until then, poll as in 3.3. |
| 2 | Native Yjs interop (y-crdt Swift bindings maturity, Markdown ↔ Y.Text mapping used by the web editor) | Live co-editing | Phase 1 uses `PUT /content` + If-Match, which the server merges into the Yjs doc; spike Yrs early in Phase 2. |
| 3 | Cross-post copy deletion: help says user chooses; API says always deleted | Delete UX | Follow the API; confirm with backend. |
| 4 | Bluesky and X linking aren't in the native link API | Integrations UX | Hand off to the website; revisit. |
| 5 | Exact scopes on device sign-in tokens (e.g. `messages:write` needed for linking) | Integrations | Verify with `GET /v1/auth/access` at sign-in. |
| 6 | APNs for Developer ID apps needs a provisioning profile and server-side support for `client_kind: macos` devices | Push | Confirm `POST /v1/me/devices` accepts macOS APNs tokens. |
| 7 | Deep links from emails (verify, invites, share links) open the website, not the app | Onboarding | Phase 5 universal links; meanwhile handle pasted links via **File ▸ Open Link…**. |
| 8 | Bundle ID and signing team | Packaging | Confirm `com.compositecode.interlinedlist` and the CompositeCode Developer ID team before Phase 0 CI. |
| 9 | Publishing documents to the blog is classed as a Documents action here, keeping the Blog tab read-only | Scope | Confirm; trivial to remove from 7.12 if not wanted. |

---

## 16. Testing and quality

- **Unit tests:** `ILClient` (refresh races, idempotency key reuse, If-Match, error mapping), schema validation and visibility-rule evaluation (table-driven from the help page's operator table), Markdown toolbar transforms, CSV/TSV paste parsing, limit pre-checks.
- **Contract tests:** decode recorded fixtures for every endpoint the app uses; nightly job against a test account on production (read-only operations plus create-then-delete of own content).
- **UI tests (XCUITest):** sign-in + 2FA, compose/edit/delete message, create/edit/delete document, create list → add field → add rows → change type with Check rows → delete/restore.
- **Snapshot tests:** key views in light/dark, Free/Standard, restricted standing, unverified email.
- **Performance:** 50k-row list load and scroll, 2 MB document open and typing latency (< 16 ms per keystroke), timeline with 1,000 messages.
- **Accessibility:** VoiceOver labels for every control and media alt text, full keyboard operation, Dynamic Type–style text size scaling, Increase Contrast, Reduce Motion.
- **Packaging test:** on a clean macOS 15 VM — install the `.pkg`, launch, sign in, quit, drag to Trash, confirm no running processes, no LaunchAgents, nothing under `/Library` or `~/Library/LaunchAgents`.

---

## 17. Parity checklist (source of truth for "done")

A feature is complete when every website capability below exists in the app. Each row maps to the help page it came from.

**Messages** — compose with Markdown, links, @mentions, #tags, extra tags (≤ 10), images (≤ 8) or video (1) with alt text, visibility (Public/Followers/Only me), length counter with per-user limit and per-network limit, auto-thread preview, schedule, content warning, cross-post targets, drafts (autosave, edit, publish, delete), scheduled (change time, change targets, publish now, cancel → draft), timeline tabs (Following/Everything/Mine/Followers), show-replies preference, follow hashtag, reply, nested threads (6 levels + continue), dig/undo, push/unpush, push & comment, bookmark, copy link, copy embed code, edit (text/CW/visibility narrowing) with edited badge and history, edit cross-posted copies where supported, delete with cross-post handling, report (6 reasons + details, re-report updates), posting rate limits, create list from message.

**Documents** — tabs My documents/Shared with me/Trash, search title+content, new document (title, folder, visibility, start from blank/template), Free limit 5, WYSIWYG Markdown with full toolbar + undo/redo, images by paste/drag/insert, autosave with Saving/Saved/Not saved, real-time co-editing with cursors (Phase 5), comments (quote selection, reply, resolve/reopen, show resolved), versions (automatic, named, view, restore), folders (new, nested, ≤ 80 chars, move, rename, share, export zip, delete), trash + restore, `_templates` + add default templates, visibility (Private/Link/Public), share by handle/email with Viewer/Commenter/Editor/Manager, share links with expiry and password, folder sharing, export Markdown/HTML, print/PDF, publish/update/unpublish as blog post, create from document/selection.

**Lists** — filters My/Shared/Watching/Deleted/All, overview as Cards/Data grid/Tree/Entity diagram, new list via Build fields/From a template/Describe it (AI), title/description/visibility/folder/parent, import CSV, Free limit 1, fields (add/edit/reorder/archive/restore; label, type, required, hidden, placeholder, help text, default, validation, conditional visibility), non-destructive type change with Check rows, 21 field types, rows by cell editing/arrow keys/Alt+↑↓/form with Add another/paste TSV with undo/CSV import all-or-nothing, row details/comments with @mentions/history with restore, edit conflict resolution (mine/theirs/merge), live changes, views Table/Kanban/Calendar/Gallery/Tree with filters/sort/hidden fields/grouping, shared vs personal views, fork, my default/default for everyone, folders (≤ 80 chars, unique, delete moves up), child lists with breadcrumbs, connections, settings, duplicate, save as template, transfer ownership, delete/restore, share roles + links + revoke + folder sharing, public page + RSS, watch, GitHub-backed lists with refresh, export CSV/JSON/Markdown, 50,000-row limit, 200-field limit.

**Blog (read-only)** — official blog index and posts, member blog index and posts, tag filtering, RSS/Atom links.

**Settings** — Profile (display name, avatar, header, bio ≤ 500, 4 links, pronouns, location, 3 pinned items, handle with 30-day rule), Account (email, password, 2FA with recovery codes, sessions, accounts on this device ≤ 5, delete/cancel deletion), Subscription (plan, usage, upgrade, manage billing), Preferences (theme, time zone, language, default visibility, messages per page, max length, default timeline, remember tab, show replies, default cross-post targets, link previews, autoplay, reduced motion), Notifications (category × in-app/push/email grid, email immediate/digest/off, push on this device, pause, quiet hours, digest time), Privacy & Safety (private account, who can message, who can mention, discoverability, noindex, blocked, muted, muted words with duration and whole word), Integrations (Mastodon, Bluesky, LinkedIn, X, GitHub: connect, verify, reconnect, disconnect, default), Developer (tokens with scopes and expiry ≤ 20, webhooks ≤ 5 with deliveries and redeliver, usage), Data (export with content/format/scope, recent exports, import CSV/Markdown zip/Mastodon/Bluesky).
