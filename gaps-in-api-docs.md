# il_macos: gaps in the InterlinedList API documentation

**Written from the perspective of the `il_macos` project** (the native macOS client for InterlinedList, https://github.com/CompositeCode/il_macos)
**For:** the InterlinedList API/core team
**Reviewed:** `https://interlinedlist.com/v1/openapi.json` (OpenAPI 3.1.0, API 1.0.0), `https://interlinedlist.com/developers` and `https://interlinedlist.com/help`, on 2026-11-30

> **Perspective.** This document is written by and for the `il_macos` project. Every gap, priority and "blocks" entry below reflects what a native macOS client built only on the public REST API needs. It is not a general review of the API, and other clients (web, CLI, sync tools) may rate these gaps differently or not need them at all. Where an item says "the app", it means the `il_macos` app.

Each item lists what's missing from the published documentation, what `il_macos` needs, and what `il_macos` does until it's answered. The IDs (G-1, G-2, …) are referenced from the project's `SPECIFICATION.md`.

| ID | Gap | Priority for il_macos | What it blocks in il_macos |
|---|---|---|---|
| G-1 | Realtime connection is undocumented | **High** | Live updates everywhere; DM typing and Seen |
| G-2 | Success response bodies are undocumented for almost every operation | **High** | Type-safe client generation |
| G-3 | Help and API disagree on deleting cross-posted copies | Medium | Correct copy in the delete confirmation |
| G-4 | Auth token responses and lifetimes are undocumented | High | Sign-in, refresh, multi-account |
| G-5 | Error code catalogue and step-up signalling are undocumented | Medium | Correct error handling and re-auth prompts |
| G-6 | DM "delete for everyone" exists in the API but not in the help | Low | Deciding whether to offer it |
| G-7 | Push device registration has no request schema; macOS support unknown | Medium | Push notification banners |
| G-8 | Pagination, rate-limit and caching headers are undocumented | Medium | Paging, back-off, conflict handling |
| G-9 | Deep links: share-link URL shape, embed code, universal links | Low | Opening links in the app; Copy embed code |

---

## G-1 — Realtime connection is undocumented (high)

**What's documented:** `POST /v1/realtime/ticket` takes `{channels: string[] (≤ 50)}` and returns "a short-lived ticket listing allowed channels (validated by interlinedlist-rt-auth)". The response is only `200 OK` with no body schema. A few event names appear in descriptions: `ai.delta`, `ai.done`, `link_preview.ready` "on the user channel", `/user/{usr}` and `/doc/{id}`.

**What's missing:**

1. The ticket response body: field names, ticket format and lifetime.
2. The realtime endpoint: URL (`wss://…`), protocol (raw WebSocket, Socket.IO, SSE, a hosted pub/sub such as Ably/Pusher/Centrifugo, AWS AppSync/IoT, …) and any client library it expects.
3. How the ticket is presented (query string, header, first frame) and how to renew it on a long-lived connection.
4. The full list of channel names and who may subscribe to each: user channel, document channel, list channel, DM conversation channel, timeline.
5. Every event name and its payload schema, including:
   - messages: `message.created/updated/deleted`, timeline "new messages" counts
   - lists: `list.row.created/updated/deleted`, field/schema changes, view changes, presence on a row
   - documents: Yjs update frames and awareness (cursor/selection) on `/doc/{id}` — encoding, framing and how to send updates over the socket vs `POST /v1/documents/{id}/updates`
   - DMs: new message, edit, delete, reaction, **typing**, **read/Seen** receipts
   - notifications: new notification, unread count changes
   - AI: `ai.delta` / `ai.done` payloads
   - `link_preview.ready`
6. Heartbeat/ping expectations, reconnect guidance, and whether missed events can be replayed (a "since" cursor) after a reconnect.

**What il_macos needs:** all of the above, ideally as an AsyncAPI document or a section on the Developers page.

**il_macos workaround until then:** the app polls (timeline updates, unread counts, DM `?after=`, document ETags, list rows) every 60 s, or every 10 s in an open conversation. DM typing indicators and live Seen receipts are left out. Live document co-editing (post-1.0) can't start without this.

## G-2 — Success response bodies are undocumented (high)

**What's documented:** of the 329 non-admin operations, only 7 describe a success response body. Every operation documents the shared error envelope (`{error: {code, message, details}}`), and request bodies are well specified. `components.schemas` is empty, so there are no shared models (User, Message, List, Field, Row, View, Document, Folder, Grant, Notification, Conversation, DM message, Media, Export, Import, Integration, …).

**What's missing:** response schemas for every operation, preferably as named reusable components, including envelope wrappers (the Developers page mentions "one envelope … and cursor pagination", but the envelope shape isn't in the spec).

**Highest priority for il_macos:** `/v1/auth/*`, `/v1/me`, `/v1/me/capabilities` (partly documented), `/v1/me/plan`, `/v1/me/settings`, `/v1/timeline`, `/v1/messages/{id}`, `/v1/messages/{id}/thread`, `/v1/lists/{id}?expand=…`, `/v1/lists/{id}/rows`, `/v1/documents/{id}`, `/v1/documents/tree`, `/v1/{lists|documents}/{id}/access`, `/v1/notifications`, `/v1/dm/conversations`, `/v1/dm/conversations/{id}/messages`, `/v1/media/{id}`, `/v1/integrations`.

**il_macos workaround until then:** the app writes response models by hand from recorded responses and runs contract tests against production to catch drift.

## G-3 — Deleting cross-posted copies: help and API disagree (medium)

- **Help → Messages → Editing and deleting:** "For cross-posted messages, you choose whether to keep or delete the copies on other networks."
- **Help → Cross-posting:** Delete is "If you opt in" for every network.
- **API `DELETE /v1/messages/{id}`:** "Delete (soft); cross-posted copies are always deleted too."

**Product decision (il_macos project owner, 2026-11-30):** deleting a message on InterlinedList also deletes its cross-posted copies. The API already behaves this way; the help pages need updating to match. `il_macos` follows the API.

## G-4 — Auth token responses and lifetimes (high)

**What's documented:** request bodies for `POST /v1/auth/login`, `/mfa/verify`, `/refresh`, `/signup`; the security scheme says a bearer may be a SubstratalApps app JWT, an IL device token (`ilt_…`) or a PAT (`ilp_…`); the help says device sign-ins last 30 days and renew while used.

**What's missing:**

1. The login/MFA/refresh/signup response bodies: field names for the access and refresh tokens, `mfa_ticket` shape, expiry fields.
2. Access-token lifetime vs refresh-token lifetime, and whether refresh tokens rotate on every use (the summary says "Rotate an IL device token pair") and what happens to a concurrently used old refresh token.
3. Which scopes a device sign-in token carries (PAT scopes are enumerated; device tokens aren't).
4. The `GET /v1/auth/access` response.
5. How `client_kind: "macos"` and `device_label` appear in Settings → Account → Sessions, and whether logout with "all of mine" also ends web sessions.

## G-5 — Error codes and step-up (medium)

**What's missing:**

1. A catalogue of `error.code` values and their HTTP statuses. Codes appear only in prose (`handle_taken`, `scope_missing`); the app also needs the codes for plan-limit reached, email not verified, account restricted/suspended, rate limited, validation errors (and the shape of `details` for field-level errors), conflict, precondition failed, not found vs forbidden.
2. How an endpoint signals that **step-up** re-authentication is required (status, error code), what `POST /v1/auth/reauthenticate` takes and returns, and how long a step-up lasts.
3. The `409 {conflicts[]}` shape for `PATCH /v1/lists/{id}/rows/{rowId}` and the per-item result shape for `POST /v1/documents/sync` (207).

## G-6 — DM "delete for everyone" (low)

`DELETE /v1/dm/messages/{id}` documents `?for=everyone` "by the sender within 15 m". The help page only describes **Delete for me**. Please confirm whether delete-for-everyone is a supported user feature. `il_macos` leaves it out until it is.

## G-7 — Push device registration (medium)

`POST /v1/me/devices` ("Register a push device (proxied to SubstratalApps)") has no request body schema. Please document:

1. The request body: token, platform (`macos`?), APNs environment (production/sandbox), bundle ID / topic, device label.
2. Whether macOS APNs tokens from a Developer ID–signed app (bundle ID `com.compositecode.interlinedlist`) are supported, and what the project needs to supply (APNs key/team ID, topic).
3. The notification payload format, including the fields the app should use to deep-link (object type and ID).

**il_macos workaround until then:** the app shows local banners only while it's running.

## G-8 — Pagination, rate-limit and caching headers (medium)

1. **Pagination:** 30 operations take a `cursor` parameter, but the response field that carries the next cursor, and the envelope it lives in, aren't specified.
2. **Rate limits:** no `Retry-After` or rate-limit headers are documented for 429 responses (posting is limited to 30/hour and 300/day; refresh of external counts to once per 10 minutes; handle changes to once per 30 days).
3. **ETags:** `ETag` is mentioned once (`/documents/{id}/state`) and `If-Match` four times. Please list which resources return an ETag, what it represents (version, watermark, schema version), and whether a mismatch returns 409 or 412.
4. **Idempotency:** how long `Idempotency-Key`s are remembered and what a replay returns.

## G-9 — Deep links (low)

1. The URL format of share links (what `/v1/shared/{token}` corresponds to on the web) and of email invites (`/v1/invites/{token}`), so `il_macos` can recognise pasted links.
2. The embed snippet behind **Copy embed code**, so `il_macos` produces the same code as the website.
3. Whether `interlinedlist.com` will publish an `apple-app-site-association` file so `https://interlinedlist.com/@handle/…`, share links, invite links and email-verification links can open in the Mac app (universal links). The `il_macos` bundle ID will be `com.compositecode.interlinedlist`.
