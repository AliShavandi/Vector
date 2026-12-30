//
//  Pane.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-11-06.
//
//  One editor pane: its own row of tabs and the one showing. Model only, like Workspace, which decides what opens and
//  closes where.
//

import Foundation
import Observation

@Observable
final class Pane: Identifiable {
    let id = UUID()
    private(set) var tabs: [EditorTab] = []
    private(set) var activeTabID: EditorTab.ID?

    var activeTab: EditorTab? {
        tabs.first { $0.id == activeTabID }
    }

    var activeIndex: Int? {
        tabs.firstIndex { $0.id == activeTabID }
    }

    /// This pane's tab for `document`, if it has one.
    func tab(for document: Document) -> EditorTab? {
        tabs.first { $0.document === document }
    }

    /// Adds `tab` at the end and shows it.
    func add(_ tab: EditorTab) {
        tabs.append(tab)
        activeTabID = tab.id
    }

    // MARK: Switching

    func activate(_ id: EditorTab.ID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        activeTabID = id
    }

    /// ⌘1–⌘8 show that tab; ⌘9 always shows the last one. Numbers past the last tab do nothing.
    func activateTab(number: Int) {
        guard !tabs.isEmpty, number >= 1 else { return }
        if number == 9 {
            activeTabID = tabs.last?.id
        } else if number <= tabs.count {
            activeTabID = tabs[number - 1].id
        }
    }

    func activateNext() { activate(offset: 1) }
    func activatePrevious() { activate(offset: -1) }

    /// Moves `offset` tabs from the active one, wrapping around.
    private func activate(offset: Int) {
        guard let index = activeIndex else { return }
        let count = tabs.count
        activeTabID = tabs[((index + offset) % count + count) % count].id
    }

    // MARK: Closing

    /// Removes the tab. Removing the active tab shows the one to its right, or else its left.
    func remove(_ tab: EditorTab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tabs.remove(at: index)
        guard tab.id == activeTabID else { return }
        activeTabID = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
    }
}
