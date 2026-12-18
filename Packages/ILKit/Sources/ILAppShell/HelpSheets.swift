import ILDesign
import SwiftUI

/// Help ▸ Uninstalling InterlinedList (SPECIFICATION.md 16.2).
public struct UninstallHelpView: View {
    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Uninstalling InterlinedList").font(.title2.weight(.semibold))
            Text("Quit InterlinedList, then drag InterlinedList from your Applications folder to the Trash. Nothing else is installed: no background helpers, login items or system extensions.")
            Text("macOS keeps a few things for every app, which you can remove if you want a clean slate:").padding(.top, 4)
            VStack(alignment: .leading, spacing: 6) {
                Label("Saved data and settings: ~/Library/Containers/com.interlinedlist.macos", systemImage: "folder")
                Label("Sign-ins in your Keychain (search Keychain Access for “interlinedlist”)", systemImage: "key")
                Label("If you used the .pkg installer: run  pkgutil --forget com.interlinedlist.macos.pkg  in Terminal", systemImage: "terminal")
            }
            .font(.callout)
            Text("Signing out of every account in Settings → Account before you uninstall removes your sign-ins and the saved data for each account.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 560)
        .textSelection(.enabled)
    }
}

/// Help ▸ Keyboard Shortcuts (SPECIFICATION.md 4.3).
public struct KeyboardShortcutsView: View {
    public init() {}

    private let groups: [(String, [(String, String)])] = [
        ("General", [("New Message", "⌘N"), ("New Conversation", "⌃⌘N"), ("Open Link…", "⇧⌘O"), ("Settings", "⌘,"),
                     ("Home / Notifications / Explore", "⌥⌘1 / ⌥⌘2 / ⌥⌘3")]),
        ("Messages", [("Post", "⌘↩"), ("Send to… (message or row focused)", "S"), ("Send to… (documents and lists)", "⌥⌘S")]),
        ("Direct messages", [("Send", "↩"), ("New line", "⇧↩")]),
        ("Documents", [("Bold / Italic / Inline code / Link", "⌘B / ⌘I / ⌘E / ⌘K"), ("Headings", "⌘1 – ⌘3"), ("Print", "⌘P")]),
        ("Lists", [("Add row", "⌘↩"), ("Move row up / down", "⌥↑ / ⌥↓"), ("Delete selected rows", "⌘⌫"), ("Edit cell", "↩"),
                   ("Next / previous cell", "⇥ / ⇧⇥")]),
    ]

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Keyboard Shortcuts").font(.title2.weight(.semibold))
                ForEach(groups, id: \.0) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(group.0).font(.headline)
                        ForEach(group.1, id: \.0) { item in
                            HStack { Text(item.0); Spacer(); Text(item.1).font(.body.monospaced()).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .padding(24)
        }
        .frame(width: 520, height: 520)
    }
}
