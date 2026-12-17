//
//  HistoryBarPresenter.swift
//  Screendrop
//
//  Personal fork: the History Bar's floating panel. A borderless,
//  non-activating strip across the top of the active screen (below the menu
//  bar). Escape, clicking outside it, or triggering it again closes it.
//

import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class HistoryBarPresenter {
    static let shared = HistoryBarPresenter()

    private var panel: NSPanel?
    private var hostingView: NSView?
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    private var isHiding = false
    /// Invalidates a hide's completion when the bar is shown again mid-exit.
    private var animationGeneration = 0

    private init() {}

    var isShown: Bool { panel?.isVisible == true && !isHiding }

    func toggle() {
        if isShown { hide() } else { show() }
    }

    func show() {
        ScreenshotHistoryStore.shared.reload()
        HistoryBarModel.shared.prepareForPresentation()

        guard let screen = ActiveDisplayResolver.activeScreen(preferPointer: true) else { return }
        let height = HistoryBarMetrics.barHeight
        let target = CGRect(
            x: screen.frame.minX,
            y: screen.visibleFrame.maxY - height,
            width: screen.frame.width,
            height: height
        )
        // Entry starts just above the screen's top edge and slides down.
        let offscreen = CGRect(
            x: target.minX,
            y: screen.frame.maxY + 12,
            width: target.width,
            height: target.height
        )

        animationGeneration += 1
        isHiding = false
        installMonitors()

        let panel: NSPanel
        if let existing = self.panel {
            panel = existing
            panel.orderFrontRegardless()
            if !panel.isVisible || panel.alphaValue < 0.01 {
                panel.setFrame(offscreen, display: false)
                panel.alphaValue = 0
            }
        } else {
            panel = makePanel(frame: offscreen)
            self.panel = panel
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.34
            // Decelerating curve: quick departure from the top edge,
            // long soft landing.
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        guard let panel, panel.isVisible, !isHiding else {
            if panel == nil { removeMonitors() }
            return
        }
        isHiding = true
        removeMonitors()
        animationGeneration += 1
        let generation = animationGeneration
        let screen = panel.screen ?? ActiveDisplayResolver.activeScreen(preferPointer: true)
        var offscreen = panel.frame
        offscreen.origin.y = (screen?.frame.maxY ?? panel.frame.maxY) + 12

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.24
            // Accelerating curve: the bar is pulled smoothly back up
            // through the top edge.
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0.0, 0.9, 0.4)
            panel.animator().setFrame(offscreen, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak panel] in
            Task { @MainActor in
                guard let self, let panel, self.animationGeneration == generation, self.isHiding else { return }
                panel.orderOut(nil)
                panel.contentView = nil
                self.panel = nil
                self.hostingView = nil
                self.isHiding = false
            }
        })
    }

    private func makePanel(frame: CGRect) -> NSPanel {
        let panel = HistoryBarPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.level = .screenSaver
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        PreviewWindowCaptureExclusion.shared.register(window: panel)

        let hosting = HistoryBarHostingView(rootView: HistoryBarView())
        panel.setHostedContent(hosting)
        self.hostingView = hosting
        return panel
    }

    // MARK: - Input

    private func installMonitors() {
        removeMonitors()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.hide()
                return nil
            }
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            Task { @MainActor in self?.hide() }
        }
        let mouseEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseEvents) { [weak self] event in
            self?.hideIfClickOutside()
            return event
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseEvents) { [weak self] _ in
            Task { @MainActor in self?.hideIfClickOutside() }
        }
    }

    private func removeMonitors() {
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        localKeyMonitor = nil
        globalKeyMonitor = nil
        localMouseMonitor = nil
        globalMouseMonitor = nil
    }

    private func hideIfClickOutside() {
        guard let panel, panel.isVisible else { return }
        if !panel.frame.contains(NSEvent.mouseLocation) {
            hide()
        }
    }
}

private final class HistoryBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // Keep Liquid Glass controls live while another app is active; see
    // CaptureShelfPanel for why these private hooks are answered.
    @objc(_hasActiveAppearance) private func hasActiveAppearance() -> Bool { true }
    @objc(_hasActiveAppearanceIgnoringKeyFocus) private func hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
    @objc(_hasKeyAppearance) private func hasKeyAppearancePrivate() -> Bool { true }
}

private final class HistoryBarHostingView<Content: View>: NSHostingView<Content> {
    required init(rootView: Content) {
        super.init(rootView: rootView)
        sizingOptions = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
