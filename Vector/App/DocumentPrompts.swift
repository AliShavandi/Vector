//
//  DocumentPrompts.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-11-02.
//
//  The sheets around saving and closing: the save panel, the unsaved-changes prompt, and error alerts. The
//  decisions themselves (what to close, when to stop) are in Workspace; this only asks and saves.
//

import AppKit

enum DocumentPrompts {
    /// Workspaces with a close in progress, so a second ⌘W doesn't stack another sheet on the first.
    private static var closing: Set<ObjectIdentifier> = []

    /// ⌘W and a tab's ×. Asks about unsaved changes only if it's the document's last tab.
    static func closeTab(_ tab: EditorTab, in workspace: Workspace, window: NSWindow? = NSApp.keyWindow) {
        whileClosing(workspace) {
            _ = await workspace.close(tab, decide: { await decide($0, in: window) },
                                      save: { await save($0, in: window) })
        }
    }

    /// ⇧⌘W and the window's close button: asks about each document with unsaved changes, then closes the window.
    /// Cancelling any prompt keeps the window and all its tabs.
    static func closeWindow(_ window: NSWindow, workspace: Workspace) {
        whileClosing(workspace) {
            if await confirmClosingAll(workspace, in: window) { window.close() }
        }
    }

    /// Asks about each of the workspace's unsaved documents in turn. Returns false if one was cancelled.
    static func confirmClosingAll(_ workspace: Workspace, in window: NSWindow?) async -> Bool {
        await workspace.confirmClosingAll(decide: { await decide($0, in: window) }, save: { await save($0, in: window) })
    }

    private static func whileClosing(_ workspace: Workspace, _ body: @escaping () async -> Void) {
        let id = ObjectIdentifier(workspace)
        guard !closing.contains(id) else { return }
        closing.insert(id)
        Task {
            await body()
            closing.remove(id)
        }
    }

    /// Save / Cancel / Don't Save, as a sheet on `window`.
    static func decide(_ document: Document, in window: NSWindow?) async -> CloseDecision {
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes you made to “\(document.title)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")  // Esc
        let dontSave = alert.addButton(withTitle: "Don’t Save")
        dontSave.keyEquivalent = "d"
        dontSave.keyEquivalentModifierMask = .command
        let response = if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
        return switch response {
        case .alertFirstButtonReturn: .save
        case .alertThirdButtonReturn: .discard
        default: .cancel
        }
    }

    // MARK: Saving

    /// Saves to the document's file, or asks where if it has none. Returns false if cancelled or the write failed.
    static func save(_ document: Document, in window: NSWindow?) async -> Bool {
        guard let url = document.fileURL else { return await saveAs(document, in: window) }
        return write(document, to: url, in: window)
    }

    /// Asks where to save, then saves there. Returns false if cancelled or the write failed.
    static func saveAs(_ document: Document, in window: NSWindow?) async -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = document.fileURL?.lastPathComponent ?? "\(document.untitledName).txt"
        let response = if let window { await panel.beginSheetModal(for: window) } else { panel.runModal() }
        guard response == .OK, let url = panel.url else { return false }
        return write(document, to: url, in: window)
    }

    private static func write(_ document: Document, to url: URL, in window: NSWindow?) -> Bool {
        do {
            try document.write(to: url)
            return true
        } catch {
            showError(error.localizedDescription, in: window)
            return false
        }
    }

    static func showError(_ message: String, in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = message
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
