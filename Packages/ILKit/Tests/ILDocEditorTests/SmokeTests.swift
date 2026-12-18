import AppKit
import Testing
@testable import ILDocEditor
@testable import ILDocModel

@MainActor
struct SmokeTests {
    @Test func typingGoesToYjs() throws {
        let e = try Harness(doc(h(1, "Title"), p("Hello")))
        #expect(e.text == "Title\nHello\n")
        e.caret([1], 5)
        e.type(" world")
        #expect(e.tree == doc(h(1, "Title"), p("Hello world")))
        #expect(e.text == "Title\nHello world\n")
        #expect(e.updates.count == 1)
        e.checkConsistent()
    }
}
