//
//  AnchorTests.swift
//  VectorTests
//
//  Created by Ali Shavandi on 2026-12-30.
//

import Foundation
import Testing
@testable import Vector

/// Where left- and right-biased anchors at each of `offsets` go, as [left, right] pairs.
private func mapped(_ offsets: [Int], through edits: [BufferEdit]) -> [[Int]] {
    offsets.map { offset in
        [Anchor.Bias.left, .right].map { Anchor(offset: offset, bias: $0).mapped(through: edits).offset }
    }
}

struct AnchorTests {
    @Test func insertionShiftsWhatFollowsAndBiasDecidesAtIt() {
        var buffer = TextBuffer("abcdef")
        let edit = buffer.edit(3..<3, with: "XY")
        #expect(mapped([2, 3, 4], through: [edit]) == [[2, 2], [3, 5], [6, 6]])
    }

    @Test func insertionAtTheEndsOfTheText() {
        var buffer = TextBuffer("abc")
        #expect(mapped([0, 3], through: [buffer.edit(0..<0, with: "XY")]) == [[0, 2], [5, 5]])
        #expect(mapped([0, 5], through: [buffer.edit(5..<5, with: "Z")]) == [[0, 0], [5, 6]])
        var empty = TextBuffer()
        #expect(mapped([0], through: [empty.edit(0..<0, with: "é")]) == [[0, 2]])
    }

    @Test func deletionCollapsesWhatItCovers() {
        var buffer = TextBuffer("abcdefgh")
        let edit = buffer.edit(2..<5, with: "")
        #expect(mapped([1, 2, 3, 4, 5, 7], through: [edit]) == [[1, 1], [2, 2], [2, 2], [2, 2], [2, 2], [4, 4]])
        #expect(mapped([0, 3, 5], through: [buffer.edit(0..<5, with: "")]) == [[0, 0], [0, 0], [0, 0]])
    }

    @Test func replacementKeepsItsEdgesAndBiasDecidesInside() {
        var buffer = TextBuffer("abcdefgh")
        let edit = buffer.edit(2..<5, with: "WXYZ")
        #expect(mapped([1, 2, 3, 5, 6], through: [edit]) == [[1, 1], [2, 2], [2, 6], [6, 6], [7, 7]])
    }

    /// CRLFs are stored as LF, and anchors must move by what was stored.
    @Test func insertedCRLFCountsAsStored() {
        var buffer = TextBuffer("ab")
        #expect(mapped([1, 2], through: [buffer.edit(1..<1, with: "\r\n\r\n")]) == [[1, 3], [4, 4]])
    }

    @Test func transactionsUndoAndRedo() {
        var buffer = TextBuffer("0123456789")
        var edits: [BufferEdit] = []
        buffer.transact { buffer in
            edits.append(buffer.edit(1..<1, with: "ab"))
            edits.append(buffer.edit(6..<6, with: "ab"))  // before the "4"
        }
        #expect(mapped([0, 1, 4, 8], through: edits) == [[0, 0], [1, 3], [6, 8], [12, 12]])
        #expect(mapped([1, 3, 6, 8, 12], through: buffer.undo()!) == [[1, 1], [1, 1], [4, 4], [4, 4], [8, 8]])
        #expect(mapped([1, 4], through: buffer.redo()!) == [[1, 3], [6, 8]])
    }

    /// Known limit: an anchor whose text was deleted doesn't return to its place inside it on undo, only to one side.
    @Test func undoingADeletionLeavesCollapsedAnchorsAtItsSides() {
        var buffer = TextBuffer("abcdefgh")
        let deletion = buffer.edit(2..<5, with: "")
        let undo = buffer.undo()!
        #expect(mapped([3], through: [deletion] + undo) == [[2, 5]])
        #expect(mapped([1, 6], through: [deletion] + undo) == [[1, 1], [6, 6]])
    }
}

// MARK: - Reference model

/// The text as a row of bytes with the anchors standing between them. An edit moves the anchors by where they stand
/// among the bytes, and an anchor's offset is the number of bytes before it, so nothing here does offset arithmetic.
private struct ReferenceText {
    private enum Item {
        case byte(UInt8)
        case anchor(id: Int, bias: Anchor.Bias)

        var isByte: Bool { if case .byte = self { true } else { false } }
    }

    private var items: [Item]
    private var anchorCount = 0

    init(_ text: String) {
        items = text.utf8.map { .byte($0) }
    }

    var bytes: [UInt8] {
        items.compactMap { if case .byte(let byte) = $0 { byte } else { nil } }
    }

    /// Every anchor's offset, in the order they were added.
    var offsets: [Int] {
        var offsets = Array(repeating: 0, count: anchorCount)
        var bytes = 0
        for item in items {
            switch item {
            case .byte: bytes += 1
            case .anchor(let id, _): offsets[id] = bytes
            }
        }
        return offsets
    }

    mutating func add(_ anchor: Anchor) {
        items.insert(.anchor(id: anchorCount, bias: anchor.bias), at: gap(before: anchor.offset).lowerBound)
        anchorCount += 1
    }

    mutating func replace(_ range: Range<Int>, with newBytes: [UInt8]) {
        let new = newBytes.map(Item.byte)
        let lower = gap(before: range.lowerBound), upper = gap(before: range.upperBound)
        // A pure insertion splits the anchors in its gap by bias. Otherwise the anchors in the gaps on either side
        // stay there, and only those between the removed bytes are split.
        let split = range.isEmpty ? items[lower] : items[lower.upperBound..<upper.lowerBound]
        let left = split.filter { if case .anchor(_, .left) = $0 { true } else { false } }
        let right = split.filter { if case .anchor(_, .right) = $0 { true } else { false } }
        let replaced = range.isEmpty ? lower : lower.upperBound..<upper.lowerBound
        items.replaceSubrange(replaced, with: left + new + right)
    }

    /// The anchors standing right before byte number `offset` (or at the end), as a range of `items`.
    private func gap(before offset: Int) -> Range<Int> {
        let bytes = items.indices.filter { items[$0].isByte }
        return (offset == 0 ? 0 : bytes[offset - 1] + 1)..<(offset == bytes.count ? items.count : bytes[offset])
    }
}

private let snippets = ["a", "b", " ", "\n", "é", "中", "😀", "word", "x\ny"]

private func randomText(_ count: ClosedRange<Int>, using rng: inout SplitMix64) -> String {
    (0..<Int.random(in: count, using: &rng)).map { _ in snippets.randomElement(using: &rng)! }.joined()
}

private func randomOffset(in text: Rope, using rng: inout SplitMix64) -> Int {
    text.clipOffset(Int.random(in: 0...text.utf8Count, using: &rng), bias: .backward)
}

/// Replays edits on the model, each with the text it put in.
private func replay(_ edits: [(BufferEdit, [UInt8])], on reference: inout ReferenceText) {
    for (edit, text) in edits { reference.replace(edit.oldRange, with: text) }
}

struct AnchorRandomizedTests {
    /// Random edits, transactions, undos, and redos on a real buffer, checked after every step.
    @Test(arguments: [60, 61, 62, 63, 64, 65] as [UInt64])
    func anchorsMatchReference(seed: UInt64) {
        var rng = SplitMix64(state: seed)
        var buffer = TextBuffer(randomText(40...60, using: &rng))
        var reference = ReferenceText(buffer.text.description)
        var anchors: [Anchor] = []

        for step in 0..<500 {
            // Two anchors at one place, one of each bias.
            if step % 10 == 0 {
                let offset = randomOffset(in: buffer.text, using: &rng)
                for bias in [Anchor.Bias.left, .right] {
                    anchors.append(Anchor(offset: offset, bias: bias))
                    reference.add(anchors.last!)
                }
            }

            let before = anchors
            var edits: [BufferEdit] = []
            switch Int.random(in: 0..<10, using: &rng) {
            case 0, 1:
                edits = buffer.undo() ?? []
                replayHistory(edits, on: &reference)
            case 2:
                edits = buffer.redo() ?? []
                replayHistory(edits, on: &reference)
            default:
                var log: [(BufferEdit, [UInt8])] = []
                buffer.transact(coalesce: Bool.random(using: &rng)) { buffer in
                    for _ in 0..<Int.random(in: 1...4, using: &rng) {
                        // Often exactly at an anchor, where bias matters.
                        let atAnchor = Bool.random(using: &rng) && log.isEmpty
                        let start = atAnchor ? before.randomElement(using: &rng)!.offset : randomOffset(in: buffer.text, using: &rng)
                        let end = Bool.random(using: &rng) ? start : buffer.text.clipOffset(
                            min(start + Int.random(in: 1...12, using: &rng), buffer.text.utf8Count), bias: .forward)
                        let edit = buffer.edit(start..<end, with: randomText(0...3, using: &rng))
                        log.append((edit, Array(buffer.text.string(in: edit.newRange).utf8)))
                    }
                }
                replay(log, on: &reference)
                edits = log.map(\.0)
            }

            anchors = anchors.map { $0.mapped(through: edits) }
            #expect(anchors.map(\.offset) == reference.offsets, "step \(step)")
            #expect(reference.bytes.count == buffer.text.utf8Count)
            #expect(anchors.allSatisfy { (0...buffer.text.utf8Count).contains($0.offset) && buffer.text.isScalarBoundary($0.offset) })
            for pair in stride(from: 0, to: anchors.count, by: 2) {
                #expect(anchors[pair].offset <= anchors[pair + 1].offset)
            }
            for bias in [Anchor.Bias.left, .right] {
                let moved = zip(before, anchors).filter { $0.0.bias == bias }.sorted { $0.0.offset < $1.0.offset }
                #expect(zip(moved, moved.dropFirst()).allSatisfy {
                    $0.0.offset == $1.0.offset ? $0.1.offset == $1.1.offset : $0.1.offset <= $1.1.offset
                })
            }
        }
    }

    /// The same check on a document's layers, with edits made through two tabs in turn.
    @Test(arguments: [70, 71, 72, 73] as [UInt64])
    @MainActor
    func layersFollowEditsFromEveryTab(seed: UInt64) {
        var rng = SplitMix64(state: seed)
        let document = Document()
        document.buffer = TextBuffer(randomText(60...80, using: &rng))
        let tabs = [EditorTab(document: document), EditorTab(document: document)]
        var layers: [AnchorLayer] = []
        var references: [ReferenceText] = []
        for _ in 0..<3 {
            let anchors = (0..<20).map { index in
                Anchor(offset: randomOffset(in: document.buffer.text, using: &rng), bias: index % 2 == 0 ? .left : .right)
            }
            layers.append(document.makeAnchorLayer(anchors))
            var reference = ReferenceText(document.buffer.text.description)
            for anchor in anchors { reference.add(anchor) }
            references.append(reference)
        }

        for step in 0..<300 {
            let tab = tabs.randomElement(using: &rng)!
            let previous = document.buffer.text
            let edits: [BufferEdit]
            switch Int.random(in: 0..<8, using: &rng) {
            case 0: edits = tab.state.undo() ?? []
            case 1: edits = tab.state.redo() ?? []
            case let roll:
                if Bool.random(using: &rng) {
                    let carets = (0..<Int.random(in: 1...4, using: &rng)).map { _ in
                        Selection(anchor: randomOffset(in: previous, using: &rng), head: randomOffset(in: previous, using: &rng))
                    }.map { Bool.random(using: &rng) ? .caret($0.head) : $0 }
                    tab.cursors.selections = SelectionSet(carets, primaryIndex: 0)
                }
                edits = roll < 6 ? tab.state.insert(randomText(1...4, using: &rng), coalesce: roll == 2) : tab.state.delete(.backward)
            }
            document.didEdit(edits, from: previous, by: tab)

            for index in layers.indices {
                replayHistory(edits, on: &references[index])
                #expect(Array(layers[index].anchors.map(\.offset)) == references[index].offsets, "step \(step)")
                #expect(references[index].bytes.count == document.buffer.text.utf8Count)
            }
        }
    }

    /// Replays edits whose intermediate texts are gone. Where the anchors go doesn't depend on what the bytes are, only
    /// on how many, so placeholders stand in for them.
    private func replayHistory(_ edits: [BufferEdit], on reference: inout ReferenceText) {
        replay(edits.map { ($0, Array(repeating: 0, count: $0.newRange.count)) }, on: &reference)
    }
}

// MARK: - Layers

@MainActor
struct AnchorLayerTests {
    private func insert(_ text: String, at offset: Int, in document: Document) {
        let previous = document.buffer.text
        let edit = document.buffer.edit(offset..<offset, with: text)
        document.didEdit([edit], from: previous, by: nil)
    }

    @Test func anchorsAddedBetweenEditsFollowTheLaterOnes() {
        let document = Document()
        document.buffer = TextBuffer("abcdef")
        let layer = document.makeAnchorLayer([Anchor(offset: 4, bias: .left)])
        insert("XX", at: 0, in: document)
        #expect(layer.append(Anchor(offset: 1, bias: .right)) == 1)
        insert("Y", at: 1, in: document)
        #expect(layer.anchors.map(\.offset) == [7, 2])
        #expect(layer[0] == Anchor(offset: 7, bias: .left))

        layer.replaceAll(with: [Anchor(offset: 3, bias: .left)])
        insert("Z", at: 0, in: document)
        #expect(layer.count == 1)
        #expect(layer[0].offset == 4)
    }

    @Test func aDocumentDoesNotKeepLayersAlive() {
        let document = Document()
        weak var released: AnchorLayer?
        autoreleasepool {
            let layer = document.makeAnchorLayer([Anchor(offset: 0, bias: .right)])
            released = layer
            insert("a", at: 0, in: document)
            #expect(layer[0].offset == 1)
        }
        #expect(released == nil)
        insert("b", at: 0, in: document)
    }
}
