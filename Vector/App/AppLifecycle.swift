//
//  AppLifecycle.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-11-02.
//
//  Quitting with unsaved tabs: every window's workspace gets asked about its unsaved tabs before the app goes.
//

import AppKit

/// Each open window and its workspace, so quitting can reach them all.
enum OpenWindows {
    private final class Entry {
        weak var workspace: Workspace?
        weak var window: NSWindow?

        init(workspace: Workspace, window: NSWindow) {
            self.workspace = workspace
            self.window = window
        }
    }

    private static var entries: [Entry] = []

    static func register(_ workspace: Workspace, window: NSWindow) {
        entries.removeAll { $0.workspace == nil || $0.window == nil || $0.workspace === workspace }
        entries.append(Entry(workspace: workspace, window: window))
    }

    static var all: [(workspace: Workspace, window: NSWindow)] {
        entries.compactMap { entry in
            guard let workspace = entry.workspace, let window = entry.window, window.isVisible else { return nil }
            return (workspace, window)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// ⌘Q, the Dock's Quit, logging out: asks about unsaved tabs window by window. Cancelling any prompt keeps the
    /// app (and every tab) open.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let unsaved = OpenWindows.all.filter { $0.workspace.documents.contains { $0.isDirty } }
        guard !unsaved.isEmpty else { return .terminateNow }
        Task {
            for (workspace, window) in unsaved {
                window.makeKeyAndOrderFront(nil)
                guard await DocumentPrompts.confirmClosingAll(workspace, in: window) else {
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
