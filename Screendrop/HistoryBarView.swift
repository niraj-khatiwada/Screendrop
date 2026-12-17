//
//  HistoryBarView.swift
//  Screendrop
//
//  Personal fork: the History Bar's UI. A frosted strip hanging from the top
//  of the screen: category tabs centered at the top, then a horizontal row
//  of captures newest first, each labelled with its relative time. Hovering
//  a card reveals the same action layout the capture shelf card uses
//  (Settings → Capture Cards), performed on the History item.
//

import AppKit
import SwiftUI

enum HistoryBarMetrics {
    static let cardSize = CGSize(width: 224, height: 140)
    static let cardRadius: CGFloat = 14
    static let cardSpacing: CGFloat = 18
    static let horizontalInset: CGFloat = 32
    static let topPadding: CGFloat = 14
    static let tabsHeight: CGFloat = 34
    static let tabsBottomSpacing: CGFloat = 18
    static let labelSpacing: CGFloat = 10
    static let labelHeight: CGFloat = 18
    static let bottomPadding: CGFloat = 18
    /// Height of the strip: tabs, cards, labels and breathing room.
    static var barHeight: CGFloat {
        topPadding + tabsHeight + tabsBottomSpacing + cardSize.height
            + labelSpacing + labelHeight + bottomPadding + 8
    }
    static let thumbnailPixelSize: CGFloat = 520
}

struct HistoryBarView: View {
    @State private var model = HistoryBarModel.shared
    @State private var history = ScreenshotHistoryStore.shared
    @State private var hoveredFilter: HistoryBarFilter?

    var body: some View {
        VStack(spacing: 0) {
            tabBar
                .padding(.top, HistoryBarMetrics.topPadding)
                .padding(.bottom, HistoryBarMetrics.tabsBottomSpacing)
            captures
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(HistoryBarBackground())
        .environment(\.appearsActive, true)
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(HistoryBarFilter.allCases) { filter in
                let selected = model.filter == filter
                Button {
                    withAnimation(.morphQuickIfAllowed) { model.filter = filter }
                } label: {
                    Text(filter.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(selected ? Color.white : Palette.label)
                        .padding(.horizontal, 16)
                        .frame(height: HistoryBarMetrics.tabsHeight)
                        .background {
                            Capsule(style: .continuous)
                                .fill(selected
                                      ? Palette.accent
                                      : (hoveredFilter == filter ? Palette.hoverFill : Color.primary.opacity(0.08)))
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredFilter = hovering ? filter : (hoveredFilter == filter ? nil : hoveredFilter)
                }
                .help("Show \(filter.title.lowercased())")
                .accessibilityLabel(filter.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private var captures: some View {
        let entries = model.entries
        if entries.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 24, weight: .regular))
                Text(emptyMessage)
                    .font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, 18)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: HistoryBarMetrics.cardSpacing) {
                    ForEach(entries) { item in
                        HistoryBarCard(item: item, model: model)
                    }
                }
                .padding(.horizontal, HistoryBarMetrics.horizontalInset)
                .padding(.top, 8)
                .padding(.bottom, 10)
            }
        }
    }

    private var emptyMessage: String {
        switch model.filter {
        case .all: "No captures yet"
        case .screenshots: "No screenshots yet"
        case .recordings: "No recordings yet"
        }
    }
}

/// The frosted strip behind the bar: full width along the top, rounded at
/// its hanging bottom corners, with a light hairline along the edge.
private struct HistoryBarBackground: View {
    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 26,
            bottomTrailingRadius: 26,
            topTrailingRadius: 0,
            style: .continuous
        )
    }

    var body: some View {
        shape
            .fill(.ultraThinMaterial)
            .overlay {
                shape.strokeBorder(.white.opacity(0.22), lineWidth: 1)
            }
            .ignoresSafeArea()
    }
}

struct HistoryBarCard: View {
    let item: ScreenshotHistoryItem
    let model: HistoryBarModel

    @State private var isHovered = false
    @State private var layoutStore = OverlayCardLayoutStore.shared
    @State private var uploader = CloudUploader.shared
    @State private var thumbnail: NSImage?

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: HistoryBarMetrics.cardRadius, style: .continuous)
    }

    private var activity: ShelfActivity? { model.activities[item.id] }
    private var flash: ShelfFlash? { model.flashes[item.id] }
    private var isUploading: Bool { uploader.uploadingItems.contains(item.id) }
    private var uploadedLink: String? { uploader.uploadedURLs[item.id] ?? item.cloudURL }
    private var showsActions: Bool { isHovered }
    private var isFrosted: Bool {
        showsActions || activity != nil || isUploading || flash != nil
    }

    var body: some View {
        VStack(spacing: HistoryBarMetrics.labelSpacing) {
            card
            Text(HistoryBarRelativeTime.string(for: item.createdAt))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovered ? Palette.label : Palette.secondaryLabel)
                .lineLimit(1)
                .frame(height: HistoryBarMetrics.labelHeight)
        }
        .frame(width: HistoryBarMetrics.cardSize.width)
    }

    private var card: some View {
        ZStack {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: HistoryBarMetrics.cardSize.width, height: HistoryBarMetrics.cardSize.height)
            } else {
                Rectangle()
                    .fill(Color.primary.opacity(0.06))
                    .overlay {
                        Image(systemName: item.isVideo ? "film" : "photo")
                            .font(.system(size: 22, weight: .regular))
                            .foregroundStyle(.tertiary)
                    }
            }
        }
        .frame(width: HistoryBarMetrics.cardSize.width, height: HistoryBarMetrics.cardSize.height)
        // Frosted under the controls, so they read on any capture.
        .blur(radius: isFrosted ? 6 : 0, opaque: true)
        .overlay { overlay }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Palette.strongHairline, lineWidth: 1) }
        .overlay {
            if showsActions {
                shape.strokeBorder(Color.accentColor, lineWidth: 2.5)
                    .transition(.opacity)
            }
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.22), radius: 12, y: 5)
        .contentShape(shape)
        .onHover { hovering in
            withAnimation(.morphQuickIfAllowed) { isHovered = hovering }
        }
        .motion(.morphQuick, value: showsActions)
        .motion(.morphQuick, value: flash)
        .motion(.morphQuick, value: activity)
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.openEditor(item) })
        .contextMenu { contextMenu }
        .help(item.isVideo ? "Double-click to edit" : "Double-click to annotate")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(item.isVideo ? "Recording" : "Screenshot")
        .task(id: thumbnailKey) { await loadThumbnail() }
    }

    // MARK: Thumbnail

    private var thumbnailKey: String {
        "\(item.id.uuidString)-\(item.updatedAt.timeIntervalSince1970)-\(item.kind.rawValue)"
    }

    private func loadThumbnail() async {
        if let cached = HistoryBarThumbnailCache.shared.image(forKey: thumbnailKey) {
            thumbnail = cached
            return
        }
        let url = item.url
        await Task.yield()
        let loaded: NSImage?
        if item.isVideo {
            loaded = await VideoPreviewImageLoader.thumbnail(
                at: url, maxPixelSize: HistoryBarMetrics.thumbnailPixelSize)
        } else {
            loaded = ScreenshotImageLoader.downsampledImage(
                at: url, maxPixelSize: HistoryBarMetrics.thumbnailPixelSize)
        }
        guard !Task.isCancelled else { return }
        if let loaded {
            HistoryBarThumbnailCache.shared.store(loaded, forKey: thumbnailKey)
            thumbnail = loaded
        }
    }

    // MARK: Overlay

    @ViewBuilder
    private var overlay: some View {
        if let activity {
            status(activity == .compressing ? "Compressing" : "Preparing") {
                ProgressView().controlSize(.small)
            }
        } else if isUploading {
            uploadProgress
        } else if let flash {
            flashView(flash)
        } else if showsActions {
            actions
                .transition(.opacity)
        } else {
            badges
        }
    }

    private var badges: some View {
        ZStack {
            if item.isVideo {
                Image(systemName: "play.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.black.opacity(0.85))
                    .frame(width: 22, height: 22)
                    .background(.white.opacity(0.92), in: .circle)
                    .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(10)
            }
            if let duration = item.duration, duration > 0 {
                Text(HistoryBarRelativeTime.duration(duration))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.55), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(8)
            }
        }
    }

    private func status<Icon: View>(_ title: String, @ViewBuilder icon: () -> Icon) -> some View {
        ZStack {
            scrim(0.38)
            VStack(spacing: 7) {
                icon()
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.white)
        }
        .transition(.opacity)
    }

    private func flashView(_ flash: ShelfFlash) -> some View {
        switch flash {
        case .linkCopied:
            status("Link Copied") { flashIcon("checkmark") }
        case .uploadFailed:
            status("Upload Failed") { flashIcon("exclamationmark.triangle.fill", tint: Palette.warning) }
        case .compressed(let summary):
            status("JPG Copied\n\(summary)") { flashIcon("checkmark") }
        case .textCopied(let lines):
            status(lines == 1 ? "Copied 1 Line" : "Copied \(lines) Lines") { flashIcon("checkmark") }
        case .noTextFound:
            status("No Text Found") { flashIcon("text.viewfinder") }
        case .copied:
            status("Copied") { flashIcon("checkmark") }
        case .saved:
            status("Saved") { flashIcon("checkmark") }
        case .failed(let message):
            status(message) { flashIcon("exclamationmark.triangle.fill", tint: Palette.warning) }
        }
    }

    private func flashIcon(_ systemImage: String, tint: Color = .white) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(tint)
            .transition(.blurPop)
    }

    private var uploadProgress: some View {
        ZStack {
            scrim(0.38)
            VStack(spacing: 9) {
                Text("Uploading")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                ProgressView(value: uploader.uploadProgress[item.id] ?? 0)
                    .progressViewStyle(.linear)
                    .tint(.white)
                    .frame(width: 96)
            }
            cornerButton("xmark", help: "Cancel upload") {
                uploader.cancelUpload(for: item.id)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(8)
        }
        .transition(.opacity)
    }

    private func scrim(_ opacity: Double) -> some View {
        Rectangle().fill(.black.opacity(opacity))
    }

    // MARK: Actions

    private var actions: some View {
        let layout = layoutStore.layout
        return ZStack {
            scrim(0.16)
            corner(layout.topLeading, .topLeading)
            corner(layout.topTrailing, .topTrailing)
            corner(layout.bottomLeading, .bottomLeading)
            corner(layout.bottomTrailing, .bottomTrailing)

            VStack(spacing: CaptureShelfMetrics.centerButtonSpacing) {
                ForEach(layout.center.filter(isAvailable)) { action in
                    ShelfChipButton(help: centerHelp(for: action), width: CaptureShelfMetrics.centerButtonWidth) {
                        perform(action)
                    } label: {
                        Text(centerTitle(for: action))
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .disabled(isBlocked(action))
                }
            }
        }
    }

    @ViewBuilder
    private func corner(_ action: OverlayCardAction?, _ alignment: Alignment) -> some View {
        if let action, isAvailable(action) {
            cornerButton(cornerSymbol(for: action), help: cornerHelp(for: action)) {
                perform(action)
            }
            .disabled(isBlocked(action))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .padding(CaptureShelfMetrics.controlInset)
        }
    }

    private func cornerButton(_ systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        ShelfChipButton(help: help, width: CaptureShelfMetrics.cornerButtonSize, action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10.5, weight: .bold))
        }
    }

    private var mediaKind: PreviewMediaKind { item.isVideo ? .video : .image }

    private func isAvailable(_ action: OverlayCardAction) -> Bool {
        switch action {
        case .pin, .compress: !item.isVideo
        case .upload: uploader.isConfigured
        default: true
        }
    }

    private func cornerSymbol(for action: OverlayCardAction) -> String {
        action == .upload && uploadedLink != nil ? "link" : action.symbol(for: mediaKind)
    }

    private func cornerHelp(for action: OverlayCardAction) -> String {
        if isBlocked(action) { return Self.deleteBlockedHelp }
        return action == .upload && uploadedLink != nil ? "Copy share link" : action.help(for: mediaKind)
    }

    private func centerHelp(for action: OverlayCardAction) -> String {
        isBlocked(action) ? Self.deleteBlockedHelp : action.help(for: mediaKind)
    }

    /// Delete waits while the capture is open in an editor.
    private func isBlocked(_ action: OverlayCardAction) -> Bool {
        action == .delete && model.isOpenInEditor(item)
    }

    private static let deleteBlockedHelp = "Close its editor to delete it"

    private func centerTitle(for action: OverlayCardAction) -> String {
        action == .upload && uploadedLink != nil ? "Copy Link" : action.label(for: mediaKind)
    }

    private func perform(_ action: OverlayCardAction) {
        model.perform(action, on: item)
    }

    // MARK: Context menu

    @ViewBuilder
    private var contextMenu: some View {
        Button(item.isVideo ? "Edit Recording" : "Annotate") { model.openEditor(item) }
        Button("Quick Look") { model.perform(.view, on: item) }

        Divider()

        Button("Copy") { model.perform(.copy, on: item) }
        if !item.isVideo {
            Button("Copy Text from Image") { model.copyText(from: item) }
            Button("Copy as Compressed JPG") { model.perform(.compress, on: item) }
        }
        Button("Save") { model.perform(.save, on: item) }
        Button("Save As…") { model.saveAs(item) }
        if !item.isVideo {
            Button("Pin to Screen") { model.perform(.pin, on: item) }
        }
        if uploader.isConfigured {
            if uploadedLink != nil {
                Button("Copy Share Link") { model.perform(.upload, on: item) }
            } else {
                Button("Upload and Copy Link") { model.perform(.upload, on: item) }
            }
        }

        Divider()

        Button("Remove from History Bar") { model.perform(.close, on: item) }
        Button(item.isVideo ? "Delete Recording" : "Delete Screenshot", role: .destructive) {
            model.perform(.delete, on: item)
        }
        .disabled(model.isOpenInEditor(item))
    }
}

enum HistoryBarRelativeTime {
    static func string(for date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 5 { return "Just now" }
        if seconds < 60 { return "\(seconds) seconds ago" }
        if seconds < 3600 {
            let minutes = seconds / 60
            return minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago"
        }
        if seconds < 86400 {
            let hours = seconds / 3600
            return hours == 1 ? "1 hour ago" : "\(hours) hours ago"
        }
        let days = seconds / 86400
        if days == 1 { return "Yesterday" }
        if days < 7 { return "\(days) days ago" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func duration(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
