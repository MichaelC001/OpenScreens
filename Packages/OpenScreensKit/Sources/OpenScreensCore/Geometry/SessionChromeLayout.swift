import CoreGraphics

/// Where the picture and the controls of a session go on a touch screen.
///
/// A screen has parts the system keeps content out of: beside a sensor
/// housing, under a status bar, around the home indicator. The picture is a
/// desktop someone has to reach every corner of, so it stays clear of
/// whatever would hide part of it, and takes everything else. The controls
/// then go, where they can, in a part the picture is not using.
///
/// Nothing here is allowed to depend on anything the layout itself changes.
/// Version 1.1.0 showed the status bar where the screen had room for it,
/// and what the screen keeps clear depends on whether the bar is showing:
/// on a device where the two disagreed, each answer undid the other, the
/// interface never came to rest and the system ended the app. The status
/// bar is hidden throughout a session, whatever the screen.
public struct SessionChromeLayout: Equatable, Sendable {
    /// Which side of a screen something is on.
    public enum Side: Equatable, Sendable {
        case left, right
    }

    public enum ControlsPlacement: Equatable, Sendable {
        /// In a strip beside the picture that the picture cannot use. The
        /// controls stand there one above the other and are always in view.
        /// The rectangle is in the screen's coordinates.
        case strip(CGRect)
        /// Over the picture at its top or bottom edge, brought out when
        /// asked for.
        case floating
    }

    /// What the system keeps content out of, at each edge.
    public var safeArea: Viewport.Insets
    /// How far the picture stays from each edge of the screen.
    public var pictureInsets: Viewport.Insets
    public var controls: ControlsPlacement

    /// The least the system keeps clear at the top of a screen with a
    /// sensor housing there. A status bar alone is 20 to 32 points.
    public static let shallowestHousing: CGFloat = 40
    /// The narrowest strip the controls fit in.
    public static let narrowestStrip: CGFloat = 56
    /// The shortest strip worth standing the controls in.
    public static let shortestStrip: CGFloat = 220

    public static let toolbarEndPadding: CGFloat = 8
    /// The least a button can be along the toolbar and still be pressed
    /// without its neighbour.
    public static let closestToolbarButton: CGFloat = 36

    /// The glass can occupy part of the camera's touch margin. Its end
    /// padding keeps the first and last buttons outside the reserved frame.
    public static func cameraExclusion(_ frame: CGRect, top: CGFloat, bottom: CGFloat) -> CGRect {
        let upper = min(toolbarEndPadding, max(0, top))
        let lower = min(toolbarEndPadding, max(0, bottom))
        return CGRect(x: frame.minX, y: frame.minY + upper, width: frame.width,
                      height: frame.height - upper - lower)
    }

    /// Share all available space between visible buttons. Scroll when
    /// even the compact rows cannot fit.
    public static func toolbarRowHeight(height: CGFloat, count: Int) -> CGFloat {
        max(38, (height - 2 * toolbarEndPadding) / CGFloat(max(1, count)))
    }

    /// The longest part of the side strip clear of the screen corners and
    /// camera.
    public static func toolbarFrame(in strip: CGRect, avoiding occlusions: [CGRect]) -> CGRect {
        // A camera already takes space at one end. Keep a smaller margin
        // at the free end of the capsule in that layout.
        let normal = strip.insetBy(dx: 0, dy: 22)
        guard occlusions.contains(where: { $0.intersects(normal) }) else { return normal }
        let area = strip.insetBy(dx: 0, dy: 8)
        let obstacles = occlusions.map { area.intersection($0) }
            .filter { !$0.isEmpty }
            .sorted { $0.minY < $1.minY }
        var start = area.minY
        var best = CGRect(x: area.minX, y: start, width: area.width, height: 0)
        for obstacle in obstacles {
            if obstacle.minY - start > best.height {
                best.origin.y = start
                best.size.height = obstacle.minY - start
            }
            start = max(start, obstacle.maxY)
        }
        if area.maxY - start > best.height {
            return CGRect(x: area.minX, y: start, width: area.width, height: area.maxY - start)
        }
        return best
    }

    /// - Parameters:
    ///   - size: The whole screen, or window.
    ///   - safeArea: What the system keeps content out of, at each edge.
    ///   - cornerTop: How far from the top the system would start content
    ///     that the screen's rounded corners must not cut into; no more
    ///     than the safe area's own top where that already clears them.
    ///   - cornerBottom: The lower edge of the same corner-adapted safe area.
    ///   - sensorSide: The side the sensor housing is on when the screen is
    ///     on its side, if that is known. The system keeps both sides clear
    ///     then, and only one of them has something in it.
    ///   - isUprightCover: Whether the folded phone is showing the session
    ///     on its cover display in the normal portrait orientation.
    ///   - coverOcclusions: Reserved regions on the folded cover display.
    public init(
        size: CGSize,
        safeArea: Viewport.Insets,
        cornerTop: CGFloat = 0,
        cornerBottom: CGFloat = 0,
        sensorSide: Side? = nil,
        isUprightCover: Bool = false,
        coverOcclusions: [CGRect] = []
    ) {
        self.safeArea = safeArea
        // The home indicator hides itself during a session, and nothing else
        // is at the bottom: the picture goes all the way down. At the top,
        // a sensor housing is something to stay clear of and a status bar
        // by itself is not: it is hidden for as long as a session is on
        // the screen, and staying clear of it would mean a desktop made
        // once for the screen with the bar and again for the screen
        // without.
        //
        // The top of a Mac's screen is its menu bar, with the Apple menu in
        // one corner and the clock in the other, and a screen with rounded
        // corners cuts into both. The picture starts as far down as the
        // system would start anything that has to be seen whole.
        let housing = safeArea.top >= Self.shallowestHousing ? safeArea.top : 0
        let corners = cornerTop > safeArea.top ? cornerTop : 0
        pictureInsets = Viewport.Insets(
            top: max(housing, corners),
            left: safeArea.left, bottom: 0, right: safeArea.right)

        let widest = max(safeArea.left, safeArea.right)
        var strip: CGRect?
        if widest >= Self.narrowestStrip {
            let side: Side
            if abs(safeArea.left - safeArea.right) > 1 {
                side = safeArea.left > safeArea.right ? .left : .right
            } else {
                // Both sides are kept clear and one has the sensors in it.
                side = sensorSide == .right ? .left : .right
            }
            let rect = CGRect(
                x: side == .left ? 0 : size.width - safeArea.right,
                y: 0,
                width: side == .left ? safeArea.left : safeArea.right,
                height: size.height)
            if rect.height >= Self.shortestStrip {
                strip = rect
            }
        }
        controls = strip.map(ControlsPlacement.strip) ?? .floating
        // On the upright cover the controls sit beside the desktop. Let the
        // picture reach the top when only the rounded corners inset it.
        if isUprightCover, strip != nil, safeArea.top == 0 {
            pictureInsets.top = 0
        } else if size.width > size.height, let strip, safeArea.top == 0,
                  corners < Self.shallowestHousing,
                  coverOcclusions.contains(where: { $0.intersects(strip) && $0.minY >= strip.midY }) {
            // The cover has different radii at the two ends. When the home
            // indicator masks the lower corner measurement, use the Duo's
            // camera-end clearance in the opposite orientation.
            let coverCorner: CGFloat = 17.5
            pictureInsets.top = 0
            pictureInsets.bottom = cornerBottom > safeArea.bottom ? cornerBottom : coverCorner
        }
    }
}

/// Keep the picture, toolbar and handle on the same edge when the Dynamic
/// Island appears on the inner display. Remember the rounded corners for
/// the current size while the indicator obscures their measurement.
public struct InnerDisplayLayout {
    private var innerSize: CGSize?
    private var cornerTop: CGFloat = 0

    public init() {}

    public mutating func resolve(
        layout: SessionChromeLayout, size: CGSize, posture: DevicePosture?
    ) -> SessionChromeLayout {
        guard posture == .open || posture == .halfOpen else {
            innerSize = nil
            return layout
        }
        if innerSize != size {
            innerSize = size
            cornerTop = 0
        }
        let safe = layout.safeArea
        // The corner-adapted region can grow even when the ordinary
        // safe area stays at zero. A housing-sized inset is not a corner.
        if safe.top == 0,
           layout.pictureInsets.top < SessionChromeLayout.shallowestHousing {
            cornerTop = layout.pictureInsets.top
        }
        var result = layout
        result.pictureInsets = Viewport.Insets(top: cornerTop, left: 0, bottom: 0, right: 0)
        return result
    }
}

/// How a folding device is being held.
public enum HingePosture {
    /// Whether a hinge is open the way a laptop's is, with one half of the
    /// screen to lay flat and the other to stand up.
    ///
    /// "Partially open" by itself is not that: it is also what a hinge
    /// reports when the device is held open with the slightest bend in it,
    /// which is how most people hold one.
    ///
    /// - Parameters:
    ///   - isPartiallyOpen: Whether the hinge reports being between closed
    ///     and fully open.
    ///   - angle: The angle between the halves, 0 when closed. Degrees by
    ///     every sign; a reading no larger than a full turn in radians is
    ///     taken to be radians. Zero or less means the angle is not known,
    ///     and then the status is all there is to go by.
    ///   - wasLaptopLike: What the answer was for the reading before this
    ///     one. A hinge held at the edge of the range reads a little to
    ///     either side of it from one moment to the next, and the answer
    ///     must not change with every reading: once open like a laptop, it
    ///     stays that until it is clearly not.
    public static func isLaptopLike(
        isPartiallyOpen: Bool, angle: CGFloat, wasLaptopLike: Bool = false
    ) -> Bool {
        guard isPartiallyOpen else { return false }
        guard angle.isFinite, angle > 0 else { return true }
        let degrees = angle <= 2 * .pi ? angle * 180 / .pi : angle
        let range: ClosedRange<CGFloat> = wasLaptopLike ? 50...145 : 60...135
        return range.contains(degrees)
    }

    /// Whether a device held half open is being used as a laptop, with the
    /// fold running across the screen, and not as a book, with the fold
    /// running down it.
    ///
    /// The hinge says how far it is open but not which way it runs, so the
    /// shape of the screen says it. An iPhone Duo's fold runs down the middle
    /// of its inner screen when the screen is wider than it is tall, as it
    /// is on its side, and across it held upright.
    ///
    /// - Parameters:
    ///   - isHalfOpen: Whether the hinge is open the way a laptop's is, from
    ///     ``isLaptopLike(isPartiallyOpen:angle:wasLaptopLike:)``.
    ///   - size: The screen, or the part of it the session has.
    public static func isLaptop(isHalfOpen: Bool, size: CGSize) -> Bool {
        isHalfOpen && size.height > size.width
    }
}
