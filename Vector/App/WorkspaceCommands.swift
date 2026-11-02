//
//  WorkspaceCommands.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-11-02.
//
//  File and Window menu commands that act on the key window's workspace: new tab, open, and tab switching.
//

import AppKit
import SwiftUI

struct WorkspaceCommands: Commands {
    @FocusedValue(\.workspace) private var workspace

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Tab") { workspace?.newUntitled() }
                .keyboardShortcut("t")
                .disabled(workspace == nil)
            Button("Open…") { workspace.map(Self.runOpenPanel) }
                .keyboardShortcut("o")
                .disabled(workspace == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close Tab") {
                guard let workspace else { return }
                if let document = workspace.activeDocument {
                    DocumentPrompts.closeTab(document, in: workspace)
                } else {
                    NSApp.keyWindow?.performClose(nil)  // no tabs left: ⌘W closes the window, like a browser
                }
            }
            .keyboardShortcut("w")
            Button("Close Window") {
                guard let workspace, let window = NSApp.keyWindow else { return }
                DocumentPrompts.closeWindow(window, workspace: workspace)
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            Divider()
            // Sent down the responder chain, so they reach the key window's EditorViewport.
            Button("Save") { NSApp.sendAction(#selector(EditorViewport.saveDocument(_:)), to: nil, from: nil) }
                .keyboardShortcut("s")
                .disabled(workspace?.activeDocument == nil)
            Button("Save As…") { NSApp.sendAction(#selector(EditorViewport.saveDocumentAs(_:)), to: nil, from: nil) }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(workspace?.activeDocument == nil)
        }
        CommandGroup(after: .windowArrangement) {
            Divider()
            // "{" and "}" are what ⇧[ and ⇧] type, which is what menu shortcuts match against.
            Button("Show Previous Tab") { workspace?.activatePrevious() }
                .keyboardShortcut("{", modifiers: .command)
            Button("Show Next Tab") { workspace?.activateNext() }
                .keyboardShortcut("}", modifiers: .command)
            ForEach(1..<10) { number in
                Button(number == 9 ? "Last Tab" : "Tab \(number)") { workspace?.activateTab(number: number) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")))
            }
        }
    }

    /// Opens the chosen files into tabs, or shows the tabs they're already open in.
    private static func runOpenPanel(for workspace: Workspace) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        let window = NSApp.keyWindow
        Task {
            let response = if let window { await panel.beginSheetModal(for: window) } else { panel.runModal() }
            guard response == .OK else { return }
            for url in panel.urls {
                do {
                    try workspace.open(url)
                } catch TextBufferError.invalidUTF8 {
                    DocumentPrompts.showError("“\(url.lastPathComponent)” isn’t valid UTF-8 text.", in: window)
                } catch {
                    DocumentPrompts.showError(error.localizedDescription, in: window)
                }
            }
        }
    }
}
