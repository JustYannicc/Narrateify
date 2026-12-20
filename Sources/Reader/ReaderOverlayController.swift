import SwiftUI
import AppKit

/// Shows a `ReadingSession` in a floating, draggable, non-activating panel.
///
/// It opens on the display the user is working on and follows them to another
/// one while reading (`ReaderScreenFollower`). The dragged position is saved
/// relative to the screen (`ReaderPlacement.Spot`), so it carries across
/// displays.
///
/// The transport methods here are what global hotkeys should call: the panel
/// is non-activating, so its own key handling (←/→, space, esc, ↑/↓) only
/// works once the user has clicked into it.
@MainActor
final class ReaderOverlayController: NSObject {
    static let shared = ReaderOverlayController()

    /// Called after the user closes the reader (button or esc). The session is
    /// already stopped by then.
    var onClose: (() -> Void)?

    private(set) var session: ReadingSession?
    private var panel: ReaderPanel?

    private let spots = ReaderSpotStore()
    private lazy var follower = ReaderScreenFollower(
        currentScreen: { [weak self] in self?.movingTo ?? self?.panelScreen },
        moveTo: { [weak self] in self?.move(to: $0) })
    private var screensObserver: NSObjectProtocol?

    var isVisible: Bool { panel?.isVisible ?? false }
    private var hideGeneration = 0
    /// Fading out after hide(); a show() in that window is a fresh show.
    private var hiding = false
    /// Bumped by every move, show and hide, so only the latest hop lands.
    private var moveGeneration = 0
    /// Where a hop still fading out is headed: the follower compares against it.
    private var movingTo: NSScreen?
    /// Mouse and panel origin when the current drag started.
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?

    /// Build the panel and SwiftUI view graph ahead of time (at launch) so the
    /// first narration doesn't pay ~100 ms of view construction on the main
    /// thread before audio can start.
    func prewarm() {
        let panel = ensurePanel()
        let dummy = ReadingSession(sections: [], synthesize: { _, _ in throw CancellationError() },
                                   player: SilentSectionPlayer(), defaults: .standard)
        let view = makeHostingView(for: dummy)
        view.layoutSubtreeIfNeeded()
        _ = panel
    }

    /// Show `session` (replacing any previous one's view). Doesn't start it.
    func show(_ session: ReadingSession) {
        self.session = session
        let interruptedHide = hiding
        hiding = false
        hideGeneration += 1          // cancels a fade-out still in flight
        let generation = hideGeneration
        moveGeneration += 1          // and a hop between displays
        movingTo = nil
        dragStart = nil              // a drag torn down with the old view never ends
        let panel = ensurePanel()
        panel.contentView = makeHostingView(for: session)
        if panel.isVisible {
            // A new reading started while the last one faded out (every read()
            // stops the previous one first): open where the user works now,
            // without sliding in again. Otherwise just swap the content in place.
            // Animated, so it replaces whatever fade or slide is still running.
            var frame = interruptedHide
                ? placedFrame(panel, on: ReaderScreenFollower.workingScreen())
                : resizedFrame(panel)
            if let target = frame, NSScreen.containing(NSPoint(x: target.midX, y: target.midY))?.displayID
                != panelScreen?.displayID {
                // Another display: jump there rather than slide across the gap.
                setFrameNow(panel, target)
                frame = nil
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                if let frame { panel.animator().setFrame(frame, display: true) }
            } completionHandler: { [weak self] in
                guard let self, self.hideGeneration == generation else { return }
                self.follower.start()
            }
            return
        }

        // Hidden, so nothing is animating it: plain frame math, no animator.
        guard let target = placedFrame(panel, on: ReaderScreenFollower.workingScreen()) else { return }
        var start = target
        start.origin.y -= 16
        panel.alphaValue = 0
        panel.setFrame(start, display: false)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        } completionHandler: { [weak self] in
            // Follow only once it has landed, so a hop can't fight the slide-in.
            guard let self, self.hideGeneration == generation else { return }
            self.follower.start()
        }
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        hideGeneration += 1
        let generation = hideGeneration
        hiding = true
        moveGeneration += 1
        movingTo = nil
        dragStart = nil
        follower.stop()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // A show() during the fade wins: don't order its panel out.
            guard let self, self.hideGeneration == generation else { return }
            self.hiding = false
            panel.orderOut(nil)
            // Drop the finished session (and its cached audio) with the view.
            panel.contentView = nil
            self.session = nil
        })
    }

    /// Forget the saved position and recenter (for Settings).
    func resetPosition() {
        spots.reset()
        if let panel, panel.isVisible, let screen = panelScreen { place(panel, on: screen) }
    }

    // MARK: Transport (bind global hotkeys here)

    func togglePlayPause() { session?.togglePlayPause() }
    func next() { session?.next() }
    func previous() { session?.previous() }
    func faster() { session?.faster() }
    func slower() { session?.slower() }

    /// Stop reading and dismiss.
    func close() {
        session?.stop()
        hide()
        onClose?()
    }

    /// Screen-space mouse delta, so moving the panel doesn't feed back into
    /// the gesture's own (window-relative) coordinates.
    private func drag(ended: Bool) {
        // A second end, or one after show()/hide() dropped the drag: nothing to finish.
        guard let panel, !(ended && dragStart == nil) else { return }
        let mouse = NSEvent.mouseLocation
        if dragStart == nil, movingTo != nil {
            // Grabbed while hopping to another display: the drag wins.
            moveGeneration += 1
            movingTo = nil
            panel.animator().alphaValue = 1
        }
        let start = dragStart ?? (mouse, panel.frame.origin)
        dragStart = ended ? nil : start
        // The content's fitted size, not the frame's: a resize still animating
        // would otherwise freeze at its in-between size.
        let size = panel.contentView?.fittingSize ?? panel.frame.size
        // Through the animator, so a settle, slide-in or resize still running
        // can't snap the panel back from under the pointer.
        setFrameNow(panel, NSRect(origin: NSPoint(x: start.origin.x + mouse.x - start.mouse.x,
                                                  y: start.origin.y + mouse.y - start.mouse.y),
                                  size: size))
        guard ended, let screen = panelScreen else { return }
        // Let go partly off-screen: settle back inside, then remember the spot.
        let vis = screen.visibleFrame
        let origin = ReaderPlacement.clamp(panel.frame.origin, size: panel.frame.size, in: vis)
        if origin != panel.frame.origin {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrameOrigin(origin)
            }
        }
        spots.save(ReaderPlacement.spot(for: NSRect(origin: origin, size: panel.frame.size), in: vis))
    }

    // MARK: Screens

    /// The display the panel is on (by its center; nearest if between them).
    private var panelScreen: NSScreen? {
        guard let panel else { return nil }
        return NSScreen.containing(NSPoint(x: panel.frame.midX, y: panel.frame.midY))
    }

    /// Hop to `screen` at the same relative spot: a quick fade rather than a
    /// slide across the gap between displays.
    private func move(to screen: NSScreen) {
        // Backstop for a drag whose end never arrived: the button is up, so it's over.
        if dragStart != nil, NSEvent.pressedMouseButtons & 1 == 0 { dragStart = nil }
        guard let panel, panel.isVisible, !hiding, dragStart == nil else { return }
        moveGeneration += 1
        let generation = moveGeneration
        movingTo = screen
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // A newer hop, show or hide took over: it owns the panel now.
            guard let self, self.moveGeneration == generation else { return }
            self.movingTo = nil
            guard panel.isVisible, !self.hiding else { return }
            // The display may have gone during the fade; then just come back.
            if let screen = NSScreen.screens.first(where: { $0.displayID == screen.displayID }) {
                self.place(panel, on: screen)
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        })
    }

    private func savedSpot(size: CGSize) -> ReaderPlacement.Spot? {
        spots.load(panelSize: size, screens: NSScreen.screens.map { ($0.frame, $0.visibleFrame) })
    }

    // MARK: Panel plumbing

    private func makeHostingView(for session: ReadingSession) -> NSView {
        let hosting = FirstMouseHostingView(rootView: ReaderOverlayView(
            session: session,
            onClose: { [weak self] in self?.close() },
            onDrag: { [weak self] ended in self?.drag(ended: ended) }
        ))
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
        return hosting
    }

    private func ensurePanel() -> ReaderPanel {
        if let panel { return panel }
        let panel = ReaderPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false                  // SwiftUI draws the shadow
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary,
                                    .stationary, .ignoresCycle]
        panel.onKey = { [weak self] key in self?.handle(key) ?? false }
        panel.onMouseDown = { [weak self] in self?.dragStart = nil }
        // A display unplugged or rearranged: stay at the same spot on whichever
        // display the panel is now nearest to.
        screensObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, panel.isVisible, !self.hiding,
                      var screen = self.panelScreen ?? ReaderScreenFollower.workingScreen() else { return }
                if let target = self.movingTo {
                    // Finish the hop now if its display is still there, else drop it.
                    if let fresh = NSScreen.screens.first(where: { $0.displayID == target.displayID }) {
                        screen = fresh
                    }
                    self.moveGeneration += 1
                    self.movingTo = nil
                    panel.animator().alphaValue = 1
                }
                self.place(panel, on: screen)
            }
        }
        self.panel = panel
        return panel
    }

    private func handle(_ key: ReaderPanel.Key) -> Bool {
        guard session != nil else { return false }
        switch key {
        case .previous:  previous()
        case .next:      next()
        case .playPause: togglePlayPause()
        case .faster:    faster()
        case .slower:    slower()
        case .close:     close()
        }
        return true
    }

    /// Size to fit and put at the saved spot (bottom-center by default) on `screen`.
    private func place(_ panel: ReaderPanel, on screen: NSScreen?) {
        if let frame = placedFrame(panel, on: screen) { setFrameNow(panel, frame) }
    }

    /// Set the frame now, replacing any frame animation still running (a plain
    /// setFrame would be overwritten when that animation lands).
    private func setFrameNow(_ panel: ReaderPanel, _ frame: NSRect) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            panel.animator().setFrame(frame, display: true)
        }
    }

    private func placedFrame(_ panel: ReaderPanel, on screen: NSScreen?) -> NSRect? {
        guard let content = panel.contentView,
              let screen = screen ?? NSScreen.main ?? NSScreen.screens.first else { return nil }
        let size = content.fittingSize
        let origin = ReaderPlacement.origin(for: size, in: screen.visibleFrame, spot: savedSpot(size: size))
        return NSRect(origin: origin, size: size)
    }

    /// Fitted to the content, growing/shrinking around the top edge so the box
    /// doesn't jump, but never past the edges of its display.
    private func resizedFrame(_ panel: ReaderPanel) -> NSRect? {
        guard let content = panel.contentView else { return nil }
        let size = content.fittingSize
        var origin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY - size.height)
        if let vis = panelScreen?.visibleFrame {
            origin = ReaderPlacement.clamp(origin, size: size, in: vis)
        }
        return NSRect(origin: origin, size: size)
    }
}
