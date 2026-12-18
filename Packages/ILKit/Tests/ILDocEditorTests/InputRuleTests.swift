import AppKit
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// Markdown shortcuts typed through the text view, as on the website (Tiptap input rules).
@MainActor
struct InputRuleTests {

    @Test func blockShortcutsAtTheStartOfAParagraph() throws {
        func typed(_ keys: [String], into start: PMNode = p("")) throws -> PMNode {
            let e = try Harness(doc(start))
            e.caret([0], 0)
            for key in keys { e.type(key) }
            e.checkConsistent()
            return e.tree.children[0]
        }
        #expect(try typed(["#", "#", " ", "T"]) == h(2, "T"))
        #expect(try typed(["-", " ", "a"]) == ul(li(p("a"))))
        #expect(try typed(["*", " "]) == ul(li(p(""))))
        #expect(try typed(["1", ".", " ", "a"]) == ol(li(p("a"))))
        #expect(try typed(["3", ".", " "]) == PMNode(.orderedList, attrs: ["start": 3], [li(p(""))]))
        #expect(try typed(["[", "]", " ", "x"]) == tasks(task(false, p("x"))))
        #expect(try typed(["[", " ", "]", " "]) == tasks(task(false, p(""))))
        #expect(try typed(["[", "x", "]", " "]) == tasks(task(true, p(""))))
        #expect(try typed([">", " ", "q"]) == quote(p("q")))
        #expect(try typed(["`", "`", "`", " "]) == code(""))
        #expect(try typed(["`", "`", "`", "s", "w", "i", "f", "t", " "]) == PMNode(.codeBlock, attrs: ["language": "swift"]))
        // The rest of the line stays in the new block.
        #expect(try typed(["#", " "], into: p("Title")) == h(1, "Title"))
    }

    @Test func ruleAndCodeFenceOnReturn() throws {
        let e = try Harness(doc(p("intro")))
        e.caret([0], 5)
        e.enter()
        for key in ["-", "-", "-"] { e.type(key) }
        #expect(e.tree == doc(p("intro"), PMNode(.horizontalRule), p("")))
        #expect(e.caretPosition == TextPosition(block: [2], offset: 0))
        for key in ["`", "`", "`", "j", "s"] { e.type(key) }
        e.enter()
        e.type("let x")
        #expect(e.tree.children[2] == PMNode(.codeBlock, attrs: ["language": "js"], [.text("let x")]))
        e.checkConsistent()
    }

    @Test func tripleReturnLeavesACodeBlock() throws {
        let e = try Harness(doc(code("let x")))
        e.caret([0], 5)
        e.enter()
        e.enter()
        #expect(e.tree == doc(code("let x\n\n")), "two Returns are newlines in the code")
        e.enter()
        #expect(e.tree == doc(code("let x"), p("")), "the third leaves the block, as on the website")
        #expect(e.caretPosition == TextPosition(block: [1], offset: 0))
        e.checkConsistent()
    }

    @Test func shortcutsDontFireWhereTheWebsiteWouldnt() throws {
        let e = try Harness(doc(p("text"), ul(li(p(""))), code("")))
        e.caret([0], 4)
        e.type("#")
        e.type(" ")                                     // not at the start of the line
        #expect(e.tree.children[0] == p("text# "))
        e.caret([1, 0, 0], 0)
        e.type("#")
        e.type(" ")                                     // a list item must start with a paragraph
        #expect(e.tree.children[1] == ul(li(p("# "))))
        e.caret([2], 0)
        e.type("-")
        e.type(" ")                                     // nothing in code blocks
        #expect(e.tree.children[2] == code("- "))
        e.checkConsistent()
    }

    @Test func backspaceRightAfterAShortcutUndoesIt() throws {
        let e = try Harness(doc(p("")))
        e.caret([0], 0)
        e.type("#")
        e.type(" ")
        #expect(e.tree == doc(PMNode(.heading, attrs: ["level": 1])))
        e.backspace()
        #expect(e.tree == doc(p("# ")), "the typed characters come back as text")
        #expect(e.caretPosition == TextPosition(block: [0], offset: 2))
        e.backspace()
        #expect(e.tree == doc(p("#")), "a second Backspace deletes normally")
        e.checkConsistent()
    }

    @Test func inlineMarkShortcuts() throws {
        let e = try Harness(doc(p("")))
        e.caret([0], 0)
        for key in "Make **this** bold, *that* italic, `code` and ~~gone~~ now".map(String.init) { e.type(key) }
        #expect(e.tree == doc(p(text("Make "), text("this", bold), text(" bold, "), text("that", italic), text(" italic, "),
                                text("code", PMMark(.code)), text(" and "), text("gone", PMMark(.strike)), text(" now"))))
        e.checkConsistent()

        let f = try Harness(doc(p("2*3*4 and a_b_c")))
        f.caret([0], 15)
        f.type("_")
        #expect(f.tree == doc(p("2*3*4 and a_b_c_")), "delimiters inside words don't format")
    }

    @Test func ruleMatchingIsPure() {
        #expect(InputRules.block(before: "######", typed: " ", blockType: "paragraph") == .heading(6))
        #expect(InputRules.block(before: "#######", typed: " ", blockType: "paragraph") == nil)
        #expect(InputRules.block(before: "#", typed: " ", blockType: "heading") == .heading(1))
        #expect(InputRules.block(before: "-", typed: " ", blockType: "heading") == nil)
        #expect(InputRules.block(before: "--", typed: "-", blockType: "paragraph") == .horizontalRule)
        #expect(InputRules.inline(before: "a **b*", typed: "*") == InputRules.Inline(range: 2..<7, text: "b", mark: "bold"))
        #expect(InputRules.inline(before: "a **b", typed: "*") == nil)
        #expect(InputRules.inline(before: "x * y ", typed: "*") == nil)
    }
}
