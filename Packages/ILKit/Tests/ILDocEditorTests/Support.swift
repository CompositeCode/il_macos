import AppKit
import Foundation
import Testing
@testable import ILDocEditor
@testable import ILDocModel

let bold = PMMark(.bold)
let italic = PMMark(.italic)

func text(_ s: String, _ marks: PMMark...) -> PMNode { .text(s, marks: marks) }
func p(_ content: PMNode...) -> PMNode { PMNode(.paragraph, content) }
func p(_ s: String) -> PMNode { s.isEmpty ? PMNode(.paragraph) : PMNode(.paragraph, [.text(s)]) }
func h(_ level: Int, _ s: String) -> PMNode { PMNode(.heading, attrs: ["level": .number(Double(level))], [.text(s)]) }
func doc(_ content: PMNode...) -> PMNode { PMNode(.doc, content) }
func li(_ content: PMNode...) -> PMNode { PMNode(.listItem, content) }
func ul(_ items: PMNode...) -> PMNode { PMNode(.bulletList, items) }
func ol(_ items: PMNode...) -> PMNode { PMNode(.orderedList, attrs: ["start": 1], items) }
func task(_ checked: Bool, _ content: PMNode...) -> PMNode { PMNode(.taskItem, attrs: ["checked": .bool(checked)], content) }
func tasks(_ items: PMNode...) -> PMNode { PMNode(.taskList, items) }
func quote(_ content: PMNode...) -> PMNode { PMNode(.blockquote, content) }
func code(_ s: String) -> PMNode { PMNode(.codeBlock, s.isEmpty ? [] : [.text(s)]) }
func embed(_ url: String, _ label: String) -> PMNode { PMNode(.ilEmbed, attrs: ["url": .string(url), "label": .string(label)]) }
func cell(_ s: String, header: Bool = false) -> PMNode {
    PMNode(type: header ? "tableHeader" : "tableCell", attrs: ["colspan": 1, "rowspan": 1], content: [p(s)])
}
func row(_ cells: PMNode...) -> PMNode { PMNode(.tableRow, cells) }
func table(_ rows: PMNode...) -> PMNode { PMNode(.table, rows) }

/// An editor on a fresh Yjs document holding `content`; collects the updates it sends.
@MainActor
final class Harness {
    let document: EditorDocument
    let bridge: DocumentModelBridge
    var updates: [Data] = []

    init(_ content: PMNode, clientID: UInt64 = 10) throws {
        let yrs = YrsDocument(clientID: clientID)
        _ = try yrs.replaceContent(with: content)
        document = EditorDocument(yrs: yrs)
        bridge = try DocumentModelBridge(document: document)
        document.onLocalUpdate = { [unowned self] in self.updates.append($0) }
    }

    /// An editor on a Yjs state (e.g. a fixture made by the real Yjs + y-prosemirror).
    init(state: Data, clientID: UInt64) throws {
        document = EditorDocument(yrs: try YrsDocument(state: state, clientID: clientID))
        bridge = try DocumentModelBridge(document: document)
        document.onLocalUpdate = { [unowned self] in self.updates.append($0) }
    }

    /// A second editor on a copy of the same document (another Mac, or the website's state).
    init(copyOf other: Harness, clientID: UInt64) throws {
        let yrs = try YrsDocument(state: other.document.yrs.encodeStateAsUpdate(), clientID: clientID)
        document = EditorDocument(yrs: yrs)
        bridge = try DocumentModelBridge(document: document)
        document.onLocalUpdate = { [unowned self] in self.updates.append($0) }
    }

    var view: DocTextView { bridge.textView }
    var tree: PMNode { (try? document.yrs.prosemirrorJSON()) ?? PMNode(type: "doc") }
    var text: String { bridge.text }

    /// Puts the caret at `offset` inside the textblock at `path`.
    func caret(_ path: [Int], _ offset: Int) {
        guard let o = bridge.offset(for: TextPosition(block: path, offset: offset)) else {
            Issue.record("no line at \(path)")
            return
        }
        bridge.select(NSRange(location: o, length: 0))
    }

    func select(from a: ([Int], Int), to b: ([Int], Int)) {
        guard let x = bridge.offset(for: TextPosition(block: a.0, offset: a.1)),
              let y = bridge.offset(for: TextPosition(block: b.0, offset: b.1)) else {
            Issue.record("no line at \(a) or \(b)")
            return
        }
        bridge.select(NSRange(location: x, length: y - x))
    }

    /// The caret as a tree position.
    var caretPosition: TextPosition? { bridge.position(at: bridge.selectedRange.location) }

    /// Types like the keyboard does (NSTextView.insertText → shouldChangeText → the bridge).
    func type(_ string: String) {
        view.insertText(string, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func backspace() { view.deleteBackward(nil) }
    func forwardDelete() { view.deleteForward(nil) }
    func enter() { view.insertNewline(nil) }
    func tab() { view.insertTab(nil) }
    func shiftTab() { view.insertBacktab(nil) }

    /// Applies updates from elsewhere as the sync service would.
    func receive(_ updates: [Data]) throws {
        for update in updates {
            try document.performRemoteChange { [document] in try document.yrs.apply(update: update) }
        }
    }

    func takeUpdates() -> [Data] { defer { updates = [] }; return updates }

    func checkConsistent(_ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        let problem = bridge.consistencyProblem()
        #expect(problem == nil, comment ?? Comment(rawValue: problem ?? ""), sourceLocation: sourceLocation)
    }
}

/// Waits (up to `timeout`) for a condition that async work makes true.
@MainActor
func eventually(timeout: Duration = .seconds(10), _ condition: @MainActor () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}
