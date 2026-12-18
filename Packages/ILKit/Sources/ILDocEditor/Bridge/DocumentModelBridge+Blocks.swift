import AppKit
import ILCore
import ILDocModel

/// Block attributes the website edits in place: a code block's `language` (Tiptap
/// `CodeBlockLowlight`) and an ordered list's `start`.
extension DocumentModelBridge {

    // MARK: Code block language

    /// Languages offered by the picker: the ids lowlight's `common` set uses on the website.
    public static let codeLanguages: [(id: String, title: String)] = [
        ("bash", "Bash"), ("c", "C"), ("cpp", "C++"), ("csharp", "C#"), ("css", "CSS"), ("diff", "Diff"),
        ("go", "Go"), ("graphql", "GraphQL"), ("xml", "HTML / XML"), ("java", "Java"), ("javascript", "JavaScript"),
        ("json", "JSON"), ("kotlin", "Kotlin"), ("markdown", "Markdown"), ("objectivec", "Objective-C"),
        ("php", "PHP"), ("python", "Python"), ("ruby", "Ruby"), ("rust", "Rust"), ("scss", "SCSS"),
        ("shell", "Shell"), ("sql", "SQL"), ("swift", "Swift"), ("typescript", "TypeScript"), ("yaml", "YAML"),
    ]

    /// Path of the code block at the caret, if the caret is in one.
    func codeBlockPath(at offset: Int? = nil) -> [Int]? {
        guard let pos = position(at: offset ?? selectedRange.location), root[path: pos.block]?.type == "codeBlock" else { return nil }
        return pos.block
    }

    /// The language of the code block at the caret: nil outside code blocks, "" for plain text.
    public var codeBlockLanguage: String? {
        guard let path = codeBlockPath() else { return nil }
        return root[path: path]?.attrs?["language"]?.stringValue ?? ""
    }

    /// Sets (or with nil / "" clears) the language of the code block at the caret or `offset`.
    @discardableResult
    public func setCodeBlockLanguage(_ language: String?, at offset: Int? = nil) -> Bool {
        guard let path = codeBlockPath(at: offset) else { return false }
        let selection = selectedRange
        let value: ILDocModel.JSONValue = (language?.isEmpty ?? true) ? .null : .string(language!.lowercased())
        let done = run { root in
            root.update(at: path) { block in
                var attrs = block.attrs ?? [:]
                attrs["language"] = value
                block.attrs = attrs.filter { !$0.value.isNull }
                if block.attrs?.isEmpty == true { block.attrs = nil }
            }
            return TextPosition(block: path, offset: 0)
        }
        if done { select(selection) }
        return done
    }

    // MARK: Ordered list start

    /// Path of the innermost ordered list around the caret (or `offset`).
    func orderedListPath(at offset: Int? = nil) -> [Int]? {
        guard let pos = position(at: offset ?? selectedRange.location) else { return nil }
        var path = pos.block
        while !path.isEmpty {
            path.removeLast()
            if root[path: path]?.type == "orderedList" { return path }
        }
        return nil
    }

    /// The start number of the ordered list at the caret, nil outside ordered lists.
    public var orderedListStart: Int? {
        orderedListPath().map { Int(root[path: $0]?.attrs?["start"]?.numberValue ?? 1) }
    }

    /// Numbers the ordered list at the caret (or `offset`) from `start` (Tiptap's `start`; ≥ 0).
    @discardableResult
    public func setOrderedListStart(_ start: Int, at offset: Int? = nil) -> Bool {
        guard let path = orderedListPath(at: offset), let caret = position(at: offset ?? selectedRange.location) else { return false }
        let selection = selectedRange
        let done = run { root in
            root.update(at: path) { list in
                var attrs = list.attrs ?? [:]
                attrs["start"] = .number(Double(max(start, 0)))
                list.attrs = attrs
            }
            return caret
        }
        if done { select(selection) }
        return done
    }

    /// A click on an ordered list's number: ask for a new start (the host may override).
    func requestListStart(atCharacterIndex index: Int) -> Bool {
        guard !document.isReadOnly, let current = orderedListPath(at: index).flatMap({ root[path: $0] }) else { return false }
        let start = Int(current.attrs?["start"]?.numberValue ?? 1)
        if let onRequestListStart {
            onRequestListStart(start) { [weak self] value in self?.setOrderedListStart(value, at: index) }
            return true
        }
        ListStartPopover.show(for: self, at: index, start: start)
        return true
    }

    // MARK: Drops from elsewhere (spec 7.3, 12 "Other ways in")

    /// The handler for dropped messages, rows and lists (cells use their table's editor's).
    var sendDropHandler: (([SendDragItem], String?) -> Void)? {
        onSendItemsDropped ?? cell?.attachment?.host?.onSendItemsDropped
    }

    /// The text of the heading at or above a buffer offset (top level), if any: Send to… inserts
    /// after it (`position: after_heading`), otherwise at the end.
    public func heading(atOrAbove offset: Int) -> String? {
        guard let ref = lineRef(at: offset) else { return nil }
        for index in stride(from: min(ref.block, root.children.count - 1), through: 0, by: -1) where root.children[index].type == "heading" {
            let title = root.children[index].textContent.trimmingCharacters(in: .whitespaces)
            if !title.isEmpty { return title }
        }
        return nil
    }

    /// Messages, rows or lists dropped at `index`: the host starts Send to… into this document.
    @discardableResult
    public func dropSendItems(_ items: [SendDragItem], atCharacterIndex index: Int) -> Bool {
        if let table = cell?.attachment, let host = table.host, let top = table.path.first, let offset = host.offset(forTopBlock: top) {
            return host.dropSendItems(items, atCharacterIndex: offset)
        }
        guard !items.isEmpty, let handler = onSendItemsDropped else { return false }
        handler(items, heading(atOrAbove: index))
        return true
    }

    // MARK: Context menu

    /// Adds Code Language and Start Numbering At… when the click is in a code block or ordered list.
    func addBlockMenuItems(to menu: NSMenu, at index: Int) {
        guard !document.isReadOnly else { return }
        var items: [NSMenuItem] = []
        if codeBlockPath(at: index) != nil {
            let current = root[path: codeBlockPath(at: index)!]?.attrs?["language"]?.stringValue ?? ""
            let item = NSMenuItem(title: "Code Language", action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: "Code Language")
            for (id, title) in [("", "Plain Text")] + Self.codeLanguages {
                let entry = BlockMenuItem(title: title) { [weak self] in self?.setCodeBlockLanguage(id, at: index) }
                entry.state = id == current ? .on : .off
                submenu.addItem(entry)
            }
            item.submenu = submenu
            items.append(item)
        }
        if orderedListPath(at: index) != nil {
            items.append(BlockMenuItem(title: "Start Numbering At…") { [weak self] in _ = self?.requestListStart(atCharacterIndex: index) })
        }
        guard !items.isEmpty else { return }
        menu.insertItem(.separator(), at: 0)
        for item in items.reversed() { menu.insertItem(item, at: 0) }
    }

    // MARK: The language picker over a code block

    var codeLanguagePicker: CodeLanguagePicker {
        if let existing = textView.subviews.compactMap({ $0 as? CodeLanguagePicker }).first { return existing }
        let picker = CodeLanguagePicker.make(for: self)
        textView.addSubview(picker)
        return picker
    }

    /// Shows the picker at the top right of the code block with the caret; hides it elsewhere.
    func updateCodeLanguagePicker() {
        guard !document.isReadOnly, textView.window != nil, let path = codeBlockPath(),
              let start = offset(for: TextPosition(block: path, offset: 0)),
              let range = textRange(NSRange(location: start, length: 0)), let layout = textView.textLayoutManager else {
            textView.subviews.compactMap { $0 as? CodeLanguagePicker }.forEach { $0.isHidden = true }
            return
        }
        var line = CGRect.zero
        layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in line = frame; return false }
        let picker = codeLanguagePicker
        picker.select(language: root[path: path]?.attrs?["language"]?.stringValue ?? "")
        let size = picker.fittingSize
        let origin = textView.textContainerOrigin
        let right = (textView.textContainer?.size.width ?? textView.bounds.width) + origin.x - 4
        picker.frame = NSRect(x: max(right - size.width, 4), y: max(line.minY + origin.y - 2, 0), width: size.width, height: size.height)
        picker.isHidden = false
    }
}

/// A menu item that runs a closure.
final class BlockMenuItem: NSMenuItem {
    private let body: () -> Void
    init(title: String, _ body: @escaping () -> Void) {
        self.body = body
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func run() { body() }
}

/// The code block's language pop-up (top right of the block holding the caret).
@MainActor
final class CodeLanguagePicker: NSPopUpButton {
    weak var bridge: DocumentModelBridge?

    static func make(for bridge: DocumentModelBridge) -> CodeLanguagePicker {
        let picker = CodeLanguagePicker(frame: .zero, pullsDown: false)
        picker.bridge = bridge
        picker.controlSize = .mini
        picker.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        picker.isBordered = false
        picker.addItem(withTitle: "Plain Text")
        picker.lastItem?.representedObject = ""
        for (id, title) in DocumentModelBridge.codeLanguages {
            picker.addItem(withTitle: title)
            picker.lastItem?.representedObject = id
        }
        picker.target = picker
        picker.action = #selector(changed)
        picker.setAccessibilityLabel("Code language")
        picker.setAccessibilityIdentifier("doc-code-language")
        picker.isHidden = true
        return picker
    }

    func select(language: String) {
        let index = itemArray.firstIndex { ($0.representedObject as? String) == language.lowercased() }
        if let index { selectItem(at: index) } else {
            // A language the website set that isn't in the list: show it as is.
            addItem(withTitle: language)
            lastItem?.representedObject = language
            select(lastItem)
        }
    }

    @objc private func changed() {
        bridge?.setCodeBlockLanguage(selectedItem?.representedObject as? String)
    }
}

/// A small popover to renumber an ordered list (a click on its number, or the context menu).
@MainActor
final class ListStartPopover: NSViewController {
    private let field = NSTextField()
    private let stepper = NSStepper()
    private weak var bridge: DocumentModelBridge?
    private var index = 0

    static func show(for bridge: DocumentModelBridge, at index: Int, start: Int) {
        let controller = ListStartPopover()
        controller.bridge = bridge
        controller.index = index
        controller.loadView()
        controller.field.integerValue = start
        controller.stepper.integerValue = start
        guard bridge.textView.window != nil, let range = bridge.textRange(NSRange(location: index, length: 0)),
              let layout = bridge.textView.textLayoutManager else { return }
        var line = CGRect.zero
        layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in line = frame; return false }
        let origin = bridge.textView.textContainerOrigin
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.show(relativeTo: line.offsetBy(dx: origin.x - 20, dy: origin.y), of: bridge.textView, preferredEdge: .minY)
    }

    override func loadView() {
        let label = NSTextField(labelWithString: "Start at")
        field.formatter = { let f = NumberFormatter(); f.minimum = 0; f.allowsFloats = false; return f }()
        field.frame.size.width = 60
        field.target = self
        field.action = #selector(commit)
        field.setAccessibilityIdentifier("doc-list-start")
        stepper.minValue = 0
        stepper.maxValue = 99_999
        stepper.target = self
        stepper.action = #selector(stepped)
        let stack = NSStackView(views: [label, field, stepper])
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        view = stack
    }

    @objc private func stepped() {
        field.integerValue = stepper.integerValue
        commit()
    }

    @objc private func commit() {
        bridge?.setOrderedListStart(field.integerValue, at: index)
    }
}
