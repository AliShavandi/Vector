//
//  FileTree.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-11-10.
//
//  The folder a window has open, as a tree of nodes loaded a folder at a time, kept current by FSEvents. Model only,
//  no SwiftUI. The listing rules (what's hidden, how entries sort) are in FileTreePolicy so they can move into an
//  extension once there is a JS runtime; the watching and the tree stay native.
//

import CoreServices
import Foundation
import Observation

/// One file or folder in the tree.
@Observable
final class FileNode: Identifiable {
    let url: URL
    let name: String
    let isDirectory: Bool
    /// A symlinked folder is shown as a folder but never expanded, so a link to an ancestor can't loop.
    let isSymlink: Bool
    /// nil until the folder is first expanded. Always nil for files.
    fileprivate(set) var children: [FileNode]?
    var isExpanded = false

    var id: URL { url }
    var canExpand: Bool { isDirectory && !isSymlink }

    fileprivate init(_ entry: DirectoryEntry) {
        url = entry.url
        name = entry.name
        isDirectory = entry.isDirectory
        isSymlink = entry.isSymlink
    }
}

/// What's listed and in what order. A value, so the listing can run off the main actor.
nonisolated struct FileTreePolicy: Sendable {
    /// Never shown. Other dotfiles are: .gitignore and .env are things people edit.
    var hiddenNames: Set<String> = [".git", ".DS_Store"]

    static let `default` = FileTreePolicy()

    func shows(_ name: String) -> Bool {
        !hiddenNames.contains(name)
    }

    /// Folders first, then Finder's ordering (so file2 sorts before file10).
    func sorted(_ entries: [DirectoryEntry]) -> [DirectoryEntry] {
        entries.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// Lists `url` as the tree shows it. A folder that can't be read (gone, unreadable) lists as empty.
    func list(_ url: URL) -> [DirectoryEntry] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .nameKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys),
                                                                  options: [])) ?? []
        return sorted(urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys), let name = values.name, shows(name) else {
                return nil
            }
            let isSymlink = values.isSymbolicLink ?? false
            // The resource value describes the link itself; a link to a folder should show as a folder.
            var isDirectory: ObjCBool = false
            if isSymlink {
                _ = FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            }
            return DirectoryEntry(url: url, name: name, isDirectory: isSymlink ? isDirectory.boolValue : values.isDirectory ?? false,
                                  isSymlink: isSymlink)
        })
    }
}

nonisolated struct DirectoryEntry: Sendable {
    var url: URL
    var name: String
    var isDirectory: Bool
    var isSymlink: Bool
}

@Observable
final class FileTree {
    let root: FileNode
    let policy: FileTreePolicy
    /// The root's real path, which is what FSEvents reports paths under.
    private let rootPath: String
    @ObservationIgnored private var watcher: FSEventsWatcher?
    /// Folders being (re)listed, so a change that arrives mid-listing lists them again rather than racing it.
    @ObservationIgnored private var loading: [URL: Task<Void, Never>] = [:]
    @ObservationIgnored private var stale: Set<URL> = []

    init(root url: URL, policy: FileTreePolicy = .default, watching: Bool = true) {
        self.policy = policy
        let url = url.standardizedFileURL
        root = FileNode(DirectoryEntry(url: url, name: url.lastPathComponent, isDirectory: true, isSymlink: false))
        root.isExpanded = true
        rootPath = Self.realPath(of: url)
        if watching {
            watcher = FSEventsWatcher(path: rootPath) { [weak self] paths, flags in
                Task { @MainActor [weak self] in self?.foldersDidChange(paths, flags: flags) }
            }
        }
    }

    /// The nodes on screen, top to bottom, each with how deep it sits under the root (which is row 0 at depth 0).
    var visibleRows: [(node: FileNode, depth: Int)] {
        var rows: [(node: FileNode, depth: Int)] = []
        func visit(_ node: FileNode, depth: Int) {
            rows.append((node, depth))
            guard node.isExpanded, let children = node.children else { return }
            for child in children { visit(child, depth: depth + 1) }
        }
        visit(root, depth: 0)
        return rows
    }

    /// The path as the filesystem spells it, with every link resolved and no trailing slash: what FSEvents reports.
    /// (`resolvingSymlinksInPath` keeps the `/var` spelling of `/private/var`, which FSEvents doesn't.)
    private static func realPath(of url: URL) -> String {
        let path = url.path(percentEncoded: false)
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The loaded node for a folder or file, by its real path.
    func node(atRealPath path: String) -> FileNode? {
        let path = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard path == rootPath || path.hasPrefix(rootPath + "/") else { return nil }
        let relative = path.dropFirst(rootPath.count).split(separator: "/").map(String.init)
        var node = root
        for name in relative {
            guard let child = node.children?.first(where: { $0.name == name }) else { return nil }
            node = child
        }
        return node
    }

    // MARK: Expanding

    /// Shows the folder's contents, listing them first if this is the first time.
    func expand(_ node: FileNode) {
        guard node.canExpand else { return }
        node.isExpanded = true
        if node.children == nil { reload(node) }
    }

    func collapse(_ node: FileNode) {
        node.isExpanded = false
    }

    func toggle(_ node: FileNode) {
        node.isExpanded ? collapse(node) : expand(node)
    }

    /// Lists the folder again. Nodes that are still there are kept, with their expansion and loaded children.
    /// Returns once the listing is in.
    func reload(_ node: FileNode) {
        guard node.canExpand else { return }
        if loading[node.url] != nil {
            stale.insert(node.url)
            return
        }
        loading[node.url] = Task { [policy, url = node.url] in
            let entries = await Task.detached { policy.list(url) }.value
            apply(entries, to: node)
            loading[url] = nil
            if stale.remove(url) != nil { reload(node) }
        }
    }

    /// Waits for every listing in progress, for tests and anything else that needs the tree settled.
    func settle() async {
        while let task = loading.values.first { await task.value }
    }

    private func apply(_ entries: [DirectoryEntry], to node: FileNode) {
        let existing = Dictionary(grouping: node.children ?? [], by: \.name)
        node.children = entries.map { entry in
            if let old = existing[entry.name]?.first, old.isDirectory == entry.isDirectory, old.isSymlink == entry.isSymlink {
                return old
            }
            return FileNode(entry)
        }
    }

    // MARK: Changes on disk

    /// FSEvents names the folders whose contents changed; only ones already loaded are listed again. A node that's
    /// gone is dropped by its parent's listing, which that folder's own event brings.
    private func foldersDidChange(_ paths: [String], flags: [FSEventStreamEventFlags]) {
        for (path, flags) in zip(paths, flags) {
            if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0 {
                reload(root)
                continue
            }
            guard let node = node(atRealPath: path), node.children != nil else { continue }
            if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0 {
                reloadLoaded(under: node)
            } else {
                reload(node)
            }
        }
    }

    private func reloadLoaded(under node: FileNode) {
        guard node.children != nil else { return }
        reload(node)
        for child in node.children ?? [] { reloadLoaded(under: child) }
    }
}

/// An FSEventStream on one folder, reporting the folders whose contents changed. Events are coalesced over a short
/// latency, so a burst like `npm install` arrives as a few callbacks, not thousands.
nonisolated final class FSEventsWatcher {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "Vector.FileTree.FSEvents")
    private let onChange: @Sendable ([String], [FSEventStreamEventFlags]) -> Void

    init?(path: String, onChange: @escaping @Sendable ([String], [FSEventStreamEventFlags]) -> Void) {
        self.onChange = onChange
        // The stream only sees a raw pointer: unretained, since the stream is stopped before this is freed.
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, _ in
            guard let info, let paths = unsafeBitCast(eventPaths, to: CFArray.self) as? [String] else { return }
            let watcher = Unmanaged<FSEventsWatcher>.fromOpaque(info).takeUnretainedValue()
            watcher.onChange(paths, Array(UnsafeBufferPointer(start: eventFlags, count: count)))
        }
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer
        guard let stream = FSEventStreamCreate(nil, callback, &context, [path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                                               FSEventStreamCreateFlags(flags)) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
