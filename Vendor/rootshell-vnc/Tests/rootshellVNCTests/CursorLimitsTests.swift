import CoreGraphics
import RFBProtocol
import XCTest
@testable import RFBRendering

/// What a server sends as the shape of the pointer, which it can make as
/// large and as many as it likes.
final class CursorLimitsTests: XCTestCase {
    private func cursor(width: Int, height: Int, isVisible: (Int, Int) -> Bool) -> RemoteCursor? {
        let rowBytes = (width + 7) / 8
        var data = Data(count: width * height * 4 + rowBytes * height)
        for y in 0..<height {
            for x in 0..<width where isVisible(x, y) {
                data[width * height * 4 + y * rowBytes + x / 8] |= 0x80 >> UInt8(x % 8)
            }
        }
        let rect = FramebufferRect(
            x: 2, y: 3, width: UInt16(width), height: UInt16(height), encoding: .cursor)
        guard case .shape(let cursor) = RemoteCursorDecoder.decode(
            rect: rect, data: data, pixelFormat: .bgra8888) else { return nil }
        return cursor
    }

    private func elementCount(of path: CGPath) -> Int {
        var count = 0
        path.applyWithBlock { _ in count += 1 }
        return count
    }

    func testAPointerIsOutlinedPixelByPixel() throws {
        // A frame of one pixel around nothing.
        let shape = try XCTUnwrap(cursor(width: 8, height: 8) { x, y in
            x == 0 || y == 0 || x == 7 || y == 7
        })
        XCTAssertEqual(shape.shapePath.boundingBoxOfPath, CGRect(x: -2, y: -3, width: 8, height: 8))
        XCTAssertTrue(shape.shapePath.contains(CGPoint(x: -1.5, y: 0.5)))
        XCTAssertFalse(shape.shapePath.contains(CGPoint(x: 1.5, y: 0.5)))
    }

    /// Every other pixel is visible, so each is a rectangle of the outline.
    /// Half a million of them took 150 MB.
    func testAPictureSentAsAPointerHasABoxForAnOutline() throws {
        let shape = try XCTUnwrap(cursor(width: 1_024, height: 1_024) { x, _ in x % 2 == 0 })
        XCTAssertLessThan(elementCount(of: shape.shapePath), 10)
        XCTAssertEqual(shape.shapePath.boundingBoxOfPath, CGRect(x: -2, y: -3, width: 1_023, height: 1_024))
    }

    func testWhatIsTooLargeToBeAPointerIsRefused() {
        XCTAssertNil(cursor(width: 1_100, height: 1_000) { _, _ in true })
        // A Mac's own kind, which is packed: 2048 by 2048 of nothing.
        var record = Data([0, 0, 0, 1, 0, 0, 0, 13])
        record.append(contentsOf: [120, 156, 99, 96, 248, 207, 0, 65, 0, 14, 251, 2, 254])
        XCTAssertNil(RemoteCursorDecoder.decodeAppleCursorRecord(
            rect: FramebufferRect(x: 0, y: 0, width: 2_048, height: 2_048, encoding: .unknown(1104)),
            data: record))
    }

    /// The Mac may ask for any of them again, so they are kept, but not
    /// without end. The one that was shown longest ago goes first.
    func testShapesAreKeptUpToALimit() throws {
        let large = try XCTUnwrap(cursor(width: 1_024, height: 1_024) { _, _ in true })
        var cache = CursorCache()
        for identifier in UInt32(0)..<64 {
            cache.store(large, as: identifier)
            // The first one is shown again and again.
            XCTAssertNotNil(cache.cursor(0), "after \(identifier)")
        }
        XCTAssertLessThanOrEqual(cache.memorySize, CursorCache.maximumMemorySize)
        XCTAssertNotNil(cache.cursor(63))
        XCTAssertNil(cache.cursor(1))
    }

    func testTheShapesOfADayAreAllKept() throws {
        let usual = try XCTUnwrap(cursor(width: 64, height: 64) { x, y in x <= y })
        var cache = CursorCache()
        for identifier in UInt32(0)..<1_000 { cache.store(usual, as: identifier) }
        for identifier in UInt32(0)..<1_000 { XCTAssertNotNil(cache.cursor(identifier)) }
    }

    /// A shape sent again under the same number takes the place of the first.
    func testAShapeThatIsReplacedIsCountedOnce() throws {
        let usual = try XCTUnwrap(cursor(width: 64, height: 64) { x, y in x <= y })
        var cache = CursorCache()
        for _ in 0..<100 { cache.store(usual, as: 7) }
        XCTAssertEqual(cache.memorySize, usual.memorySize)
    }
}
