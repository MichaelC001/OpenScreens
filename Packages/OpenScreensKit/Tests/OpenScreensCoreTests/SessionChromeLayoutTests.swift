import CoreGraphics
import Foundation
import Testing
@testable import OpenScreensCore

@Suite("Session chrome layout")
struct SessionChromeLayoutTests {
    private func insets(_ top: CGFloat, _ left: CGFloat, _ bottom: CGFloat, _ right: CGFloat) -> Viewport.Insets {
        Viewport.Insets(top: top, left: left, bottom: bottom, right: right)
    }

    // MARK: The picture

    @Test func thePictureGoesDownToTheBottomOfTheScreen() {
        // An iPhone upright: a sensor housing at the top, the home indicator
        // at the bottom.
        let layout = SessionChromeLayout(size: CGSize(width: 402, height: 874), safeArea: insets(62, 0, 34, 0))
        #expect(layout.pictureInsets == insets(62, 0, 0, 0))
        #expect(layout.safeArea == insets(62, 0, 34, 0))
    }

    @Test func aStatusBarAloneIsNotStayedClearOf() {
        // An iPad: nothing at the top but the status bar, which is hidden.
        // Staying clear of it would mean one desktop for the screen with
        // the bar and another, a moment later, for the screen without.
        let layout = SessionChromeLayout(size: CGSize(width: 1032, height: 1376), safeArea: insets(24, 0, 20, 0))
        #expect(layout.pictureInsets == .zero)
        #expect(layout.controls == .floating)
    }

    @Test func aScreenWithNothingInItsWayIsAllPicture() {
        // An iPhone Duo's inner display.
        let layout = SessionChromeLayout(size: CGSize(width: 951, height: 669), safeArea: insets(0, 0, 34, 0))
        #expect(layout.pictureInsets == .zero)
        #expect(layout.controls == .floating)
    }

    @Test func anIslandOverlaysTheInnerDesktopWithoutMovingItsCorners() {
        let size = CGSize(width: 951, height: 669)
        for posture in [DevicePosture.open, .halfOpen] {
            var innerDisplay = InnerDisplayLayout()
            for safe in [insets(0, 0, 34, 84), insets(0, 0, 34, 0), insets(62, 0, 34, 0),
                         insets(0, 84, 34, 0), insets(0, 0, 34, 0)] {
                let layout = SessionChromeLayout(
                    size: size, safeArea: safe, cornerTop: max(16, safe.top))
                let resolved = innerDisplay.resolve(layout: layout, size: size, posture: posture)
                #expect(resolved.pictureInsets == insets(16, 0, 0, 0))
                #expect(resolved.safeArea == safe)
            }
        }
    }

    @Test func aLargerCornerRegionAloneDoesNotSqueezeTheDesktop() {
        var innerDisplay = InnerDisplayLayout()
        let size = CGSize(width: 951, height: 669)
        let normal = SessionChromeLayout(size: size, safeArea: insets(0, 0, 34, 0), cornerTop: 16)
        // The charging indicator on an open Duo changes only the corner region.
        for top: CGFloat in [16, 104 + 1.0 / 3, 119 + 2.0 / 3, 16] {
            let layout = SessionChromeLayout(size: size, safeArea: insets(0, 0, 34, 0), cornerTop: top)
            #expect(innerDisplay.resolve(layout: layout, size: size, posture: .open) == normal)
        }
    }

    @Test func aFoldOrRotationDoesNotReuseThePreviousCornerClearance() {
        var innerDisplay = InnerDisplayLayout()
        let wide = CGSize(width: 951, height: 669)
        let tall = CGSize(width: 669, height: 951)
        let inner = SessionChromeLayout(size: wide, safeArea: .zero, cornerTop: 16)
        let island = SessionChromeLayout(size: tall, safeArea: insets(62, 0, 34, 0), cornerTop: 62)
        #expect(innerDisplay.resolve(layout: inner, size: wide, posture: .open) == inner)
        #expect(innerDisplay.resolve(layout: island, size: tall, posture: .open).pictureInsets == .zero)
        for posture in [DevicePosture.folded, nil] {
            #expect(innerDisplay.resolve(layout: inner, size: wide, posture: .open) == inner)
            #expect(innerDisplay.resolve(layout: island, size: tall, posture: posture) == island)
        }
    }

    @Test func thePictureStartsBelowWhatTheScreensCornersCutInto() {
        // An iPhone Duo's inner display: nothing in the way at the top, but
        // corners that would take the Apple menu and the clock.
        let inner = SessionChromeLayout(
            size: CGSize(width: 951, height: 669), safeArea: insets(0, 0, 34, 0), cornerTop: 16)
        #expect(inner.pictureInsets == insets(16, 0, 0, 0))

        // Its cover display, with the strip down its side as well.
        let cover = SessionChromeLayout(
            size: CGSize(width: 466, height: 678), safeArea: insets(0, 0, 34, 84), cornerTop: 17.5)
        #expect(cover.pictureInsets == insets(17.5, 0, 0, 84))

        // A sensor housing is deeper than any corner: nothing changes.
        let phone = SessionChromeLayout(
            size: CGSize(width: 402, height: 874), safeArea: insets(62, 0, 34, 0), cornerTop: 62)
        #expect(phone.pictureInsets == insets(62, 0, 0, 0))
    }

    @Test func cornersAlreadyClearedByAStatusBarAskForNothingMore() {
        // An iPad whose status bar is still showing: the bar clears the
        // corners, and is about to be hidden. Not a reason to make a
        // desktop for the screen with the bar.
        let layout = SessionChromeLayout(
            size: CGSize(width: 1032, height: 1376), safeArea: insets(24, 0, 20, 0), cornerTop: 24)
        #expect(layout.pictureInsets == .zero)

        // Once it is hidden the corners are what is left.
        let hidden = SessionChromeLayout(
            size: CGSize(width: 1032, height: 1376), safeArea: insets(0, 0, 20, 0), cornerTop: 9.5)
        #expect(hidden.pictureInsets == insets(9.5, 0, 0, 0))
    }

    // MARK: Nothing the layout changes

    /// Version 1.1.0 showed the status bar where there was room for it. On
    /// a device where showing it changed what the screen kept clear, each
    /// layout undid the other and the app never came to rest. A session
    /// hides the bar whatever the screen, and so the layout has nothing to
    /// say about it: the same screen always gives the same layout.
    @Test func theSameScreenAlwaysGivesTheSameLayout() {
        let screens: [(CGSize, Viewport.Insets, CGFloat)] = [
            (CGSize(width: 402, height: 874), insets(62, 0, 34, 0), 62),
            (CGSize(width: 874, height: 402), insets(0, 62, 20, 62), 0),
            (CGSize(width: 466, height: 678), insets(0, 0, 34, 84), 17.5),
            (CGSize(width: 951, height: 669), insets(0, 0, 34, 0), 16),
            (CGSize(width: 1032, height: 1376), insets(0, 0, 20, 0), 9.5),
        ]
        for (size, safeArea, cornerTop) in screens {
            let first = SessionChromeLayout(size: size, safeArea: safeArea, cornerTop: cornerTop)
            let again = SessionChromeLayout(size: size, safeArea: safeArea, cornerTop: cornerTop)
            #expect(first == again)
            // And the picture never takes less room than the safe area
            // would have given it below the top.
            #expect(first.pictureInsets.bottom == 0)
            #expect(first.pictureInsets.left == safeArea.left)
            #expect(first.pictureInsets.right == safeArea.right)
        }
    }

    // MARK: The controls

    @Test func cameraMarginCanHoldGlassButNotButtons() {
        let top = CGRect(x: 12, y: 0, width: 60, height: 82)
        let bottom = CGRect(x: 12, y: 384, width: 60, height: 82)
        let padding = SessionChromeLayout.toolbarEndPadding
        let upper = SessionChromeLayout.cameraExclusion(top, top: 0, bottom: 12)
        let lower = SessionChromeLayout.cameraExclusion(bottom, top: 4, bottom: 0)
        #expect(upper.maxY + padding == top.maxY)
        #expect(lower.minY == bottom.minY + 4)
        #expect(lower.minY - padding <= bottom.minY)
        #expect(SessionChromeLayout.cameraExclusion(top, top: 0, bottom: 0) == top)
        for count in 7...9 {
            let row = SessionChromeLayout.toolbarRowHeight(height: 384, count: count)
            #expect(abs(row * CGFloat(count) + 2 * padding - 384) < 0.001)
        }
        #expect(SessionChromeLayout.toolbarRowHeight(height: 300, count: 9) == 38)
    }

    /// Nine with the one for Picture in Picture, which the Simulator never
    /// has. The one that ends the session is the last of them, and on most
    /// iPhones it was past the end of the bar.
    @Test func everyButtonOfTheToolbarIsInViewOnAnyIPhone() {
        let needed = 9 * SessionChromeLayout.closestToolbarButton + 2 * SessionChromeLayout.toolbarEndPadding
        // Upright, over the picture and ten points from each of its sides.
        for width in [375.0, 390, 393, 402, 420, 430, 440] {
            #expect(needed <= width - 20, "\(width) points wide")
        }
        // On its side, in the strip where the sensors would be. Phones with
        // a narrower screen have none, and the whole width for the toolbar.
        for height in [393.0, 402, 420, 430, 440] {
            let strip = CGRect(x: 0, y: 0, width: 62, height: height)
            let toolbar = SessionChromeLayout.toolbarFrame(in: strip, avoiding: [])
            #expect(needed <= toolbar.height, "\(height) points high")
        }
    }

    @Test func foldedLandscapeCornerClearanceFollowsTheCameraEnd() {
        let size = CGSize(width: 678, height: 466)
        let safe = insets(0, 0, 34, 84)
        let bottom = CGRect(x: 606, y: 376, width: 60, height: 90)
        let top = CGRect(x: 12, y: 0, width: 60, height: 90)
        let down = SessionChromeLayout(size: size, safeArea: safe, cornerTop: 2,
                                       cornerBottom: 34, coverOcclusions: [bottom])
        #expect(down.pictureInsets == insets(0, 0, 17.5, 84))
        #expect(down.controls == SessionChromeLayout(size: size, safeArea: safe).controls)
        let up = SessionChromeLayout(size: size, safeArea: insets(0, 84, 34, 0), cornerTop: 17.5,
                                     coverOcclusions: [top])
        #expect(up.pictureInsets == insets(17.5, 84, 0, 0))
        #expect(down.pictureInsets.bottom == up.pictureInsets.top)
        let measured = SessionChromeLayout(size: size, safeArea: insets(0, 0, 0, 84),
                                           cornerTop: 0, cornerBottom: 18, coverOcclusions: [bottom])
        #expect(measured.pictureInsets == insets(0, 0, 18, 84))
        let housing = SessionChromeLayout(size: size, safeArea: insets(62, 0, 34, 84),
                                          cornerTop: 62, coverOcclusions: [bottom])
        #expect(housing.pictureInsets == insets(62, 0, 0, 84))
    }

    @Test func cameraMovesTheToolbarInBothFoldedLandscapeOrientations() {
        let left = CGRect(x: 0, y: 0, width: 84, height: 466)
        let right = CGRect(x: 594, y: 0, width: 84, height: 466)
        let top = CGRect(x: 12, y: 0, width: 60, height: 90)
        let bottom = CGRect(x: 606, y: 376, width: 60, height: 90)
        #expect(SessionChromeLayout.toolbarFrame(in: left, avoiding: [top])
            == CGRect(x: 0, y: 90, width: 84, height: 368))
        #expect(SessionChromeLayout.toolbarFrame(in: right, avoiding: [bottom])
            == CGRect(x: 594, y: 8, width: 84, height: 368))
        #expect(SessionChromeLayout.toolbarFrame(in: left, avoiding: [bottom]) == left.insetBy(dx: 0, dy: 22))
        #expect(SessionChromeLayout.toolbarFrame(in: right, avoiding: []) == right.insetBy(dx: 0, dy: 22))
    }

    @Test func toolbarUsesTheLongestClearSpanBetweenOverlappingRegions() {
        let strip = CGRect(x: 0, y: 0, width: 84, height: 466)
        let frames = [CGRect(x: 0, y: 310, width: 60, height: 60),
                      CGRect(x: 20, y: 70, width: 40, height: 40),
                      CGRect(x: 20, y: 30, width: 40, height: 60)]
        #expect(SessionChromeLayout.toolbarFrame(in: strip, avoiding: frames)
            == CGRect(x: 0, y: 110, width: 84, height: 200))
        #expect(SessionChromeLayout.toolbarFrame(in: strip, avoiding: [strip]).isEmpty)
    }

    @Test func theControlsStandInAStripThePictureCannotUse() {
        // An iPhone Duo's cover display keeps a strip clear down its right.
        let layout = SessionChromeLayout(size: CGSize(width: 466, height: 678), safeArea: insets(0, 0, 34, 84))
        #expect(layout.controls == .strip(CGRect(x: 382, y: 0, width: 84, height: 678)))
        #expect(layout.pictureInsets == insets(0, 0, 0, 84))
    }

    @Test func uprightCoverUsesTheTopEdgeWhenControlsAreBesideTheDesktop() {
        let size = CGSize(width: 466, height: 678)
        let safe = insets(0, 0, 34, 84)
        let layout = SessionChromeLayout(
            size: size, safeArea: safe, cornerTop: 17.5, isUprightCover: true)
        #expect(layout.pictureInsets == insets(0, 0, 0, 84))
        #expect(layout.controls == .strip(CGRect(x: 382, y: 0, width: 84, height: 678)))
        #expect(layout.safeArea == safe)

        let floating = SessionChromeLayout(
            size: size, safeArea: insets(0, 0, 34, 0), cornerTop: 17.5, isUprightCover: true)
        #expect(floating.controls == .floating)
        #expect(floating.pictureInsets.top == 17.5)

        let housing = SessionChromeLayout(
            size: size, safeArea: insets(62, 0, 34, 84), cornerTop: 62, isUprightCover: true)
        #expect(housing.pictureInsets.top == 62)
    }

    @Test func aStripOnTheLeftIsFoundToo() {
        let layout = SessionChromeLayout(size: CGSize(width: 466, height: 678), safeArea: insets(0, 84, 34, 0))
        #expect(layout.controls == .strip(CGRect(x: 0, y: 0, width: 84, height: 678)))
    }

    @Test func onItsSideThePhonesControlsTakeTheSideWithoutTheSensors() {
        let size = CGSize(width: 874, height: 402)
        let safeArea = insets(0, 62, 20, 62)
        let sensorsLeft = SessionChromeLayout(size: size, safeArea: safeArea, sensorSide: .left)
        #expect(sensorsLeft.controls == .strip(CGRect(x: 812, y: 0, width: 62, height: 402)))

        let sensorsRight = SessionChromeLayout(size: size, safeArea: safeArea, sensorSide: .right)
        #expect(sensorsRight.controls == .strip(CGRect(x: 0, y: 0, width: 62, height: 402)))

        // Not knowing which side they are on is no reason to cover the
        // picture.
        let unknown = SessionChromeLayout(size: size, safeArea: safeArea)
        #expect(unknown.controls == .strip(CGRect(x: 812, y: 0, width: 62, height: 402)))
        #expect(unknown.pictureInsets == insets(0, 62, 0, 62))
    }

    @Test func aStripTooNarrowOrTooShortIsNotUsed() {
        // The margins of an older phone on its side.
        let narrow = SessionChromeLayout(size: CGSize(width: 844, height: 390), safeArea: insets(0, 47, 21, 47))
        #expect(narrow.controls == .floating)

        let short = SessionChromeLayout(
            size: CGSize(width: 466, height: 200), safeArea: insets(0, 0, 34, 84))
        #expect(short.controls == .floating)
    }
}

@Suite("Hinge posture")
struct HingePostureTests {
    @Test func aClosedOrFlatDeviceIsNotALaptop() {
        #expect(!HingePosture.isLaptopLike(isPartiallyOpen: false, angle: 0))
        #expect(!HingePosture.isLaptopLike(isPartiallyOpen: false, angle: 100))
        #expect(!HingePosture.isLaptopLike(isPartiallyOpen: false, angle: 180))
    }

    @Test(arguments: [60.0, 75, 90, 110, 135])
    func halfOpenIsALaptop(degrees: Double) {
        #expect(HingePosture.isLaptopLike(isPartiallyOpen: true, angle: degrees))
    }

    @Test(arguments: [12.0, 40, 59, 136, 150, 165, 179])
    func nearlyShutOrNearlyFlatIsNot(degrees: Double) {
        // Held open with a slight bend, a device reports itself partially
        // open; that is someone holding a tablet, not using a laptop.
        #expect(!HingePosture.isLaptopLike(isPartiallyOpen: true, angle: degrees))
    }

    @Test func anAngleInRadiansIsUnderstood() {
        let upright = CGFloat.pi / 2
        let nearlyFlat = CGFloat.pi * 0.95
        #expect(HingePosture.isLaptopLike(isPartiallyOpen: true, angle: upright))
        #expect(!HingePosture.isLaptopLike(isPartiallyOpen: true, angle: nearlyFlat))
    }

    /// A hinge held at the edge of the range reads to either side of it
    /// from one moment to the next.
    @Test func aHingeAtTheEdgeOfTheRangeDoesNotFlicker() {
        var isLaptop = false
        var changes = 0
        for degrees in [133.0, 136, 134, 137, 135, 138, 134, 139, 133, 140] {
            let now = HingePosture.isLaptopLike(
                isPartiallyOpen: true, angle: degrees, wasLaptopLike: isLaptop)
            if now != isLaptop { changes += 1 }
            isLaptop = now
        }
        #expect(isLaptop)
        #expect(changes == 1)

        // Opened flat, or shut, it stops being one.
        let flat = HingePosture.isLaptopLike(isPartiallyOpen: true, angle: 150, wasLaptopLike: true)
        let shut = HingePosture.isLaptopLike(isPartiallyOpen: true, angle: 40, wasLaptopLike: true)
        let notPartial = HingePosture.isLaptopLike(isPartiallyOpen: false, angle: 100, wasLaptopLike: true)
        #expect(!flat)
        #expect(!shut)
        #expect(!notPartial)
        // And not having been one, it does not become one from further off.
        let from140 = HingePosture.isLaptopLike(isPartiallyOpen: true, angle: 140, wasLaptopLike: false)
        #expect(!from140)
    }

    @Test func withoutAnAngleTheStatusDecides() {
        #expect(HingePosture.isLaptopLike(isPartiallyOpen: true, angle: 0))
        #expect(HingePosture.isLaptopLike(isPartiallyOpen: true, angle: .nan))
        #expect(HingePosture.isLaptopLike(isPartiallyOpen: true, angle: -1))
    }

    /// An iPhone Duo's inner screen is 669 by 951 points held upright, and
    /// its fold then runs across it: half open, that is a laptop. On its
    /// side, 951 by 669, the fold runs down the middle, and half open it is
    /// a book. These used to be the other way round.
    @Test func aDuoUprightIsALaptopAndOnItsSideABook() {
        let upright = CGSize(width: 669, height: 951)
        let onItsSide = CGSize(width: 951, height: 669)
        #expect(HingePosture.isLaptop(isHalfOpen: true, size: upright))
        #expect(!HingePosture.isLaptop(isHalfOpen: true, size: onItsSide))
        // Open flat, or shut on its cover screen, it is neither.
        #expect(!HingePosture.isLaptop(isHalfOpen: false, size: upright))
        #expect(!HingePosture.isLaptop(isHalfOpen: false, size: CGSize(width: 466, height: 678)))
    }
}

@Suite("Flip-flop guard")
struct FlipFlopGuardTests {
    private let portrait = SessionChromeLayout(
        size: CGSize(width: 466, height: 678),
        safeArea: Viewport.Insets(top: 0, left: 0, bottom: 34, right: 84))
    private let other = SessionChromeLayout(
        size: CGSize(width: 466, height: 678),
        safeArea: Viewport.Insets(top: 54, left: 0, bottom: 34, right: 0))
    private let landscape = SessionChromeLayout(
        size: CGSize(width: 874, height: 402),
        safeArea: Viewport.Insets(top: 0, left: 62, bottom: 20, right: 62))

    /// What version 1.1.0 did on a device it had not been tried on: two
    /// layouts, each of which brought the other back, in one unbroken run
    /// on the main thread. However long that goes on, only a handful of
    /// changes may come of it.
    @Test func twoLayoutsUndoingEachOtherAreStopped() {
        var flipFlop = FlipFlopGuard<SessionChromeLayout>()
        var current: SessionChromeLayout?
        var changes = 0
        var time: TimeInterval = 100
        for pass in 0..<10_000 {
            let wanted = pass.isMultiple(of: 2) ? portrait : other
            if flipFlop.admits(wanted, replacing: current, at: time) {
                current = wanted
                changes += 1
            }
            time += 0.0002
        }
        // Two seconds of it, and all but the first moments of them held.
        #expect(changes <= 6)
    }

    /// And if whatever set them against each other is still there when the
    /// hold is over, it is stopped again, as often as it takes.
    @Test func anOscillationThatGoesOnIsStoppedEveryTime() {
        var flipFlop = FlipFlopGuard<SessionChromeLayout>()
        var current: SessionChromeLayout?
        var changes = 0
        var time: TimeInterval = 0
        // A minute of a change wanted sixty times a second.
        for pass in 0..<3600 {
            let wanted = pass.isMultiple(of: 2) ? portrait : other
            if flipFlop.admits(wanted, replacing: current, at: time) {
                current = wanted
                changes += 1
            }
            time += 1.0 / 60
        }
        #expect(changes < 100)
    }

    @Test func aLayoutThatIsAlreadyInPlaceChangesNothing() {
        var flipFlop = FlipFlopGuard<SessionChromeLayout>()
        let first = flipFlop.admits(portrait, replacing: nil, at: 0)
        let again = flipFlop.admits(portrait, replacing: portrait, at: 0.1)
        #expect(first)
        #expect(!again)
    }

    /// Turning a device on its side and back is a layout returning, too.
    @Test func turningADeviceOverAndBackIsLetThrough() {
        var flipFlop = FlipFlopGuard<SessionChromeLayout>()
        var current: SessionChromeLayout?
        var time: TimeInterval = 0
        var refused = 0
        for turn in 0..<40 {
            let wanted = turn.isMultiple(of: 2) ? portrait : landscape
            if flipFlop.admits(wanted, replacing: current, at: time) {
                current = wanted
            } else {
                refused += 1
            }
            // Nobody turns a device over more than once or so a second.
            time += 0.8
        }
        #expect(refused == 0)
        #expect(current == landscape)
    }

    @Test func valuesThatDoNotComeBackAreNeverHeld() {
        var flipFlop = FlipFlopGuard<Int>()
        var current: Int?
        var refused = 0
        for value in 0..<1000 {
            if flipFlop.admits(value, replacing: current, at: Double(value) * 0.001) {
                current = value
            } else {
                refused += 1
            }
        }
        #expect(refused == 0)
    }

    @Test func aHoldEnds() {
        var flipFlop = FlipFlopGuard<Int>(tolerance: 1, window: 2, hold: 5)
        var current: Int?
        var time: TimeInterval = 0
        var admitted: [Bool] = []
        for value in [1, 2, 1, 2] {
            let result = flipFlop.admits(value, replacing: current, at: time)
            if result { current = value }
            admitted.append(result)
            time += 0.01
        }
        // 1, 2, back to 1 once, and then no more.
        #expect(admitted == [true, true, true, false])
        let duringHold = flipFlop.admits(2, replacing: current, at: 3)
        #expect(!duringHold)
        let afterHold = flipFlop.admits(2, replacing: current, at: 6)
        #expect(afterHold)
    }
}
