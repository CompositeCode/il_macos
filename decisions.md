# Decisions

Decisions for the InterlinedList for macOS app (`il_macos`). `SPECIFICATION.md` refers to these by ID. API documentation questions for the core team are in `gaps-in-api-docs.md`, not here.

## Open — need a decision

| ID | Question | Why it matters | Recommendation | Needed by |
|---|---|---|---|---|
| D-9 | Which Apple Developer account and team ID signs the app? | Phase 6 needs a **Developer ID Application** and a **Developer ID Installer** certificate, a notarization API key, and a Developer ID provisioning profile with Push Notifications for `com.compositecode.interlinedlist`. Not needed before then. | Use the CompositeCode team. Store the certificates and notary key as GitHub Actions secrets. | Phase 6 |
| D-19 | How do beta testers outside the core team get builds? | Unsigned builds only run where they were built, so testers must build from source in Xcode. | Keep beta to people who can build from source. If wider testers are needed before Phase 6, bring D-9 forward and hand out a Developer ID–signed, notarized `.zip` of the app (still no installer). | Phase 5 |
| D-20 | Where on interlinedlist.com is the installer published, and when? | The download page, release notes location and later the Sparkle feed all live there. | Decide during Phase 5, once the beta is stable. | Phase 6 |
| D-10 | Does "managed only on the website" include **GitHub**? | GitHub is a list integration, not a cross-posting network. | Yes, so all connected accounts are managed in one place (spec 13.7). The app still lets you pick a repository when creating a GitHub-backed list. | Phase 3 |
| D-11 | Keep the **Subscribe by email…** button in the read-only Blog reader? | It writes a subscription but doesn't create or edit blog content. | Keep it. | Phase 4 |
| D-12 | Admin and moderator tools (`/v1/admin/*`): out of the Mac app? | You confirmed DMs etc. for 1.0; admin tools weren't mentioned. | Leave them out. Staff use the website. | Before Phase 4 |
| D-13 | Minimum macOS version | macOS 15 Sequoia covers most current Macs, including Intel. Requiring macOS 26 would simplify some SwiftUI work but exclude more Macs. | macOS 15, universal binary. | Phase 0 |
| D-14 | Auto-updates | Without updates, users must download each new `.pkg` themselves. | Add Sparkle 2 after 1.0 (Phase 7), with its feed on interlinedlist.com. It installs nothing outside the app, so Trash uninstall keeps working. | Phase 7 |
| D-15 | Can **default cross-posting targets** be changed in the Mac app's Preferences? | It's a preference about accounts, not account management. | Yes: tick boxes for accounts already connected on the website. LinkedIn page targets stay on the website. | Phase 1 |

## Decided

| ID | Decision | Date | Where in the spec |
|---|---|---|---|
| D-1 | **Direct messages, People** (profiles, following, Explore, Who to follow) and the **Notification inbox** are in the first release. | 2026-11-30 | 1.1, 9, 10, 11, 17 |
| D-2 | Documents ship first **without live co-editing**: saves use `PUT /v1/documents/{id}/content` with `If-Match`. Live co-editing with cursors comes after 1.0. | 2026-11-30 | 2, 7.3, 17 |
| D-3 | **Publishing a document as a blog post** is a Documents action (Publish / Blog post settings / Unpublish). The Blog tab stays read-only. | 2026-11-30 | 7.12, 14 |
| D-4 | The undocumented **live-update (realtime) connection** goes to the API/core team via `gaps-in-api-docs.md` (G-1). The app polls until then. | 2026-11-30 | 3.3, gaps G-1 |
| D-5 | **Deleting a message on InterlinedList also deletes its cross-posted copies.** There is no "keep copies" option. The project owner will align the help pages (gaps G-3). | 2026-11-30 | 6.7 |
| D-6 | **Cross-posting and integration accounts are connected and managed only on the website.** The Mac app lists them read-only and links to the website. | 2026-11-30 | 1.2, 13.7 |
| D-7 | Identifiers: bundle ID `com.compositecode.interlinedlist`, URL scheme `interlinedlist://`, Keychain service `com.compositecode.interlinedlist.auth`, API `client_kind` `macos`. | 2026-11-30 | 2.1 |
| D-8 | The GitHub repo `CompositeCode/il_macos` is **public**. The installer will eventually be published on **interlinedlist.com** (page and timing in D-20), not on GitHub Releases. | 2026-11-30 | 16.3 |
| D-16 | Distribution is a signed, notarized **`.pkg`** only (no App Store). Uninstall is dragging the app to the Trash, so the installer runs no scripts and installs nothing outside the app. | 2026-11-30 | 16 |
| D-18 | **Build and iterate first, sign and package later.** Phases 0–5 (features, then beta) use local, unsigned development builds run from source. Signing, notarization, remote push and the installer are Phase 6, after the beta is running well. | 2026-11-30 | 15.3, 16, 17 |
| D-17 | The full specification and delivery plan live in **one file**, `SPECIFICATION.md`. | 2026-11-30 | — |
