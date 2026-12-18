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

        WindowGroup("Document", id: "document", for: String.self) { $id in
            if let id { DocumentWindowRoot(documentID: id).environment(model) }
        }
        .defaultSize(width: 980, height: 760)

        WindowGroup("List", id: "list", for: String.self) { $id in
            if let id { ListWindowRoot(listID: id).environment(model) }
        }
        .defaultSize(width: 1200, height: 760)

        Settings {
            SettingsRoot()
                .environment(model.accounts)
        }
    }
}
