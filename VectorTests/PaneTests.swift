//
//  PaneTests.swift
//  VectorTests
//
//  Created by Ali Shavandi on 2026-11-06.
//

import AppKit
import Testing
@testable import Vector

private func temporaryFile(_ name: String, contents: String = "") throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "VectorTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appending(path: name)
    try Data(contents.utf8).write(to: url)
    return url
}

/// Gives `tab`'s document an unsaved edit.
@MainActor
private func dirty(_ tab: EditorTab) {
    tab.state.insert("x")
    tab.document.updateDirty()
}

@MainActor
struct PaneTests {
    @Test func splitShowsTheSameDocumentInATabOfItsOwn() throws {
        let workspace = Workspace(startingUntitled: false)
        let document = try workspace.open(temporaryFile("a.swift", contents: "let a = 1\n"))
        let left = workspace.activePane
        let leftTab = try #require(workspace.activeTab)
        leftTab.cursors.selections = SelectionSet(.caret(4))

        let right = try #require(workspace.splitRight())
        #expect(workspace.panes.map(\.id) == [left.id, right.id])
        #expect(workspace.activePane === right)
        let rightTab = try #require(right.activeTab)
        #expect(rightTab !== leftTab)
        #expect(rightTab.document === document)
        #expect(workspace.documents.count == 1)
        #expect(rightTab.cursors.selections.primary == .caret(4))  // starts where the split was made

        rightTab.state.insert("x")  // ...but moves on its own
        #expect(rightTab.cursors.selections.primary == .caret(5))
        #expect(leftTab.cursors.selections.primary == .caret(4))

        // A split goes right of the active pane, not at the end.
        workspace.activate(left)
        let middle = try #require(workspace.splitRight())
        #expect(workspace.panes.map(\.id) == [left.id, middle.id, right.id])

        #expect(Workspace(startingUntitled: false).splitRight() == nil)  // nothing to show
    }

    @Test func openingGoesToTheActivePaneAndReusesTheDocument() throws {
        let a = try temporaryFile("a.swift")
        let b = try temporaryFile("b.swift")
        let workspace = Workspace(startingUntitled: false)
        let documentA = try workspace.open(a)
        let left = workspace.activePane
        let right = try #require(workspace.splitRight())

        let documentB = try workspace.open(b)
        #expect(right.tabs.map(\.document.id) == [documentA.id, documentB.id])
        #expect(left.tabs.map(\.document.id) == [documentA.id])

        workspace.activate(left)
        #expect(try workspace.open(b) === documentB)  // the document right already has, in a tab of left's own
        #expect(left.tabs.map(\.document.id) == [documentA.id, documentB.id])
        #expect(workspace.documents.count == 2)

        try workspace.open(a)  // left already has a tab for it: shows that one
        #expect(left.tabs.count == 2)
        #expect(left.activeTab?.document === documentA)
        #expect(right.activeTab?.document === documentB)  // other panes don't move
    }

    @Test func onlyADocumentsLastTabAsksBeforeClosing() async throws {
        let workspace = Workspace(startingUntitled: false)
        let document = try workspace.open(temporaryFile("a.swift"))
        let leftTab = try #require(workspace.activeTab)
        let rightTab = try #require(workspace.splitRight()?.activeTab)
        dirty(leftTab)
        var asked = 0
        let decide = { (_: Document) async -> CloseDecision in asked += 1; return .cancel }

        #expect(await workspace.close(leftTab, decide: decide, save: { _ in true }))
        #expect(asked == 0)  // the right pane still shows it
        #expect(workspace.documents.map(\.id) == [document.id])

        #expect(!(await workspace.close(rightTab, decide: decide, save: { _ in true })))
        #expect(asked == 1)
        #expect(workspace.tabs(of: document).map(\.id) == [rightTab.id])  // cancelled: still open
    }

    @Test func closingAllAsksOncePerDocumentAndShowsIt() async throws {
        let workspace = Workspace(startingUntitled: false)
        let a = try workspace.open(temporaryFile("a.swift"))
        dirty(workspace.activeTab!)
        let left = workspace.activePane
        let right = try #require(workspace.splitRight())
        let b = try workspace.open(temporaryFile("b.swift"))
        dirty(workspace.activeTab!)
        let c = workspace.newUntitled()  // clean: never asked about
        right.activateTab(number: 3)
        #expect(workspace.activeDocument === c)

        var asked: [(document: Document, active: Document?)] = []
        let confirmed = await workspace.confirmClosingAll(decide: { document in
            asked.append((document, workspace.activeDocument))
            return .discard
        }, save: { _ in true })
        #expect(confirmed)
        #expect(asked.map(\.document.id) == [a.id, b.id])  // a is in both panes, but asked about once
        #expect(asked.allSatisfy { $0.document === $0.active })  // each one is showing while it's asked about
        #expect(workspace.activePane === right)  // a was shown in the active pane, which has a tab for it
        #expect(left.tabs.count == 1)
    }

    @Test func emptiedPanesGoAwayExceptTheLast() throws {
        let workspace = Workspace(startingUntitled: false)
        let document = try workspace.open(temporaryFile("a.swift"))
        let left = workspace.activePane
        let middle = try #require(workspace.splitRight())
        let right = try #require(workspace.splitRight())

        workspace.activate(middle)
        workspace.close(middle.activeTab!)
        #expect(workspace.panes.map(\.id) == [left.id, right.id])
        #expect(workspace.activePane === left)  // the closed pane's left neighbor
        #expect(workspace.documents.map(\.id) == [document.id])  // still showing in two panes

        workspace.close(left.activeTab!)
        #expect(workspace.panes.map(\.id) == [right.id])
        #expect(workspace.activePane === right)  // no left neighbor: the right one

        workspace.close(right.activeTab!)
        #expect(workspace.panes.map(\.id) == [right.id])  // the last pane stays, empty
        #expect(workspace.documents.isEmpty)
        #expect(workspace.activeTab == nil)

        // Closing a background pane's tab leaves the active pane alone.
        let other = Workspace()
        let first = other.activePane
        let second = try #require(other.splitRight())
        other.activate(first)
        other.close(second.activeTab!)
        #expect(other.panes.map(\.id) == [first.id])
        #expect(other.activePane === first)
    }

    @Test func switchingTabsStaysInTheActivePane() throws {
        let workspace = Workspace(startingUntitled: false)
        let left = workspace.activePane
        let untitled = (0..<3).map { _ in workspace.newUntitled() }
        let right = try #require(workspace.splitRight())  // shows Untitled 3
        workspace.newUntitled()

        workspace.activateTab(number: 1)
        #expect(right.activeTab?.document === untitled[2])
        workspace.activateNext()
        #expect(right.activeIndex == 1)
        workspace.activateNext()
        #expect(right.activeIndex == 0)  // wraps within the pane
        #expect(left.activeTab?.document === untitled[2])

        workspace.activate(left)
        workspace.activateTab(number: 9)
        #expect(left.activeTab?.document === untitled[2])
        workspace.activatePrevious()
        #expect(left.activeTab?.document === untitled[1])
        #expect(right.activeIndex == 0)
    }

    @Test func closedPanesAndTheirDocumentsAreFreed() async throws {
        let workspace = Workspace(startingUntitled: false)
        weak var document: Document?
        weak var pane: Pane?
        weak var tab: EditorTab?
        do {
            let opened = try workspace.open(temporaryFile("D.swift", contents: "let d = 1\n"))
            let left = workspace.activePane
            tab = try #require(workspace.splitRight()).activeTab
            document = opened
            pane = left
            for each in workspace.tabs(of: opened) { workspace.close(each) }
            #expect(workspace.panes.count == 1)  // left went; the split pane stays as the last, empty one
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while document != nil || pane != nil || tab != nil {
            try #require(ContinuousClock.now < deadline, "a closed document, pane, or tab is still alive")
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor
struct PaneFocusTests {
    /// Two viewports side by side in one window, as two panes.
    private func twoPanes() -> (EditorViewport, EditorViewport, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let left = EditorViewport(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        let right = EditorViewport(frame: NSRect(x: 400, y: 0, width: 400, height: 400))
        right.isActivePane = false
        window.contentView!.addSubview(left)
        window.contentView!.addSubview(right)
        return (left, right, window)
    }

    private func textView(of viewport: EditorViewport) -> NSTextView {
        (viewport.subviews.first as! NSScrollView).documentView as! NSTextView
    }

    @Test func theActivePaneHasTheFocus() {
        let (left, right, window) = twoPanes()
        defer { window.close() }
        #expect(window.firstResponder === textView(of: left))  // an inactive pane doesn't take it on appearing

        right.isActivePane = true
        left.isActivePane = false
        #expect(window.firstResponder === textView(of: right))
    }

    @Test func clickingIntoAPaneReportsIt() {
        let (left, right, window) = twoPanes()
        defer { window.close() }
        var focused: [String] = []
        left.didBecomeFocused = { focused.append("left") }
        right.didBecomeFocused = { focused.append("right") }

        window.makeFirstResponder(textView(of: right))  // as a click does
        #expect(focused == ["right"])
        window.makeFirstResponder(textView(of: right))  // already focused: no second report
        #expect(focused == ["right"])
    }
}
