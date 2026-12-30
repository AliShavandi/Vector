//
//  ViewportTests.swift
//  VectorTests
//
//  Created by Ali Shavandi on 2026-11-04.
//

import AppKit
import Testing
@testable import Vector

/// A long document whose lines aren't all the same height (emoji fall back to a taller font), so positions past what's
/// been laid out can't be guessed.
private func longText() -> String {
    (0..<3_000).map { $0.isMultiple(of: 7) ? "line \($0) 😀 中文" : "line \($0)" }.joined(separator: "\n")
}

@MainActor
struct ViewportTests {
    /// The top of the line fragment holding UTF-16 `index`, as the layout manager places it now.
    private func lineTop(at index: Int, in textView: NSTextView) -> CGFloat {
        let layoutManager = textView.layoutManager!
        let glyph = layoutManager.glyphIndexForCharacter(at: index)
        return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + textView.textContainerOrigin.y
    }

    /// Lets the window run a layout and display pass, as it would before the next frame on screen.
    private func settle(_ window: NSWindow) {
        window.layoutIfNeeded()
        window.contentView!.display()
        window.layoutIfNeeded()
    }

    @Test func secondaryCaretsStayOnTheirLinesAfterSwitchingTabs() throws {
        let (viewport, textView, window) = viewportInWindow()
        defer { window.close() }
        let first = EditorTab(document: Document())
        first.document.buffer = TextBuffer(longText())
        let second = EditorTab(document: Document())
        second.document.buffer = TextBuffer(longText())

        let text = first.document.buffer.text
        let rows = [2_000, 2_003, 2_010]
        first.cursors.selections = SelectionSet(rows.map { .caret(text.lineRange($0).lowerBound + 2) }, primaryIndex: 2)
        first.viewState.topOffset = text.lineRange(1_995).lowerBound  // scrolled to the carets when last shown

        viewport.show(first)
        viewport.show(second)
        viewport.show(first)
        settle(window)

        let carets = rows.dropLast().map { text.utf16Offset(at: text.lineRange($0).lowerBound + 2) }
        func expectCaretsOnTheirLines(_ when: String) throws {
            let frames = textView.secondaryCaretFrames
            try #require(frames.count == carets.count)
            for (frame, caret) in zip(frames, carets) {
                let line = lineTop(at: caret, in: textView)
                #expect(abs(frame.minY - line) < 1, "\(when): caret at \(frame.minY), its line at \(line)")
            }
        }
        try expectCaretsOnTheirLines("after switching back")

        // Laying out everything moves text that was only estimated; the carets follow on the next pass.
        textView.layoutManager!.ensureLayout(for: textView.textContainer!)
        settle(window)
        try expectCaretsOnTheirLines("after full layout")
    }
}
