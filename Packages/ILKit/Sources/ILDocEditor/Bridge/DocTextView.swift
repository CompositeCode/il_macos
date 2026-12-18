import AppKit
import ILCore
import ILDocModel
import UniformTypeIdentifiers

extension NSPasteboard.PasteboardType {
    /// `SendDragItem` (messages, rows, lists being dragged to start Send to…).
    static let ilSendItem = NSPasteboard.PasteboardType(UTType.interlinedListSendItem.identifier)
}

/// The editor's `NSTextView` (TextKit 2). Every way text changes — typing, deletion, paste, drop,
/// autocorrection, dictation, Writing Tools, input methods — passes through `shouldChangeText`,
/// which hands it to the bridge. Keys with block semantics (Return, Backspace at a line start,
/// Tab) and undo go to the bridge directly.
@MainActor
public final class DocTextView: NSTextView {
    weak var bridge: DocumentModelBridge?
    /// True while `setMarkedText` runs (the first marked-text change arrives before
    /// `hasMarkedText()` turns true).
    private(set) var isSettingMarkedText = false

    static func make() -> DocTextView {
        let view = DocTextView(usingTextLayoutManager: true)
        view.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        view.isRichText = true
        view.allowsUndo = false // yrs UndoManager: undo reverts only your own changes
        view.importsGraphics = false
        view.usesFindBar = false // DocumentFindClient searches the main buffer and table cells
        view.isIncrementalSearchingEnabled = false
        view.isContinuousSpellCheckingEnabled = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.textContainerInset = NSSize(width: 24, height: 20)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.drawsBackground = true
        view.backgroundColor = .textBackgroundColor
        view.setAccessibilityLabel("Document")
        // Writing Tools rewrites in place as plain text; the bridge diffs each line, so block
        // structure and untouched marks survive (rich results would be flattened anyway).
        view.writingToolsBehavior = .complete
        view.allowedWritingToolsResultOptions = [.plainText]
        return view
    }

    // MARK: The single entry point for buffer changes

    public override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard super.shouldChangeText(in: affectedCharRange, replacementString: replacementString) else { return false }
        return bridge?.shouldChange(in: affectedCharRange, replacement: replacementString) ?? true
    }

    public override func didChangeText() {
        super.didChangeText()
        bridge?.didChangeText()
    }

    // MARK: Input methods

    public override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        // A selection across lines is deleted (structurally) before composing starts.
        if !hasMarkedText(), let bridge, self.selectedRange().length > 0,
           bridge.lineRef(at: self.selectedRange().location)?.start != bridge.lineRef(at: NSMaxRange(self.selectedRange()))?.start {
            bridge.structuralReplace(self.selectedRange(), with: "")
        }
        isSettingMarkedText = true
        defer { isSettingMarkedText = false }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        if !hasMarkedText() { bridge?.compositionEnded() }
    }

    public override func unmarkText() {
        super.unmarkText()
        bridge?.compositionEnded()
    }

    public override func insertText(_ string: Any, replacementRange: NSRange) {
        let wasComposing = hasMarkedText()
        if wasComposing { isSettingMarkedText = true }
        super.insertText(string, replacementRange: replacementRange)
        isSettingMarkedText = false
        if wasComposing { bridge?.compositionEnded() }
    }

    // MARK: Keys with block semantics

    public override func insertNewline(_ sender: Any?) {
        guard let bridge, !hasMarkedText() else { return super.insertNewline(sender) }
        if bridge.slashMenu.isOpen, bridge.slashMenu.choose() { return }
        if NSApp?.currentEvent?.modifierFlags.contains(.shift) == true { bridge.insertHardBreak() } else { bridge.insertNewline() }
    }

    public override func insertLineBreak(_ sender: Any?) {
        guard let bridge else { return super.insertLineBreak(sender) }
        bridge.insertHardBreak()
    }

    public override func insertParagraphSeparator(_ sender: Any?) { insertNewline(sender) }

    public override func insertTab(_ sender: Any?) {
        if let menu = bridge?.slashMenu, menu.isOpen, menu.choose() { return }
        if bridge?.indent(true) == true { return }
        super.insertTab(sender)
    }

    public override func insertBacktab(_ sender: Any?) {
        if bridge?.indent(false) == true { return }
        super.insertBacktab(sender)
    }

    public override func deleteBackward(_ sender: Any?) {
        if !hasMarkedText(), bridge?.undoInputRule() == true { return }
        if !hasMarkedText(), bridge?.deleteBackwardAtLineStart() == true { return }
        super.deleteBackward(sender)
    }

    public override func deleteForward(_ sender: Any?) {
        if !hasMarkedText(), bridge?.deleteForwardAtLineEnd() == true { return }
        super.deleteForward(sender)
    }

    // MARK: Arrow keys (slash menu, tables)

    public override func moveUp(_ sender: Any?) {
        if let menu = bridge?.slashMenu, menu.isOpen, !menu.items.isEmpty { menu.move(by: -1); return }
        guard let bridge, !hasMarkedText(), bridge.handleArrow(.up, moveWithTextSystem: { super.moveUp(sender) }) else { return super.moveUp(sender) }
    }

    public override func moveDown(_ sender: Any?) {
        if let menu = bridge?.slashMenu, menu.isOpen, !menu.items.isEmpty { menu.move(by: 1); return }
        guard let bridge, !hasMarkedText(), bridge.handleArrow(.down, moveWithTextSystem: { super.moveDown(sender) }) else { return super.moveDown(sender) }
    }

    public override func moveLeft(_ sender: Any?) {
        guard let bridge, !hasMarkedText(), bridge.handleArrow(.left, moveWithTextSystem: { super.moveLeft(sender) }) else { return super.moveLeft(sender) }
    }

    public override func moveRight(_ sender: Any?) {
        guard let bridge, !hasMarkedText(), bridge.handleArrow(.right, moveWithTextSystem: { super.moveRight(sender) }) else { return super.moveRight(sender) }
    }

    public override func cancelOperation(_ sender: Any?) {
        if let menu = bridge?.slashMenu, menu.isOpen { menu.dismiss(); return }
        super.cancelOperation(sender)
    }

    // MARK: Copy, paste and drop

    public override func paste(_ sender: Any?) {
        guard let bridge else { return super.paste(sender) }
        // Copied cells pasted into a cell fill the cells from here (prosemirror-tables).
        if let cell = bridge.cell, let table = cell.attachment, !bridge.document.isReadOnly,
           table.pasteCells(from: .general, at: (cell.row, cell.column)) { return }
        bridge.paste(from: .general)
    }

    /// Paste and Match Style (⌥⇧⌘V): plain text, keeping the structure rules.
    public override func pasteAsPlainText(_ sender: Any?) {
        guard let bridge else { return super.pasteAsPlainText(sender) }
        bridge.paste(from: .general, plain: true)
    }

    public override func pasteAsRichText(_ sender: Any?) { paste(sender) }

    public override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let bridge else { return super.readSelection(from: pboard, type: type) }
        bridge.paste(from: pboard)
        return true
    }

    public override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.ilDocSlice, .fileURL, .html, .rtf, .string, .URL, .png, .tiff]
    }

    public override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let bridge else { return super.writeSelection(to: pboard, types: types) }
        return bridge.writeSelection(to: pboard)
    }

    public override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.ilDocSlice, .html, .string] }

    public override func copy(_ sender: Any?) {
        guard let bridge else { return super.copy(sender) }
        bridge.writeSelection(to: .general)
    }

    public override func cut(_ sender: Any?) {
        guard let bridge, !bridge.document.isReadOnly, bridge.writeSelection(to: .general) else { return }
        bridge.structuralReplace(selectedRange(), with: "")
    }

    // MARK: Dragging blocks

    public override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [Self.blockDragType, .ilDocSlice, .ilSendItem]
    }

    /// Messages, rows or lists dragged from elsewhere in the app (`SendDragItem`): dropping them
    /// starts Send to… into this document, positioned after the heading above the drop point.
    private func sendItems(_ sender: any NSDraggingInfo) -> [SendDragItem]? {
        guard bridge?.sendDropHandler != nil, bridge?.document.isReadOnly == false else { return nil }
        let items = (sender.draggingPasteboard.pasteboardItems ?? []).compactMap { item in
            item.data(forType: .ilSendItem).flatMap { try? JSONDecoder().decode(SendDragItem.self, from: $0) }
        }
        return items.isEmpty ? nil : items
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.availableType(from: [.ilSendItem]) != nil { return sendItems(sender) != nil ? .copy : [] }
        return super.draggingEntered(sender)
    }

    public override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        if session.draggingPasteboard.availableType(from: [Self.blockDragType]) != nil { return context == .withinApplication ? .move : [] }
        // Dragging selected text inside the app copies it: the move half (deleting the source
        // through the text system's offsets) would bypass the tree. Blocks move with the grip.
        return context == .withinApplication ? .copy : super.draggingSession(session, sourceOperationMaskFor: context)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.availableType(from: [.ilSendItem]) != nil { return sendItems(sender) != nil ? .copy : [] }
        let operation = super.draggingUpdated(sender)
        if sender.draggingPasteboard.availableType(from: [Self.blockDragType]) != nil {
            return (sender.draggingSource as AnyObject?) === self ? .move : []
        }
        return operation
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let value = sender.draggingPasteboard.string(forType: Self.blockDragType), let from = Int(value) {
            guard (sender.draggingSource as AnyObject?) === self else { return false }
            let point = convert(sender.draggingLocation, from: nil)
            return handleBlockDrop(from: from, characterIndex: characterIndexForInsertion(at: point))
        }
        if sender.draggingPasteboard.availableType(from: [.ilSendItem]) != nil {
            guard let bridge, let items = sendItems(sender) else { return false }
            let point = convert(sender.draggingLocation, from: nil)
            return bridge.dropSendItems(items, atCharacterIndex: characterIndexForInsertion(at: point))
        }
        return super.performDragOperation(sender)
    }

    // MARK: The block grip follows the pointer

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.userInfo?["il.blockHandle"] != nil { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: ["il.blockHandle": true]))
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateBlockHandle(at: convert(event.locationInWindow, from: nil))
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        let point = convert(event.locationInWindow, from: nil)
        if !blockHandle.frame.insetBy(dx: -4, dy: -4).contains(point) { blockHandle.isHidden = true }
    }

    // MARK: Focus and the table context menu

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, let bridge, let table = bridge.cell?.attachment {
            table.lastFocused = bridge
            table.clearCellSelection()
        }
        return accepted
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard let bridge else { return menu }
        if let cell = bridge.cell, let table = cell.attachment {
            let tableMenu = TableMenu.make(for: table, row: cell.row, column: cell.column)
            let item = NSMenuItem(title: "Table", action: nil, keyEquivalent: "")
            item.submenu = tableMenu
            menu.insertItem(.separator(), at: 0)
            menu.insertItem(item, at: 0)
        }
        bridge.addBlockMenuItems(to: menu, at: characterIndexForInsertion(at: convert(event.locationInWindow, from: nil)))
        return menu
    }

    // MARK: Find (across the main editor and table cells)

    public override func performTextFinderAction(_ sender: Any?) {
        guard let client = bridge?.findClient, let action = Self.finderAction(sender) else { return super.performTextFinderAction(sender) }
        client.perform(action)
    }

    public override func performFindPanelAction(_ sender: Any?) { performTextFinderAction(sender) }

    static func finderAction(_ sender: Any?) -> NSTextFinder.Action? {
        guard let tag = (sender as? NSValidatedUserInterfaceItem)?.tag ?? (sender as? NSControl)?.tag else { return nil }
        return NSTextFinder.Action(rawValue: tag)
    }

    // MARK: Undo (yrs UndoManager, local origin only)

    @objc public func undo(_ sender: Any?) { bridge?.undo() }
    @objc public func redo(_ sender: Any?) { bridge?.redo() }

    public override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): return bridge?.document.canUndo ?? false
        case #selector(redo(_:)): return bridge?.document.canRedo ?? false
        case #selector(performTextFinderAction(_:)), #selector(performFindPanelAction(_:)):
            guard let client = bridge?.findClient, let action = NSTextFinder.Action(rawValue: item.tag) else { return false }
            return client.validate(action)
        default: return super.validateUserInterfaceItem(item)
        }
    }

    // MARK: Formatting shortcuts (⌘B ⌘I ⌘U)

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let bridge, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              let key = event.charactersIgnoringModifiers else { return super.performKeyEquivalent(with: event) }
        switch key {
        case "b": bridge.toggleMark(PMMark(.bold)); return true
        case "i": bridge.toggleMark(PMMark(.italic)); return true
        case "u": bridge.toggleMark(PMMark(.underline)); return true
        case "k":
            guard bridge.onRequestLink != nil else { return super.performKeyEquivalent(with: event) }
            bridge.onRequestLink?()
            return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    // MARK: Accessibility (markers aren't text: checkboxes as children, list items as rotors)

    public override func accessibilityChildren() -> [Any]? {
        (super.accessibilityChildren() ?? []) + taskCheckboxElements()
    }

    public override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        super.accessibilityCustomRotors() + listRotors()
    }

    // MARK: Task checkboxes

    public override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let index = checkboxCharacterIndex(at: point), bridge?.toggleTask(atCharacterIndex: index) == true { return }
        if let index = orderedMarkerCharacterIndex(at: point), bridge?.requestListStart(atCharacterIndex: index) == true { return }
        if let bridge, let cell = bridge.cell, let table = cell.attachment, let grid = table.gridView {
            // Shift-click in another cell, or a drag that leaves this cell: a cell selection.
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.shift), let from = table.lastFocused?.cell ?? table.cellSelection.map({ .init(table, $0.anchor.row, $0.anchor.index) }),
               from.row != cell.row || from.column != cell.column {
                table.selectCells(from: (from.row, from.column), to: (cell.row, cell.column))
                return
            }
            let index = characterIndexForInsertion(at: point)
            let selection = selectedRange()
            let insideSelection = selection.length > 0 && NSLocationInRange(index, selection)
            if event.clickCount == 1, flags.isEmpty, !insideSelection {
                table.clearCellSelection()
                grid.trackSelection(from: bridge, event: event)
                return
            }
        }
        if event.clickCount == 1, let bridge, let handler = bridge.onCommentClicked {
            let index = characterIndexForInsertion(at: point)
            if let id = bridge.comment(atCharacterIndex: index) { handler(id) }
        }
        super.mouseDown(with: event)
    }

    /// The character index of the task line whose checkbox is under `point`, if any.
    func checkboxCharacterIndex(at point: NSPoint) -> Int? {
        guard let layout = textLayoutManager, let content = textContentStorage else { return nil }
        let inContainer = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        guard let fragment = layout.textLayoutFragment(for: inContainer) else { return nil }
        let index = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        guard index < (textStorage?.length ?? 0),
              let decoration = textStorage?.attribute(.ilDecoration, at: index, effectiveRange: nil) as? LineDecoration,
              case .task = decoration.marker else { return nil }
        let box = BlockLayoutFragment.markerRect(for: decoration, in: fragment.layoutFragmentFrame)
        return box.insetBy(dx: -4, dy: -4).contains(inContainer) ? index : nil
    }

    /// The character index of the ordered-list line whose number is under `point`, if any.
    func orderedMarkerCharacterIndex(at point: NSPoint) -> Int? {
        guard let layout = textLayoutManager, let content = textContentStorage else { return nil }
        let inContainer = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        guard let fragment = layout.textLayoutFragment(for: inContainer) else { return nil }
        let index = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        guard index < (textStorage?.length ?? 0),
              let decoration = textStorage?.attribute(.ilDecoration, at: index, effectiveRange: nil) as? LineDecoration,
              case .ordered = decoration.marker else { return nil }
        // Numbers are right-aligned to the marker box and may run left of it ("12.").
        let box = BlockLayoutFragment.markerRect(for: decoration, in: fragment.layoutFragmentFrame)
        return CGRect(x: box.minX - 24, y: box.minY - 2, width: box.width + 26, height: box.height + 4).contains(inContainer) ? index : nil
    }
}
