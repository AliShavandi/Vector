//
//  MultiViewTests.swift
//  VectorTests
//
//  Created by Ali Shavandi on 2026-11-05.
//
//  Two viewports showing tabs of one document: every way of changing the text in one must reach the other's storage,
//  cursors, and scroll position.
//

import AppKit
import Testing
@testable import Vector

/// Two viewports, each in its own offscreen window, showing tabs `a` and `b` of one document.
@MainActor
private struct TwoViews {
    let document: Document
    let a: EditorTab
    let b: EditorTab
    let viewportA: EditorViewport
    let viewportB: EditorViewport
    let textA: EditorTextView
    let textB: EditorTextView
    private let windows: [NSWindow]

    /// `prepare` runs before the tabs are shown, to set their cursors and scroll positions.
    init(_ document: Document, prepare: (EditorTab, EditorTab) -> Void = { _, _ in }) {
        self.document = document
        a = EditorTab(document: document)
        b = EditorTab(document: document)
        prepare(a, b)
        let (viewportA, textA, windowA) = viewportInWindow()
        let (viewportB, textB, windowB) = viewportInWindow()
        (self.viewportA, self.textA, self.viewportB, self.textB) = (viewportA, textA, viewportB, textB)
        windows = [windowA, windowB]
        viewportA.show(a)
        viewportB.show(b)
        settle()
    }

    init(text: String, prepare: (EditorTab, EditorTab) -> Void = { _, _ in }) {
        let document = Document()
        document.buffer = TextBuffer(text)
        self.init(document, prepare: prepare)
    }

    var text: Rope { document.buffer.text }

    /// Both storages hold exactly the buffer's text.
    func expectInSync(sourceLocation: SourceLocation = #_sourceLocation) {
        let expected = text.description
        #expect(textA.textStorage?.string == expected, "A's storage", sourceLocation: sourceLocation)
        #expect(textB.textStorage?.string == expected, "B's storage", sourceLocation: sourceLocation)
    }

    /// A layout and display pass, as before the next frame on screen.
    func settle() {
        for window in windows {
            window.layoutIfNeeded()
            window.contentView!.display()
        }
    }

    func close() {
        for window in windows { window.close() }
    }
}

private let noReplacement = NSRange(location: NSNotFound, length: 0)

private func lines(_ count: Int) -> String {
    (0..<count).map { "line \($0)" }.joined(separator: "\n")
}

/// The start of `row`, as a byte offset.
private func start(of row: Int, in text: Rope) -> Int {
    text.lineRange(row).lowerBound
}

/// Waits for `condition`, which background parsing or a queued main-actor task will make true.
@MainActor
private func waitUntil(_ what: Comment, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        try #require(ContinuousClock.now < deadline, what)
        try await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
struct MultiViewTests {
    @Test func typingInOneViewReachesTheOther() {
        let original = TextBuffer(lines(20)).text
        var hidden: EditorTab?
        let views = TwoViews(text: lines(20)) { a, b in
            a.cursors.selections = SelectionSet(.caret(start(of: 5, in: original)))
            b.cursors.selections = SelectionSet([.caret(start(of: 2, in: original)), .caret(start(of: 10, in: original))],
                                                primaryIndex: 1)
            // A third tab that no view is showing still has its cursors kept on the same text.
            hidden = EditorTab(document: a.document)
            hidden!.cursors.selections = SelectionSet(.caret(start(of: 15, in: original)))
        }
        defer { views.close() }

        views.textA.insertText("new ", replacementRange: noReplacement)
        views.expectInSync()
        #expect(views.text.string(in: views.text.lineRange(5)) == "new line 5")
        #expect(views.b.cursors.selections.items.map(\.head) == [start(of: 2, in: views.text), start(of: 10, in: views.text)])
        #expect(views.textB.secondaryCaretFrames.count == 1)
        #expect(hidden!.cursors.selections.primary.head == start(of: 15, in: views.text))
        #expect(views.a.cursors.selections.primary.head == start(of: 5, in: views.text) + 4)
    }

    @Test func multiCursorEditsAndUndoReachTheOtherView() {
        let original = TextBuffer(lines(10)).text
        let views = TwoViews(text: lines(10)) { a, b in
            a.cursors.selections = SelectionSet([.caret(start(of: 1, in: original)), .caret(start(of: 3, in: original))],
                                                primaryIndex: 0)
            b.cursors.selections = SelectionSet(.caret(start(of: 4, in: original) + 2))
        }
        defer { views.close() }

        views.viewportA.insertAtSelections("// ")
        views.expectInSync()
        #expect(views.b.cursors.selections.primary.head == start(of: 4, in: views.text) + 2)

        views.viewportB.undo()  // undo is the document's, so B undoes A's edit
        views.expectInSync()
        #expect(views.text.description == lines(10))
        #expect(views.a.cursors.selections.items.map(\.head) == [start(of: 1, in: views.text), start(of: 3, in: views.text)])

        views.viewportA.redo()
        views.expectInSync()
        #expect(views.text.string(in: views.text.lineRange(3)) == "// line 3")
    }

    /// The way the find bar's Replace All changes the text: several ranges in one native change.
    @Test func multiRangeNativeChangesReachTheOtherView() throws {
        let views = TwoViews(text: lines(4))
        defer { views.close() }
        let ranges = [0, 2].map { NSRange(location: views.text.utf16Offset(at: start(of: $0, in: views.text)), length: 4) }
        let storage = try #require(views.textA.textStorage)

        try #require(views.textA.shouldChangeText(inRanges: ranges.map { NSValue(range: $0) },
                                                  replacementStrings: ["LINE", "LINE"]))
        storage.beginEditing()
        for range in ranges.reversed() { storage.replaceCharacters(in: range, with: "LINE") }
        storage.endEditing()
        views.textA.didChangeText()

        views.expectInSync()
        #expect(views.text.description == "LINE 0\nline 1\nLINE 2\nline 3")
    }

    /// CRLF is rejected and reinserted normalized on the next main-actor turn; the reinsertion must reach B too.
    @Test func crlfPasteReachesTheOtherView() async throws {
        let views = TwoViews(text: "ab")
        defer { views.close() }
        views.textA.setSelectedRange(NSRange(location: 1, length: 0))
        views.textA.insertText("x\r\ny", replacementRange: noReplacement)
        try await waitUntil("the normalized text was never reinserted") { views.text.description == "ax\nyb" }
        views.expectInSync()
    }

    /// Every way a viewport changes the text moves the document's anchors, once, whichever view it was.
    @Test func anchorsFollowEditsFromEitherView() async throws {
        let original = TextBuffer(lines(12)).text
        let views = TwoViews(text: lines(12)) { a, b in
            a.cursors.selections = SelectionSet(.caret(start(of: 2, in: original)))
            b.cursors.selections = SelectionSet([.caret(start(of: 4, in: original)), .caret(start(of: 6, in: original))],
                                                primaryIndex: 0)
        }
        defer { views.close() }
        let layer = views.document.makeAnchorLayer((0..<12).map { Anchor(offset: start(of: $0, in: original), bias: .right) })
        /// Each anchor still stands right before its own line's text.
        func expectAttached(_ change: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
            let text = views.text
            let found = layer.anchors.map { text.string(in: $0.offset..<text.lineEnd(of: $0.offset)).lowercased() }
            #expect(Array(found) == (0..<12).map { "line \($0)" }, change, sourceLocation: sourceLocation)
            views.expectInSync(sourceLocation: sourceLocation)
        }

        views.textA.insertText("new ", replacementRange: noReplacement)
        expectAttached("typing in A")
        views.viewportB.insertAtSelections("// ")
        expectAttached("multi-cursor insert in B")
        #expect(views.text.string(in: views.text.lineRange(6)) == "// line 6")
        views.viewportA.undo()
        expectAttached("undo from A")
        views.viewportB.redo()
        expectAttached("redo from B")

        // The way Replace All does it: several ranges in one native change.
        let ranges = [0, 8].map { NSRange(location: views.text.utf16Offset(at: start(of: $0, in: views.text)), length: 4) }
        let storage = try #require(views.textA.textStorage)
        try #require(views.textA.shouldChangeText(inRanges: ranges.map { NSValue(range: $0) }, replacementStrings: ["LINE", "LINE"]))
        storage.beginEditing()
        for range in ranges.reversed() { storage.replaceCharacters(in: range, with: "LINE") }
        storage.endEditing()
        views.textA.didChangeText()
        expectAttached("multi-range replacement in A")

        views.textB.setSelectedRange(NSRange(location: 0, length: 0))
        views.textB.insertText("x\r\ny ", replacementRange: noReplacement)
        try await waitUntil("the normalized text was never reinserted") { views.text.lineCount == 13 }
        expectAttached("CRLF paste in B")
    }

    @Test func theOtherViewKeepsItsTopLineWhenTextIsAddedAbove() throws {
        let original = TextBuffer(lines(3_000)).text
        let views = TwoViews(text: lines(3_000)) { _, b in
            b.viewState.topOffset = start(of: 1_000, in: original)
        }
        defer { views.close() }
        #expect(topRow(of: views.textB, in: views.text) == 1_000)

        views.textA.insertText(String(repeating: "added\n", count: 50), replacementRange: noReplacement)
        views.settle()
        views.expectInSync()
        #expect(views.text.string(in: views.text.lineRange(1_050)) == "line 1000")
        #expect(topRow(of: views.textB, in: views.text) == 1_050)
    }

    @Test func saveAsColorsEveryView() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "VectorTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "notes.txt")
        try Data("struct S {}\n".utf8).write(to: url)
        let views = TwoViews(try Document(contentsOf: url))
        defer { views.close() }

        try views.document.write(to: folder.appending(path: "S.swift"))
        try await waitUntil("both views should color `struct`") {
            views.settle()
            return [views.textA, views.textB].allSatisfy { textView in
                textView.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) != nil
            }
        }
    }

    /// The line at the top of the visible area.
    private func topRow(of textView: NSTextView, in text: Rope) -> Int {
        let layoutManager = textView.layoutManager!
        let visible = textView.enclosingScrollView!.contentView.bounds
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: 0, y: visible.minY - textView.textContainerOrigin.y + 1),
                                             in: textView.textContainer!)
        return text.point(at: text.offset(atUTF16: layoutManager.characterIndexForGlyph(at: glyph))).row
    }
}

@MainActor
struct TreeObserverTests {
    /// Every observer hears about each new tree until its owner is freed.
    @Test func observersStopWhenTheirOwnerGoes() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "VectorTests-\(UUID().uuidString).swift")
        try Data("let a = 1\n".utf8).write(to: url)
        let document = try Document(contentsOf: url)
        let syntax = try #require(document.syntax)
        let tab = EditorTab(document: document)
        var calls = [0, 0]
        let kept = NSObject()
        var released: NSObject? = NSObject()
        syntax.observeTrees(by: kept) { calls[0] += 1 }
        syntax.observeTrees(by: released!) { calls[1] += 1 }

        func edit(_ text: String) {
            let previous = document.buffer.text
            let edits = tab.state.insert(text)
            document.didEdit(edits, from: previous, by: tab)
        }
        edit("let b = 2\n")
        try await waitUntil("no new tree") { syntax.isCurrent && calls == [1, 1] }

        released = nil
        edit("let c = 3\n")
        try await waitUntil("no new tree") { syntax.isCurrent && calls[0] == 2 }
        #expect(calls[1] == 1)
    }
}
