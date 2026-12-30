//
//  TabBar.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-11-02.
//
//  A pane's row of tabs, above its editor. SwiftUI chrome: it observes only each document's title and dirty flag,
//  never its text, so typing doesn't redraw it.
//

import SwiftUI

struct TabBar: View {
    let pane: Pane
    /// Shows a tab; also makes the pane active.
    let activate: (EditorTab) -> Void
    /// Closes a tab, asking about unsaved changes first.
    let close: (EditorTab) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(pane.tabs) { tab in
                        Tab(document: tab.document, isActive: tab.id == pane.activeTabID,
                            activate: { activate(tab) }, close: { close(tab) })
                            .id(tab.id)
                    }
                }
            }
            .onChange(of: pane.activeTabID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) }
            }
        }
        .frame(height: 30)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct Tab: View {
    let document: Document
    let isActive: Bool
    let activate: () -> Void
    let close: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(document.title)
                .lineLimit(1)
                .foregroundStyle(isActive ? .primary : .secondary)
            // One fixed-size slot, so tabs don't shift: × on hover (and on the active tab when clean), else the
            // unsaved-changes dot.
            ZStack {
                if isHovering || (isActive && !document.isDirty) {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Close Tab")
                    .accessibilityLabel("Close \(document.title)")
                } else if document.isDirty {
                    Circle()
                        .frame(width: 7, height: 7)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Unsaved changes")
                }
            }
            .frame(width: 16, height: 16)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .frame(maxHeight: .infinity)
        .background(isActive ? Color(nsColor: .textBackgroundColor) : .clear)
        .overlay(alignment: .trailing) { Divider() }
        .contentShape(Rectangle())
        .onTapGesture(perform: activate)
        .onHover { isHovering = $0 }
        .help(document.fileURL?.path(percentEncoded: false) ?? document.title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
}
