//
//  Document.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-11-01.
//
//  One open file (or untitled buffer): its text, undo history, where it's saved, and its parse. What belongs to one
//  view of it (cursors, scroll position) is on EditorTab, so several tabs can show the same document.
//

import Foundation
import Observation

@Observable
final class Document: Identifiable {
    let id = UUID()
    /// Text and undo history. Not observed: it changes on every keystroke, and SwiftUI only needs `isDirty` and
    /// `title`. Empty while a tab has it lent out for an operation (see `EditorTab.state`).
    @ObservationIgnored var buffer: TextBuffer
    /// True while a tab has `buffer` lent out.
    @ObservationIgnored var isBufferLent = false
    private(set) var fileURL: URL?
    /// Whether the text differs from what was last opened or saved. Updated by `updateDirty()`.
    private(set) var isDirty = false
    /// The text as last opened or saved. Undo restores exact Rope versions, so identity tells us if we're back.
    @ObservationIgnored private(set) var savedText: Rope
    /// The parse for the file's language; nil for plain text and untitled documents.
    @ObservationIgnored private(set) var syntax: DocumentSyntax?
    /// Shown when there's no file name yet.
    let untitledName: String
    /// Every tab showing this document. Weak: a tab registers itself and is dropped when it goes away.
    @ObservationIgnored private let tabs = NSHashTable<EditorTab>.weakObjects()
    /// The anchors to move with the text. Weak: a layer lasts as long as the consumer that asked for it keeps it.
    @ObservationIgnored private let anchorLayers = NSHashTable<AnchorLayer>.weakObjects()

    init(untitledName: String = "Untitled") {
        buffer = TextBuffer()
        savedText = buffer.text
        self.untitledName = untitledName
    }

    /// Reads the file. Throws `TextBufferError.invalidUTF8` for files that aren't UTF-8 text.
    init(contentsOf url: URL) throws {
        buffer = try TextBuffer(contentsOf: Data(contentsOf: url))
        savedText = buffer.text
        fileURL = url
        untitledName = "Untitled"
        updateSyntax()
    }

    var title: String { fileURL?.lastPathComponent ?? untitledName }
    var language: SyntaxLanguage? { syntax?.language }

    /// Call after edits, undo, and redo. Only writes `isDirty` when it changes, so typing doesn't redraw SwiftUI.
    func updateDirty() {
        assert(!isBufferLent, "updateDirty while the buffer is lent out")
        let dirty = !buffer.text.isIdentical(to: savedText)
        if dirty != isDirty { isDirty = dirty }
    }

    /// Called by `EditorTab.init`.
    func register(_ tab: EditorTab) {
        tabs.add(tab)
    }

    /// Anchors at positions in the current text, which follow every later edit for as long as the caller keeps the layer.
    func makeAnchorLayer(_ anchors: some Sequence<Anchor> = []) -> AnchorLayer {
        assert(!isBufferLent, "makeAnchorLayer while the buffer is lent out")
        let layer = AnchorLayer(anchors)
        anchorLayers.add(layer)
        return layer
    }

    /// Call after every change to the buffer (typing, engine edits, undo, redo) with its edits, in application order,
    /// and the text from before them. Moves the anchors and updates the parse once, and moves every other tab's cursors
    /// and scroll position with the text and brings any view showing them up to date. `tab` is the one the change was
    /// made through, which has already updated itself.
    func didEdit(_ edits: [BufferEdit], from previous: Rope, by tab: EditorTab?) {
        assert(!isBufferLent, "didEdit while the buffer is lent out")
        guard !edits.isEmpty else { return }
        // First, so a view redrawing below reads anchors that match the new text.
        for layer in anchorLayers.allObjects { layer.bufferDidChange(edits) }
        syntax?.bufferDidChange(edits)
        for other in tabs.allObjects where other !== tab {
            other.documentDidChange(edits, from: previous)
        }
    }

    /// Saves to `url`, which becomes the document's file. A new extension can change the language. Returns whether
    /// the save was atomic (see `SafeSave`).
    @discardableResult
    func write(to url: URL) throws -> SafeSave.Method {
        let method = try SafeSave.write(buffer.encoded(), to: url)
        fileURL = url
        savedText = buffer.text
        // Keep the saved state reachable by undo.
        buffer.breakUndoCoalescing()
        updateSyntax()
        updateDirty()
        for tab in tabs.allObjects { tab.view?.documentFileDidChange() }
        return method
    }

    /// Starts, replaces, or drops the parse to match the file name's language. Keeps the running one (and its tree)
    /// when the language is unchanged.
    private func updateSyntax() {
        let language = fileURL.flatMap(SyntaxLanguage.forFile)
        guard language !== syntax?.language else { return }
        syntax = language.map { language in
            DocumentSyntax(language: language) { [weak self] in
                self.map { document in
                    assert(!document.isBufferLent, "the parse read the buffer while it was lent out")
                    return (document.buffer.text, document.buffer.version)
                }
            }
        }
    }
}
