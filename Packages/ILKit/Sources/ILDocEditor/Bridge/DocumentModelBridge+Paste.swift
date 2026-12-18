import AppKit
import ILCore
import ILDocModel
import OSLog
import UniformTypeIdentifiers

private let logger = Logger(subsystem: "com.compositecode.interlinedlist", category: "DocEditor.Paste")

extension NSPasteboard.PasteboardType {
    /// The editor's own copy format: the selected slice as ProseMirror JSON (exact round trip).
    static let ilDocSlice = NSPasteboard.PasteboardType("com.interlinedlist.doc-slice")
}

/// Copy, cut, rich and plain paste, drops, and pasting an InterlinedList link (spec 7.3).
extension DocumentModelBridge {

    // MARK: Copy

    /// Writes the selection as the editor's slice, HTML and plain text.
    @discardableResult
    func writeSelection(to pasteboard: NSPasteboard) -> Bool {
        guard selectedRange.length > 0, let slice = selectedSlice() else { return false }
        pasteboard.clearContents()
        if let json = try? slice.jsonData() { pasteboard.setData(json, forType: .ilDocSlice) }
        pasteboard.setString(HTMLSerializer.html(slice.children), forType: .html)
        pasteboard.setString(selectedPlainText, forType: .string)
        return true
    }

    // MARK: Paste

    /// Paste or drop: the editor's own slice, else HTML, else RTF, else plain text (with the
    /// paste-a-link choice). `plain` is Paste and Match Style.
    func paste(from pasteboard: NSPasteboard, plain: Bool = false) {
        guard !document.isReadOnly else { return }
        if !plain, let onImagePaste, let image = Self.image(from: pasteboard) {
            onImagePaste(image.data, image.filename, image.contentType)
            return
        }
        if !plain, let blocks = Self.richBlocks(from: pasteboard), !blocks.isEmpty {
            pasteBlocks(blocks)
            return
        }
        if let string = pasteboard.string(forType: .string) {
            pasteText(string)
        } else if let url = pasteboard.string(forType: .URL) {
            pasteText(url)
        }
    }

    /// An image file, or image data with nothing textual beside it (a copy from Preview).
    static func image(from pasteboard: NSPasteboard) -> (data: Data, filename: String, contentType: String)? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true,
                                                               .urlReadingContentsConformToTypes: [UTType.image.identifier]]
        if let url = (pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL])?.first,
           let data = try? Data(contentsOf: url) {
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "image/png"
            return (data, url.lastPathComponent, type)
        }
        guard pasteboard.availableType(from: [.ilDocSlice, .html, .rtf, .string]) == nil else { return nil }
        if let png = pasteboard.data(forType: .png) { return (png, "Pasted image.png", "image/png") }
        if let tiff = pasteboard.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return (png, "Pasted image.png", "image/png")
        }
        return nil
    }

    static func richBlocks(from pasteboard: NSPasteboard) -> [PMNode]? {
        if let data = pasteboard.data(forType: .ilDocSlice), let slice = try? PMNode.decode(json: data) { return slice.children }
        if let html = pasteboard.string(forType: .html) {
            let blocks = HTMLImporter.blocks(fromHTML: html)
            if !blocks.isEmpty { return blocks }
        }
        if let rtf = pasteboard.data(forType: .rtf) {
            let blocks = AttributedImporter.blocks(fromRTF: rtf)
            if !blocks.isEmpty { return blocks }
        }
        return nil
    }

    /// Inserts pasted blocks at the selection (one undo step after the selection's deletion).
    public func pasteBlocks(_ blocks: [PMNode]) {
        if selectedRange.length > 0 { structuralReplace(selectedRange, with: "") }
        guard let pos = position(at: selectedRange.location) else {
            if let leaf = lineRef(at: selectedRange.location), !leaf.info.isTextblock {
                // On a rule or embed line: paste into a new paragraph after it.
                run { root in
                    let paths = self.flatLines.paths
                    let caret = EditorCommands.paragraphBeside(&root, leaf: paths[self.flatIndex(leaf)], after: true)
                    return EditorCommands.insertFragment(&root, blocks, at: caret)
                }
            }
            return
        }
        // Inside a table cell editor, tables can't nest usefully: paste their text instead.
        let fitted = isCellEditor ? blocks.map { $0.type == "table" ? PMNode(type: "paragraph", content: [.text($0.textContent)]) : $0 } : blocks
        run { EditorCommands.insertFragment(&$0, fitted, at: pos) }
    }

    /// Plain text: a lone InterlinedList link asks Embed / Insert content / Keep link; anything
    /// else keeps the structure rules (each line a block, list items in lists).
    public func pasteText(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if embeds != nil, !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace), EmbedKind.of(trimmed) != nil,
           trimmed.hasPrefix("http"), position(at: selectedRange.location).map({ root[path: $0.block]?.type != "codeBlock" }) == true {
            pasteLink(trimmed)
            return
        }
        structuralReplace(selectedRange, with: string)
    }

    // MARK: Pasting a link

    /// Inserts the link, then asks what to do with it. Embed is the default (Enter).
    func pasteLink(_ url: String) {
        if selectedRange.length > 0 { structuralReplace(selectedRange, with: "") }
        guard let pos = position(at: selectedRange.location) else { return }
        let link = EditorCommands.linkMark(href: url)
        guard run({ EditorCommands.insertInline(&$0, [.text(url, marks: [link])], at: pos) }) else { return }
        let choice = (linkPasteChooser ?? Self.menuChooser)(self, url)
        switch choice {
        case .keepLink:
            break
        case .embed:
            replaceLink(at: pos, url: url) { root, at in EditorCommands.insertBlockAt(&root, PMNode(type: "ilEmbed", attrs: ["url": .string(url)]), at: at) }
        case .insertContent:
            guard let embeds, let anchor = try? document.yrs.anchorJSON(for: TextPosition(block: (scope ?? []) + pos.block, offset: pos.offset), assoc: 0) else { return }
            Task { [weak self] in
                guard let blocks = await embeds.content(for: url), !blocks.isEmpty else { return }
                self?.replaceLink(anchor: anchor, url: url, with: blocks)
            }
        }
    }

    /// Replaces the pasted link text at `start` (if it's still there) with what `transform` makes.
    private func replaceLink(at start: TextPosition, url: String, _ transform: @escaping (inout PMNode, TextPosition) -> TextPosition?) {
        let length = url.utf16.count
        run { root in
            guard let block = root[path: start.block],
                  Inline.slice(block.children, from: start.offset, to: start.offset + length).first?.text == url else { return nil }
            root.update(at: start.block) { $0.content = Inline.delete($0.children, from: start.offset, to: start.offset + length) }
            return transform(&root, start)
        }
    }

    private func replaceLink(anchor: String, url: String, with blocks: [PMNode]) {
        guard let scope, let resolved = try? document.yrs.resolveAnchor(json: anchor), resolved.block.starts(with: scope) else { return }
        let start = TextPosition(block: Array(resolved.block.dropFirst(scope.count)), offset: resolved.offset)
        replaceLink(at: start, url: url) { root, at in EditorCommands.insertFragment(&root, blocks, at: at) }
    }

    /// The default chooser: a menu at the caret with Embed highlighted (Return picks it).
    static func menuChooser(_ bridge: DocumentModelBridge, _ url: String) -> LinkPasteChoice {
        let view = bridge.textView
        guard view.window != nil else { return .keepLink }
        let menu = NSMenu()
        let kind = EmbedKind.of(url)?.rawValue ?? "item"
        let titles: [(String, LinkPasteChoice)] = [("Embed \(kind)", .embed), ("Insert Content", .insertContent), ("Keep Link", .keepLink)]
        var choice = LinkPasteChoice.keepLink
        let target = MenuTarget { choice = $0 }
        for (title, value) in titles {
            let item = NSMenuItem(title: title, action: #selector(MenuTarget.pick(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = value
            menu.addItem(item)
        }
        var caret = NSRect(x: 40, y: 40, width: 0, height: 18)
        if let range = bridge.textRange(NSRange(location: view.selectedRange().location, length: 0)), let layout = view.textLayoutManager {
            layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in caret = frame; return false }
        }
        let origin = view.textContainerOrigin
        menu.popUp(positioning: menu.items.first, at: NSPoint(x: caret.minX + origin.x, y: caret.maxY + origin.y + 4), in: view)
        _ = target
        return choice
    }
}

/// Collects a menu choice (`NSMenu.popUp` is modal, so the choice is known when it returns).
@MainActor
private final class MenuTarget: NSObject {
    let picked: (LinkPasteChoice) -> Void
    init(_ picked: @escaping (LinkPasteChoice) -> Void) { self.picked = picked }
    @objc func pick(_ item: NSMenuItem) { if let value = item.representedObject as? LinkPasteChoice { picked(value) } }
}

extension EditorCommands {
    /// Puts a block leaf at an inline position: an empty paragraph becomes it, at a block's start
    /// it goes before, at its end after, and in the middle the block is split around it.
    static func insertBlockAt(_ root: inout PMNode, _ node: PMNode, at pos: TextPosition) -> TextPosition? {
        guard let block = root[path: pos.block], block.isTextblock, let index = pos.block.last else { return nil }
        let parent = Array(pos.block.dropLast())
        if block.children.isEmpty || pos.offset >= block.inlineLength {
            return insertBlock(&root, node, at: pos)
        }
        if pos.offset == 0 {
            root.insert([node], at: pos.block)
            return TextPosition(block: parent + [index + 1], offset: 0)
        }
        let (head, tail) = Inline.split(block.children, at: pos.offset)
        root.replace(at: pos.block, with: [PMNode(type: block.type, attrs: block.attrs, content: head), node,
                                           PMNode(type: block.type == "heading" ? "paragraph" : block.type, content: tail)])
        return TextPosition(block: parent + [index + 2], offset: 0)
    }
}
