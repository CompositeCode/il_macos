import AppKit
import Foundation
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// Two editors on separate Y.Docs, edited through their text views and exchanging updates with
/// delays, converge to the same tree and the same buffer.
@MainActor
struct ConvergenceTests {

    @Test func scriptedConcurrentSession() throws {
        let a = try Harness(doc(h(1, "Plan"), p("Intro text"), ul(li(p("one")), li(p("two"))), tasks(task(false, p("todo")))), clientID: 10)
        let b = try Harness(copyOf: a, clientID: 11)

        a.caret([1], 5); a.type(" shared")          // both type in the same paragraph
        b.caret([1], 5); b.type(" concurrent")
        a.caret([2, 1, 0], 3); a.enter(); a.type("three")
        b.caret([2, 1, 0], 0); b.tab()               // B indents "two" while A splits after it
        a.caret([0], 4); a.bridge.setHeading(2)
        b.caret([3, 0, 0], 4); b.type(" soon")
        let box = try #require(b.bridge.offset(for: TextPosition(block: [3, 0, 0], offset: 0)))
        b.bridge.toggleTask(atCharacterIndex: box)

        try b.receive(a.takeUpdates())
        try a.receive(b.takeUpdates())
        #expect(a.tree == b.tree)
        #expect(a.text == b.text)
        a.checkConsistent()
        b.checkConsistent()
        let tree = a.tree
        #expect(tree.children[1].textContent.contains("shared"))
        #expect(tree.children[1].textContent.contains("concurrent"))
        #expect(tree.children[3] == tasks(task(true, p("todo soon"))))
    }

    /// Seeded random editing through both text views: typing, deleting, Return, Backspace at
    /// line starts, Tab/Shift-Tab, block types, lists, marks, paste, selections across blocks,
    /// IME commits and undo, with partial and delayed delivery.
    @Test(arguments: [1, 2, 3, 4, 5, 6, 7, 8])
    func randomConcurrentEditingConverges(seed: UInt64) throws {
        let steps = Int(ProcessInfo.processInfo.environment["IL_D22_FUZZ_STEPS"] ?? "") ?? 120
        let base = UInt64(ProcessInfo.processInfo.environment["IL_D22_FUZZ_SEED_BASE"] ?? "") ?? 0
        let seed = seed + base * 1000
        var rng = SplitMix(seed: seed)
        let a = try Harness(doc(h(1, "Fuzz"), p("alpha beta"), ul(li(p("one")), li(p("two"))),
                                tasks(task(false, p("t1"))), quote(p("q")), code("c = 1"), p("end")), clientID: 10)
        let b = try Harness(copyOf: a, clientID: 11)
        var inFlightA: [Data] = [], inFlightB: [Data] = []

        for step in 0..<steps {
            let editor = rng.next() % 2 == 0 ? a : b
            let before = editor.bridge.tree
            let op = editor.randomEdit(&rng)
            if let problem = editor.bridge.consistencyProblem() {
                Issue.record("seed \(seed) step \(step) \(op): \(problem)\nbefore: \(editor.compact(before))\ncached: \(editor.compact(editor.bridge.tree))\nyjs:    \(editor.compact(editor.tree))")
                return
            }
            inFlightA += a.takeUpdates()
            inFlightB += b.takeUpdates()
            // Deliver some of what's in flight, in order (the server orders by watermark).
            if rng.next() % 3 == 0, !inFlightA.isEmpty {
                let n = Int(rng.next() % UInt64(inFlightA.count)) + 1
                try b.receive(Array(inFlightA.prefix(n))); inFlightA.removeFirst(n)
            }
            if rng.next() % 3 == 0, !inFlightB.isEmpty {
                let n = Int(rng.next() % UInt64(inFlightB.count)) + 1
                try a.receive(Array(inFlightB.prefix(n))); inFlightB.removeFirst(n)
            }
            if let problem = a.bridge.consistencyProblem() ?? b.bridge.consistencyProblem() {
                Issue.record("seed \(seed) step \(step) after delivery: \(problem)")
                return
            }
        }
        try b.receive(inFlightA + a.takeUpdates())
        try a.receive(inFlightB + b.takeUpdates())
        #expect(a.tree == b.tree, "seed \(seed)")
        #expect(a.text == b.text, "seed \(seed)")
        a.checkConsistent()
        b.checkConsistent()
        #expect(try a.document.yrs.stateVector() == b.document.yrs.stateVector())
    }
}

extension Harness {
    func compact(_ node: PMNode) -> String {
        String(decoding: (try? JSONEncoder().encode(node)) ?? Data(), as: UTF8.self)
    }

    @discardableResult
    func randomEdit(_ rng: inout SplitMix) -> String {
        let e = self
        let length = e.text.utf16.count
        guard length > 0 else { return "none" }
        let at = Int(rng.next() % UInt64(length))
        e.bridge.select(NSRange(location: at, length: 0))
        let words = ["x", "hello ", "é", "👩‍💻", "42", " ", "ok"]
        switch rng.next() % 16 {
        case 0, 1, 2, 3:
            let w = words[Int(rng.next() % UInt64(words.count))]
            e.type(w); return "type \(w) at \(at)"
        case 4, 5: e.backspace(); return "backspace at \(at)"
        case 6: e.forwardDelete(); return "delete at \(at)"
        case 7: e.enter(); return "enter at \(at)"
        case 8: e.tab(); return "tab at \(at)"
        case 9: e.shiftTab(); return "shift-tab at \(at)"
        case 10:
            let level = Int(rng.next() % 4)
            e.bridge.setHeading(level == 0 ? nil : level); return "heading \(level) at \(at)"
        case 11:
            let kinds: [DocSchema.Node] = [.bulletList, .orderedList, .taskList]
            let kind = kinds[Int(rng.next() % 3)]
            e.bridge.toggleList(kind); return "toggle \(kind) at \(at)"
        case 12:
            let end = min(at + Int(rng.next() % 12), length - 1)
            e.bridge.select(NSRange(location: at, length: end - at))
            let mark = rng.next() % 2 == 0 ? bold : italic
            e.bridge.toggleMark(mark); return "mark \(mark.type) \(at)..<\(end)"
        case 13:
            let text = rng.next() % 2 == 0 ? "p1\np2" : "pasted"
            e.bridge.paste(text); return "paste \(text.debugDescription) at \(at)"
        case 14:
            let end = min(at + Int(rng.next() % 20), length - 1)
            e.bridge.select(NSRange(location: at, length: end - at))
            let typed = rng.next() % 2 == 0 ? "" : "R"
            e.type(typed)
            if e.bridge.selectedRange.length > 0 { e.backspace() }
            return "replace \(at)..<\(end) with \(typed.debugDescription)"
        default:
            if rng.next() % 2 == 0 {
                let none = NSRange(location: NSNotFound, length: 0)
                e.view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
                e.view.insertText("漢", replacementRange: none)
                return "ime at \(at)"
            }
            e.bridge.undo(); return "undo"
        }
    }
}

/// Deterministic RNG for reproducible fuzz runs.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
