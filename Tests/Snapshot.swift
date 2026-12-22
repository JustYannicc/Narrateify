import XCTest
import SwiftUI
@testable import Narrateify

/// Renders views to PNGs for eyeballing UI changes (`xcodebuild test`, then
/// open /tmp/*.png). Not assertions: they pass as long as rendering works.
@MainActor
enum Snapshot {
    /// Hosts the view in a real (offscreen-positioned) window over a desktop-ish
    /// backdrop so materials and AppKit-backed controls render like they do live.
    static func render<V: View>(_ view: V, scheme: ColorScheme, backdrop: Bool = true, to url: URL) throws {
        let gradient = LinearGradient(colors: scheme == .dark
                                          ? [Color(red: 0.13, green: 0.16, blue: 0.27), Color(red: 0.32, green: 0.18, blue: 0.30)]
                                          : [Color(red: 0.80, green: 0.86, blue: 0.95), Color(red: 0.95, green: 0.85, blue: 0.80)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
        let root = view
            .background { if backdrop { gradient } else { Color(nsColor: .windowBackgroundColor) } }
            .environment(\.colorScheme, scheme)
        let hosting = NSHostingView(rootView: root)
        hosting.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = hosting.appearance
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))   // let layout + preferences settle

        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: url)
    }
}

/// The app's windows and panels, light and dark, to /tmp/narrateify-ui-*.png.
@MainActor
final class InterfaceSnapshotTests: XCTestCase {
    private func both<V: View>(_ name: String, backdrop: Bool = false, _ view: () -> V) throws {
        for (scheme, tag) in [(ColorScheme.dark, "dark"), (.light, "light")] {
            try Snapshot.render(view(), scheme: scheme, backdrop: backdrop,
                                to: URL(fileURLWithPath: "/tmp/narrateify-ui-\(name)-\(tag).png"))
        }
    }

    func testSpeechSettings() throws {
        try both("speech-change") {
            SpeechChangeNotice(engines: [.apple, .supertonic], needsModel: true) { _ in }
        }
        try both("cloud") { CloudView().environmentObject(AppState.shared).frame(width: 620, height: 600) }
        try both("engines") { EnginesView().environmentObject(AppState.shared).frame(width: 620, height: 900) }
        try both("reading") {
            ReadingSettingsView(narrator: AppState.shared.narrator).frame(width: 620, height: 800)
        }
    }

    func testMenuPanel() throws {
        try both("menu") { MenuContent().environmentObject(AppState.shared) }
    }

    func testQuickNarrate() throws {
        try both("quick-narrate-empty") {
            QuickNarrateView(onClose: {}).environmentObject(AppState.shared).frame(width: 460, height: 260)
        }
        try both("quick-narrate-text") {
            QuickNarrateView(initialText: "The reader follows you to the display you're working on.", onClose: {})
                .environmentObject(AppState.shared).frame(width: 460, height: 260)
        }
    }

    func testOnboarding() throws {
        for step in 0...2 {
            try both("onboarding-\(step)") { OnboardingView(onFinish: {}, step: step) }
        }
    }
}
