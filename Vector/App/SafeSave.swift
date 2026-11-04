//
//  SafeSave.swift
//  Vector
//
//  Created by Ali Shavandi on 2026-11-02.
//
//  Writing a file so a crash or full disk mid-save can't leave it truncated: write a complete copy to a temporary
//  folder on the same volume, then swap it into place. This is how NSDocument safe-saves. The swap can fail where
//  the file is writable but its folder isn't (a read-only folder) or on filesystems that don't support replacing a
//  file this way; then we write in place instead and log it.
//

import Foundation
import OSLog

enum SafeSave {
    enum Method: Equatable {
        /// Swapped in whole: the file was always either the old or the new contents.
        case atomic
        /// Overwritten in place, because the swap failed (or the file didn't exist yet).
        case inPlace
    }

    /// Writes `data` to `url`. `replace` swaps the finished temporary file into place; tests inject failures here.
    @discardableResult
    static func write(_ data: Data, to url: URL,
                      replace: (_ original: URL, _ replacement: URL) throws -> Void = defaultReplace) throws -> Method {
        // Replace the file a symlink points to, not the symlink itself.
        let target = url.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: target.path) else {
            // A new file has no old contents to protect.
            try data.write(to: target)
            return .inPlace
        }

        do {
            let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                     appropriateFor: target, create: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let replacement = folder.appending(path: target.lastPathComponent)
            try data.write(to: replacement)
            try coordinatedWrite(at: target) { try replace(target, replacement) }
            Logger.save.info("Saved \(target.lastPathComponent, privacy: .public) atomically")
            return .atomic
        } catch {
            // Nothing above touched the original, so falling back is safe.
            Logger.save.notice("""
                Atomic save of \(target.lastPathComponent, privacy: .public) failed, writing in place: \
                \(error.localizedDescription, privacy: .public)
                """)
        }
        try coordinatedWrite(at: target) { try data.write(to: target) }
        return .inPlace
    }

    static func defaultReplace(_ original: URL, _ replacement: URL) throws {
        // Keeps the original's permissions, extended attributes, and creation date.
        _ = try FileManager.default.replaceItemAt(original, withItemAt: replacement)
    }

    /// Runs `body` as a coordinated write, so other processes watching the file (iCloud, editors with it open) see
    /// one change rather than a partial one.
    private static func coordinatedWrite(at url: URL, _ body: () throws -> Void) throws {
        var coordinationError: NSError?
        var bodyError: (any Error)?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing,
                                                         error: &coordinationError) { _ in
            do { try body() } catch { bodyError = error }
        }
        if let error = coordinationError ?? bodyError { throw error }
    }
}

nonisolated extension Logger {
    static let save = Logger(subsystem: "com.alishavandi.Vector", category: "Save")
}
