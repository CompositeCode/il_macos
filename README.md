# il_macos

[![CI](https://github.com/CompositeCode/il_macos/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/CompositeCode/il_macos/actions/workflows/ci.yml) ![Swift 6.0](https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white) ![macOS 15.0+](https://img.shields.io/badge/macOS-15.0%2B-000000?logo=apple&logoColor=white) [![Last commit](https://img.shields.io/github/last-commit/CompositeCode/il_macos)](https://github.com/CompositeCode/il_macos/commits/main) [![Open issues](https://img.shields.io/github/issues/CompositeCode/il_macos)](https://github.com/CompositeCode/il_macos/issues)

A native macOS client for [InterlinedList](https://interlinedlist.com): Messages, Documents and Lists with full create, edit and delete support, plus Direct messages, People, Notifications, a read-only Blog reader and the complete Settings area.

See [SPECIFICATION.md](SPECIFICATION.md) for the full specification and delivery plan, and [decisions.md](decisions.md) for decisions made and still open.

## Status

In development (Phase 0–1). Build and run from source. After beta the app will be distributed both as a Developer ID download from [interlinedlist.com](https://interlinedlist.com) (`.pkg`, or `.dmg`) and on the Mac App Store. Uninstalling is dragging `InterlinedList.app` to the Trash.

## Build and run

Requirements: macOS 15 or later, Xcode 26 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
xcodegen generate            # creates InterlinedList.xcodeproj from project.yml
open InterlinedList.xcodeproj
```

The first build compiles the generated API client and takes a few minutes; later builds are incremental. Xcode asks once to trust the OpenAPI generator build plugin.

- **Against production:** run the `InterlinedList` scheme and sign in with your InterlinedList account.
- **Against the in-process mock API:** add the launch argument `-ILMockAPI` (or set `IL_API_MODE=mock`). Test accounts are in `Packages/ILKit/Sources/ILMock/MockState.swift` (`MockAccounts`), for example `ada@example.com` with password `correct horse battery staple`.

## Tests

```sh
# Core, mock API and end-to-end flow tests (no UI)
cd Packages/ILKit && swift test

# End-to-end UI tests (XCUITest against the mock API)
xcodebuild -project InterlinedList.xcodeproj -scheme InterlinedList -destination 'platform=macOS' \
  -skipPackagePluginValidation -skipMacroValidation test
```

macOS UI tests need Developer Mode and Automation Mode enabled once:

```sh
sudo DevToolsSecurity -enable
sudo automationmodetool enable-automationmode-without-authentication
```

## API contract

The app is generated from the production contract. Refresh it at the start of each phase:

```sh
./scripts/update-contract.sh
```

The core team's consolidated gap list is [InterlinedList_API_Feature_Gaps.md](https://github.com/CompositeCode/interlinedlist_v2/blob/main/InterlinedList_API_Feature_Gaps.md), and its developer documentation summary for each app is [new-docs-for-apps.md](https://github.com/CompositeCode/interlinedlist_v2/blob/main/new-docs-for-apps.md).
