import AppKit

/// Keyboard intents from the table (Interface Segregation: the table knows nothing about data).
@MainActor
protocol GridTableKeyboardHandler: AnyObject {
    func gridBeginEditing(initialText: String?)
    func gridMoveFocus(by delta: Int, wrapsRows: Bool)
    func gridMoveSelectedRows(_ direction: GridMoveDirection)
    func gridCopy()
    func gridPaste()
    func gridDeleteSelectedRows()
    /// ↑/↓ (⇧ extends). Returns false to let `NSTableView` handle the key.
    func gridMoveRowSelection(by delta: Int, extending: Bool) -> Bool
}

/// `NSTableView` with a spreadsheet keyboard model on top of row selection:
/// ←/→ and Tab/⇧Tab move the cell cursor, ↑/↓ (⇧ extends) move rows, Return or typing edits,
/// Space toggles checkboxes, ⌥↑/⌥↓ move rows, ⌘C/⌘V copy and paste TSV.
@MainActor
final class GridTableView: NSTableView {
    weak var keyboardHandler: GridTableKeyboardHandler?

    private enum Key {
        static let tab: UInt16 = 48, returnKey: UInt16 = 36, enter: UInt16 = 76, space: UInt16 = 49
        static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
        static let delete: UInt16 = 51, forwardDelete: UInt16 = 117
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case Key.delete where modifiers.contains(.command), Key.forwardDelete where modifiers.contains(.command):
            keyboardHandler?.gridDeleteSelectedRows()
        case Key.up where modifiers.contains(.option):
            keyboardHandler?.gridMoveSelectedRows(.up)
        case Key.down where modifiers.contains(.option):
            keyboardHandler?.gridMoveSelectedRows(.down)
        case Key.up where modifiers.subtracting([.numericPad, .function, .shift]).isEmpty
                && keyboardHandler?.gridMoveRowSelection(by: -1, extending: modifiers.contains(.shift)) == true:
            break
        case Key.down where modifiers.subtracting([.numericPad, .function, .shift]).isEmpty
                && keyboardHandler?.gridMoveRowSelection(by: 1, extending: modifiers.contains(.shift)) == true:
            break
        case Key.left where modifiers.subtracting([.numericPad, .function]).isEmpty:
            keyboardHandler?.gridMoveFocus(by: -1, wrapsRows: false)
        case Key.right where modifiers.subtracting([.numericPad, .function]).isEmpty:
            keyboardHandler?.gridMoveFocus(by: 1, wrapsRows: false)
        case Key.tab:
            keyboardHandler?.gridMoveFocus(by: modifiers.contains(.shift) ? -1 : 1, wrapsRows: true)
        case Key.returnKey, Key.enter:
            keyboardHandler?.gridBeginEditing(initialText: nil)
        case Key.space where modifiers.isEmpty:
            keyboardHandler?.gridBeginEditing(initialText: " ")
        default:
            if modifiers.isDisjoint(with: [.command, .control, .option]),
               let characters = event.characters, let scalar = characters.unicodeScalars.first,
               !CharacterSet.controlCharacters.contains(scalar), scalar.value < 0xF700 {
                // Typing replaces the cell's value, as in a spreadsheet.
                keyboardHandler?.gridBeginEditing(initialText: characters)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    @objc func copy(_ sender: Any?) { keyboardHandler?.gridCopy() }
    @objc func paste(_ sender: Any?) { keyboardHandler?.gridPaste() }

    /// Without an Edit menu (benchmark window, tests) ⌘C/⌘V still reach the grid.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, NSApp.mainMenu?.item(withTitle: "Edit") == nil,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "c": copy(nil); return true
        case "v": paste(nil); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): return selectedRow >= 0
        case #selector(paste(_:)): return selectedRow >= 0 && NSPasteboard.general.string(forType: .string) != nil
        default: return super.validateUserInterfaceItem(item)
        }
    }
}
