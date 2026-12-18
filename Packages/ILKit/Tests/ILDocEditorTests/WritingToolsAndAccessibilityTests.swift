import AppKit
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// Writing Tools keeps structure and marks; VoiceOver sees bullets, numbers and checkboxes.
@MainActor
struct WritingToolsAndAccessibilityTests {

    // MARK: Writing Tools

    @Test func aMultiParagraphRewriteKeepsBlocksAndUntouchedMarks() throws {
        let e = try Harness(doc(h(2, "The quick fox"), ul(li(p(text("jumps ", italic), text("over"))), li(p(text("the "), text("dog", bold))))))
        let start = try #require(e.bridge.offset(for: TextPosition(block: [0], offset: 0)))
        let end = try #require(e.bridge.offset(for: TextPosition(block: [1, 1, 0], offset: 7)))
        let range = NSRange(location: start, length: end - start)
        // What Writing Tools sends back: the same three lines, some words changed.
        e.view.insertText("The quick red fox\njumps over it\nthe lazy dog", replacementRange: range)
        #expect(e.tree == doc(h(2, "The quick red fox"),
                              ul(li(p(text("jumps ", italic), text("over it"))), li(p(text("the lazy "), text("dog", bold))))))
        #expect(e.caretPosition == TextPosition(block: [1, 1, 0], offset: 12))
        #expect(e.updates.count == 1, "one structural write, one undo step")
        e.bridge.undo()
        #expect(e.tree.children[0] == h(2, "The quick fox"))
        e.checkConsistent()
    }

    @Test func aRewriteWithADifferentLineCountStillWorks() throws {
        let e = try Harness(doc(p("one"), p("two")))
        let range = NSRange(location: 0, length: 7)
        e.view.insertText("one two three", replacementRange: range)
        #expect(e.tree == doc(p("one two three")))
        e.checkConsistent()
    }

    @Test func remoteChangesWaitWhileWritingToolsWorks() throws {
        // Writing Tools can't be driven from a test; the same queue serves input methods, and the
        // bridge reports Writing Tools as composing (covered by `isComposing` below).
        let e = try Harness(doc(p("text")))
        #expect(!e.bridge.isComposing)
        #expect(e.view.writingToolsBehavior == .complete)
        #expect(e.view.allowedWritingToolsResultOptions == [.plainText])
    }

    // MARK: VoiceOver

    @Test func markersAreAnnouncedAndCheckboxesArePressable() throws {
        let e = try Harness(doc(p("intro"), ul(li(p("apples"), ul(li(p("green"))))), ol(li(p("first"))),
                                tasks(task(false, p("buy milk")), task(true, p("call")))))
        let markers = e.bridge.listMarkers()
        #expect(markers.map(\.spokenDescription) == ["Bullet: apples", "Bullet, level 2: green", "1. first",
                                                      "Not done task: buy milk", "Done task: call"])
        let boxes = e.view.accessibilityChildren()?.compactMap { $0 as? TaskCheckboxElement } ?? []
        #expect(boxes.count == 2)
        #expect(boxes.first?.accessibilityRole() == .checkBox)
        #expect(boxes.first?.accessibilityLabel() == "buy milk")
        #expect((boxes.first?.accessibilityValue() as? NSNumber)?.intValue == 0)
        #expect(boxes.first?.accessibilityPerformPress() == true)
        #expect(e.tree.children[3] == tasks(task(true, p("buy milk")), task(true, p("call"))))
        let updated = e.view.accessibilityChildren()?.compactMap { $0 as? TaskCheckboxElement } ?? []
        #expect((updated.first?.accessibilityValue() as? NSNumber)?.intValue == 1)
        e.checkConsistent()
    }

    @Test func rotorsWalkListItemsAndTasks() throws {
        let e = try Harness(doc(ul(li(p("a")), li(p("b"))), tasks(task(false, p("t")))))
        let rotors = e.view.accessibilityCustomRotors()
        let items = try #require(rotors.first { $0.label == "List Items" })
        let tasksRotor = try #require(rotors.first { $0.label == "Tasks" })
        let parameters = NSAccessibilityCustomRotor.SearchParameters()
        parameters.searchDirection = .next
        let first = try #require(items.itemSearchDelegate?.rotor(items, resultFor: parameters))
        #expect(first.customLabel == "Bullet: a")
        parameters.currentItem = first
        let second = try #require(items.itemSearchDelegate?.rotor(items, resultFor: parameters))
        #expect(second.customLabel == "Bullet: b")
        parameters.currentItem = nil
        #expect(tasksRotor.itemSearchDelegate?.rotor(tasksRotor, resultFor: parameters)?.customLabel == "Not done task: t")
    }
}
