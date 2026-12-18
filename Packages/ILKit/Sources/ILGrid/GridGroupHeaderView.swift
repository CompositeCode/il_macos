import AppKit

/// A full-width group header row in a grouped table: disclosure triangle, the group's value and its row count.
@MainActor
final class GridGroupHeaderView: NSTableCellView {
    let disclosure = NSButton()
    private let title = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private(set) var header: GridGroupHeader?
    /// Called with the group key when the triangle is clicked (or VoiceOver presses the header).
    var onToggle: ((String) -> Void)?

    static let identifier = NSUserInterfaceItemIdentifier("grid.group-header")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.title = ""
        disclosure.target = self
        disclosure.action = #selector(toggle)
        disclosure.refusesFirstResponder = true
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        count.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        count.textColor = .secondaryLabelColor
        for view in [disclosure, title, count] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            disclosure.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            disclosure.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.leadingAnchor.constraint(equalTo: disclosure.trailingAnchor, constant: 2),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            count.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 6),
            count.centerYAnchor.constraint(equalTo: centerYAnchor),
            count.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.disclosureTriangle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var label: String { title.stringValue }

    func configure(_ header: GridGroupHeader, label: String) {
        self.header = header
        title.stringValue = label
        count.stringValue = header.countText
        disclosure.state = header.isCollapsed ? .off : .on
        let rows = header.count == 1 && header.isCountExact ? "1 row" : "\(header.countText) rows"
        setAccessibilityLabel("Group \(label), \(rows)")
        setAccessibilityValue(header.isCollapsed ? "collapsed" : "expanded")
        setAccessibilityIdentifier("grid-group-\(label)")
        toolTip = header.isCountExact ? nil : "More rows in this group appear as they load."
    }

    override func accessibilityPerformPress() -> Bool {
        toggle()
        return true
    }

    @objc func toggle() {
        guard let header else { return }
        onToggle?(header.key)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: isFlipped ? bounds.maxY - 1 : 0, width: bounds.width, height: 1).fill()
    }
}
