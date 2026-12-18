import AppKit
import ILCore
import ILDesign
import SwiftUI

/// The DM composer: Markdown, ≤ 10,000 characters with a counter, ↩ sends and ⇧↩ adds a line,
/// with the quoted message when replying (SPECIFICATION.md 9.3).
struct DMComposer: View {
    @Environment(Session.self) private var session
    @Bindable var model: ConversationModel
    @State private var text = ""
    @State private var attachments = AttachmentModel(purpose: "dm")
    @State private var picking = false

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { text.count > DMLimits.length }
    private var canSend: Bool {
        (!trimmed.isEmpty || !attachments.items.isEmpty) && !tooLong && !model.isSending && attachments.allReady && session.can(\.sendDm)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reply = model.replyingTo {
                HStack(alignment: .top, spacing: 8) {
                    Rectangle().fill(Color.accentColor).frame(width: 3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Replying to \(model.name(of: reply.senderID))").font(.caption).fontWeight(.semibold)
                        Text(reply.deleted ? "This message was unsent." : reply.body).font(.caption).lineLimit(2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        model.replyingTo = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Cancel reply")
                    .accessibilityLabel("Cancel reply")
                    .accessibilityIdentifier("dm-cancel-reply")
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("dm-reply-preview")
            }
            if !session.me.emailVerified {
                Label("Verify your email address before sending messages.", systemImage: "envelope.badge")
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("verify-email-prompt")
            }
            if let error = model.error { ErrorBanner(error) { model.error = nil } }
            if !attachments.items.isEmpty { AttachmentStrip(model: attachments) }
            HStack(alignment: .bottom, spacing: 8) {
                Button { picking = true } label: { Image(systemName: "photo") }
                    .buttonStyle(.borderless)
                    .help("Attach up to 8 images")
                    .disabled(attachments.items.count >= 8)
                    .accessibilityIdentifier("dm-attach")
                ComposerTextView(text: $text, onSubmit: send, onType: model.userTyped)
                    .frame(minHeight: 40, maxHeight: 120)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("Message").foregroundStyle(.tertiary).padding(.leading, 9).padding(.top, 7).allowsHitTesting(false)
                        }
                    }
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(text.count) / \(DMLimits.length.formatted())")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(tooLong ? .red : .secondary)
                        .accessibilityIdentifier("dm-composer-counter")
                    Button("Send", action: send)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSend)
                        .help(session.can(\.sendDm) ? "Send (↩). ⇧↩ adds a line." : (session.denial("send_dm") == "email_unverified"
                            ? "Verify your email address to send messages." : "You can't send messages right now."))
                        .accessibilityIdentifier("dm-send")
                }
            }
        }
        .padding(10)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                let granted = urls.filter { $0.startAccessingSecurityScopedResource() }
                attachments.add(urls: Array(urls.prefix(8 - attachments.items.count)), session: session, imagesOnly: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { granted.forEach { $0.stopAccessingSecurityScopedResource() } }
            }
        }
    }

    private func send() {
        guard canSend else { return }
        let draft = text
        let media = attachments.mediaIDs
        text = ""
        Task {
            try? await attachments.saveAltText(session: session)
            // Keep the text if sending fails, so a retry reuses it (and its idempotency key).
            if await model.send(draft, mediaIDs: media) { attachments.clear() } else { text = draft }
        }
    }
}

/// A plain-text editor where ↩ submits and ⇧↩ (or ⌥↩) inserts a line break.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    var onSubmit: () -> Void
    var onType: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = .preferredFont(forTextStyle: .body)
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.string = text
        textView.setAccessibilityLabel("Message")
        textView.setAccessibilityIdentifier("dm-composer-text")
        Task { @MainActor in textView.window?.makeFirstResponder(textView) }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView, textView.string != text else { return }
        textView.string = text
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView

        init(_ parent: ComposerTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            if !textView.string.isEmpty { parent.onType() }
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
            } else if !textView.hasMarkedText() {
                parent.onSubmit()
            } else {
                return false
            }
            return true
        }
    }
}
