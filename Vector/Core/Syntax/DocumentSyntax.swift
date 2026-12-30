//
//  DocumentSyntax.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-11-01.
//
//  One document's parse: a SyntaxParser fed with the buffer's edits, and the newest tree that matches the buffer.
//  It belongs to the document, not the view, so a document keeps its tree (and finishes any parse in flight) while
//  it isn't shown.
//

import Foundation

final class DocumentSyntax {
    let language: SyntaxLanguage
    private let parser: SyntaxParser
    /// The buffer's current text and version; nil once the document is gone.
    let currentText: () -> (text: Rope, version: UInt64)?

    /// The newest tree that matches the buffer, and the buffer version it was parsed from.
    private(set) var tree: SyntaxTree?
    private(set) var treeVersion: UInt64?
    /// Edits made since the snapshot of the parse in flight (or the last parse).
    private var pendingEdits: [BufferEdit] = []
    private var isParsing = false

    /// Told whenever `tree` is replaced with one matching the buffer: one per view showing the document.
    private var treeObservers: [TreeObserver] = []

    private struct TreeObserver {
        weak var owner: AnyObject?
        let onNewTree: () -> Void
    }

    init(language: SyntaxLanguage, currentText: @escaping () -> (text: Rope, version: UInt64)?) {
        self.language = language
        parser = SyntaxParser(language: language)
        self.currentText = currentText
        parseIfIdle()
    }

    /// Calls `onNewTree` after each new tree, for as long as `owner` is alive.
    func observeTrees(by owner: AnyObject, _ onNewTree: @escaping () -> Void) {
        treeObservers.append(TreeObserver(owner: owner, onNewTree: onNewTree))
    }

    /// Whether `tree` matches the buffer as it is now.
    var isCurrent: Bool {
        treeVersion != nil && treeVersion == currentText()?.version
    }

    /// Call with the edits from every buffer change (typing, undo, redo), in order.
    func bufferDidChange(_ edits: [BufferEdit]) {
        pendingEdits += edits
        parseIfIdle()
    }

    /// One parse at a time: edits that arrive meanwhile queue up and go into the next parse together, which keeps
    /// them ordered and coalesces fast typing.
    private func parseIfIdle() {
        guard !isParsing, let (text, version) = currentText() else { return }
        let edits = pendingEdits
        pendingEdits = []
        isParsing = true
        Task { [weak self, parser] in
            let tree = await parser.parse(text, edits: edits)
            self?.didParse(tree, version: version)
        }
    }

    private func didParse(_ tree: SyntaxTree, version: UInt64) {
        isParsing = false
        guard pendingEdits.isEmpty else {
            parseIfIdle()  // already stale
            return
        }
        guard version == currentText()?.version else { return }
        self.tree = tree
        treeVersion = version
        treeObservers.removeAll { $0.owner == nil }
        for observer in treeObservers { observer.onNewTree() }
    }
}
