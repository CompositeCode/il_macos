import Foundation
import Testing
@testable import ILDocModel

/// Seeded random concurrent editing across three replicas with partial, out-of-order syncs.
/// With `IL_S1_INTEROP_DIR` set, the converged states are checked in Yjs by `interop.mjs verify`.
struct FuzzTests {
    struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static func textblocks(_ node: PMNode, _ path: [Int] = []) -> [([Int], PMNode)] {
        if node.nodeType?.isTextblock == true { return [(path, node)] }
        return node.children.enumerated().flatMap { textblocks($1, path + [$0]) }
    }

    static func randomEdit(_ doc: YrsDocument, _ rng: inout SplitMix64) throws -> Data? {
        let tree = try doc.prosemirrorJSON()
        let blocks = textblocks(tree)
        guard let (path, block) = blocks.randomElement(using: &rng) else { return nil }
        let size = block.children.reduce(0) { $0 + $1.inlineSize }
        let words = ["a", "β", "👩‍💻", "lorem ", "x\u{301}", "🇨🇦"]
        switch Int.random(in: 0..<10, using: &rng) {
        case 0...3:
            let marks: [PMMark] = block.type == "codeBlock" ? [] : [[], [bold], [italic, bold]].randomElement(using: &rng)!
            let offset = safeOffset(block, Int.random(in: 0...size, using: &rng))
            return try doc.insertText(words.randomElement(using: &rng)!, at: TextPosition(block: path, offset: offset), marks: marks)
        case 4, 5:
            guard size > 0 else { return nil }
            let from = safeOffset(block, Int.random(in: 0..<size, using: &rng))
            let to = safeOffset(block, min(size, from + Int.random(in: 1...4, using: &rng)))
            return to > from ? try doc.deleteText(in: path, from: from, length: to - from) : nil
        case 6:
            guard size > 0, block.type != "codeBlock" else { return nil }
            let from = safeOffset(block, Int.random(in: 0..<size, using: &rng))
            let to = safeOffset(block, min(size, from + Int.random(in: 1...6, using: &rng)))
            let mark = [PMMark(.bold), PMMark(.italic), PMMark(.strike), PMMark(.code)].randomElement(using: &rng)!
            return to > from ? try doc.toggleMark(mark, in: path, from: from, length: to - from) : nil
        case 7:
            if let task = tree.children.firstIndex(where: { $0.type == "taskList" }) { return try doc.toggleTaskItem(at: [task, 0]) }
            return nil
        case 8:
            guard path.count == 1, block.type != "codeBlock" else { return nil }
            return try doc.setHeading(level: [nil, 1, 2, 3].randomElement(using: &rng)!, at: path)
        default:
            let index = Int.random(in: 0...tree.children.count, using: &rng)
            return try doc.insertEmbed(url: "https://interlinedlist.com/m/\(index)", label: "m\(index)", at: [index])
        }
    }

    /// Snaps an inline offset so it never lands inside a UTF-16 surrogate pair. (The TextKit
    /// bridge gets this for free: NSTextView never puts the caret inside a composed character.)
    static func safeOffset(_ block: PMNode, _ offset: Int) -> Int {
        var pos = 0
        for child in block.children {
            if child.isText, let s = child.text {
                let units = Array(s.utf16)
                if offset > pos, offset < pos + units.count, UTF16.isTrailSurrogate(units[offset - pos]) { return offset - 1 }
            }
            pos += child.inlineSize
        }
        return offset
    }

    /// `IL_S1_FUZZ_SEEDS=50` for a longer run (the S-1 report used 50 seeds x 400 edits).
    static let seeds: [UInt64] = Array(1...UInt64(ProcessInfo.processInfo.environment["IL_S1_FUZZ_SEEDS"].flatMap(UInt64.init) ?? 5))
    static let rounds = Int(ProcessInfo.processInfo.environment["IL_S1_FUZZ_ROUNDS"] ?? "") ?? 150

    @Test(arguments: seeds)
    func threeReplicasConverge(seed: UInt64) throws {
        var rng = SplitMix64(state: seed)
        let base = try Fixture.data("base.bin")
        let replicas = try (0..<3).map { try YrsDocument(state: base, clientID: 100 + UInt64($0)) }
        var outbox: [[Data]] = [[], [], []]
        for _ in 0..<Self.rounds {
            let i = Int.random(in: 0..<3, using: &rng)
            if let u = try Self.randomEdit(replicas[i], &rng) {
                for j in 0..<3 where j != i { outbox[j].append(u) }
            }
            // Deliver some pending updates, shuffled (out of causal order on purpose).
            let j = Int.random(in: 0..<3, using: &rng)
            if Bool.random(using: &rng), !outbox[j].isEmpty {
                outbox[j].shuffle(using: &rng)
                let n = Int.random(in: 1...outbox[j].count, using: &rng)
                for u in outbox[j].prefix(n) { try replicas[j].apply(update: u) }
                outbox[j].removeFirst(n)
            }
        }
        for j in 0..<3 { for u in outbox[j] { try replicas[j].apply(update: u) } }
        let tree = try replicas[0].prosemirrorJSON()
        #expect(try replicas[1].prosemirrorJSON() == tree)
        #expect(try replicas[2].prosemirrorJSON() == tree)
        #expect(try replicas[0].stateVector() == replicas[2].stateVector())

        if let dir = ProcessInfo.processInfo.environment["IL_S1_INTEROP_DIR"] {
            let out = URL(fileURLWithPath: dir, isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try replicas[0].encodeStateAsUpdate().write(to: out.appendingPathComponent("fuzz-\(seed)-state.bin"))
            try tree.jsonData().write(to: out.appendingPathComponent("fuzz-\(seed).json"))
        }
    }
}
