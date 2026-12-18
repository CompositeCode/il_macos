import ILAppShell
import SwiftUI

/// Menu bar commands (SPECIFICATION.md 4.3). Feature-specific items arrive with their phases.
struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Open Link…") { model.router.openLinkRequested = true }.keyboardShortcut("o", modifiers: [.command, .shift])
        }
        CommandGroup(after: .sidebar) {
            Button("Home") { model.router.selection = .home }.keyboardShortcut("1", modifiers: [.command, .option])
            Button("Notifications") { model.router.selection = .notifications }.keyboardShortcut("2", modifiers: [.command, .option])
            Button("Explore") { model.router.selection = .explore }.keyboardShortcut("3", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .help) {
            Link("InterlinedList Help", destination: URL(string: "https://interlinedlist.com/help")!)
            Link("Fair-Use Limits", destination: URL(string: "https://interlinedlist.com/help/limits")!)
            Divider()
            Button("Keyboard Shortcuts") { openWindow(id: "help-shortcuts") }.keyboardShortcut("/", modifiers: [.command, .shift])
            Button("Uninstalling InterlinedList") { openWindow(id: "help-uninstall") }
        }
    }
}
