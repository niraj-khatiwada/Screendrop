//
//  HistoryBarModel.swift
//  Screendrop
//
//  Personal fork: the History Bar. A horizontal strip of recent captures
//  (screenshots and recordings, newest first) with category tabs and the
//  capture shelf's own hover actions, performed on History items.
//

import AppKit
import Observation
import OSLog
import SwiftUI

nonisolated enum HistoryBarFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case screenshots
    case recordings

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "All"
        case .screenshots: "Screenshots"
        case .recordings: "Recordings"
        }
    }
}

@MainActor
@Observable
final class HistoryBarModel {
    static let shared = HistoryBarModel()
    private static let logger = Logger(subsystem: "com.fayazahmed.Screendrop", category: "HistoryBar")

    var filter: HistoryBarFilter = .all
    /// Cards dismissed from this presentation of the bar. Cleared on the
    /// next presentation; files are untouched.
    private(set) var dismissedIDs: Set<UUID> = []
    private(set) var flashes: [UUID: ShelfFlash] = [:]
    private(set) var activities: [UUID: ShelfActivity] = [:]

    @ObservationIgnored private var flashTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var activityTasks: [UUID: Task<Void, Never>] = [:]

    private init() {}

    /// The visible captures for the selected tab, newest first.
    var entries: [ScreenshotHistoryItem] {
        ScreenshotHistoryStore.shared.items
            .filter { !dismissedIDs.contains($0.id) }
            .filter { item in
                switch filter {
                case .all: true
                case .screenshots: !item.isVideo
                case .recordings: item.isVideo
                }
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// A fresh presentation: earlier dismissals are forgotten and the
    /// filter returns to All.
    func prepareForPresentation() {
        dismissedIDs.removeAll()
        filter = .all
    }

    // MARK: - Actions

    func perform(_ action: OverlayCardAction, on item: ScreenshotHistoryItem) {
        switch action {
        case .copy: copy(item)
        case .compress: compress(item)
        case .save: save(item, choosingLocation: false)
        case .pin: pin(item)
        case .annotate: openEditor(item)
        case .view: view(item)
        case .upload: upload(item)
        case .delete: delete(item)
        case .close: dismiss(item)
        }
    }

    func copyText(from item: ScreenshotHistoryItem) {
        guard !item.isVideo else { return }
        let id = item.id
        Task {
            let text = await ImageTextRecognizer.recognizeText(at: item.url)
            let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
            guard !lines.isEmpty else {
                flash(.noTextFound, on: id)
                return
            }
            copyString(text)
            flash(.textCopied(lines: lines.count), on: id)
        }
    }

    func openEditor(_ item: ScreenshotHistoryItem) {
        QuickLookPreviewPresenter.dismiss()
        HistoryBarPresenter.shared.hide()
        switch item.kind {
        case .image: CaptureShelfPresenter.shared.onAnnotate?(item.url)
        case .video: CaptureShelfPresenter.shared.onEditVideo?(item.url)
        }
    }

    func saveAs(_ item: ScreenshotHistoryItem) {
        save(item, choosingLocation: true)
    }

    func isOpenInEditor(_ item: ScreenshotHistoryItem) -> Bool {
        CaptureLibraryOpenEditors.isEditing(item.editorURL)
    }

    // MARK: - Action implementations

    private func copy(_ item: ScreenshotHistoryItem) {
        let id = item.id
        switch item.kind {
        case .image:
            do {
                try ScreenshotFileActions.copyImageToClipboard(from: item.url)
                flash(.copied, on: id)
            } catch {
                flash(.failed("Couldn’t Copy"), on: id)
            }
        case .video:
            Task {
                do {
                    // Resolve (and render when stale) through the same path
                    // the shelf uses; the card shows "Preparing" meanwhile.
                    let deliverable = try await prepareDeliverable(item)
                    try VideoFileActions.copyToClipboard(from: deliverable)
                    flash(.copied, on: id)
                } catch {
                    Self.logger.error("Video copy failed: \(error.localizedDescription, privacy: .public)")
                    // If flattening the deliverable failed, the session's
                    // raw screen master is still a copyable movie.
                    if let session = RecordingDeliverable.session(for: item.url),
                       FileManager.default.fileExists(atPath: session.screenURL.path),
                       (try? VideoFileActions.copyToClipboard(from: session.screenURL)) != nil {
                        flash(.copied, on: id)
                    } else {
                        flash(.failed("Couldn’t Copy"), on: id)
                    }
                }
            }
        }
    }

    private func compress(_ item: ScreenshotHistoryItem) {
        guard item.kind == .image, activities[item.id] == nil else { return }
        let id = item.id
        let sourceURL = item.url
        let quality = ScreenshotCompressionService.defaultJPEGQuality
        activities[id] = .compressing
        activityTasks[id] = Task {
            defer {
                activityTasks[id] = nil
                activities[id] = nil
            }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try ScreenshotCompressionService.compressToTemporaryJPEG(sourceURL: sourceURL, quality: quality)
                }.value
                try Task.checkCancellation()
                try ScreenshotFileActions.copyImageToClipboard(from: result.outputURL)
                flash(.compressed(summary: result.displaySummary), on: id)
            } catch is CancellationError {
                return
            } catch {
                flash(.failed("Couldn’t Compress"), on: id)
            }
        }
    }

    private func save(_ item: ScreenshotHistoryItem, choosingLocation: Bool) {
        let id = item.id
        if !choosingLocation && ScreendropPreferences.saveButtonUsesConfiguredFolder {
            Task {
                do {
                    if item.isVideo {
                        let deliverable = try await prepareDeliverable(item)
                        _ = try await VideoFileActions.saveToDefaultLocation(from: deliverable)
                    } else {
                        _ = try ScreenshotFileActions.saveToDefaultLocation(from: item.url)
                    }
                    flash(.saved, on: id)
                } catch {
                    flash(.failed("Couldn’t Save"), on: id)
                }
            }
            return
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = item.isVideo
            ? VideoExportContainer.allCases.map(\.contentType)
            : [ScreenshotFileActions.exportContentType]
        panel.nameFieldStringValue = item.isVideo
            ? VideoFileActions.exportFileName(for: item.url)
            : ScreenshotFileActions.exportFileName(for: item.url)
        panel.canCreateDirectories = true
        panel.title = item.isVideo ? "Save Recording" : "Save Screenshot"
        panel.begin { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            Task { @MainActor in
                guard let self else { return }
                do {
                    if item.isVideo {
                        let deliverable = try await self.prepareDeliverable(item)
                        try await VideoFileActions.save(from: deliverable, to: destination)
                    } else {
                        try ScreenshotFileActions.save(from: item.url, to: destination)
                    }
                    self.flash(.saved, on: id)
                } catch {
                    FailureAlert.present(message: "The capture could not be saved", error: error)
                }
            }
        }
    }

    private func pin(_ item: ScreenshotHistoryItem) {
        guard item.kind == .image else { return }
        HistoryBarPresenter.shared.hide()
        PinnedScreenshotPresenter.shared.pin(url: item.url)
    }

    private func view(_ item: ScreenshotHistoryItem) {
        QuickLookPreviewPresenter.dismiss()
        let id = item.id
        switch item.kind {
        case .image:
            HistoryBarPresenter.shared.hide()
            QuickLookPreviewPresenter.show(url: item.url)
        case .video:
            Task {
                do {
                    let deliverable = try await prepareDeliverable(item)
                    HistoryBarPresenter.shared.hide()
                    QuickLookPreviewPresenter.show(url: deliverable)
                } catch {
                    Self.logger.error("Video preview failed: \(error.localizedDescription, privacy: .public)")
                    flash(.failed("Couldn’t Preview"), on: id)
                }
            }
        }
    }

    private func upload(_ item: ScreenshotHistoryItem) {
        let id = item.id
        if let link = CloudUploader.shared.uploadedURLs[id] ?? item.cloudURL {
            copyString(link)
            flash(.linkCopied, on: id)
            return
        }
        guard CloudUploader.shared.isConfigured else { return }
        Task {
            do {
                let result = try await CloudUploader.shared.upload(
                    itemID: id,
                    fileURL: item.url,
                    socialEnabled: CloudUploadPreferences.lastSocialEnabled
                )
                copyString(result.url)
                ScreenshotHistoryStore.shared.setLibraryCloudURL(id: id, cloudURL: result.url)
                flash(.linkCopied, on: id)
            } catch is CancellationError {
                return
            } catch {
                CloudUploader.shared.clearFailed(for: id)
                flash(.uploadFailed, on: id)
            }
        }
    }

    private func delete(_ item: ScreenshotHistoryItem) {
        guard !isOpenInEditor(item) else { return }
        let id = item.id
        let session = item.recordingSession
        // Move the capture's owned files to the macOS Trash so a delete is
        // recoverable. A recording's package goes as one folder; a
        // screenshot takes its preserved base and sidecar with it.
        let urls: [URL]
        if let session {
            urls = [session.directoryURL]
        } else {
            urls = [
                item.url,
                ScreenshotHistoryStore.baseImageURL(for: item.url),
                ScreenshotHistoryStore.editDocumentURL(for: item.url),
            ]
        }
        var moved: [(original: URL, trashed: URL)] = []
        do {
            for url in urls where FileManager.default.fileExists(atPath: url.path) {
                var destination: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
                if let destination { moved.append((url, destination as URL)) }
            }
        } catch {
            // Put back whatever already moved, so the capture stays whole.
            for entry in moved.reversed() {
                try? FileManager.default.moveItem(at: entry.trashed, to: entry.original)
            }
            Self.logger.error("Move to Trash failed: \(error.localizedDescription, privacy: .public)")
            flash(.failed("Couldn’t Move to Trash"), on: id)
            return
        }

        QuickLookPreviewPresenter.dismiss()
        if let session {
            CaptureShelf.shared.dismissRecordingSession(session.directoryURL)
        } else {
            let url = item.url.standardizedFileURL
            for card in CaptureShelf.shared.items where card.url.standardizedFileURL == url {
                CaptureShelf.shared.dismiss(id: card.id)
            }
        }
        ScreenshotHistoryStore.shared.removeTrashedItems(ids: [id])
        if item.recordingSessionPath != nil {
            RecordingProjectStore.shared.reload()
        }
        flashTasks[id]?.cancel()
        flashTasks[id] = nil
        flashes[id] = nil
        activities[id] = nil
    }

    private func dismiss(_ item: ScreenshotHistoryItem) {
        let id = item.id
        flashTasks[id]?.cancel()
        flashTasks[id] = nil
        flashes[id] = nil
        withAnimation(.morphQuickIfAllowed) {
            _ = dismissedIDs.insert(id)
        }
    }

    // MARK: - Helpers

    /// Flattens a recording first when its deliverable is stale, showing
    /// the card's "Preparing" state while it renders.
    private func prepareDeliverable(_ item: ScreenshotHistoryItem) async throws -> URL {
        guard RecordingDeliverable.needsRender(for: item.url) else {
            return try await RecordingDeliverable.resolve(for: item.url)
        }
        activities[item.id] = .preparing
        defer { activities[item.id] = nil }
        return try await RecordingDeliverable.resolve(for: item.url)
    }

    private func flash(_ value: ShelfFlash, on id: UUID) {
        withAnimation(.morphQuickIfAllowed) { flashes[id] = value }
        flashTasks[id]?.cancel()
        flashTasks[id] = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            withAnimation(.morphQuickIfAllowed) { flashes[id] = nil }
            flashTasks[id] = nil
        }
    }

    private func copyString(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

/// Bounded in-memory thumbnail cache for the History Bar. Keys include
/// `updatedAt` so an annotated screenshot loads its new pixels.
@MainActor
final class HistoryBarThumbnailCache {
    static let shared = HistoryBarThumbnailCache()

    private var images: [String: NSImage] = [:]
    private var order: [String] = []
    private let limit = 160

    private init() {}

    func image(forKey key: String) -> NSImage? { images[key] }

    func store(_ image: NSImage, forKey key: String) {
        if images[key] == nil { order.append(key) }
        images[key] = image
        while order.count > limit {
            let oldest = order.removeFirst()
            images.removeValue(forKey: oldest)
        }
    }
}
