import XCTest
import SwiftUI
@testable import Narrateify

@MainActor
final class QuickNarrateTests: XCTestCase {
    /// Esc closes the window even while the editor has focus. NSTextView would
    /// take esc itself (word completion) if Cancel's key equivalent didn't win.
    func testEscapeClosesWhileTypingInTheEditor() throws {
        var closed = 0
        let hosting = NSHostingView(rootView: QuickNarrateView(initialText: "Some text", onClose: { closed += 1 })
            .environmentObject(AppState.shared))
        hosting.frame = NSRect(x: 0, y: 0, width: 460, height: 260)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        let textView = try XCTUnwrap(Self.find(NSTextView.self, in: hosting))
        XCTAssertTrue(window.makeFirstResponder(textView))
        let esc = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                 isARepeat: false, keyCode: 53))
        XCTAssertTrue(window.performKeyEquivalent(with: esc), "esc handled as Cancel's key equivalent")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(closed, 1)
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for sub in view.subviews { if let match = find(type, in: sub) { return match } }
        return nil
    }
}
