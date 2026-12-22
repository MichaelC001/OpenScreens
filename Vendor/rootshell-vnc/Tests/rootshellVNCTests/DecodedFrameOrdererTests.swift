import CoreMedia
import CoreVideo
import XCTest
@testable import RFBRendering

final class DecodedFrameOrdererTests: XCTestCase {
    func testOutOfOrderCallbacksAreReleasedInSubmissionOrder() throws {
        let received = LockedSources()
        let orderer = VideoStreamManager.DecodedFrameOrderer { _, source, _ in
            received.append(source)
        }
        let pixelBuffer = try makePixelBuffer()

        orderer.submit(
            pixelBuffer: pixelBuffer,
            pts: CMTime(value: 3_000, timescale: 90_000),
            ssrc: 11)
        XCTAssertEqual(received.values, [])

        orderer.submit(
            pixelBuffer: pixelBuffer,
            pts: CMTime(value: 0, timescale: 90_000),
            ssrc: 10)
        XCTAssertEqual(received.values, [10, 11])
    }

    func testSparseOutputSkipsMissingFrameAfterBoundedHold() throws {
        let deliveredSecond = expectation(description: "newer sparse frame delivered")
        let received = LockedSources()
        let orderer = VideoStreamManager.DecodedFrameOrderer { _, source, _ in
            received.append(source)
            if source == 2 { deliveredSecond.fulfill() }
        }
        let pixelBuffer = try makePixelBuffer()

        orderer.submit(
            pixelBuffer: pixelBuffer,
            pts: CMTime(value: 0, timescale: 90_000),
            ssrc: 0)
        orderer.submit(
            pixelBuffer: pixelBuffer,
            pts: CMTime(value: 6_000, timescale: 90_000),
            ssrc: 2)

        wait(for: [deliveredSecond], timeout: 1)
        XCTAssertEqual(received.values, [0, 2])
    }

    /// A stand-in is decoded only to be made from, and gives no picture.
    /// The pictures after it used to wait a tenth of a second for it.
    func testAFrameThatGivesNoPictureHoldsNothingBack() throws {
        let received = LockedSources()
        let orderer = VideoStreamManager.DecodedFrameOrderer { _, source, _ in
            received.append(source)
        }
        let pixelBuffer = try makePixelBuffer()

        orderer.submit(pixelBuffer: pixelBuffer, pts: Self.pts(0), ssrc: 0)
        orderer.skip(pts: Self.pts(1))
        orderer.submit(pixelBuffer: pixelBuffer, pts: Self.pts(2), ssrc: 2)
        XCTAssertEqual(received.values, [0, 2])

        // Told ahead of time, as a stand-in is.
        orderer.skip(pts: Self.pts(4))
        orderer.submit(pixelBuffer: pixelBuffer, pts: Self.pts(5), ssrc: 5)
        XCTAssertEqual(received.values, [0, 2])
        orderer.submit(pixelBuffer: pixelBuffer, pts: Self.pts(3), ssrc: 3)
        XCTAssertEqual(received.values, [0, 2, 3, 5])

        // Told twice, by the stand-in and by the decoder, it is still one.
        orderer.skip(pts: Self.pts(4))
        orderer.submit(pixelBuffer: pixelBuffer, pts: Self.pts(6), ssrc: 6)
        XCTAssertEqual(received.values, [0, 2, 3, 5, 6])
    }

    /// A decoder made again in the middle of a stream starts where the
    /// stream is, and its first picture is not held back waiting for the
    /// stream's first.
    func testADecoderMadeAgainStartsWhereTheStreamIs() throws {
        let received = LockedSources()
        let ordinals = LockedSources()
        let orderer = VideoStreamManager.DecodedFrameOrderer(
            callback: { _, source, ordinal in
                received.append(source)
                ordinals.append(UInt32(ordinal))
            },
            firstIndex: 40)
        let pixelBuffer = try makePixelBuffer()

        orderer.submit(pixelBuffer: pixelBuffer, pts: Self.pts(40), ssrc: 1)
        orderer.submit(pixelBuffer: pixelBuffer, pts: Self.pts(41), ssrc: 1)
        XCTAssertEqual(received.values, [1, 1])
        XCTAssertEqual(ordinals.values, [40, 41])
    }

    /// VideoToolbox hands pictures over on its own threads, and a picture
    /// waited for too long is given up on by a timer on another. A picture
    /// released while the one before it was still being handed over got to
    /// the screen first, and the older one then replaced it.
    func testAPictureIsNotHandedOverWhileTheOneBeforeItStillIs() throws {
        let received = LockedSources()
        let firstIsBeingHandedOver = DispatchSemaphore(value: 0)
        let secondWasSubmitted = DispatchSemaphore(value: 0)
        let orderer = VideoStreamManager.DecodedFrameOrderer { _, source, _ in
            if source == 0 {
                firstIsBeingHandedOver.signal()
                _ = secondWasSubmitted.wait(timeout: .now() + 5)
            }
            received.append(source)
        }
        let picture = SharedPicture(buffer: try makePixelBuffer())
        let bothAreDone = expectation(description: "both pictures were handed over")
        bothAreDone.expectedFulfillmentCount = 2

        DispatchQueue.global().async {
            orderer.submit(pixelBuffer: picture.buffer, pts: Self.pts(0), ssrc: 0)
            bothAreDone.fulfill()
        }
        XCTAssertEqual(firstIsBeingHandedOver.wait(timeout: .now() + 5), .success)
        DispatchQueue.global().async {
            orderer.submit(pixelBuffer: picture.buffer, pts: Self.pts(1), ssrc: 1)
            secondWasSubmitted.signal()
            bothAreDone.fulfill()
        }

        wait(for: [bothAreDone], timeout: 12)
        XCTAssertEqual(received.values, [0, 1])
    }

    private static func pts(_ ordinal: Int64) -> CMTime {
        CMTime(value: ordinal * 3_000, timescale: 90_000)
    }

    private func makePixelBuffer() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            2,
            2,
            kCVPixelFormatType_32BGRA,
            nil,
            &buffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        return try XCTUnwrap(buffer)
    }
}

private final class LockedSources: @unchecked Sendable {
    private let lock = NSLock()
    private var sources: [UInt32] = []

    func append(_ source: UInt32) {
        lock.lock()
        sources.append(source)
        lock.unlock()
    }

    var values: [UInt32] {
        lock.lock()
        defer { lock.unlock() }
        return sources
    }
}

private struct SharedPicture: @unchecked Sendable {
    let buffer: CVPixelBuffer
}
