import ILAppShell
import ILSettingsFeature
import SwiftUI

@main
struct InterlinedListApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("InterlinedList", id: "main") {
            RootView()
                .environment(model)
        }
        .defaultSize(width: 1100, height: 760)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsRoot()
                .environment(model.accounts)
        }
    }
}
