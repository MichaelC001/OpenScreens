import XCTest
@testable import rootshellVNC

/// What is done about pictures that come and are not shown.
final class VideoStreamWatchTests: XCTestCase {
    private let second: UInt64 = 1_000_000_000

    func testAStillDesktopIsLeftAlone() {
        var watch = VideoStreamWatch(coversTheStart: true)
        for tick in 1...600 {
            XCTAssertEqual(
                watch.observe(arrived: 40, submitted: 40, shown: 40, nowNanos: UInt64(tick) * second / 4),
                .none)
        }
    }

    func testAPictureLostBeforeALongPauseIsForgotten() {
        // The last picture before the desktop went still could not be made.
        // Half a minute later something moves, and the first picture of that
        // is seen on its way to the decoder.
        var watch = VideoStreamWatch(coversTheStart: false)
        XCTAssertEqual(watch.observe(arrived: 10, submitted: 10, shown: 10, nowNanos: second), .none)
        for tick in 1...120 {
            XCTAssertEqual(
                watch.observe(
                    arrived: 11, submitted: 10, shown: 10, nowNanos: second + UInt64(tick) * second / 4),
                .none)
        }
        XCTAssertEqual(
            watch.observe(arrived: 12, submitted: 11, shown: 10, nowNanos: 31 * second + second / 4), .none)
        XCTAssertEqual(
            watch.observe(arrived: 27, submitted: 26, shown: 25, nowNanos: 31 * second + second / 2), .none)
    }

    func testAPictureThatIsShownNowAndThenIsLeftAlone() {
        // A network that loses most pictures, but not all of them.
        var watch = VideoStreamWatch(coversTheStart: true)
        for tick in 1...600 {
            XCTAssertNotEqual(
                watch.observe(
                    arrived: UInt64(tick * 15), submitted: UInt64(tick),
                    shown: UInt64(tick / 4), nowNanos: UInt64(tick) * second / 4),
                .askForNewStream)
        }
    }

    func testPicturesThatAreNotGivenToTheDecoderAreNoticed() {
        // None of them can be made, so none is given to the decoder. Watching
        // only what the decoder is given, nothing seemed to be wrong.
        var watch = VideoStreamWatch(coversTheStart: false)
        XCTAssertEqual(watch.observe(arrived: 10, submitted: 10, shown: 10, nowNanos: second), .none)
        var actions: [VideoStreamWatch.Action] = []
        for tick in 1...16 {
            actions.append(watch.observe(
                arrived: 10 + UInt64(tick * 15), submitted: 10, shown: 10,
                nowNanos: second + UInt64(tick) * second / 4))
        }
        XCTAssertEqual(actions.filter { $0 == .askForNewStream }.count, 1, "it is asked for once")
        XCTAssertEqual(actions.firstIndex(of: .askForNewStream), 8, "after two seconds")
        XCTAssertFalse(actions.contains(.rebuildDecoder), "the decoder has done nothing wrong")
    }

    func testADecoderThatGivesNothingBackIsMadeAgainFirst() {
        var watch = VideoStreamWatch(coversTheStart: false)
        XCTAssertEqual(watch.observe(arrived: 10, submitted: 10, shown: 10, nowNanos: second), .none)
        var actions: [VideoStreamWatch.Action] = []
        for tick in 1...12 {
            let count = 10 + UInt64(tick * 15)
            actions.append(watch.observe(
                arrived: count, submitted: count, shown: 10, nowNanos: second + UInt64(tick) * second / 4))
        }
        XCTAssertEqual(actions.filter { $0 != .none }, [.rebuildDecoder, .askForNewStream])
    }

    func testTheStartOfTheFirstDisplayIsLeftToItsOwnWatchdog() {
        var first = VideoStreamWatch(coversTheStart: false)
        var other = VideoStreamWatch(coversTheStart: true)
        var actions: ([VideoStreamWatch.Action], [VideoStreamWatch.Action]) = ([], [])
        for tick in 1...12 {
            let count = UInt64(tick * 15)
            let now = UInt64(tick) * second / 4
            actions.0.append(first.observe(arrived: count, submitted: 0, shown: 0, nowNanos: now))
            actions.1.append(other.observe(arrived: count, submitted: 0, shown: 0, nowNanos: now))
        }
        XCTAssertFalse(actions.0.contains(.askForNewStream))
        XCTAssertTrue(actions.1.contains(.askForNewStream))
    }

    func testWhatCameWhileTheAppWasPutAwayIsNotCounted() {
        var watch = VideoStreamWatch(coversTheStart: false)
        XCTAssertEqual(watch.observe(arrived: 10, submitted: 10, shown: 10, nowNanos: second), .none)
        XCTAssertEqual(watch.observe(arrived: 20, submitted: 10, shown: 10, nowNanos: 2 * second), .none)
        watch.startAgain()
        // Back after a minute, with the first picture to come not shown yet.
        XCTAssertEqual(watch.observe(arrived: 900, submitted: 10, shown: 10, nowNanos: 62 * second), .none)
        XCTAssertEqual(watch.observe(arrived: 901, submitted: 11, shown: 11, nowNanos: 63 * second), .none)
    }
}
