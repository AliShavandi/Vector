//
//  Document.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-11-01.
//
//  One open file (or untitled buffer): its text, undo history and selections, where it's saved, and its parse.
//  The editor viewport shows one document at a time; everything that should survive switching away lives here.
//

import Foundation
import Observation

@Observable
final class Document: Identifiable {
    let id = UUID()
    /// Buffer, undo history, and selections. Not observed: it changes on every keystroke, and SwiftUI only needs
    /// `isDirty` and `title`.
    @ObservationIgnored var state: EditorState
    private(set) var fileURL: URL?
    /// Whether the text differs from what was last opened or saved. Updated by `updateDirty()`.
    private(set) var isDirty = false
    /// The text as last opened or saved. Undo restores exact Rope versions, so identity tells us if we're back.
    @ObservationIgnored private(set) var savedText: Rope
    /// The parse for the file's language; nil for plain text and untitled documents.
    @ObservationIgnored private(set) var syntax: DocumentSyntax?
    /// Shown when there's no file name yet.
    let untitledName: String
    /// Where the view was scrolled, kept while another document is showing.
    @ObservationIgnored var viewState = ViewState()

    struct ViewState {
        /// Byte offset of the first character on the top visible line, and how far past that line's top the view was.
        var topOffset = 0
        var offsetIntoTopLine = 0.0
        var scrollX = 0.0
    }

    init(untitledName: String = "Untitled") {
        state = EditorState()
        savedText = state.buffer.text
        self.untitledName = untitledName
    }

    /// Reads the file. Throws `TextBufferError.invalidUTF8` for files that aren't UTF-8 text.
    init(contentsOf url: URL) throws {
        state = EditorState(buffer: try TextBuffer(contentsOf: Data(contentsOf: url)))
        savedText = state.buffer.text
        fileURL = url
        untitledName = "Untitled"
        updateSyntax()
    }

    var title: String { fileURL?.lastPathComponent ?? untitledName }
    var language: SyntaxLanguage? { syntax?.language }

    /// Call after edits, undo, and redo. Only writes `isDirty` when it changes, so typing doesn't redraw SwiftUI.
    func updateDirty() {
        let dirty = !state.buffer.text.isIdentical(to: savedText)
        if dirty != isDirty { isDirty = dirty }
    }

    /// Saves to `url`, which becomes the document's file. A new extension can change the language. Returns whether
    /// the save was atomic (see `SafeSave`).
    @discardableResult
    func write(to url: URL) throws -> SafeSave.Method {
        let method = try SafeSave.write(state.buffer.encoded(), to: url)
        fileURL = url
        savedText = state.buffer.text
        // Keep the saved state reachable by undo.
        state.buffer.breakUndoCoalescing()
        updateSyntax()
        updateDirty()
        return method
    }

    /// Starts, replaces, or drops the parse to match the file name's language. Keeps the running one (and its tree)
    /// when the language is unchanged.
    private func updateSyntax() {
        let language = fileURL.flatMap(SyntaxLanguage.forFile)
        guard language !== syntax?.language else { return }
        syntax = language.map { language in
            DocumentSyntax(language: language) { [weak self] in
                self.map { ($0.state.buffer.text, $0.state.buffer.version) }
            }
        }
    }
}
