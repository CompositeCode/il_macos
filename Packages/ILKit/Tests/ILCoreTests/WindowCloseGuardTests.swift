import AppKit
import ILDesign
import Testing

/// The document window asks before closing while it's offline with unsent changes (the outbox
/// keeps them, so closing is safe, but the person should know they aren't on the server yet).
@MainActor
struct WindowCloseGuardTests {
    final class Original: NSObject, NSWindowDelegate {
        var resized = 0
        func windowDidResize(_ notification: Notification) { resized += 1 }
    }

    func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    @Test func closesFreelyWhenThereIsNothingToWarnAbout() {
        let w = window()
        let original = Original()
        var presented = 0
        let closeGuard = WindowCloseGuard(original: original, prompt: .init(title: "t", message: "m"), shouldWarn: { false }) { _, _, _ in presented += 1 }
        #expect(closeGuard.windowShouldClose(w))
        #expect(presented == 0)
        // Everything else still reaches SwiftUI's delegate.
        #expect(closeGuard.responds(to: #selector(NSWindowDelegate.windowDidResize(_:))))
        w.delegate = closeGuard
        w.setContentSize(NSSize(width: 320, height: 220))
        #expect(original.resized >= 1)
    }

    @Test func asksWhileOfflineAndClosesOnlyIfTheyChooseTo() {
        let w = window()
        w.orderFront(nil)
        var answer: (@MainActor (Bool) -> Void)?
        var prompt: WindowCloseGuard.Prompt?
        let closeGuard = WindowCloseGuard(original: nil, prompt: .init(title: "Not saved yet", message: "Offline"), shouldWarn: { true }) { _, p, done in
            prompt = p
            answer = done
        }
        w.delegate = closeGuard
        #expect(!closeGuard.windowShouldClose(w))
        #expect(prompt?.title == "Not saved yet" && prompt?.closeTitle == "Close Anyway")
        answer?(false)
        #expect(w.isVisible, "Keep Open")
        #expect(!closeGuard.windowShouldClose(w))
        answer?(true)
        #expect(!w.isVisible, "Close Anyway")
    }
}
