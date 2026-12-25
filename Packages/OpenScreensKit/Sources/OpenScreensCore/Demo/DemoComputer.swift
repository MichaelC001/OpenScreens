import CoreGraphics
import Foundation

/// The computer that is in the app itself: a small desktop to try a session
/// on, for whoever has no other computer at hand.
///
/// Nothing is connected to. The app draws the desktop, and a session shows
/// it, controls it and hears it as it does any other.
public enum DemoComputer {
    /// The same on every device. No computer of the library ever has it.
    public static let id = UUID(uuid: (0x0F, 0x5C, 0, 0, 0, 0, 0x40, 0, 0x90, 0, 0, 0, 0, 0, 0, 1))

    public static func make() -> Computer {
        var settings = ConnectionSettings.defaults(for: .other)
        // Whoever uses the app for the first time taps what is to be clicked.
        settings.touchInput = .touch
        return Computer(
            id: id,
            name: String(localized: "Demo Computer"),
            // Never looked up, and by its ending nobody's (RFC 2606).
            host: "demo.invalid",
            kind: .other,
            settings: settings)
    }

    public static func isDemo(_ computer: Computer) -> Bool { computer.id == id }

    /// The desktop while it is not made to fit where it is shown.
    static let ownSize = CGSize(width: 1280, height: 800)
    static let ownScale = 200

    /// More pixels than this take longer to draw than anybody waits for.
    private static let mostPixels: CGFloat = 12_000_000

    /// The desktop that fits a view of this many points with every pixel the
    /// screen has, or `nil` for a view with no size.
    ///
    /// - Parameter minimum: The smallest desktop to make, in points. A view
    ///   smaller than this gets one that is shown smaller.
    /// - Returns: The size in pixels, and how much of it goes to a point, in
    ///   percent.
    public static func desktop(
        fitting room: CGSize, displayScale: CGFloat, minimum: CGSize = .zero
    ) -> (size: CGSize, scalePercent: Int)? {
        guard let points = StandardDesktop.size(fitting: room, minimum: minimum), displayScale.isFinite else {
            return nil
        }
        let most = (mostPixels / (points.width * points.height)).squareRoot()
        let scale = max(1, min(displayScale, 3, most))
        return (
            CGSize(width: (points.width * scale).rounded(), height: (points.height * scale).rounded()),
            Int((scale * 100).rounded()))
    }

    /// The same for a desktop of its own size.
    public static var ownDesktop: (size: CGSize, scalePercent: Int) {
        let scale = CGFloat(ownScale) / 100
        return (CGSize(width: ownSize.width * scale, height: ownSize.height * scale), ownScale)
    }
}
