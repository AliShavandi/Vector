//
//  FileTreeSidebar.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-11-10.
//
//  The folder's file tree, as the window's sidebar. One flat list of the visible rows, indented by depth, rather than
//  nested disclosure groups: it stays quick on big folders, and the model already knows what's expanded.
//

import SwiftUI

struct FileTreeSidebar: View {
    let tree: FileTree
    let workspace: Workspace

    var body: some View {
        let activeURL = workspace.activeDocument?.fileURL
        List(tree.visibleRows, id: \.node.id) { row in
            FileRow(node: row.node, depth: row.depth, isActive: row.node.url == activeURL) {
                if row.node.canExpand {
                    tree.toggle(row.node)
                } else if !row.node.isDirectory {
                    open(row.node.url)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 180, ideal: 240)
    }

    /// Opens the file in the active pane, with the same errors as File › Open.
    private func open(_ url: URL) {
        do {
            try workspace.open(url)
        } catch TextBufferError.invalidUTF8 {
            DocumentPrompts.showError("“\(url.lastPathComponent)” isn’t valid UTF-8 text.", in: NSApp.keyWindow)
        } catch {
            DocumentPrompts.showError(error.localizedDescription, in: NSApp.keyWindow)
        }
    }
}

private struct FileRow: View {
    let node: FileNode
    let depth: Int
    let isActive: Bool
    let select: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(node.isExpanded ? 90 : 0))
                .frame(width: 12)
                .opacity(node.canExpand ? 1 : 0)
            Image(systemName: node.isDirectory ? "folder" : "doc")
                .foregroundStyle(node.isDirectory ? Color.accentColor : .secondary)
                .frame(width: 16)
            Text(node.name)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.leading, CGFloat(depth) * 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .listRowBackground(isActive ? Color.accentColor.opacity(0.2) : nil)
        .help(node.url.path(percentEncoded: false))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
