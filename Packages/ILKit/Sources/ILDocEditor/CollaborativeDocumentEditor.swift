import AppKit
import ILCore
import ILDocModel
import Observation
import SwiftUI

/// One collaborative editing session: the sync service, the TextKit 2 bridge and awareness,
/// wired together. This is what a Phase 3 document window would own (ILDocumentsFeature keeps
/// its Markdown editor until D-22 is decided).
@MainActor
@Observable
public final class CollaborativeDocumentEditor {
    public let sync: YjsDocumentSync
    public private(set) var bridge: DocumentModelBridge?
    public private(set) var awareness: DocumentAwareness?
    public private(set) var remoteCursors: [RemoteCursor] = []
    public private(set) var error: ILError?

    /// After every change, local or remote (the host refreshes its Markdown preview, debounced).
    @ObservationIgnored public var onDocumentChange: (() -> Void)?

    @ObservationIgnored private let publisher: DocumentAwareness.Publisher
    @ObservationIgnored private let userName: String
    @ObservationIgnored private let color: String

    public init(sync: YjsDocumentSync, userName: String, color: String, publisher: @escaping DocumentAwareness.Publisher) {
        self.sync = sync
        self.userName = userName
        self.color = color
        self.publisher = publisher
    }

    public convenience init(session: Session, documentID: String, outbox: DocumentOutboxStorage? = nil) {
        let realtime = session.realtime
        self.init(sync: YjsDocumentSync(session: session, documentID: documentID, outbox: outbox),
                  userName: session.me.displayName,
                  color: Self.color(for: session.me.id),
                  publisher: { channel, type, data in await realtime.publish(channel: channel, type: type, data: data) })
    }

    /// A stable colour per person (the website derives one the same way from the user id).
    static func color(for id: String) -> String {
        let palette = ["#e5484d", "#f76b15", "#ffc53d", "#30a46c", "#12a594", "#0090ff", "#6e56cf", "#d6409f"]
        let index = id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff } % palette.count
        return palette[index]
    }

    public func open() async {
        do {
            let document = try await sync.open()
            let bridge = try DocumentModelBridge(document: document)
            let awareness = DocumentAwareness(documentID: sync.documentID, clientID: document.yrs.clientID,
                                              userName: userName, color: color, publisher: publisher)
            sync.onAwareness = { [weak self, weak awareness] event in
                awareness?.receive(event)
                self?.refreshCursors()
            }
            bridge.onSelectionChange = { [weak awareness, weak document] anchor, head in
                guard let awareness, let document else { return }
                let a = anchor.flatMap { try? document.yrs.anchorJSON(for: $0) }
                let h = head.flatMap { try? document.yrs.anchorJSON(for: $0) }
                awareness.setCursor(anchorJSON: a, headJSON: h)
            }
            // After the edit cycle (the buffer is updated after the model), coalesced.
            document.onChange = { [weak self] in
                self?.scheduleCursorRefresh()
                self?.onDocumentChange?()
            }
            self.bridge = bridge
            self.awareness = awareness
            awareness.start()
        } catch {
            self.error = ILError.from(error)
        }
    }

    @ObservationIgnored private var cursorRefreshScheduled = false

    private func scheduleCursorRefresh() {
        guard !cursorRefreshScheduled else { return }
        cursorRefreshScheduled = true
        Task { @MainActor [weak self] in
            self?.cursorRefreshScheduled = false
            self?.refreshCursors()
        }
    }

    public func refreshCursors() {
        guard let bridge, let awareness else { return }
        remoteCursors = bridge.showRemoteCursors(Array(awareness.peers.values))
    }

    public func close() async {
        await awareness?.stop()
        await sync.close()
    }
}

/// Hosts the editor's text view in a scroll view.
public struct CollaborativeDocumentView: NSViewRepresentable {
    let bridge: DocumentModelBridge

    public init(bridge: DocumentModelBridge) { self.bridge = bridge }

    public func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        bridge.textView.frame = NSRect(origin: .zero, size: scroll.contentSize)
        scroll.documentView = bridge.textView
        bridge.textView.minSize = NSSize(width: 0, height: 0)
        bridge.textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        return scroll
    }

    public func updateNSView(_ view: NSScrollView, context: Context) {}
}
