import XCTest
@testable import rootshellVNC

final class DecodeOutputStallDetectorTests: XCTestCase {
    func testStaticStreamDoesNotLookStalled() {
        var detector = DecodeOutputStallDetector(
            stallThresholdNanos: 100,
            recoveryCooldownNanos: 200)

        XCTAssertFalse(detector.observe(
            submittedFrameCount: 0,
            deliveredFrameCount: 0,
            nowNanos: 1_000))
        XCTAssertFalse(detector.observe(
            submittedFrameCount: 0,
            deliveredFrameCount: 0,
            nowNanos: 10_000))
    }

    func testContinuingSubmissionsWithoutOutputTriggerRecovery() {
        var detector = DecodeOutputStallDetector(
            stallThresholdNanos: 100,
            recoveryCooldownNanos: 200)

        XCTAssertFalse(detector.observe(
            submittedFrameCount: 1,
            deliveredFrameCount: 0,
            nowNanos: 1_000))
        XCTAssertFalse(detector.observe(
            submittedFrameCount: 2,
            deliveredFrameCount: 0,
            nowNanos: 1_099))
        XCTAssertTrue(detector.observe(
            submittedFrameCount: 3,
            deliveredFrameCount: 0,
            nowNanos: 1_100))
        XCTAssertFalse(detector.observe(
            submittedFrameCount: 4,
            deliveredFrameCount: 0,
            nowNanos: 1_200))
        XCTAssertTrue(detector.observe(
            submittedFrameCount: 5,
            deliveredFrameCount: 0,
            nowNanos: 1_300))
    }

    func testAPictureAfterAPauseIsGivenTimeToBeShown() {
        var detector = DecodeOutputStallDetector(
            stallThresholdNanos: 100,
            recoveryCooldownNanos: 200)

        // The last picture before the desktop went quiet is never shown.
        XCTAssertFalse(detector.observe(
            submittedFrameCount: 1,
            deliveredFrameCount: 0,
            nowNanos: 1_000))
        for now in stride(from: UInt64(1_025), through: 9_000, by: 25) {
            XCTAssertFalse(detector.observe(
                submittedFrameCount: 1,
                deliveredFrameCount: 0,
                nowNanos: now))
        }
        // The next one is seen before it is.
        XCTAssertFalse(detector.observe(
            submittedFrameCount: 2,
            deliveredFrameCount: 0,
            nowNanos: 9_025))
        XCTAssertFalse(detector.observe(
            submittedFrameCount: 3,
            deliveredFrameCount: 1,
            nowNanos: 9_050))

        // And pictures that keep coming after a pause, with none of them
        // shown, are a stall as soon as they would have been without one.
        for (index, now) in stride(from: UInt64(20_000), to: 20_100, by: 25).enumerated() {
            XCTAssertFalse(detector.observe(
                submittedFrameCount: 4 + UInt64(index),
                deliveredFrameCount: 1,
                nowNanos: now))
        }
        XCTAssertTrue(detector.observe(
            submittedFrameCount: 9,
            deliveredFrameCount: 1,
            nowNanos: 20_100))
    }

    func testOutputProgressClearsStallWindow() {
        var detector = DecodeOutputStallDetector(
            stallThresholdNanos: 100,
            recoveryCooldownNanos: 200)

        XCTAssertFalse(detector.observe(
            submittedFrameCount: 1,
            deliveredFrameCount: 0,
            nowNanos: 1_000))
        XCTAssertFalse(detector.observe(
            submittedFrameCount: 2,
            deliveredFrameCount: 1,
            nowNanos: 1_100))
        XCTAssertFalse(detector.observe(
            submittedFrameCount: 3,
            deliveredFrameCount: 1,
            nowNanos: 1_200))
        XCTAssertFalse(detector.observe(
            submittedFrameCount: 4,
            deliveredFrameCount: 1,
            nowNanos: 1_299))
        XCTAssertTrue(detector.observe(
            submittedFrameCount: 5,
            deliveredFrameCount: 1,
            nowNanos: 1_300))
    }
}
