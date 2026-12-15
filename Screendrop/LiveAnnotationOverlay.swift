//
//  LiveAnnotationOverlay.swift
//  Screendrop
//
//  The annotate-before-saving overlay: after an area is drawn, the
//  capture stays exactly where it was taken and annotations are drawn
//  on it in place, in a borderless panel over the selection. Return
//  (or Done) finishes through the normal capture path — the annotated
//  screenshot is imported and the usual shelf card appears, from
//  where the full editor is one click away. Escape discards the
//  annotations and saves the plain capture. Only the tool dock, color,
//  and stroke width are offered here; styling depth lives in the
//  full editor.
//

import AppKit
import OSLog
import SwiftUI

@MainActor
final class LiveAnnotationOverlayPresenter {
    static let shared = LiveAnnotationOverlayPresenter()
    private static let logger = Logger(subsystem: "com.fayazahmed.Screendrop", category: "LiveOverlay")

    private final class Session {
        let id = UUID()
        let tempURL: URL
        let source: CaptureSource?
        let model = AnnotationEditorModel()
        var isFinishing = false

        init(tempURL: URL, source: CaptureSource?) {
            self.tempURL = tempURL
            self.source = source
        }
    }

    private var session: Session?
    private var panel: LiveAnnotationPanel?
    private var hostingView: NSHostingView<LiveAnnotationOverlayView>?

    private init() {}

    /// Presents the overlay over `quartzRect` (global Quartz points, as
    /// `CaptureSourceProbe.drawnArea` reports). Falls back to a plain
    /// finished capture whenever the overlay cannot be shown, so the
    /// screenshot is never lost.
    func present(tempURL: URL, source: CaptureSource?, quartzRect: CGRect) {
        Self.logger.info("present temp=\(tempURL.lastPathComponent, privacy: .public) rect=\(quartzRect.debugDescription, privacy: .public)")
        if let active = session {
            if active.isFinishing {
                finishPlainNow(tempURL: tempURL, source: source)
                return
            }
            finishPlainSync(active)
        }
        guard quartzRect.width >= 8, quartzRect.height >= 8,
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(appKitRect(fromQuartz: quartzRect)) })
                ?? NSScreen.main,
              ScreenshotImageLoader.imageSize(at: tempURL).map({ $0.width > 0 && $0.height > 0 }) == true
        else {
            finishPlainNow(tempURL: tempURL, source: source)
            return
        }

        let selection = appKitRect(fromQuartz: quartzRect)
        let session = Session(tempURL: tempURL, source: source)
        self.session = session

        let toolbar = LiveAnnotationToolbar(model: session.model) { [weak self] apply in
            self?.finish(token: session.id, applyAnnotations: apply)
        }
        let toolbarSize = measuredSize(of: toolbar)
        let toolbarHeight = toolbarSize.height
        let below = selection.minY - 8 - toolbarHeight >= screen.visibleFrame.minY
        var toolbarRect = CGRect(
            x: selection.midX - toolbarSize.width / 2,
            y: below ? selection.minY - 8 - toolbarHeight : selection.maxY + 8,
            width: toolbarSize.width,
            height: toolbarHeight
        )
        // The toolbar can be wider than the selection; keep it fully
        // on screen (the panel itself spans the screen, below).
        let maxToolbarX = max(screen.frame.minX + 8, screen.frame.maxX - toolbarSize.width - 8)
        toolbarRect.origin.x = min(max(toolbarRect.minX, screen.frame.minX + 8), maxToolbarX)
        let panelRect = screen.frame

        let view = LiveAnnotationOverlayView(
            model: session.model,
            tempURL: tempURL,
            selectionSize: selection.size,
            canvasOffset: CGPoint(x: selection.minX - panelRect.minX, y: panelRect.maxY - selection.maxY),
            toolbarOffset: CGPoint(x: toolbarRect.minX - panelRect.minX, y: panelRect.maxY - toolbarRect.maxY),
            panelSize: panelRect.size,
            onFinish: { [weak self] apply in
                self?.finish(token: session.id, applyAnnotations: apply)
            }
        )
        let hostingView = NSHostingView(rootView: view)
        hostingView.sizingOptions = []

        let panel = LiveAnnotationPanel(
            contentRect: NSRect(origin: panelRect.origin, size: panelRect.size),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.setHostedContent(hostingView)

        self.panel = panel
        self.hostingView = hostingView
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    /// Finishes the session: applying annotations commits them (which
    /// imports the capture), discarding imports the plain temp capture.
    /// Either way the result goes through the normal shelf finish.
    private func finish(token: UUID, applyAnnotations: Bool) {
        guard let session, session.id == token, !session.isFinishing else { return }
        session.isFinishing = true
        let model = session.model
        let tempURL = session.tempURL
        let source = session.source
        Self.logger.info("finish apply=\(applyAnnotations) shapes=\(session.model.shapes.count) hasUnsaved=\(session.model.hasUnsavedChanges)")
        Task { @MainActor in
            var finalURL: URL?
            if applyAnnotations {
                // A failed render keeps the plain capture rather than
                // losing it.
                do {
                    finalURL = try await model.commitEdits()
                } catch {
                    Self.logger.error("commitEdits failed: \(error.localizedDescription, privacy: .public)")
                }
                Self.logger.info("commitEdits -> \(finalURL?.lastPathComponent ?? "nil", privacy: .public)")
            }
            let resolved = finalURL
                ?? ScreenshotHistoryStore.shared.importScreenshot(from: tempURL, source: source)
            finishToShelf(url: resolved)
            if tempURL.standardizedFileURL != resolved.standardizedFileURL {
                try? FileManager.default.removeItem(at: tempURL)
            }
            model.releaseEditorResources()
            self.closePanel()
        }
    }

    /// Synchronous plain finish, used when a new capture supersedes the
    /// overlay currently on screen.
    private func finishPlainSync(_ session: Session) {
        guard self.session === session, !session.isFinishing else { return }
        session.isFinishing = true
        let finalURL = ScreenshotHistoryStore.shared.importScreenshot(
            from: session.tempURL, source: session.source)
        finishToShelf(url: finalURL)
        try? FileManager.default.removeItem(at: session.tempURL)
        session.model.releaseEditorResources()
        closePanel()
    }

    private func finishPlainNow(tempURL: URL, source: CaptureSource?) {
        let finalURL = ScreenshotHistoryStore.shared.importScreenshot(from: tempURL, source: source)
        finishToShelf(url: finalURL)
        try? FileManager.default.removeItem(at: tempURL)
    }

    /// Hands the finished capture to the shelf exactly like a normal
    /// capture: the card is added (running copy/save/upload/pin per
    /// preferences, never a second editor open) and its panel is
    /// shown when the preview overlay preference is on.
    private func finishToShelf(url: URL) {
        CaptureCoordinator.playCaptureSound()
        CaptureShelf.shared.add(url: url, suppressAnnotate: true)
        if AfterCaptureActions.isEnabled(.showOverlay, for: .screenshot) {
            CaptureShelfPresenter.shared.show(displayID: nil)
        }
    }

    private func closePanel() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        hostingView = nil
        session = nil
    }

    private func appKitRect(fromQuartz quartzRect: CGRect) -> CGRect {
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        return CGRect(
            x: quartzRect.minX,
            y: primaryHeight - quartzRect.maxY,
            width: quartzRect.width,
            height: quartzRect.height
        )
    }

    private func measuredSize(of view: some View) -> CGSize {
        let probe = NSHostingView(rootView: view)
        probe.sizingOptions = []
        probe.setFrameSize(NSSize(width: 4000, height: 200))
        probe.layoutSubtreeIfNeeded()
        let size = probe.fittingSize
        return CGSize(
            width: size.width.isFinite && size.width > 0 ? size.width : 640,
            height: size.height.isFinite && size.height > 0 ? size.height : 52
        )
    }
}

private final class LiveAnnotationPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct LiveAnnotationOverlayView: View {
    @Bindable var model: AnnotationEditorModel
    let tempURL: URL
    let selectionSize: CGSize
    let canvasOffset: CGPoint
    let toolbarOffset: CGPoint
    let panelSize: CGSize
    let onFinish: (Bool) -> Void

    @Namespace private var glass
    @State private var didLoad = false
    @Environment(\.dismiss) private var dismissWindow

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Dim everything outside the selection so its edge reads
            // clearly against any content behind the overlay.
            Path { path in
                path.addRect(CGRect(origin: .zero, size: panelSize))
                path.addRect(CGRect(
                    x: canvasOffset.x, y: canvasOffset.y,
                    width: selectionSize.width, height: selectionSize.height))
            }
            .fill(Color.black.opacity(0.38), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            if let image = model.previewImage {
                AnnotationCanvas(
                    model: model,
                    image: image,
                    onEditorInteraction: {},
                    fitsExactFrame: true
                )
                .frame(width: selectionSize.width, height: selectionSize.height)
                // Borders attach before the offset so they ride along
                // with the canvas; an overlay after .offset aligns to
                // the unshifted layout frame instead.
                .overlay {
                    Rectangle()
                        .strokeBorder(.white.opacity(0.9), lineWidth: 1)
                        .padding(-1.5)
                }
                .overlay {
                    Rectangle()
                        .strokeBorder(.black.opacity(0.5), lineWidth: 1.5)
                }
                .offset(x: canvasOffset.x, y: canvasOffset.y)
            }

            LiveAnnotationToolbar(model: model, onFinish: onFinish)
                .offset(x: toolbarOffset.x, y: toolbarOffset.y)
        }
        .frame(width: panelSize.width, height: panelSize.height, alignment: .topLeading)
        .background(AnnotationKeyCommandHandler(
            isEnabled: { !model.isCommitting },
            onDelete: model.deleteSelectedAnnotation,
            onSave: { onFinish(true) },
            onFinishLiveCapture: {
                guard !model.isCropping, model.editingTextID == nil else { return false }
                onFinish(true)
                return true
            },
            onEscape: { onFinish(false) },
            onUndo: model.undo,
            onRedo: model.redo,
            onSelectAll: model.selectAllAnnotations,
            onSelectTool: model.selectTool,
            onZoomIn: {},
            onZoomOut: {},
            onFitCanvas: {},
            onActualSize: {},
            onToggleCrop: {},
            onApplyCrop: {},
            onCancelCrop: {},
            onNudgeCrop: { _ in },
            isCropping: { model.isCropping }
        ))
        .task {
            guard !didLoad else { return }
            didLoad = true
            model.load(url: tempURL, dismiss: dismissWindow)
            // The overlay annotates the plain capture: no preset
            // background or padding behind it. Re-baseline so the
            // reset itself isn't mistaken for an edit.
            model.backgroundSettings = AnnotationBackgroundSettings()
            model.appliedBackgroundPresetID = nil
            model.markSaved()
        }
        .onDisappear {
            // Closed without finishing (the finish paths clear the
            // session first, so this only fires for a stray close):
            // apply nothing, keep the plain capture.
            onFinish(false)
        }
    }
}

/// The overlay's floating toolbar: the editor's tool dock (without
/// crop), color and stroke width, undo/redo, and Cancel/Done.
private struct LiveAnnotationToolbar: View {
    @Bindable var model: AnnotationEditorModel
    let onFinish: (Bool) -> Void

    @Namespace private var glass

    var body: some View {
        HStack(spacing: 10) {
            AnnotationToolDock(
                model: model,
                onEditorAction: {},
                canCrop: false,
                showsCrop: false,
                onCrop: {},
                glass: glass
            )

            HStack(spacing: 10) {
                AnnotationSwatchStrip(selectedSwatch: model.selectedSwatch, onSelect: model.setSwatch)
                    .frame(width: 168)

                strokeWidths

                separator

                toolButton(systemImage: "arrow.uturn.backward", help: "Undo") { model.undo() }
                toolButton(systemImage: "arrow.uturn.forward", help: "Redo") { model.redo() }

                separator

                Button {
                    onFinish(false)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Cancel annotations (Esc)")
                .accessibilityLabel("Cancel annotations")

                Button {
                    onFinish(true)
                } label: {
                    Label("Done", systemImage: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.glassProminent)
                .tint(Palette.accent)
                .help("Save annotated screenshot (Return)")
                .accessibilityLabel("Save annotated screenshot")
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .glassEffect(.regular, in: .capsule)
        }
    }

    private var strokeWidths: some View {
        HStack(spacing: 6) {
            ForEach([2, 4, 8], id: \.self) { width in
                Button {
                    model.setStrokeWidth(CGFloat(width))
                } label: {
                    Circle()
                        .fill(model.strokeWidth == CGFloat(width) ? Palette.accent : Palette.label)
                        .frame(width: CGFloat(width) + 3, height: CGFloat(width) + 3)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("\(width) px")
                .accessibilityLabel("\(width) pixels")
                .accessibilityAddTraits(model.strokeWidth == CGFloat(width) ? .isSelected : [])
            }
        }
    }

    private func toolButton(systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.label)
                .frame(width: 30, height: 30)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private var separator: some View {
        Rectangle()
            .fill(Palette.hairline)
            .frame(width: 1, height: 18)
            .accessibilityHidden(true)
    }
}
