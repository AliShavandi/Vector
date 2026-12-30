//
//  FileTreeTests.swift
//  VectorTests
//
//  Created by Ali Shavandi on 2026-11-10.
//

import Foundation
import Testing
@testable import Vector

/// A fresh folder laid out from `paths`: a trailing "/" makes a folder, anything else an empty file.
private func folder(with paths: [String] = []) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "VectorTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for path in paths {
        let url = root.appending(path: path)
        if path.hasSuffix("/") {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
    }
    return root
}

@MainActor
private func waitUntil(_ what: Comment, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        try #require(ContinuousClock.now < deadline, what)
        try await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor
struct FileTreeTests {
    @Test func foldersSortFirstThenLikeFinder() async throws {
        let root = try folder(with: ["b.txt", "file10.txt", "file2.txt", "Zed/", "apple/", "a.txt", ".gitignore"])
        let tree = FileTree(root: root, watching: false)
        tree.reload(tree.root)
        await tree.settle()
        #expect(tree.root.children?.map(\.name) == ["apple", "Zed", ".gitignore", "a.txt", "b.txt", "file2.txt", "file10.txt"])
        #expect(tree.root.children?.map(\.isDirectory) == [true, true, false, false, false, false, false])
    }

    @Test func gitAndDSStoreAreHiddenButOtherDotfilesShow() async throws {
        let root = try folder(with: [".git/HEAD", ".DS_Store", ".env", "src/.DS_Store", "src/main.swift"])
        let tree = FileTree(root: root, watching: false)
        tree.reload(tree.root)
        await tree.settle()
        #expect(tree.root.children?.map(\.name) == ["src", ".env"])
        let src = try #require(tree.root.children?.first)
        tree.expand(src)
        await tree.settle()
        #expect(src.children?.map(\.name) == ["main.swift"])
    }

    @Test func foldersLoadWhenFirstExpanded() async throws {
        let root = try folder(with: ["a/b/c.txt", "a/d.txt"])
        let tree = FileTree(root: root, watching: false)
        #expect(tree.root.isExpanded)
        #expect(tree.root.children == nil)
        tree.reload(tree.root)
        await tree.settle()
        let a = try #require(tree.root.children?.first)
        #expect(a.children == nil)  // not listed until opened
        #expect(tree.visibleRows.map(\.node.name) == [root.lastPathComponent, "a"])

        tree.toggle(a)
        await tree.settle()
        #expect(a.children?.map(\.name) == ["b", "d.txt"])
        #expect(tree.visibleRows.map { ($0.node.name, $0.depth) }.map { "\($0.0)@\($0.1)" }
                == ["\(root.lastPathComponent)@0", "a@1", "b@2", "d.txt@2"])
        tree.toggle(a)
        #expect(tree.visibleRows.count == 2)
        #expect(a.children?.count == 2)  // collapsing keeps what was loaded

        let file = try #require(a.children?.last)
        tree.expand(file)  // files don't expand
        #expect(!file.isExpanded)
    }

    @Test func symlinkedFoldersShowButDontFollow() async throws {
        let root = try folder(with: ["a/x.txt"])
        try FileManager.default.createSymbolicLink(at: root.appending(path: "a/loop"), withDestinationURL: root)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "a/link.txt"),
                                                   withDestinationURL: root.appending(path: "a/x.txt"))
        let tree = FileTree(root: root, watching: false)
        tree.reload(tree.root)
        await tree.settle()
        let a = try #require(tree.root.children?.first)
        tree.expand(a)
        await tree.settle()
        #expect(a.children?.map(\.name) == ["loop", "link.txt", "x.txt"])
        let loop = try #require(a.children?.first)
        #expect(loop.isDirectory && loop.isSymlink && !loop.canExpand)
        tree.expand(loop)
        await tree.settle()
        #expect(loop.children == nil && !loop.isExpanded)
    }

    @Test func reloadingKeepsNodesAndTheirExpansion() async throws {
        let root = try folder(with: ["a/b/c.txt", "z.txt"])
        let tree = FileTree(root: root, watching: false)
        tree.reload(tree.root)
        await tree.settle()
        let a = try #require(tree.root.children?.first)
        tree.expand(a)
        await tree.settle()
        let b = try #require(a.children?.first)
        tree.expand(b)
        await tree.settle()

        try Data().write(to: root.appending(path: "m.txt"))
        try FileManager.default.removeItem(at: root.appending(path: "z.txt"))
        tree.reload(tree.root)
        await tree.settle()
        #expect(tree.root.children?.map(\.name) == ["a", "m.txt"])
        #expect(tree.root.children?.first === a)  // the same node...
        #expect(a.isExpanded && a.children?.first === b && b.isExpanded)  // ...with everything under it

        // Replacing a folder by a file of the same name is a different node.
        try FileManager.default.removeItem(at: root.appending(path: "a"))
        try Data().write(to: root.appending(path: "a"))
        tree.reload(tree.root)
        await tree.settle()
        let replaced = try #require(tree.root.children?.first)
        #expect(replaced !== a && !replaced.isDirectory)
    }

    @Test func changesOnDiskReachLoadedFolders() async throws {
        let root = try folder(with: ["src/a.swift", "docs/readme.md"])
        let tree = FileTree(root: root)
        tree.reload(tree.root)
        await tree.settle()
        let src = try #require(tree.root.children?.last)
        tree.expand(src)
        await tree.settle()
        let docs = try #require(tree.root.children?.first)
        #expect(docs.children == nil)

        try Data().write(to: root.appending(path: "src/b.swift"))
        try Data().write(to: root.appending(path: "docs/other.md"))
        try Data().write(to: root.appending(path: "top.txt"))
        try await waitUntil("src never saw the new file") { src.children?.map(\.name) == ["a.swift", "b.swift"] }
        try await waitUntil("the root never saw the new file") { tree.root.children?.map(\.name) == ["docs", "src", "top.txt"] }
        #expect(docs.children == nil)  // never opened: not listed just because it changed

        try FileManager.default.moveItem(at: root.appending(path: "src/a.swift"), to: root.appending(path: "src/c.swift"))
        try await waitUntil("the rename never arrived") { src.children?.map(\.name) == ["b.swift", "c.swift"] }
        try FileManager.default.removeItem(at: root.appending(path: "src"))
        try await waitUntil("the removed folder never left") { tree.root.children?.map(\.name) == ["docs", "top.txt"] }
    }

    @Test func releasedTreesStopWatching() async throws {
        let root = try folder()
        weak var tree: FileTree?
        do {
            let made = FileTree(root: root)
            made.reload(made.root)
            await made.settle()
            tree = made
        }
        try await waitUntil("the tree is still alive") { tree == nil }
    }
}
