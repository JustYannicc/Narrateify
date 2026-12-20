import AppKit

/// Watches which display the user is working on while the reader is up, and
/// says when that's no longer the display the reader is on. (Display
/// arrangement changes are the controller's job: it re-places in place.)
///
/// "Working on" is the display of the app that just came forward (its front
/// window), else the display with the mouse. App and Space switches are acted
/// on at once; plain mouse travel only after the pointer has stayed on the
/// other display for `dwell`, so sweeping across a display edge doesn't drag
/// the reader along.
@MainActor
final class ReaderScreenFollower {
    /// Asked for the reader's current display; answered with the display to move to.
    private let currentScreen: () -> NSScreen?
    private let moveTo: (NSScreen) -> Void
    private let dwell: Duration

    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var pending: Task<Void, Never>?
    private var lastMouseDisplay: CGDirectDisplayID?

    init(dwell: Duration = .milliseconds(350),
         currentScreen: @escaping () -> NSScreen?,
         moveTo: @escaping (NSScreen) -> Void) {
        self.dwell = dwell
        self.currentScreen = currentScreen
        self.moveTo = moveTo
    }

    func start() {
        guard monitor == nil else { return }
        lastMouseDisplay = Self.mouseScreen()?.displayID
        // Mouse-moved global monitors need no Accessibility grant (only key
        // events do). Our own panel's events never reach a global monitor, and
        // don't need to: the pointer is on the reader's display then.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseMoved() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let screen = Self.mouseScreen() else { return }
                self.move(to: screen)
            }
        })
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            MainActor.assumeIsolated {
                guard let self else { return }
                // Our own windows (Quick Narrate, Settings) say nothing about where the user works.
                guard pid != ProcessInfo.processInfo.processIdentifier else { return }
                if let screen = pid.flatMap(Self.frontWindowScreen(of:)) ?? Self.mouseScreen() {
                    self.move(to: screen)
                }
            }
        })
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach {
            NSWorkspace.shared.notificationCenter.removeObserver($0)
            NotificationCenter.default.removeObserver($0)
        }
        observers = []
        cancelPending()
    }

    /// The display under the mouse right now.
    static func mouseScreen() -> NSScreen? { NSScreen.containing(NSEvent.mouseLocation) }

    /// The display holding the front-most normal window of `pid`, if any.
    /// Window bounds need no Screen Recording grant (only titles do).
    static func frontWindowScreen(of pid: pid_t) -> NSScreen? {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]],
              let window = info.first(where: {
                  ($0[kCGWindowOwnerPID as String] as? pid_t) == pid
                      && ($0[kCGWindowLayer as String] as? Int) == 0
              }),
              let boundsDict = window[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsDict),
              let primary = NSScreen.screens.first else { return nil }
        // CG windows use a top-left origin on the primary display; AppKit bottom-left.
        return NSScreen.containing(CGPoint(x: bounds.midX, y: primary.frame.maxY - bounds.midY))
    }

    /// The mouse moved. Only a crossing onto another display counts, so after
    /// an app switch moved the reader, idle mouse movement can't pull it back.
    private func mouseMoved() {
        guard let screen = Self.mouseScreen(), let id = screen.displayID else { return }
        defer { lastMouseDisplay = id }
        guard let last = lastMouseDisplay, last != id else { return }
        cancelPending()
        guard currentScreen()?.displayID != id else { return }
        pending = Task { [weak self, dwell] in
            try? await Task.sleep(for: dwell)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            if let now = Self.mouseScreen(), now.displayID == id { self.move(to: now) }
        }
    }

    private func move(to screen: NSScreen) {
        cancelPending()
        guard currentScreen()?.displayID != screen.displayID else { return }
        moveTo(screen)
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
    }
}

extension NSScreen {
    /// The display containing `point` (AppKit coordinates), else the nearest one.
    static func containing(_ point: CGPoint) -> NSScreen? {
        let all = screens
        return ReaderPlacement.screenIndex(containing: point, in: all.map(\.frame)).map { all[$0] }
    }

    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
