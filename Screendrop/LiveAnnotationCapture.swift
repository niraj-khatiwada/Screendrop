//
//  LiveAnnotationCapture.swift
//  Screendrop
//
//  Bookkeeping for "annotate before saving" area captures. The capture
//  stays a temp file while the annotation editor works on it; finishing
//  imports the result (or the plain capture, when nothing was drawn or
//  the annotations were discarded) into the Library and runs the usual
//  after-capture actions on it. A mid-edit ⌘S checkpoint imports early
//  (see `markImported`) so later saves edit the Library file directly
//  instead of importing a duplicate.
//

import Foundation

@MainActor
final class LiveAnnotationCaptureRegistry {
    static let shared = LiveAnnotationCaptureRegistry()

    private struct Pending {
        let tempURL: URL
        let source: CaptureSource?
        /// Set by a checkpoint save: the Library file the temp capture
        /// was imported as, so finishing never imports a second copy.
        var importedURL: URL?
    }

    private var pending: [URL: Pending] = [:]

    private init() {}

    private func key(_ url: URL) -> URL { url.standardizedFileURL }

    func begin(tempURL: URL, source: CaptureSource?) {
        pending[key(tempURL)] = Pending(tempURL: tempURL, source: source, importedURL: nil)
    }

    func isPending(_ url: URL?) -> Bool { tempURL(forSource: url) != nil }

    /// The temp URL of the live session behind a source URL, which is
    /// the temp file until a checkpoint save repoints the editor at
    /// its imported Library file.
    func tempURL(forSource url: URL?) -> URL? {
        guard let url else { return nil }
        let standardized = key(url)
        if pending[standardized] != nil { return standardized }
        return pending.values.first { $0.importedURL == url }?.tempURL
    }

    func markImported(tempURL: URL, importedURL: URL) {
        pending[key(tempURL)]?.importedURL = importedURL
    }

    /// Resolves the finished capture, runs the finish actions on it,
    /// and removes the temp file. `annotatedResultURL` is the editor's
    /// commit result (a Library URL), or nil when there is nothing
    /// annotated to keep. Idempotent once the session is cleared.
    @discardableResult
    func finish(tempURL: URL, annotatedResultURL: URL?) -> URL? {
        guard let session = pending.removeValue(forKey: key(tempURL)) else {
            return annotatedResultURL
        }
        let finalURL = annotatedResultURL
            ?? session.importedURL
            ?? ScreenshotHistoryStore.shared.importScreenshot(from: session.tempURL, source: session.source)
        CaptureShelf.shared.runLiveFinishActions(url: finalURL)
        if session.tempURL.standardizedFileURL != finalURL.standardizedFileURL {
            try? FileManager.default.removeItem(at: session.tempURL)
        }
        return finalURL
    }
}
