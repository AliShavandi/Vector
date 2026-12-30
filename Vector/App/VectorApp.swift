//
//  VectorApp.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-10-25.
//

import AppKit
import SwiftUI

@main
struct VectorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Tabs are Vector's own; macOS window tabs would add a second, competing set of tab commands.
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    var body: some Scene {
        // Keyed by folder: Open Folder from a window that already has one opens (or brings forward) that folder's
        // window. A plain new window has none.
        WindowGroup(for: URL.self) { $folder in
            ContentView(folder: folder)
        }
        .commands {
            WorkspaceCommands()
            SidebarCommands()  // Toggle Sidebar, ⌃⌘S
            // SwiftUI's default Edit menu has no Find items, so the text view's find bar had no way to open.
            CommandGroup(after: .pasteboard) {
                Menu("Find") {
                    Button("Find…") { find(.showFindInterface) }
                        .keyboardShortcut("f")
                    Button("Find and Replace…") { find(.showReplaceInterface) }
                        .keyboardShortcut("f", modifiers: [.command, .option])
                    Button("Find Next") { find(.nextMatch) }
                        .keyboardShortcut("g")
                    Button("Find Previous") { find(.previousMatch) }
                        .keyboardShortcut("g", modifiers: [.command, .shift])
                    Button("Use Selection for Find") { find(.setSearchString) }
                        .keyboardShortcut("e")
                }
            }
        }
    }

    /// NSTextView reads which find action to run from the sender's tag, as it would from a menu item's.
    private func find(_ action: NSTextFinder.Action) {
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        NSApp.sendAction(#selector(NSTextView.performTextFinderAction(_:)), to: nil, from: sender)
    }
}
