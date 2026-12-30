//
//  WorkspaceTests.swift
//  VectorTests
//
//  Created by Ali Shavandi on 2026-11-01.
//

import Foundation
import Testing
@testable import Vector

/// A fresh folder per test, so files from different tests never collide.
private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "VectorTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func file(_ name: String, in folder: URL, contents: String) throws -> URL {
    let url = folder.appending(path: name)
    try Data(contents.utf8).write(to: url)
    return url
}

private extension Document {
    /// Runs an editing-engine operation through a throwaway tab, for tests that don't need a view's cursors to last.
    @discardableResult
    func edit<Result>(_ operation: (inout EditorState) -> Result) -> Result {
        let tab = EditorTab(document: self)
        return operation(&tab.state)
    }
}

private extension Workspace {
    /// The tests below were written for one pane, where each document has exactly one tab: these speak of tabs by
    /// their document.
    var activeID: Document.ID? { activeDocument?.id }

    func activate(_ id: Document.ID) {
        if let document = documents.first(where: { $0.id == id }) { reveal(document) }
    }

    func close(_ id: Document.ID) {
        for document in documents where document.id == id {
            for tab in tabs(of: document) { close(tab) }
        }
    }

    func close(_ document: Document, decide: (Document) async -> CloseDecision,
               save: (Document) async -> Bool) async -> Bool {
        await close(tabs(of: document)[0], decide: decide, save: save)
    }
}

/// Waits until `syntax` has parsed the buffer as it is now.
@MainActor
private func waitForTree(_ syntax: DocumentSyntax) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !syntax.isCurrent {
        try #require(ContinuousClock.now < deadline, "the parse never caught up")
        try await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
struct DocumentTests {
    @Test func dirtyTracksEditsUndoAndSave() throws {
        let url = try file("a.swift", in: temporaryFolder(), contents: "let a = 1\n")
        let document = try Document(contentsOf: url)
        #expect(!document.isDirty)

        document.edit { $0.insert("x") }
        document.updateDirty()
        #expect(document.isDirty)
        document.edit { $0.undo() }
        document.updateDirty()
        #expect(!document.isDirty)  // back to the saved text

        document.edit { $0.insert("// ") }
        document.updateDirty()
        try document.write(to: url)
        #expect(!document.isDirty)
        #expect(try String(contentsOf: url, encoding: .utf8) == "// let a = 1\n")
        document.edit { $0.undo() }
        document.updateDirty()
        #expect(document.isDirty)  // undoing past a save is a change again
    }

    @Test func saveAsChangesTitleAndLanguage() throws {
        let folder = try temporaryFolder()
        let document = try Document(contentsOf: file("notes.txt", in: folder, contents: "struct S {}\n"))
        #expect(document.title == "notes.txt")
        #expect(document.language == nil)

        try document.write(to: folder.appending(path: "S.swift"))
        #expect(document.title == "S.swift")
        #expect(document.language === SyntaxLanguage.swift)
        let syntax = try #require(document.syntax)

        try document.write(to: folder.appending(path: "T.swift"))
        #expect(document.syntax === syntax)  // same language: the parse carries on
        try document.write(to: folder.appending(path: "T.txt"))
        #expect(document.syntax == nil)

        #expect(Document().title == "Untitled")
        #expect(Document(untitledName: "Untitled 2").title == "Untitled 2")
    }

    @Test func crlfFilesSaveWithCRLF() throws {
        let url = try file("w.txt", in: temporaryFolder(), contents: "one\r\ntwo\r\n")
        let document = try Document(contentsOf: url)
        #expect(document.buffer.text.description == "one\ntwo\n")
        document.edit { state in
            state.selections = SelectionSet(.caret(state.buffer.text.utf8Count))
            return state.insert("three\n")
        }
        try document.write(to: url)
        #expect(try Data(contentsOf: url) == Data("one\r\ntwo\r\nthree\r\n".utf8))
    }

    @Test func invalidUTF8Throws() throws {
        let url = try temporaryFolder().appending(path: "bin.dat")
        try Data([0x61, 0xFF, 0x62]).write(to: url)
        #expect(throws: TextBufferError.invalidUTF8) { try Document(contentsOf: url) }
    }

    /// Each document parses its own text: edits to one never reach the other's parser, and each tree matches a fresh
    /// parse of its own document.
    @Test func eachDocumentKeepsItsOwnParse() async throws {
        let folder = try temporaryFolder()
        let first = try Document(contentsOf: file("A.swift", in: folder, contents: "struct A {}\n"))
        let second = try Document(contentsOf: file("B.swift", in: folder, contents: "enum B { case b }\n"))
        var rng = SplitMix64(state: 40)
        let snippets = ["func f() {}\n", "let x = 1\n", "/* c */", "\"s\"", "}", "{", "\n"]

        for step in 0..<40 {
            let document = step.isMultiple(of: 2) ? first : second
            let text = document.buffer.text
            let offset = text.clipOffset(Int.random(in: 0...text.utf8Count, using: &rng), bias: .backward)
            let snippet = snippets.randomElement(using: &rng)!
            let edits = document.edit { state in
                state.selections = SelectionSet(.caret(offset))
                return state.insert(snippet)
            }
            document.syntax?.bufferDidChange(edits)
        }
        for document in [first, second] {
            let syntax = try #require(document.syntax)
            try await waitForTree(syntax)
            let fresh = await SyntaxParser(language: .swift).parse(document.buffer.text, edits: [])
            #expect(syntax.tree?.sExpression == fresh.sExpression)
        }
    }

    /// Nothing keeps a document (or its parse) alive once its last owner lets go, even mid-parse.
    @Test func releasedDocumentsAreFreed() async throws {
        weak var document: Document?
        weak var syntax: DocumentSyntax?
        do {
            let opened = try Document(contentsOf: file("C.swift", in: temporaryFolder(), contents: "let c = 3\n"))
            opened.syntax?.bufferDidChange(opened.edit { $0.insert("let d = 4\n") })  // a parse is now in flight
            document = opened
            syntax = opened.syntax
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while document != nil || syntax != nil {
            try #require(ContinuousClock.now < deadline, "document or syntax still alive")
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor
struct EditorTabTests {
    @Test func tabsOnOneDocumentShareTheTextButNotTheCursors() {
        let document = Document()
        let first = EditorTab(document: document)
        let second = EditorTab(document: document)
        first.state.insert("hello")
        second.state.selections = SelectionSet(.caret(0))
        second.state.insert("> ")
        #expect(document.buffer.text.description == "> hello")
        #expect(first.cursors.selections.primary == .caret(5))
        #expect(second.cursors.selections.primary == .caret(2))

        // "Select next occurrence" remembers its word per tab.
        first.state.selections = SelectionSet(.caret(3))
        let selected = first.state.selectNextOccurrence()
        #expect(selected)
        #expect(first.cursors.selections.primary == Selection(anchor: 2, head: 7))
        #expect(second.cursors.selections.primary == .caret(2))
    }

    @Test func operationsBorrowTheBufferAndGiveItBack() {
        let document = Document()
        let tab = EditorTab(document: document)
        tab.state.insert("abc")
        let version = document.buffer.version
        tab.state.buffer.transact { buffer in
            // Lent, not copied: the document holds nothing while the operation runs.
            #expect(document.isBufferLent)
            #expect(document.buffer.text.utf8Count == 0)
            buffer.edit(3..<3, with: "d")
        }
        #expect(!document.isBufferLent)
        #expect(document.buffer.text.description == "abcd")
        #expect(document.buffer.version == version + 1)
        #expect(document.buffer.canUndo)
    }

    @Test func workspaceGivesEachDocumentATab() throws {
        let workspace = Workspace(startingUntitled: false)
        #expect(workspace.activeTab == nil)
        let first = workspace.newUntitled()
        let second = workspace.newUntitled()
        let secondTab = try #require(workspace.activeTab)
        #expect(secondTab.document === second)
        workspace.activate(first.id)
        #expect(workspace.activeTab?.document === first)
        workspace.activate(second.id)
        #expect(workspace.activeTab === secondTab)  // the same tab, so its cursors and scroll survive switching
        workspace.close(second.id)
        #expect(workspace.activeTab?.document === first)
    }
}

@MainActor
struct WorkspaceTests {
    private func ids(_ workspace: Workspace) -> [Document.ID] { workspace.documents.map(\.id) }

    @Test func openingAnOpenFileShowsItsTab() throws {
        let folder = try temporaryFolder()
        let a = try file("a.swift", in: folder, contents: "a")
        let b = try file("b.swift", in: folder, contents: "b")
        let workspace = Workspace(startingUntitled: false)
        let first = try workspace.open(a)
        let second = try workspace.open(b)
        #expect(workspace.activeID == second.id)

        // Another spelling of the path, a symlink, and a hard link are all the same file.
        let spelled = folder.appending(path: "sub/../a.swift")
        try FileManager.default.createDirectory(at: folder.appending(path: "sub"), withIntermediateDirectories: true)
        let symlink = folder.appending(path: "link.swift")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: a)
        let hardLink = folder.appending(path: "hard.swift")
        try FileManager.default.linkItem(at: a, to: hardLink)
        for url in [a, spelled, symlink, hardLink] {
            workspace.activate(second.id)
            #expect(try workspace.open(url) === first)
            #expect(workspace.activeID == first.id)
        }
        #expect(workspace.documents.count == 2)
    }

    @Test func untitledDocumentsTakeTheLowestFreeNumber() {
        let workspace = Workspace()
        let second = workspace.newUntitled()
        let third = workspace.newUntitled()
        #expect(workspace.documents.map(\.title) == ["Untitled", "Untitled 2", "Untitled 3"])
        workspace.close(second.id)
        #expect(workspace.newUntitled().title == "Untitled 2")
        _ = third
    }

    @Test func switchingWrapsAndNumbersPickTabs() {
        let workspace = Workspace(startingUntitled: false)
        let tabs = (0..<4).map { _ in workspace.newUntitled() }
        workspace.activateNext()
        #expect(workspace.activeID == tabs[0].id)  // from the last, wraps to the first
        workspace.activatePrevious()
        #expect(workspace.activeID == tabs[3].id)
        workspace.activateTab(number: 2)
        #expect(workspace.activeID == tabs[1].id)
        workspace.activateTab(number: 9)
        #expect(workspace.activeID == tabs[3].id)  // ⌘9 is always the last tab
        workspace.activateTab(number: 6)
        #expect(workspace.activeID == tabs[3].id)  // past the end: nothing
    }

    @Test func closingTheActiveTabShowsTheNextOneOver() {
        let workspace = Workspace(startingUntitled: false)
        let tabs = (0..<3).map { _ in workspace.newUntitled() }
        workspace.activate(tabs[1].id)
        workspace.close(tabs[1].id)
        #expect(workspace.activeID == tabs[2].id)  // the one to the right
        workspace.close(tabs[2].id)
        #expect(workspace.activeID == tabs[0].id)  // no right neighbor: the left one
        workspace.close(tabs[0].id)
        #expect(workspace.activeID == nil)
        #expect(workspace.activeDocument == nil)

        let other = Workspace()
        let background = other.newUntitled()
        let front = other.documents[0]
        other.activate(front.id)
        other.close(background.id)  // closing a background tab keeps the active one
        #expect(other.activeID == front.id)
    }
}

// MARK: - Randomized comparison

/// What a tab should hold: its text history (each state with an id, so "back to the saved state" is the same
/// identity test the document does), and the file it's backed by.
private struct ReferenceTab {
    var id: Document.ID
    var file: Int?
    var history: [(id: Int, text: [UInt8])]
    var savedState: Int

    var text: [UInt8] { history.last!.text }
    var isDirty: Bool { history.last!.id != savedState }
}

@MainActor
struct WorkspaceRandomizedTests {
    /// Opens, switches, edits, undoes, saves, and closes at random. After every step, the tabs, the active tab, and
    /// every document's text and dirty flag must match the reference; in particular an edit changes only the active
    /// document.
    @Test(arguments: [50, 51, 52] as [UInt64])
    func workspaceMatchesReference(seed: UInt64) throws {
        var rng = SplitMix64(state: seed)
        let folder = try temporaryFolder()
        var disk = (0..<5).map { "file \($0)\n" }
        let files = try disk.indices.map { try file("f\($0).swift", in: folder, contents: disk[$0]) }
        let workspace = Workspace(startingUntitled: false)
        var tabs: [ReferenceTab] = []
        var activeID: Document.ID?
        var nextState = 0
        func newState() -> Int { nextState += 1; return nextState }

        for step in 0..<600 {
            let active = tabs.firstIndex { $0.id == activeID }
            switch Int.random(in: 0..<100, using: &rng) {
            case 0..<15:
                let index = Int.random(in: 0..<files.count, using: &rng)
                // Sometimes by another spelling of the same path.
                let url = Bool.random(using: &rng) ? files[index] : folder.appending(path: "./x/../f\(index).swift")
                let document = try workspace.open(url)
                if let open = tabs.first(where: { $0.file == index }) {
                    #expect(document.id == open.id, "step \(step): reopened instead of focusing")
                } else {
                    let state = newState()
                    tabs.append(ReferenceTab(id: document.id, file: index, history: [(state, Array(disk[index].utf8))],
                                             savedState: state))
                }
                activeID = document.id
            case 15..<20:
                let document = workspace.newUntitled()
                let state = newState()
                tabs.append(ReferenceTab(id: document.id, file: nil, history: [(state, [])], savedState: state))
                activeID = document.id
            case 20..<35 where !tabs.isEmpty:
                switch Int.random(in: 0..<3, using: &rng) {
                case 0:
                    let number = Int.random(in: 1...9, using: &rng)
                    workspace.activateTab(number: number)
                    if number == 9 { activeID = tabs.last!.id } else if number <= tabs.count { activeID = tabs[number - 1].id }
                case 1:
                    workspace.activateNext()
                    activeID = tabs[(active! + 1) % tabs.count].id
                default:
                    workspace.activatePrevious()
                    activeID = tabs[(active! + tabs.count - 1) % tabs.count].id
                }
            case 35..<65 where active != nil:
                let document = workspace.activeDocument!
                let bytes = tabs[active!].text
                let cuts = [0] + bytes.indices.filter { !bytes[$0].isUTF8Continuation }.dropFirst().map { $0 } + [bytes.count]
                let offset = cuts.randomElement(using: &rng)!
                let inserted = ["x", "é", "😀", "\n", "let a = 1"].randomElement(using: &rng)!
                document.edit { state in
                    state.selections = SelectionSet(.caret(offset))
                    return state.insert(inserted)
                }
                document.updateDirty()
                var text = bytes
                text.insert(contentsOf: Array(inserted.utf8), at: offset)
                tabs[active!].history.append((newState(), text))
            case 65..<75 where active != nil:
                let document = workspace.activeDocument!
                document.edit { $0.undo() }
                document.updateDirty()
                if tabs[active!].history.count > 1 { tabs[active!].history.removeLast() }
            case 75..<85 where active != nil && tabs[active!].file != nil:
                let document = workspace.activeDocument!
                try document.write(to: document.fileURL!)
                tabs[active!].savedState = tabs[active!].history.last!.id
                disk[tabs[active!].file!] = String(decoding: tabs[active!].text, as: UTF8.self)
            case 85..<100 where !tabs.isEmpty:
                // Any tab, dirty or not: closing discards (the prompt lives in the UI).
                let index = Int.random(in: 0..<tabs.count, using: &rng)
                workspace.close(tabs[index].id)
                if tabs[index].id == activeID {
                    activeID = tabs.count == 1 ? nil : tabs[index + 1 < tabs.count ? index + 1 : index - 1].id
                }
                tabs.remove(at: index)
            default:
                break
            }

            try #require(workspace.documents.map(\.id) == tabs.map(\.id), "step \(step): documents diverged")
            try #require(workspace.activePane.tabs.map(\.document.id) == tabs.map(\.id), "step \(step): tabs diverged")
            try #require(workspace.activeID == activeID, "step \(step): active tab diverged")
            for (document, tab) in zip(workspace.documents, tabs) {
                try #require(Array(document.buffer.text.description.utf8) == tab.text,
                             "step \(step): “\(document.title)” text diverged")
                try #require(document.isDirty == tab.isDirty, "step \(step): “\(document.title)” dirty flag diverged")
            }
            for (index, url) in files.enumerated() {
                #expect(try String(contentsOf: url, encoding: .utf8) == disk[index])
            }
        }
    }
}

@MainActor
struct CloseTests {
    /// A workspace with three tabs; the ones at `dirty` have an unsaved edit.
    private func workspace(dirty: Set<Int>) -> (Workspace, [Document]) {
        let workspace = Workspace(startingUntitled: false)
        let tabs = (0..<3).map { _ in workspace.newUntitled() }
        for index in dirty {
            tabs[index].edit { $0.insert("x") }
            tabs[index].updateDirty()
        }
        return (workspace, tabs)
    }

    @Test func cleanTabsCloseWithoutAsking() async {
        let (workspace, tabs) = workspace(dirty: [])
        var asked = false
        let closed = await workspace.close(tabs[0], decide: { _ in asked = true; return .cancel }, save: { _ in true })
        #expect(closed && !asked)
        #expect(workspace.documents.count == 2)
    }

    @Test(arguments: [
        (CloseDecision.cancel, true, false),   // keep the tab
        (.discard, true, true),                // close without saving
        (.save, true, true),                   // saved, then closed
        (.save, false, false),                 // the save failed or its panel was cancelled: keep the tab
    ])
    func dirtyTabsCloseOnlyAsDecided(decision: CloseDecision, saveSucceeds: Bool, closes: Bool) async {
        let (workspace, tabs) = workspace(dirty: [1])
        var saved: [Document.ID] = []
        let closed = await workspace.close(tabs[1], decide: { _ in decision },
                                           save: { saved.append($0.id); return saveSucceeds })
        #expect(closed == closes)
        #expect(workspace.documents.contains { $0 === tabs[1] } == !closes)
        #expect(saved == (decision == .save ? [tabs[1].id] : []))
    }

    @Test func confirmingAllShowsEachDirtyTabAndStopsAtCancel() async {
        let (workspace, tabs) = workspace(dirty: [0, 2])
        var asked: [(document: Document.ID, active: Document.ID?)] = []
        let confirmed = await workspace.confirmClosingAll(decide: { document in
            asked.append((document.id, workspace.activeID))
            return document === tabs[0] ? .discard : .cancel
        }, save: { _ in true })
        #expect(!confirmed)
        #expect(asked.map(\.document) == [tabs[0].id, tabs[2].id])  // the clean tab isn't asked about
        #expect(asked.allSatisfy { $0.document == $0.active })  // each one is showing while it's asked about
        #expect(workspace.documents.count == 3)  // cancelling closes nothing, not even the discarded tab

        let (other, _) = self.workspace(dirty: [0, 1])
        var saves = 0
        #expect(await other.confirmClosingAll(decide: { _ in .save }, save: { _ in saves += 1; return true }))
        #expect(saves == 2)
        #expect(!(await other.confirmClosingAll(decide: { _ in .save }, save: { _ in false })))  // a failed save stops
    }

    @Test func closedTabsAreFreed() async throws {
        let workspace = Workspace(startingUntitled: false)
        weak var document: Document?
        weak var syntax: DocumentSyntax?
        do {
            let opened = try workspace.open(file("D.swift", in: temporaryFolder(), contents: "let d = 1\n"))
            opened.syntax?.bufferDidChange(opened.edit { $0.insert("let e = 2\n") })
            opened.updateDirty()
            document = opened
            syntax = opened.syntax
            #expect(await workspace.close(opened, decide: { _ in .discard }, save: { _ in true }))
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while document != nil || syntax != nil {
            try #require(ContinuousClock.now < deadline, "closed document or its parse still alive")
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor
struct SafeSaveTests {
    private struct InjectedFailure: Error {}

    @Test func existingFilesAreReplacedWhole() throws {
        let url = try file("a.txt", in: temporaryFolder(), contents: "old contents")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
        let method = try SafeSave.write(Data("new".utf8), to: url)
        #expect(method == .atomic)
        #expect(try Data(contentsOf: url) == Data("new".utf8))
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o640)  // the replacement keeps the original's attributes
    }

    @Test func aRefusedSwapFallsBackToWritingInPlace() throws {
        let url = try file("b.txt", in: temporaryFolder(), contents: "old contents")
        var swapped = false
        let method = try SafeSave.write(Data("new".utf8), to: url) { _, _ in
            swapped = true
            throw InjectedFailure()
        }
        #expect(swapped)
        #expect(method == .inPlace)
        #expect(try Data(contentsOf: url) == Data("new".utf8))
    }

    @Test func newFilesAreWrittenDirectly() throws {
        let url = try temporaryFolder().appending(path: "new.txt")
        #expect(try SafeSave.write(Data("hello".utf8), to: url) == .inPlace)
        #expect(try Data(contentsOf: url) == Data("hello".utf8))
    }

    @Test func savingThroughASymlinkUpdatesItsTarget() throws {
        let folder = try temporaryFolder()
        let target = try file("target.txt", in: folder, contents: "old")
        let link = folder.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try SafeSave.write(Data("new".utf8), to: link)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
        #expect(try Data(contentsOf: target) == Data("new".utf8))
    }

    @Test func documentsSaveAtomically() throws {
        let url = try file("c.swift", in: temporaryFolder(), contents: "let c = 1\n")
        let document = try Document(contentsOf: url)
        document.edit { $0.insert("// ") }
        #expect(try document.write(to: url) == .atomic)
        #expect(try String(contentsOf: url, encoding: .utf8) == "// let c = 1\n")
        #expect(!document.isDirty)
    }
}
