import XCTest
@testable import Narrateify

/// Where the reader lands on which display, and how a dragged spot carries
/// across displays of different sizes.
final class ReaderPlacementTests: XCTestCase {
    // A laptop at the origin and a bigger display to its right, slightly higher.
    private let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let laptopVisible = CGRect(x: 0, y: 0, width: 1512, height: 949)      // menu bar
    private let external = CGRect(x: 1512, y: 200, width: 2560, height: 1440)
    private let externalVisible = CGRect(x: 1512, y: 280, width: 2560, height: 1335) // dock + menu bar
    private let panel = CGSize(width: 424, height: 210)

    func testDefaultIsBottomCenterOnEachDisplay() {
        for vis in [laptopVisible, externalVisible] {
            let o = ReaderPlacement.origin(for: panel, in: vis, spot: nil)
            XCTAssertEqual(o.x + panel.width / 2, vis.midX, accuracy: 0.5)
            XCTAssertEqual(o.y, vis.minY + ReaderPlacement.defaultBottomInset, accuracy: 0.5)
        }
    }

    func testSpotRoundTripsOnTheSameDisplay() {
        let frame = CGRect(origin: CGPoint(x: 300, y: 600), size: panel)
        let spot = ReaderPlacement.spot(for: frame, in: laptopVisible)
        let o = ReaderPlacement.origin(for: panel, in: laptopVisible, spot: spot)
        XCTAssertEqual(o.x, 300, accuracy: 0.01)
        XCTAssertEqual(o.y, 600, accuracy: 0.01)
    }

    /// Top-right corner on the laptop is top-right on the external display, not
    /// some absolute point that's on neither.
    func testSpotCarriesToAnotherDisplayAtTheSameRelativePlace() {
        let topRight = CGRect(x: laptopVisible.maxX - panel.width, y: laptopVisible.maxY - panel.height,
                              width: panel.width, height: panel.height)
        let spot = ReaderPlacement.spot(for: topRight, in: laptopVisible)
        XCTAssertEqual(spot, .init(x: 1, y: 1))
        let o = ReaderPlacement.origin(for: panel, in: externalVisible, spot: spot)
        XCTAssertEqual(o.x, externalVisible.maxX - panel.width, accuracy: 0.01)
        XCTAssertEqual(o.y, externalVisible.maxY - panel.height, accuracy: 0.01)

        let centered = CGPoint(x: laptopVisible.midX - panel.width / 2, y: laptopVisible.midY - panel.height / 2)
        let middle = ReaderPlacement.spot(for: CGRect(origin: centered, size: panel), in: laptopVisible)
        let m = ReaderPlacement.origin(for: panel, in: externalVisible, spot: middle)
        XCTAssertEqual(m.x + panel.width / 2, externalVisible.midX, accuracy: 0.5)
        XCTAssertEqual(m.y + panel.height / 2, externalVisible.midY, accuracy: 0.5)
    }

    /// Dragged half off-screen, the spot is clamped so it can't place the panel
    /// outside any display.
    func testSpotIsClampedToTheVisibleFrame() {
        let offRight = CGRect(origin: CGPoint(x: laptopVisible.maxX - 50, y: -400), size: panel)
        XCTAssertEqual(ReaderPlacement.spot(for: offRight, in: laptopVisible), .init(x: 1, y: 0))
        let o = ReaderPlacement.origin(for: panel, in: laptopVisible, spot: .init(x: 7, y: -3))
        XCTAssertTrue(laptopVisible.contains(CGRect(origin: o, size: panel)))
    }

    func testScreenWithThePointElseNearest() {
        let frames = [laptop, external]
        XCTAssertEqual(ReaderPlacement.screenIndex(containing: CGPoint(x: 10, y: 10), in: frames), 0)
        XCTAssertEqual(ReaderPlacement.screenIndex(containing: CGPoint(x: 2000, y: 900), in: frames), 1)
        // The shared edge belongs to the first display listed that contains it.
        XCTAssertEqual(ReaderPlacement.screenIndex(containing: CGPoint(x: 1512, y: 500), in: frames), 0)
        // Below the external display, beside the laptop's top: nearest is the external one.
        XCTAssertEqual(ReaderPlacement.screenIndex(containing: CGPoint(x: 3000, y: 100), in: frames), 1)
        XCTAssertNil(ReaderPlacement.screenIndex(containing: .zero, in: []))
    }

    func testClampKeepsAPanelBiggerThanTheScreenAtItsCorner() {
        let tiny = CGRect(x: 0, y: 0, width: 300, height: 100)
        let o = ReaderPlacement.clamp(CGPoint(x: 50, y: 50), size: panel, in: tiny)
        XCTAssertEqual(o, CGPoint(x: 0, y: 0))
    }

    // MARK: Saved spot

    private func store() -> ReaderSpotStore {
        let defaults = UserDefaults(suiteName: "ReaderPlacementTests")!
        defaults.removePersistentDomain(forName: "ReaderPlacementTests")
        return ReaderSpotStore(defaults: defaults)
    }

    func testStoreSavesLoadsAndResets() {
        let s = store()
        let screens = [(frame: laptop, visible: laptopVisible)]
        XCTAssertNil(s.load(panelSize: panel, screens: screens))
        s.save(.init(x: 0.25, y: 0.75))
        XCTAssertEqual(s.load(panelSize: panel, screens: screens), .init(x: 0.25, y: 0.75))
        s.reset()
        XCTAssertNil(s.load(panelSize: panel, screens: screens))
    }

    /// An absolute origin from an older build becomes a spot on the display
    /// it was on, once.
    func testStoreMigratesTheOldAbsoluteOrigin() {
        let s = store()
        let topRight = CGPoint(x: externalVisible.maxX - panel.width, y: externalVisible.maxY - panel.height)
        s.defaults.set(Double(topRight.x), forKey: ReaderSpotStore.legacyXKey)
        s.defaults.set(Double(topRight.y), forKey: ReaderSpotStore.legacyYKey)
        let screens = [(frame: laptop, visible: laptopVisible), (frame: external, visible: externalVisible)]
        XCTAssertEqual(s.load(panelSize: panel, screens: screens), .init(x: 1, y: 1))
        XCTAssertNil(s.defaults.object(forKey: ReaderSpotStore.legacyXKey))
        XCTAssertEqual(s.load(panelSize: panel, screens: [(frame: laptop, visible: laptopVisible)]),
                       .init(x: 1, y: 1), "kept as a spot after the old keys are gone")
    }
}
