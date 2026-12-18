import AppKit
import Foundation
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// Timings through the whole bridge (text view included) on a document at the 2 MB limit.
/// The gate report quotes a release build:
/// `swift test -c release -Xswiftc -enable-testing --filter EditorPerformanceTests`.
@MainActor
struct EditorPerformanceTests {
    static func largeDocument(bytes: Int) -> PMNode {
        let sentence = "The quick brown fox jumps over the lazy dog, then reads the InterlinedList docs. "
        var blocks: [PMNode] = []
        var size = 0
        var i = 0
        while size < bytes {
            let body = String(repeating: sentence, count: 2)
            switch i % 10 {
            case 0: blocks.append(h(2, "Section \(i)"))
            case 5: blocks.append(ul(li(p(text(body)))))
            default: blocks.append(p(text("Para \(i) "), text(body, bold), text("tail")))
            }
            size += body.utf8.count + 16
            i += 1
        }
        return PMNode(.doc, blocks)
    }

    @Test func twoMegabyteDocumentThroughTheBridge() throws {
        let clock = ContinuousClock()
        let tree = Self.largeDocument(bytes: 2_000_000)
        // A `/state` body, as the server would send it.
        let state = try #require(try YrsDocument(clientID: 1).replaceContent(with: tree))
        var harness: Harness?
        let open = try clock.measure { harness = try Harness(state: state, clientID: 10) }
        let e = try #require(harness)
        let other = try Harness(copyOf: e, clientID: 11)

        func perKeystroke(at path: [Int], _ n: Int) -> Duration {
            e.caret(path, 0)
            let total = clock.measure { for _ in 0..<n { e.type("x") } }
            return total / n
        }
        let paragraphs = tree.children.indices.filter { tree.children[$0].type == "paragraph" }
        let middle = paragraphs[paragraphs.count / 2]
        let end = paragraphs.last ?? 0
        let keyEnd = perKeystroke(at: [end], 50)
        let keyMiddle = perKeystroke(at: [middle], 50)
        e.caret([middle], 3)
        let enter = clock.measure { e.enter() }
        let backspaceJoin = clock.measure { e.backspace() }
        other.caret([10], 0)
        other.type("remote ")
        let remoteUpdates = other.takeUpdates()
        e.caret([middle], 2)
        let remote = try clock.measure { try e.receive(remoteUpdates) }
        let undo = clock.measure { e.bridge.undo() }
        #expect(e.bridge.consistencyProblem() == nil)
        print("""
        D-22 editor perf (\(tree.children.count) blocks, buffer \(e.text.utf16.count) UTF-16):
          open from /state (load + read + render + TextKit) \(open)
          keystroke at the end \(keyEnd), in the middle \(keyMiddle)
          Return in the middle \(enter), Backspace join \(backspaceJoin)
          remote update (selection kept) \(remote), undo \(undo)
        """)
    }
}
