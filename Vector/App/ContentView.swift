//
//  ContentView.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-10-25.
//

import AppKit
import SwiftUI

struct ContentView: View {
    /// Each window has its own folder, panes and tabs.
    @State private var workspace: Workspace
    @State private var sidebar = NavigationSplitViewVisibility.all

    init(folder: URL? = nil) {
        _workspace = State(initialValue: Workspace(folder: folder))
    }

    var body: some View {
        let active = workspace.activeDocument
        let hasFolder = workspace.rootURL != nil
        NavigationSplitView(columnVisibility: $sidebar) {
            if let tree = workspace.fileTree {
                FileTreeSidebar(tree: tree, workspace: workspace)
            }
        } detail: {
            HSplitView {
                // Keyed by pane, so splitting or closing a pane never hands another pane's viewport (its text view,
                // focus, and find bar) to a different pane.
                ForEach(workspace.panes) { pane in
                    PaneView(pane: pane, workspace: workspace)
                        .frame(minWidth: 200, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar(removing: hasFolder ? nil : .sidebarToggle)
        .onChange(of: hasFolder, initial: true) { _, hasFolder in sidebar = hasFolder ? .all : .detailOnly }
        // Reading every document's `isDirty` here is cheap: it only changes when a tab gains or loses its dot.
        .background(WindowState(workspace: workspace, title: title(for: active), url: active?.fileURL,
                                isEdited: workspace.documents.contains { $0.isDirty }))
        .focusedSceneValue(\.workspace, workspace)
    }

    /// "folder — file", or whichever of the two there is.
    private func title(for document: Document?) -> String {
        [workspace.rootURL?.lastPathComponent, document?.title].compactMap { $0 }.joined(separator: " — ")
            .ifEmpty("Vector")
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

/// One pane: its tab bar over the editor showing its active tab.
private struct PaneView: View {
    let pane: Pane
    let workspace: Workspace

    var body: some View {
        let activate = { [workspace, pane] in workspace.activate(pane) }
        VStack(spacing: 0) {
            TabBar(pane: pane, activate: { tab in
                activate()
                pane.activate(tab.id)
            }, close: { DocumentPrompts.closeTab($0, in: workspace) })
            if let tab = pane.activeTab {
                EditorViewportRepresentable(tab: tab, isActive: pane.id == workspace.activePaneID,
                                            didBecomeFocused: activate)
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
    }
}

extension FocusedValues {
    /// The key window's workspace, for menu commands.
    @Entry var workspace: Workspace?
}

/// Hosts the AppKit editor viewport and points it at the pane's active tab. The viewport keeps its own state, so
/// switching tabs and moving the focus between panes are the only updates.
struct EditorViewportRepresentable: NSViewRepresentable {
    let tab: EditorTab
    let isActive: Bool
    let didBecomeFocused: () -> Void

    func makeNSView(context: Context) -> EditorViewport {
        let viewport = EditorViewport()
        update(viewport)
        return viewport
    }

    func updateNSView(_ viewport: EditorViewport, context: Context) {
        update(viewport)
    }

    private func update(_ viewport: EditorViewport) {
        viewport.show(tab)
        viewport.didBecomeFocused = didBecomeFocused
        viewport.isActivePane = isActive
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
