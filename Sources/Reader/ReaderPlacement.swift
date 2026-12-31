import CoreGraphics
import Foundation

/// Where the reader sits, as pure math over screen rectangles so it can be
/// tested without windows.
///
/// The saved spot is relative to a screen's visible frame, not an absolute
/// point: 0…1 across the room the panel can travel on each axis. So a spot
/// dragged on one display lands at the same relative place on any other, and a
/// spot can't put the panel off-screen.
enum ReaderPlacement {
    struct Spot: Equatable, Codable {
        var x: Double
        var y: Double
    }

    /// Gap above the bottom of the visible frame for the default spot.
    static let defaultBottomInset: CGFloat = 120

    /// Origin for a panel of `size` on a screen with visible frame `visible`.
    /// No spot: horizontally centered, `defaultBottomInset` above the bottom.
    static func origin(for size: CGSize, in visible: CGRect, spot: Spot?) -> CGPoint {
        let roomX = max(0, visible.width - size.width)
        let roomY = max(0, visible.height - size.height)
        guard let spot else {
            return clamp(CGPoint(x: visible.midX - size.width / 2,
                                 y: visible.minY + defaultBottomInset),
                         size: size, in: visible)
        }
        return CGPoint(x: visible.minX + roomX * unit(spot.x),
                       y: visible.minY + roomY * unit(spot.y))
    }

    /// The spot a panel at `frame` occupies on a screen with visible frame `visible`.
    static func spot(for frame: CGRect, in visible: CGRect) -> Spot {
        let roomX = visible.width - frame.width
        let roomY = visible.height - frame.height
        return Spot(x: roomX > 0 ? unit((frame.minX - visible.minX) / roomX) : 0.5,
                    y: roomY > 0 ? unit((frame.minY - visible.minY) / roomY) : 0.5)
    }

    /// Keep a panel of `size` at `origin` inside `visible` (as far as it fits).
    static func clamp(_ origin: CGPoint, size: CGSize, in visible: CGRect) -> CGPoint {
        CGPoint(x: min(max(origin.x, visible.minX), max(visible.minX, visible.maxX - size.width)),
                y: min(max(origin.y, visible.minY), max(visible.minY, visible.maxY - size.height)))
    }

    /// Index of the screen (by full frame) containing `point`, else the one
    /// nearest to it; nil only when there are no screens. Edges count as
    /// inside, matching the mouse's range on a display.
    static func screenIndex(containing point: CGPoint, in frames: [CGRect]) -> Int? {
        if let i = frames.firstIndex(where: {
            point.x >= $0.minX && point.x <= $0.maxX && point.y >= $0.minY && point.y <= $0.maxY
        }) { return i }
        return frames.indices.min { distance(point, frames[$0]) < distance(point, frames[$1]) }
    }

    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }

    private static func unit(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0.5 }
}

/// The reader's saved spot in `UserDefaults`.
struct ReaderSpotStore {
    var defaults: UserDefaults = .standard

    static let spotKey = "readerOverlaySpot"
    /// Absolute origin saved by builds before the spot; migrated on first load.
    static let legacyXKey = "readerOverlayOriginX"
    static let legacyYKey = "readerOverlayOriginY"

    /// The saved spot, nil for the default. An old absolute origin becomes a
    /// spot on the display it was on (`screens`: full and visible frames).
    func load(panelSize: CGSize, screens: [(frame: CGRect, visible: CGRect)]) -> ReaderPlacement.Spot? {
        if let data = defaults.data(forKey: Self.spotKey),
           let spot = try? JSONDecoder().decode(ReaderPlacement.Spot.self, from: data) {
            return spot
        }
        guard defaults.object(forKey: Self.legacyXKey) != nil,
              defaults.object(forKey: Self.legacyYKey) != nil else { return nil }
        let origin = CGPoint(x: defaults.double(forKey: Self.legacyXKey),
                             y: defaults.double(forKey: Self.legacyYKey))
        defaults.removeObject(forKey: Self.legacyXKey)
        defaults.removeObject(forKey: Self.legacyYKey)
        guard let i = ReaderPlacement.screenIndex(containing: origin, in: screens.map(\.frame)) else { return nil }
        let spot = ReaderPlacement.spot(for: CGRect(origin: origin, size: panelSize), in: screens[i].visible)
        save(spot)
        return spot
    }

    func save(_ spot: ReaderPlacement.Spot) {
        if let data = try? JSONEncoder().encode(spot) { defaults.set(data, forKey: Self.spotKey) }
    }

    func reset() {
        [Self.spotKey, Self.legacyXKey, Self.legacyYKey].forEach(defaults.removeObject(forKey:))
    }
}
