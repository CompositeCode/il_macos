import AppKit
import Foundation
import ILCore
import Testing
@testable import ILGrid

/// A fixed in-memory data source (no paging) for driving the AppKit grid.
@MainActor
final class StaticRows: GridDataSource {
    var rows: [GridRow]
    var changeHandler: (@MainActor (GridDataSourceChange) -> Void)?
    init(count: Int) {
        rows = (0..<count).map { GridRow(id: "r_\($0)", version: 1, position: "\($0)", data: ["title": .string("Row \($0)"), "done": .bool(false)]) }
    }
    var rowCount: Int { rows.count }
    func row(at index: Int) -> GridRow? { rows.indices.contains(index) ? rows[index] : nil }
    func visibleRangeDidChange(_ range: Range<Int>) {}
}

/// S-2 keyboard smoke test: the spreadsheet keyboard model on a real `NSTableView` in an offscreen window
/// (←/→ and Tab move the cell cursor, typing edits and Return commits, Space toggles a checkbox,
/// ⌥↓ moves rows, ⌘⌫ deletes, focus changes are reported for presence).
@MainActor
struct GridKeyboardSmokeTests {
    final class Recorder {
        var commits: [(row: Int, key: String, value: JSONValue)] = []
        var moves: [([Int], GridMoveDirection)] = []
        var deletes: [[Int]] = []
        var focus: [(Int?, String?)] = []
    }

    func makeGrid() -> (GridTableController, NSWindow, Recorder) {
        let fields = [GridField(key: "title", label: "Title", type: .text), GridField(key: "done", label: "Done", type: .boolean)]
        let controller = GridTableController(dataSource: StaticRows(count: 6), fields: fields)
        let recorder = Recorder()
        controller.actions = DataGridActions(
            commit: { recorder.commits.append(($0, $1, $2)) },
            move: { recorder.moves.append(($0, $1)) },
            deleteRows: { recorder.deletes.append($0) },
            focusChanged: { recorder.focus.append(($0, $1)) })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = controller.scrollView
        controller.scrollView.frame = window.contentLayoutRect
        controller.scrollView.layoutSubtreeIfNeeded()
        window.makeFirstResponder(controller.tableView)
        return (controller, window, recorder)
    }

    func key(_ window: NSWindow, _ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    @Test func arrowsTabAndFocusReporting() {
        let (grid, window, recorder) = makeGrid()
        defer { window.close() }
        grid.select(row: 1, column: 0)
        #expect(grid.focusedColumn == 0)
        grid.tableView.keyDown(with: key(window, 124, "\u{F703}"))      // →
        #expect(grid.focusedColumn == 1)
        #expect(recorder.focus.last?.0 == 1 && recorder.focus.last?.1 == "done")
        grid.tableView.keyDown(with: key(window, 48, "\t"))             // Tab wraps to the next row
        #expect(grid.tableView.selectedRow == 2)
        #expect(grid.focusedColumn == 0)
        grid.tableView.keyDown(with: key(window, 48, "\t", .shift))     // ⇧Tab wraps back
        #expect(grid.tableView.selectedRow == 1)
        #expect(grid.focusedColumn == 1)
        grid.tableView.keyDown(with: key(window, 123, "\u{F702}"))      // ←
        #expect(grid.focusedColumn == 0)
    }

    @Test func typingEditsAndReturnCommits() throws {
        let (grid, window, recorder) = makeGrid()
        defer { window.close() }
        grid.select(row: 2, column: 0)
        grid.tableView.keyDown(with: key(window, 0, "N"))               // typing starts an edit with that text
        let cell = try #require(grid.tableView.view(atColumn: 0, row: 2, makeIfNecessary: false) as? GridTextCellView)
        let editor = try #require(cell.editor)
        #expect(editor.stringValue == "N")
        editor.stringValue = "New title"
        let handled = grid.control(editor, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(handled)
        #expect(recorder.commits.count == 1)
        #expect(recorder.commits.first?.row == 2 && recorder.commits.first?.key == "title" && recorder.commits.first?.value == "New title")
        #expect(grid.tableView.selectedRow == 3, "Return commits and moves down")
        #expect(cell.editor == nil)

        // Esc cancels without committing.
        grid.tableView.keyDown(with: key(window, 36, "\r"))
        let next = try #require(grid.tableView.view(atColumn: 0, row: 3, makeIfNecessary: false) as? GridTextCellView)
        let cancelEditor = try #require(next.editor)
        _ = grid.control(cancelEditor, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        #expect(recorder.commits.count == 1)
    }

    @Test func spaceTogglesCheckboxOptionArrowMovesCommandDeleteDeletes() {
        let (grid, window, recorder) = makeGrid()
        defer { window.close() }
        grid.select(row: 0, column: 1)
        grid.tableView.keyDown(with: key(window, 49, " "))              // Space toggles the checkbox
        #expect(recorder.commits.last?.key == "done")
        #expect(recorder.commits.last?.value == .bool(true))

        grid.tableView.selectRowIndexes(IndexSet([1, 2]), byExtendingSelection: false)
        grid.tableView.keyDown(with: key(window, 125, "\u{F701}", [.option, .numericPad, .function]))  // ⌥↓
        #expect(recorder.moves.count == 1)
        #expect(recorder.moves.first?.0 == [1, 2])
        #expect(recorder.moves.first?.1 == .down)
        #expect(grid.tableView.selectedRowIndexes == IndexSet([2, 3]), "selection follows the moved rows")

        grid.tableView.keyDown(with: key(window, 51, "\u{7F}", .command))  // ⌘⌫
        #expect(recorder.deletes == [[2, 3]])
    }

    @Test func presenceBadgesRefreshOnlyChangedRows() {
        let (grid, window, _) = makeGrid()
        defer { window.close() }
        grid.setPresence(["r_1": ["title": "GH"]])
        #expect(grid.presence["r_1"]?["title"] == "GH")
        grid.setPresence([:])
        #expect(grid.presence.isEmpty)
    }
}
