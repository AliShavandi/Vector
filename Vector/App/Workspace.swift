//
//  Workspace.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-11-02.
//
//  A window's folder, its open documents, and the panes showing them, in one row left to right. Each file is one Document however
//  many tabs show it; each pane has its own tabs. Model only: panels, prompts, and the tab bars live in the UI layer
//  and call into this.
//

import Foundation
import Observation

@Observable
final class Workspace {
    /// Every open document, in the order they were opened. Each has at least one tab in some pane.
    private(set) var documents: [Document] = []
    /// Never empty. Only the last remaining pane may have no tabs.
    private(set) var panes: [Pane]
    private(set) var activePaneID: Pane.ID
    /// The folder the window has open, if any; set once, since Open Folder in a window that has one opens another.
    private(set) var rootURL: URL?
    private(set) var fileTree: FileTree?

    /// With no folder, starts with one untitled document, so a new window is ready to type in.
    init(folder: URL? = nil, startingUntitled: Bool = true) {
        let pane = Pane()
        panes = [pane]
        activePaneID = pane.id
        if let folder {
            setRoot(folder)
        } else if startingUntitled {
            newUntitled()
        }
    }

    /// Opens `folder` in the sidebar. Only for a window without one; returns whether it took.
    @discardableResult
    func setRoot(_ folder: URL) -> Bool {
        guard rootURL == nil else { return false }
        rootURL = folder.standardizedFileURL
        let tree = FileTree(root: folder)
        tree.reload(tree.root)
        fileTree = tree
        return true
    }

    /// The pane menu commands and opened files go to.
    var activePane: Pane {
        panes.first { $0.id == activePaneID }!
    }

    var activeTab: EditorTab? { activePane.activeTab }
    var activeDocument: Document? { activeTab?.document }

    /// Every tab showing `document`, across all panes.
    func tabs(of document: Document) -> [EditorTab] {
        panes.flatMap(\.tabs).filter { $0.document === document }
    }

    // MARK: Opening

    /// Shows `url` in the active pane: its tab there if it has one, else a new tab, on the already-open document if
    /// another pane has it. Throws if the file can't be read.
    @discardableResult
    func open(_ url: URL) throws -> Document {
        if let existing = document(for: url) {
            show(existing, in: activePane)
            return existing
        }
        // Stored standardized, so the tab's path reads cleanly and "x/../" spellings don't depend on x existing.
        let document = try Document(contentsOf: url.standardizedFileURL)
        add(document)
        return document
    }

    /// A new empty document, named "Untitled" or "Untitled N" with the lowest number no open document uses.
    @discardableResult
    func newUntitled() -> Document {
        let taken = Set(documents.filter { $0.fileURL == nil }.map(\.untitledName))
        let name = (1...).lazy.map { $0 == 1 ? "Untitled" : "Untitled \($0)" }.first { !taken.contains($0) }!
        let document = Document(untitledName: name)
        add(document)
        return document
    }

    /// The open document for this file, if any. Different spellings of a path, symlinks, and hard links all count
    /// as the same file.
    func document(for url: URL) -> Document? {
        documents.first { document in document.fileURL.map { Self.isSameFile($0, url) } ?? false }
    }

    private func add(_ document: Document) {
        documents.append(document)
        activePane.add(EditorTab(document: document))
    }

    /// Shows `document` in `pane`, adding a tab for it there if needed.
    private func show(_ document: Document, in pane: Pane) {
        if let tab = pane.tab(for: document) {
            pane.activate(tab.id)
        } else {
            pane.add(EditorTab(document: document))
        }
    }

    static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        let a = a.standardizedFileURL.resolvingSymlinksInPath()
        let b = b.standardizedFileURL.resolvingSymlinksInPath()
        if a.path == b.path { return true }
        // Hard links, and case-insensitive volumes where "A.swift" and "a.swift" are one file.
        let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let first = try? a.resourceValues(forKeys: key).fileResourceIdentifier,
              let second = try? b.resourceValues(forKeys: key).fileResourceIdentifier else { return false }
        return first.isEqual(second)
    }

    // MARK: Panes

    func activate(_ pane: Pane) {
        guard panes.contains(where: { $0 === pane }), pane.id != activePaneID else { return }
        activePaneID = pane.id
    }

    /// Adds a pane to the right of the active one, showing the active document in a tab of its own (so with its own
    /// cursors and scroll), and makes it active. Does nothing without an active document.
    @discardableResult
    func splitRight() -> Pane? {
        guard let document = activeDocument,
              let index = panes.firstIndex(where: { $0.id == activePaneID }) else { return nil }
        let pane = Pane()
        let tab = EditorTab(document: document)
        if let source = activeTab {
            tab.cursors = source.cursors
            tab.viewState = source.view?.viewState ?? source.viewState
        }
        pane.add(tab)
        panes.insert(pane, at: index + 1)
        activePaneID = pane.id
        return pane
    }

    // MARK: Switching (in the active pane)

    func activateTab(number: Int) { activePane.activateTab(number: number) }
    func activateNext() { activePane.activateNext() }
    func activatePrevious() { activePane.activatePrevious() }

    /// Shows `document`: in the active pane if it has a tab there, else in the first pane that does.
    func reveal(_ document: Document) {
        let pane = activePane.tab(for: document) != nil ? activePane : panes.first { $0.tab(for: document) != nil }
        guard let pane, let tab = pane.tab(for: document) else { return }
        activate(pane)
        pane.activate(tab.id)
    }

    // MARK: Closing

    /// Closes `tab`. Only the document's last tab asks about unsaved changes, with `decide`; `save` saves it and
    /// reports whether that worked (a cancelled save panel counts as not). Returns whether the tab closed.
    func close(_ tab: EditorTab, decide: (Document) async -> CloseDecision,
               save: (Document) async -> Bool) async -> Bool {
        if tabs(of: tab.document).count == 1 {
            guard await confirmClosing(tab.document, decide: decide, save: save) else { return false }
        }
        close(tab)
        return true
    }

    /// Before the window closes or the app quits: asks about each document with unsaved changes, showing it first.
    /// Returns false at the first cancel (or failed save). Closes no tabs either way, so cancelling leaves everything
    /// as it was; the caller closes the window.
    func confirmClosingAll(decide: (Document) async -> CloseDecision, save: (Document) async -> Bool) async -> Bool {
        for document in documents where document.isDirty {
            reveal(document)
            guard await confirmClosing(document, decide: decide, save: save) else { return false }
        }
        return true
    }

    /// Whether `document` may close: true if it's clean, saved, or discarded.
    private func confirmClosing(_ document: Document, decide: (Document) async -> CloseDecision,
                                save: (Document) async -> Bool) async -> Bool {
        guard document.isDirty else { return true }
        return switch await decide(document) {
        case .cancel: false
        case .save: await save(document)
        case .discard: true
        }
    }

    /// Removes the tab without asking. The document goes with its last tab, and an emptied pane goes too unless it's
    /// the only one; closing the active pane that way makes its left neighbor active, or else its right.
    func close(_ tab: EditorTab) {
        guard let paneIndex = panes.firstIndex(where: { $0.tabs.contains { $0 === tab } }) else { return }
        let pane = panes[paneIndex]
        pane.remove(tab)
        if tabs(of: tab.document).isEmpty {
            documents.removeAll { $0 === tab.document }
        }
        guard pane.tabs.isEmpty, panes.count > 1 else { return }
        panes.remove(at: paneIndex)
        if pane.id == activePaneID {
            activePaneID = panes[max(paneIndex - 1, 0)].id
        }
    }
}

/// The answer to "Do you want to save the changes you made?".
enum CloseDecision {
    case save
    case discard
    case cancel
}
