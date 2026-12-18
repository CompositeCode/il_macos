import ILCore
import SwiftUI

/// What the focused document window offers the Format menu.
struct DocumentFormatActions {
    let formatter: any DocumentFormatter
    let canEdit: Bool
    let insertImage: () -> Void
}

extension FocusedValues {
    @Entry var documentFormatActions: DocumentFormatActions?
}

/// Format ▸ for documents (SPECIFICATION.md 4.3), against whichever editor is focused.
public struct DocumentFormatCommands: Commands {
    @FocusedValue(\.documentFormatActions) private var actions

    public init() {}

    public var body: some Commands {
        CommandMenu("Format") {
            item(.heading1, "1")
            item(.heading2, "2")
            item(.heading3, "3")
            Divider()
            item(.bold, "b")
            item(.italic, "i")
            item(.strikethrough, "x", [.command, .shift])
            item(.inlineCode, "e")
            item(.link, "k")
            Divider()
            item(.quote, "'")
            item(.bulletList, "8", [.command, .shift])
            item(.numberedList, "7", [.command, .shift])
            item(.taskList, "9", [.command, .shift])
            item(.codeBlock, "c", [.command, .option])
            Divider()
            item(.rule, nil)
            item(.table, nil)
            Button("Insert Image…") { actions?.insertImage() }
                .disabled(actions?.canEdit != true)
            Divider()
            Button("Move Block Up") { actions?.formatter.moveBlock(up: true) }
                .keyboardShortcut(.upArrow, modifiers: [.control, .command])
                .disabled(actions?.canEdit != true)
            Button("Move Block Down") { actions?.formatter.moveBlock(up: false) }
                .keyboardShortcut(.downArrow, modifiers: [.control, .command])
                .disabled(actions?.canEdit != true)
        }
    }

    @ViewBuilder
    private func item(_ action: MarkdownAction, _ key: Character?, _ modifiers: EventModifiers = .command) -> some View {
        let button = Button(action.title) { actions?.formatter.apply(action) }
            .disabled(actions?.canEdit != true)
        if let key { button.keyboardShortcut(KeyEquivalent(key), modifiers: modifiers) } else { button }
    }
}
