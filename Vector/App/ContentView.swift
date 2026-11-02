//
//  ContentView.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-10-25.
//

import AppKit
import SwiftUI

struct ContentView: View {
    /// Each window has its own tabs.
    @State private var workspace = Workspace()

    var body: some View {
        let active = workspace.activeDocument
        VStack(spacing: 0) {
            TabBar(workspace: workspace) { DocumentPrompts.closeTab($0, in: workspace) }
            if let active {
                EditorViewportRepresentable(document: active)
            } else {
                VStack(spacing: 6) {
                    Text("No open files")
                    Text("⌘O to open a file · ⌘T for a new tab")
                        .font(.callout)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
            }
        }
        // Reading every tab's `isDirty` here is cheap: it only changes when a tab gains or loses its dot.
        .background(WindowState(workspace: workspace, title: active?.title ?? "Vector", url: active?.fileURL,
                                isEdited: workspace.documents.contains { $0.isDirty }))
        .focusedSceneValue(\.workspace, workspace)
    }
}

extension FocusedValues {
    /// The key window's workspace, for menu commands.
    @Entry var workspace: Workspace?
}

/// Hosts the AppKit editor viewport and points it at the active document. The viewport keeps its own state, so
/// switching documents is the only update.
struct EditorViewportRepresentable: NSViewRepresentable {
    let document: Document

    func makeNSView(context: Context) -> EditorViewport {
        let viewport = EditorViewport()
        viewport.show(document)
        return viewport
    }

    func updateNSView(_ viewport: EditorViewport, context: Context) {
        viewport.show(document)
    }
}

/// Puts the active document's title and file (for the proxy icon) on the window, and marks the window edited while
/// any tab has unsaved changes. Also makes the window's close button ask about unsaved tabs, and registers the window
/// so quitting can ask too.
private struct WindowState: NSViewRepresentable {
    let workspace: Workspace
    let title: String
    let url: URL?
    let isEdited: Bool

    func makeNSView(context: Context) -> StateView { StateView() }

    func updateNSView(_ view: StateView, context: Context) {
        view.workspace = workspace
        view.state = (title, url, isEdited)
    }

    final class StateView: NSView {
        weak var workspace: Workspace? {
            didSet { if workspace !== oldValue { attach() } }
        }
        var state: (title: String, url: URL?, isEdited: Bool) = ("", nil, false) {
            didSet { apply() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
            apply()  // the first update can arrive before the view is in a window
        }

        /// Needs both the window and the workspace, which can arrive in either order.
        private func attach() {
            guard let window, let workspace else { return }
            OpenWindows.register(workspace, window: window)
            // The button's own action closes the window outright; SwiftUI owns the window's delegate, so redirect
            // the button rather than the delegate.
            let closeButton = window.standardWindowButton(.closeButton)
            closeButton?.target = self
            closeButton?.action = #selector(closeButtonClicked(_:))
        }

        @objc private func closeButtonClicked(_ sender: Any?) {
            guard let window else { return }
            guard let workspace else { return window.performClose(sender) }
            DocumentPrompts.closeWindow(window, workspace: workspace)
        }

        private func apply() {
            guard let window else { return }
            window.title = state.title
            window.representedURL = state.url
            window.isDocumentEdited = state.isEdited
        }
    }
}

#Preview {
    ContentView()
}
