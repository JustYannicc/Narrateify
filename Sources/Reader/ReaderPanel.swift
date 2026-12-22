import SwiftUI
import AppKit

/// Borderless panel that can become key (so its controls and keys work)
/// without activating the app. Intercepts the reader's shortcut keys.
final class ReaderPanel: NSPanel {
    enum Key { case previous, next, playPause, faster, slower, close }

    var onKey: ((Key) -> Bool)?
    /// Every press, before SwiftUI sees it: a new drag can't inherit a stale one.
    var onMouseDown: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { onMouseDown?() }
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let key = Self.key(for: event.keyCode),
           onKey?(key) == true {
            return
        }
        super.sendEvent(event)
    }

    private static func key(for code: UInt16) -> Key? {
        switch code {
        case 123: return .previous    // ←
        case 124: return .next        // →
        case 49:  return .playPause   // space
        case 126: return .faster      // ↑
        case 125: return .slower      // ↓
        case 53:  return .close       // esc
        default:  return nil
        }
    }
}

/// The panel never activates the app, so without this the first click only
/// focuses it: buttons and dragging would need a second try.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
