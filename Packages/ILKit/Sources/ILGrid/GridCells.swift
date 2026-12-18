import AppKit
import ILCore

/// What a cell needs to draw: value, field, and placeholder/focus state. Cells never know about rows,
/// paging or the network (they forward intent to `GridCellActions`).
struct GridCellContent {
    var value: JSONValue?
    var field: GridField
    var isPlaceholder: Bool
    var isEditable: Bool
    /// Initials of someone else whose cell cursor is here (realtime presence).
    var presence: String? = nil
    /// Text from the grid owner instead of the raw value (names for person and link-to-row IDs).
    var displayText: String? = nil

    var text: String { displayText ?? CellValueCodec.display(value, for: field) }
}

@MainActor
protocol GridCellActions: AnyObject {
    func cell(_ cell: GridCellView, commit value: JSONValue)
}

/// Row view. Optionally flattens its cells into one layer (`canDrawSubviewsIntoLayer`) and records
/// drawing for a background thread (`drawsAsynchronously`); both were measured in S-2
/// (docs/spikes/S-2-data-grid.md).
final class GridRowView: NSTableRowView {
    init(frame frameRect: NSRect, flattens: Bool, drawsAsynchronously: Bool) {
        super.init(frame: frameRect)
        canDrawSubviewsIntoLayer = flattens
        if flattens, drawsAsynchronously {
            wantsLayer = true
            layer?.drawsAsynchronously = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// Base cell: draws itself (no NSTextField, no sublayers) so scrolling creates no per-cell layers.
/// Subclasses draw their content; the placeholder bar (row still loading) and the keyboard cell
/// cursor are drawn here. Editors are real controls, created only while editing.
@MainActor
class GridCellView: NSTableCellView {
    weak var actions: GridCellActions?
    private(set) var content: GridCellContent?

    var isCellFocused = false {
        didSet { if oldValue != isCellFocused { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isOpaque: Bool { false }

    func configure(_ content: GridCellContent) {
        Self.configureCount += 1
        self.content = content
        needsDisplay = true
    }

    // Accessibility is answered on demand: VoiceOver asks only for the cells it visits, so scrolling
    // doesn't pay for formatting an accessibility value per cell.
    override func accessibilityLabel() -> String? { content?.field.label }

    override func accessibilityValue() -> Any? {
        guard let content else { return nil }
        return content.isPlaceholder ? "Loading" : accessibilityText(for: content)
    }

    func accessibilityText(for content: GridCellContent) -> String {
        content.text
    }

    /// Cell draws since launch (measurement: draws per frame tell whether scrolling redraws old rows).
    nonisolated(unsafe) static var drawCount = 0
    /// Cell configurations since launch.
    nonisolated(unsafe) static var configureCount = 0

    override func draw(_ dirtyRect: NSRect) {
        Self.drawCount += 1
        guard let content else { return }
        if content.isPlaceholder {
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: 6, y: (bounds.height - 8) / 2, width: max(bounds.width * 0.6 - 6, 8), height: 8),
                         xRadius: 3, yRadius: 3).fill()
        } else {
            drawContent(content, in: bounds.insetBy(dx: 5, dy: 0))
        }
        // Grid lines are drawn by the cells: NSTableView's own grid and alternating-row drawing cost
        // ~2 ms per frame while scrolling in S-2.
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
        NSRect(x: 0, y: isFlipped ? bounds.maxY - 1 : 0, width: bounds.width, height: 1).fill()
        if let presence = content.presence {
            NSColor.systemOrange.setStroke()
            let outline = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
            outline.lineWidth = 2
            outline.stroke()
            let badge = NSRect(x: bounds.maxX - 18, y: isFlipped ? 1 : bounds.maxY - 11, width: 17, height: 10)
            NSColor.systemOrange.setFill()
            NSBezierPath(roundedRect: badge, xRadius: 2, yRadius: 2).fill()
            Self.drawText(String(presence.prefix(2)), in: badge, color: .white, alignment: .center, font: .systemFont(ofSize: 7, weight: .bold))
        }
        if isCellFocused {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 2, yRadius: 2)
            ring.lineWidth = 2
            ring.stroke()
        }
    }

    func drawContent(_ content: GridCellContent, in rect: NSRect) {}

    /// Begins type-specific editing. Returns true when an inline text editor took focus.
    func beginEditing(initialText: String?) -> Bool { false }

    /// Draws one line of text, vertically centred, truncated with an ellipsis.
    static func drawText(_ text: String, in rect: NSRect, color: NSColor = .labelColor, alignment: NSTextAlignment = .natural,
                         font: NSFont = .systemFont(ofSize: NSFont.systemFontSize)) {
        guard !text.isEmpty else { return }
        let attributes = TextAttributes.make(color: color, alignment: alignment, font: font)
        let height = ceil(font.ascender - font.descender)
        let line = NSRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        (text as NSString).draw(with: line, options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], attributes: attributes)
    }
}

/// Attribute dictionaries would otherwise be rebuilt on every draw; cache them per style.
@MainActor
enum TextAttributes {
    private struct Key: Hashable { var color: NSColor; var alignment: Int; var font: NSFont }
    private static var cache: [Key: [NSAttributedString.Key: Any]] = [:]

    static func make(color: NSColor, alignment: NSTextAlignment, font: NSFont) -> [NSAttributedString.Key: Any] {
        let key = Key(color: color, alignment: alignment.rawValue, font: font)
        if let cached = cache[key] { return cached }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        cache[key] = attributes
        return attributes
    }
}

// MARK: - Text (text, textarea, markdown, number, currency, email, url, tel, duration, datetime, and fallback)

@MainActor
final class GridTextCellView: GridCellView {
    /// The inline editor; exists only while editing.
    private(set) var editor: NSTextField?
    weak var editorDelegate: NSTextFieldDelegate?
    private var displayText = ""

    override func configure(_ content: GridCellContent) {
        super.configure(content)
        displayText = content.isPlaceholder ? "" : content.text
    }

    override func drawContent(_ content: GridCellContent, in rect: NSRect) {
        guard editor == nil else { return }
        Self.drawText(displayText, in: rect,
                      color: content.field.type.isTextEditable ? .labelColor : .secondaryLabelColor,
                      alignment: content.field.type.isNumeric ? .right : .natural)
    }

    override func beginEditing(initialText: String?) -> Bool {
        guard let content, content.isEditable, content.field.type.isTextEditable, editor == nil else { return false }
        let editor = NSTextField(string: initialText ?? CellValueCodec.clipboardText(content.value, for: content.field))
        editor.isBordered = false
        editor.focusRingType = .none
        editor.drawsBackground = true
        editor.backgroundColor = .textBackgroundColor
        editor.font = .systemFont(ofSize: NSFont.systemFontSize)
        editor.alignment = content.field.type.isNumeric ? .right : .natural
        editor.cell?.usesSingleLineMode = true
        editor.cell?.isScrollable = true
        editor.delegate = editorDelegate
        editor.setAccessibilityLabel(content.field.label)
        let height = editor.intrinsicContentSize.height
        editor.frame = NSRect(x: 3, y: (bounds.height - height) / 2, width: bounds.width - 6, height: height)
        editor.autoresizingMask = [.width]
        addSubview(editor)
        self.editor = editor
        needsDisplay = true
        guard window?.makeFirstResponder(editor) == true else { endEditingUI(); return false }
        if initialText != nil, let fieldEditor = editor.currentEditor() {
            fieldEditor.selectedRange = NSRange(location: (fieldEditor.string as NSString).length, length: 0)
        }
        return true
    }

    func cancelEditing() { endEditingUI() }

    func endEditingUI() {
        editor?.delegate = nil
        editor?.removeFromSuperview()
        editor = nil
        needsDisplay = true
    }
}

// MARK: - Boolean (checkbox)

@MainActor
final class GridCheckboxCellView: GridCellView {
    private let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        checkbox.target = self
        checkbox.action = #selector(toggled)
        checkbox.refusesFirstResponder = true
        addSubview(checkbox)
    }

    override func layout() {
        super.layout()
        let size = checkbox.intrinsicContentSize
        checkbox.frame = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    override func configure(_ content: GridCellContent) {
        super.configure(content)
        checkbox.isHidden = content.isPlaceholder
        checkbox.isEnabled = content.isEditable
        let state: NSControl.StateValue = content.value?.boolValue == true ? .on : .off
        if checkbox.state != state { checkbox.state = state }
        checkbox.setAccessibilityLabel(content.field.label)
    }

    @objc private func toggled() { actions?.cell(self, commit: .bool(checkbox.state == .on)) }

    /// Space / Return toggles.
    override func beginEditing(initialText: String?) -> Bool {
        guard let content, content.isEditable else { return false }
        checkbox.state = checkbox.state == .on ? .off : .on
        toggled()
        return false
    }
}

// MARK: - Select / priority (pill + popup menu)

@MainActor
final class GridSelectCellView: GridCellView {
    private var label = ""
    private static let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)

    override func configure(_ content: GridCellContent) {
        super.configure(content)
        label = content.isPlaceholder ? "" : CellValueCodec.display(content.value, for: content.field)
    }

    override func drawContent(_ content: GridCellContent, in rect: NSRect) {
        guard !label.isEmpty else { return }
        let attributes = TextAttributes.make(color: .labelColor, alignment: .natural, font: Self.font)
        let width = min((label as NSString).size(withAttributes: attributes).width + 12, rect.width)
        let pill = NSRect(x: rect.minX, y: rect.midY - 8, width: width, height: 16)
        Self.color(for: content.value?.stringValue ?? "").setFill()
        NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4).fill()
        Self.drawText(label, in: pill.insetBy(dx: 6, dy: 0), font: Self.font)
    }

    /// Stable colour per option value (the app would use the option's colour from the schema).
    static func color(for value: String) -> NSColor {
        let hue = Double(value.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
        return NSColor(hue: hue, saturation: 0.25, brightness: 0.95, alpha: 0.6)
    }

    /// Return / click opens the options as a menu anchored on the cell.
    override func beginEditing(initialText: String?) -> Bool {
        guard let content, content.isEditable else { return false }
        let menu = NSMenu()
        let clear = NSMenuItem(title: "None", action: #selector(choose(_:)), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
        menu.addItem(.separator())
        for option in content.field.options {
            let item = NSMenuItem(title: option.label, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.value
            item.state = content.value?.stringValue == option.value ? .on : .off
            menu.addItem(item)
        }
        let selected = menu.items.first { $0.state == .on }
        menu.popUp(positioning: selected, at: NSPoint(x: 4, y: bounds.height - 2), in: self)
        return false
    }

    @objc private func choose(_ item: NSMenuItem) {
        actions?.cell(self, commit: (item.representedObject as? String).map(JSONValue.string) ?? .null)
    }
}

// MARK: - Rating (stars; click or digits)

@MainActor
final class GridRatingCellView: GridCellView {
    private static let font = NSFont.systemFont(ofSize: 12)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked(_:))))
    }

    private var rating: Int { content?.value.flatMap(CellValueCodec.numberValue).map(Int.init) ?? 0 }

    override func accessibilityText(for content: GridCellContent) -> String {
        "\(min(rating, content.field.ratingMax)) of \(content.field.ratingMax)"
    }

    override func drawContent(_ content: GridCellContent, in rect: NSRect) {
        let max = content.field.ratingMax
        let value = min(rating, max)
        let filled = String(repeating: "★", count: value)
        Self.drawText(filled, in: rect, color: .systemOrange, font: Self.font)
        let filledWidth = (filled as NSString).size(withAttributes: [.font: Self.font]).width
        Self.drawText(String(repeating: "☆", count: max - value), in: rect.offsetBy(dx: filledWidth, dy: 0),
                      color: .tertiaryLabelColor, font: Self.font)
    }

    @objc private func clicked(_ recognizer: NSClickGestureRecognizer) {
        guard let content, content.isEditable, !content.isPlaceholder else { return }
        let starWidth = max(("★" as NSString).size(withAttributes: [.font: Self.font]).width, 1)
        let x = recognizer.location(in: self).x - 5
        let clickedStar = min(max(Int(x / starWidth) + 1, 0), content.field.ratingMax)
        // Clicking the current rating clears it.
        actions?.cell(self, commit: .number(Double(clickedStar == rating ? 0 : clickedStar)))
    }

    /// Typing a digit sets the rating.
    override func beginEditing(initialText: String?) -> Bool {
        guard let content, content.isEditable, let initialText, let digit = Int(initialText), digit <= content.field.ratingMax else { return false }
        actions?.cell(self, commit: .number(Double(digit)))
        return false
    }
}

// MARK: - Date (text + calendar popover)

@MainActor
final class GridDateCellView: GridCellView, NSPopoverDelegate {
    private var displayText = ""
    private var popover: NSPopover?
    private var picker: NSDatePicker?

    override func configure(_ content: GridCellContent) {
        super.configure(content)
        displayText = content.isPlaceholder ? "" : CellValueCodec.display(content.value, for: content.field)
    }

    override func drawContent(_ content: GridCellContent, in rect: NSRect) {
        Self.drawText(displayText, in: rect)
    }

    override func beginEditing(initialText: String?) -> Bool {
        guard let content, content.isEditable else { return false }
        let picker = NSDatePicker()
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.timeZone = TimeZone(identifier: "UTC")
        picker.dateValue = content.value?.stringValue.flatMap(Formatters.isoDate.date(from:)) ?? Date()
        picker.sizeToFit()
        let controller = NSViewController()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: picker.frame.width + 16, height: picker.frame.height + 16))
        picker.frame.origin = NSPoint(x: 8, y: 8)
        container.addSubview(picker)
        controller.view = container
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.delegate = self
        self.picker = picker
        self.popover = popover
        popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        window?.makeFirstResponder(picker)
        return false
    }

    /// Commits the picked date when the popover closes.
    func popoverDidClose(_ notification: Notification) {
        defer { popover = nil; picker = nil }
        guard let picker, let content else { return }
        let iso = Formatters.isoDate.string(from: picker.dateValue)
        if content.value?.stringValue != iso { actions?.cell(self, commit: .string(iso)) }
    }
}
