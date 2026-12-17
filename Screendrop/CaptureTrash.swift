//
//  CaptureTrash.swift
//  Screendrop
//
//  Personal fork: one move-to-Trash helper for every capture delete surface
//  (Library, capture shelf popup, History Bar, Studio project delete), so a
//  delete is always recoverable from the macOS Trash.
//

import Foundation

nonisolated enum CaptureTrash {
    /// Moves the existing files in `urls` to the user's Trash. If any move
    /// fails, the files already moved are put back and the error is thrown,
    /// so a capture is never left half-deleted.
    static func move(_ urls: [URL]) throws {
        var moved: [(original: URL, trashed: URL)] = []
        do {
            for url in urls where FileManager.default.fileExists(atPath: url.path) {
                var destination: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
                if let destination { moved.append((url, destination as URL)) }
            }
        } catch {
            for entry in moved.reversed() {
                try? FileManager.default.moveItem(at: entry.trashed, to: entry.original)
            }
            throw error
        }
    }
}
