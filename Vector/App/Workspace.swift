//
//  Workspace.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-11-02.
//
//  A window's open documents, in tab order, and which one is showing. Model only: panels, prompts, and the tab bar
//  live in the UI layer and call into this.
//

import Foundation
import Observation

@Observable
final class Workspace {
    private(set) var documents: [Document] = []
    private(set) var activeID: Document.ID?

    /// Starts with one untitled document, so a new window is ready to type in.
    init(startingUntitled: Bool = true) {
        if startingUntitled { newUntitled() }
    }

    var activeDocument: Document? {
        documents.first { $0.id == activeID }
    }

    var activeIndex: Int? {
        documents.firstIndex { $0.id == activeID }
    }

    // MARK: Opening

    /// Opens `url` in a new tab, or shows the tab it's already open in. Throws if the file can't be read.
    @discardableResult
    func open(_ url: URL) throws -> Document {
        if let existing = document(for: url) {
            activeID = existing.id
            return existing
        }
        // Stored standardized, so the tab's path reads cleanly and "x/../" spellings don't depend on x existing.
        let document = try Document(contentsOf: url.standardizedFileURL)
        add(document)
        return document
    }

    /// A new empty document, named "Untitled" or "Untitled N" with the lowest number no open tab uses.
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
        activeID = document.id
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

    // MARK: Switching

    func activate(_ id: Document.ID) {
        guard documents.contains(where: { $0.id == id }) else { return }
        activeID = id
    }

    /// ⌘1–⌘8 show that tab; ⌘9 always shows the last one. Numbers past the last tab do nothing.
    func activateTab(number: Int) {
        guard !documents.isEmpty, number >= 1 else { return }
        if number == 9 {
            activeID = documents.last?.id
        } else if number <= documents.count {
            activeID = documents[number - 1].id
        }
    }

    func activateNext() { activate(offset: 1) }
    func activatePrevious() { activate(offset: -1) }

    /// Moves `offset` tabs from the active one, wrapping around.
    private func activate(offset: Int) {
        guard let index = activeIndex else { return }
        let count = documents.count
        activeID = documents[((index + offset) % count + count) % count].id
    }

    // MARK: Closing

    /// Closes `document`, first asking about unsaved changes with `decide`; `save` saves it and reports whether that
    /// worked (a cancelled save panel counts as not). Returns whether the tab closed.
    func close(_ document: Document, decide: (Document) async -> CloseDecision,
               save: (Document) async -> Bool) async -> Bool {
        guard await confirmClosing(document, decide: decide, save: save) else { return false }
        close(document.id)
        return true
    }

    /// Before the window closes or the app quits: asks about each tab with unsaved changes, showing it first. Returns
    /// false at the first cancel (or failed save). Closes no tabs either way, so cancelling leaves everything as it
    /// was; the caller closes the window.
    func confirmClosingAll(decide: (Document) async -> CloseDecision, save: (Document) async -> Bool) async -> Bool {
        for document in documents where document.isDirty {
            activate(document.id)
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

    /// Removes the tab without asking. Closing the active tab shows the one to its right, or else its left.
    func close(_ id: Document.ID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents.remove(at: index)
        guard id == activeID else { return }
        activeID = documents.isEmpty ? nil : documents[min(index, documents.count - 1)].id
    }
}

/// The answer to "Do you want to save the changes you made?".
enum CloseDecision {
    case save
    case discard
    case cancel
}
