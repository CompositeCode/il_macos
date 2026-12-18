import AppKit
import ILDocModel

/// VoiceOver for what the layout fragment draws instead of storing as text: list bullets and
/// numbers, and task checkboxes (gate caveat 3). Task checkboxes are accessibility children
/// (checkbox role, checked value, press toggles); every list item is reachable through the
/// **List Items** and **Tasks** rotors, which announce the marker with the item's text.
public struct ListMarkerInfo: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Nesting depth, 0 for a top-level list.
        case bullet(level: Int)
        case ordered(String)
        case task(checked: Bool)
    }
    public var kind: Kind
    /// The line's range in the buffer (without its "\n").
    public var range: NSRange
    public var text: String

    /// What VoiceOver says for the item.
    public var spokenDescription: String {
        switch kind {
        case .bullet(let depth): return depth > 0 ? "Bullet, level \(depth + 1): \(text)" : "Bullet: \(text)"
        case .ordered(let label): return "\(label) \(text)"
        case .task(let checked): return "\(checked ? "Done" : "Not done") task: \(text)"
        }
    }
}

extension DocumentModelBridge {
    /// The list markers of every line, in order.
    public func listMarkers() -> [ListMarkerInfo] {
        var out: [ListMarkerInfo] = []
        let string = storage.string as NSString
        for block in blocks {
            for line in block.lines where line.isTextblock {
                let start = block.location + line.offset
                guard start < storage.length,
                      let decoration = storage.attribute(.ilDecoration, at: start, effectiveRange: nil) as? LineDecoration else { continue }
                let kind: ListMarkerInfo.Kind
                switch decoration.marker {
                case .none: continue
                case .bullet(let level): kind = .bullet(level: level)
                case .ordered(let label): kind = .ordered(label)
                case .task(let checked): kind = .task(checked: checked)
                }
                let range = NSRange(location: start, length: line.length)
                out.append(ListMarkerInfo(kind: kind, range: range, text: Self.plain(string.substring(with: range))))
            }
        }
        return out
    }
}

/// A task item's checkbox, for VoiceOver.
@MainActor
final class TaskCheckboxElement: NSAccessibilityElement {
    weak var textView: DocTextView?
    let marker: ListMarkerInfo

    init(textView: DocTextView, marker: ListMarkerInfo) {
        self.textView = textView
        self.marker = marker
        super.init()
        setAccessibilityParent(textView)
        setAccessibilityRole(.checkBox)
        if case .task(let checked) = marker.kind { setAccessibilityValue(NSNumber(value: checked ? 1 : 0)) }
        setAccessibilityLabel(marker.text.isEmpty ? "Task" : marker.text)
        setAccessibilityHelp("Ticks or unticks the task.")
    }

    override func accessibilityFrame() -> NSRect {
        guard let textView, let window = textView.window, let rect = textView.markerRect(forLineAt: marker.range.location) else { return .zero }
        return window.convertToScreen(textView.convert(rect, to: nil))
    }

    override func accessibilityPerformPress() -> Bool {
        textView?.bridge?.toggleTask(atCharacterIndex: marker.range.location) ?? false
    }
}

extension DocTextView {
    /// The marker's rectangle for the line starting at `location` (view coordinates).
    func markerRect(forLineAt location: Int) -> NSRect? {
        guard let layout = textLayoutManager, let content = textContentStorage,
              let textLocation = content.location(content.documentRange.location, offsetBy: location),
              let fragment = layout.textLayoutFragment(for: textLocation),
              let decoration = textStorage?.attribute(.ilDecoration, at: location, effectiveRange: nil) as? LineDecoration else { return nil }
        let box = BlockLayoutFragment.markerRect(for: decoration, in: fragment.layoutFragmentFrame)
        return box.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// Checkbox elements for the task items (rebuilt when asked; VoiceOver asks after changes).
    func taskCheckboxElements() -> [TaskCheckboxElement] {
        guard let bridge else { return [] }
        return bridge.listMarkers().compactMap { marker in
            guard case .task = marker.kind else { return nil }
            return TaskCheckboxElement(textView: self, marker: marker)
        }
    }

    func listRotors() -> [NSAccessibilityCustomRotor] {
        [NSAccessibilityCustomRotor(label: "List Items", itemSearchDelegate: ListRotorDelegate(view: self, tasksOnly: false)),
         NSAccessibilityCustomRotor(label: "Tasks", itemSearchDelegate: ListRotorDelegate(view: self, tasksOnly: true))]
    }
}

/// Walks list items (or only tasks) for a VoiceOver rotor.
@MainActor
final class ListRotorDelegate: NSObject, @preconcurrency NSAccessibilityCustomRotorItemSearchDelegate {
    weak var view: DocTextView?
    let tasksOnly: Bool
    /// Rotors hold their delegate weakly; keep each one alive with its view.
    private static var alive: [ObjectIdentifier: [ListRotorDelegate]] = [:]

    init(view: DocTextView, tasksOnly: Bool) {
        self.view = view
        self.tasksOnly = tasksOnly
        super.init()
        var kept = Self.alive[ObjectIdentifier(view)] ?? []
        kept.removeAll { $0.tasksOnly == tasksOnly }
        kept.append(self)
        Self.alive[ObjectIdentifier(view)] = kept
    }

    func rotor(_ rotor: NSAccessibilityCustomRotor, resultFor parameters: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        guard let view, let bridge = view.bridge else { return nil }
        let markers = bridge.listMarkers().filter { marker in
            if case .task = marker.kind { return true }
            return !tasksOnly
        }
        let current = parameters.currentItem?.targetRange.location ?? (parameters.searchDirection == .next ? -1 : Int.max)
        let next = parameters.searchDirection == .next
            ? markers.first { $0.range.location > current }
            : markers.last { $0.range.location < current }
        guard let next else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: view)
        result.targetRange = next.range
        result.customLabel = next.spokenDescription
        return result
    }
}
