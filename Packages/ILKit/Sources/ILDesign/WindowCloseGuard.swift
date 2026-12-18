import AppKit
import SwiftUI

/// Asks before a window closes while `shouldWarn()` is true (a document with changes that are
/// only on this Mac because it's offline). SwiftUI owns the window's delegate, so the guard sits in
/// front of it as a proxy that answers `windowShouldClose` and forwards everything else.
@MainActor
public final class WindowCloseGuard: NSObject, NSWindowDelegate {
    public struct Prompt: Sendable {
        public var title: String
        public var message: String
        public var closeTitle: String
        public var keepTitle: String
        public init(title: String, message: String, closeTitle: String = "Close Anyway", keepTitle: String = "Keep Open") {
            self.title = title; self.message = message; self.closeTitle = closeTitle; self.keepTitle = keepTitle
        }
    }

    /// Shows the prompt and calls back with true to close.
    public typealias Presenter = @MainActor (NSWindow, Prompt, @escaping @MainActor (Bool) -> Void) -> Void

    weak var original: NSWindowDelegate?
    let shouldWarn: @MainActor () -> Bool
    let prompt: Prompt
    let present: Presenter
    /// Set once the person chose to close: the next close goes through.
    private var allowed = false

    public init(original: NSWindowDelegate?, prompt: Prompt, shouldWarn: @escaping @MainActor () -> Bool,
                present: @escaping Presenter = WindowCloseGuard.sheet) {
        self.original = original
        self.prompt = prompt
        self.shouldWarn = shouldWarn
        self.present = present
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowed || !shouldWarn() { return original?.windowShouldClose?(sender) ?? true }
        present(sender, prompt) { [weak self, weak sender] close in
            guard close, let self, let sender else { return }
            self.allowed = true
            sender.performClose(nil)
        }
        return false
    }

    // Everything else goes to SwiftUI's delegate.
    public override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    public override func forwardingTarget(for selector: Selector!) -> Any? {
        (original?.responds(to: selector) ?? false) ? original : super.forwardingTarget(for: selector)
    }

    /// An alert sheet on the window.
    public static func sheet(_ window: NSWindow, _ prompt: Prompt, _ done: @escaping @MainActor (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        alert.addButton(withTitle: prompt.keepTitle)
        alert.addButton(withTitle: prompt.closeTitle)
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { done(response == .alertSecondButtonReturn) }
        }
    }
}

/// Installs a `WindowCloseGuard` on the window that hosts it.
struct WindowCloseGuardInstaller: NSViewRepresentable {
    let prompt: WindowCloseGuard.Prompt
    let shouldWarn: @MainActor () -> Bool

    final class HostView: NSView {
        var prompt: WindowCloseGuard.Prompt?
        var shouldWarn: (@MainActor () -> Bool)?
        private(set) var installed: WindowCloseGuard?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, installed == nil, let prompt, let shouldWarn else { return }
            let closeGuard = WindowCloseGuard(original: window.delegate, prompt: prompt, shouldWarn: shouldWarn)
            window.delegate = closeGuard
            installed = closeGuard
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil, let installed, let window, window.delegate === installed {
                window.delegate = installed.original
                self.installed = nil
            }
            super.viewWillMove(toWindow: newWindow)
        }
    }

    func makeNSView(context: Context) -> HostView {
        let view = HostView()
        view.prompt = prompt
        view.shouldWarn = shouldWarn
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {
        view.prompt = prompt
        view.shouldWarn = shouldWarn
    }
}

public extension View {
    /// Asks before the window closes while `shouldWarn()` is true.
    func warnBeforeClosing(_ prompt: WindowCloseGuard.Prompt, when shouldWarn: @escaping @MainActor () -> Bool) -> some View {
        background(WindowCloseGuardInstaller(prompt: prompt, shouldWarn: shouldWarn).frame(width: 0, height: 0))
    }
}
