//
//  Anchor.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-12-30.
//
//  Positions that stay attached to text while it's edited, for diagnostics, marks, and multibuffer excerpts. They
//  belong to a document rather than to a view: `Document.didEdit` moves them once per change, whichever view made it.
//

/// A buffer position (a byte offset on a scalar boundary) that follows edits; see `BufferEdit.map(_:bias:through:)`.
nonisolated struct Anchor: Hashable, Sendable {
    /// Which side of the anchor text goes when the position alone doesn't say: text inserted exactly at the anchor, or
    /// replacing a range around it.
    enum Bias: Sendable {
        /// Stays before the new text.
        case left
        /// Moves after the new text.
        case right
    }

    var offset: Int
    var bias: Bias

    func mapped(through edits: [BufferEdit]) -> Anchor {
        Anchor(offset: BufferEdit.map(offset, bias: bias, through: edits), bias: bias)
    }
}

/// One consumer's anchors in a document, such as the diagnostics from one source. Made by
/// `Document.makeAnchorLayer(_:)`, and updated for as long as the consumer keeps it.
///
/// Edits never reorder, merge, or remove anchors, so an index keeps meaning the same anchor until `replaceAll`.
///
/// Between a change to the buffer and the `Document.didEdit` that reports it, the offsets are still those of the old
/// text; don't read them there.
final class AnchorLayer {
    private(set) var anchors: ContiguousArray<Anchor>

    init(_ anchors: some Sequence<Anchor> = []) {
        self.anchors = ContiguousArray(anchors)
    }

    var count: Int { anchors.count }

    subscript(index: Int) -> Anchor { anchors[index] }

    /// Adds an anchor at a position in the current text, and returns its index.
    @discardableResult
    func append(_ anchor: Anchor) -> Int {
        anchors.append(anchor)
        return anchors.count - 1
    }

    func replaceAll(with anchors: some Sequence<Anchor>) {
        self.anchors = ContiguousArray(anchors)
    }

    /// Called by `Document.didEdit`, with the edits in application order.
    func bufferDidChange(_ edits: [BufferEdit]) {
        anchors.withUnsafeMutableBufferPointer { anchors in
            for edit in edits {
                for index in anchors.indices {
                    let bias = anchors[index].bias
                    anchors[index].offset = edit.map(anchors[index].offset, insertedAt: bias, replacedAround: bias)
                }
            }
        }
    }
}
