//
//  EditorTab.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-11-04.
//
//  One document as one tab shows it: the cursors and scroll position that belong to this view rather than to the
//  document. Several tabs can show the same Document, each with its own.
//

import Foundation

final class EditorTab: Identifiable {
    let id = UUID()
    let document: Document
    /// This view's selections. Not observed: they change on every keystroke.
    var cursors = EditorState.Cursors()
    /// Where the view was scrolled, kept while another tab is showing.
    var viewState = ViewState()
    /// The view showing this tab, if one is.
    weak var view: (any EditorTabView)?

    struct ViewState {
        /// Byte offset of the first character on the top visible line, and how far past that line's top the view was.
        var topOffset = 0
        var offsetIntoTopLine = 0.0
        var scrollX = 0.0
    }

    init(document: Document) {
        self.document = document
        document.register(self)
    }

    /// The document changed through another tab: keeps the cursors and scroll position on the same text, and brings
    /// the view showing this tab (if any) up to date.
    func documentDidChange(_ edits: [BufferEdit], from previous: Rope) {
        cursors.selections = cursors.selections.mapped(through: edits)
        viewState.topOffset = BufferEdit.map(viewState.topOffset, through: edits)
        view?.tab(self, didChange: edits, from: previous)
    }

    /// The document's buffer with this tab's cursors, for editing-engine operations.
    ///
    /// Mutating it lends the buffer out of the document for the duration (swapped, not copied), so the rope stays
    /// uniquely referenced and keeps its in-place edit path; a get/set round trip would copy it. Until the operation
    /// returns, the document's own buffer is empty.
    var state: EditorState {
        get { EditorState(buffer: document.buffer, cursors: cursors) }
        _modify {
            precondition(!document.isBufferLent, "the buffer is already lent out")
            var state = EditorState(buffer: TextBuffer(), cursors: cursors)
            swap(&state.buffer, &document.buffer)
            document.isBufferLent = true
            defer {
                swap(&state.buffer, &document.buffer)
                document.isBufferLent = false
                cursors = state.cursors
            }
            yield &state
        }
    }
}

/// Something showing an EditorTab on screen.
protocol EditorTabView: AnyObject {
    /// The tab's document changed through another tab. The tab's cursors have already moved; `previous` is the text the
    /// view is showing.
    func tab(_ tab: EditorTab, didChange edits: [BufferEdit], from previous: Rope)
    /// The document was saved, possibly under a new name and language.
    func documentFileDidChange()
    /// Where the view is scrolled now. The tab's own `viewState` is only brought up to date when the view moves on.
    var viewState: EditorTab.ViewState { get }
}
