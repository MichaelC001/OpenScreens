import Crypto
import Foundation
import Testing
@testable import RDP

private func hex(_ string: String) -> Data { Data(hex: string)! }
private func sha256(_ bytes: [UInt8]) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }

@Suite("Planar codec")
struct PlanarTests {

    /// A picture with gradients, edges and noise: every kind of run.
    static func picture(width: Int, height: Int) -> [UInt8] {
        var generator = SplitMix(seed: 7)
        var bgra = [UInt8](repeating: 0xFF, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                if x < width / 3 {
                    bgra[o] = UInt8((x * 7) & 0xFF); bgra[o + 1] = UInt8((y * 5) & 0xFF); bgra[o + 2] = UInt8((x + y) & 0xFF)
                } else if x < 2 * width / 3 {
                    let on = (x / 4 + y / 4) % 2 == 0
                    bgra[o] = on ? 0x10 : 0xF0; bgra[o + 1] = on ? 0x20 : 0xE0; bgra[o + 2] = on ? 0x30 : 0xD0
                } else {
                    bgra[o] = UInt8.random(in: 0...255, using: &generator)
                    bgra[o + 1] = UInt8.random(in: 0...255, using: &generator)
                    bgra[o + 2] = UInt8.random(in: 0...255, using: &generator)
                }
            }
        }
        return bgra
    }

    @Test(arguments: [(64, 64), (13, 7), (1, 1), (100, 3)])
    func whatIsEncodedDecodesToTheSamePicture(size: (Int, Int)) throws {
        let (width, height) = size
        let original = Self.picture(width: width, height: height)
        for bottomUp in [true, false] {
            let encoded = PlanarCodec.encode(bgra: original, width: width, height: height, bottomUp: bottomUp)
            let decoded = try PlanarCodec.decode(Data(encoded), width: width, height: height, bottomUp: bottomUp)
            #expect(decoded == original)
        }
    }

    @Test func rawPlanesAreReadAsTheyAre() throws {
        // No RLE, no alpha: red, green and blue planes of a 2 by 2 picture,
        // stored bottom row first, then a pad byte.
        let data = Data([0x20, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 0])
        let decoded = try PlanarCodec.decode(data, width: 2, height: 2, bottomUp: true)
        // The top row is the second stored row: red 3, 4; green 7, 8; blue 11, 12.
        #expect(Array(decoded[0..<8]) == [11, 7, 3, 0xFF, 12, 8, 4, 0xFF])
        #expect(Array(decoded[8..<16]) == [9, 5, 1, 0xFF, 10, 6, 2, 0xFF])
    }

    @Test func aPictureWithAlphaKeepsIt() throws {
        // RLE, with alpha, 40 pixels by 2: the planes of alpha, red, green
        // and blue. A low half of 1 or 2 is a long run, of 16 or 32 more than
        // the high half says; it goes on with the last byte before it in the
        // row, or 0. In the second row the bytes are differences.
        let data = Data([
            0x10,
            0x13, 0x80, 0x42, /**/ 0x13, 3, 0x42,               // 128, then 2 less
            0x13, 10, 0x42, /**/ 0x82,                          // 10, then the same
            0x13, 20, 0x42, /**/ 0x10, 2, 0x71, 0x01,           // 20, then 1 more
            0x82, /**/ 0x13, 1, 0x42,                           // 0, then 1 less
        ])
        let rows: [[UInt8]] = [[0, 20, 10, 128], [255, 21, 10, 126]].map { pixel in
            (0..<40).flatMap { _ in pixel }
        }
        #expect(try PlanarCodec.decode(data, width: 40, height: 2, bottomUp: false) == rows[0] + rows[1])
        #expect(try PlanarCodec.decode(data, width: 40, height: 2, bottomUp: true) == rows[1] + rows[0])
    }

    @Test func colourLossLevelIsYCoCg() throws {
        // CLL 1, raw planes, no alpha, one pixel: Y 100, Co 20, Cg -10.
        let data = Data([0x21, 100, 20, UInt8(bitPattern: -10), 0])
        let decoded = try PlanarCodec.decode(data, width: 1, height: 1, bottomUp: false)
        // R = Y + Co - Cg, G = Y + Cg, B = Y - Co - Cg
        #expect(Array(decoded) == [90, 90, 130, 0xFF])
    }

    @Test func subsampledChromaCoversTwoByTwo() throws {
        // CLL 1 and chroma subsampling on a 2 by 2 picture: four luma values,
        // one chroma pair for all four.
        let data = Data([0x29, 10, 20, 30, 40, 4, 2, 0])
        let decoded = try PlanarCodec.decode(data, width: 2, height: 2, bottomUp: false)
        let luma: [Int] = [10, 20, 30, 40]
        for index in 0..<4 {
            let y = luma[index]
            let expected: [UInt8] = [UInt8(y - 6), UInt8(y + 2), UInt8(y + 2)]
            let actual = Array(decoded[(index * 4)..<(index * 4 + 3)])
            #expect(actual == expected)
        }
    }

    /// Tiles of a Windows 11 desktop as the server sent them; the hashes are
    /// of what FreeRDP's planar decoder makes of the same bytes.
    @Test(arguments: [
        ("windows-planar-1", "fbd6cb10df0dd3b0bf45bc2221a44e0a20fb7f6e792d3211eb1a85beabeab11b"),
        ("windows-planar-2", "d584deca2d6f456138452d8b366ecdc2216ab3926968fc34936c6e5d8c079ba4"),
    ])
    func windowsBitmapsDecodeAsFreeRDPDecodesThem(fixture: (String, String)) throws {
        let url = try #require(Bundle.module.url(forResource: fixture.0, withExtension: "bin", subdirectory: "Fixtures"))
        let file = try Data(contentsOf: url)
        // A header of five little-endian words: width, height, depth,
        // compressed, length. Then the bitmap as it arrived.
        func word(_ index: Int) -> Int {
            Int(file[index * 4]) | Int(file[index * 4 + 1]) << 8 | Int(file[index * 4 + 2]) << 16 | Int(file[index * 4 + 3]) << 24
        }
        let decoded = try PlanarCodec.decode(file.dropFirst(20), width: word(0), height: word(1), bottomUp: true)
        #expect(sha256(decoded) == fixture.1)
    }

    @Test func aRunPastTheEndOfARowIsRefused() {
        // RLE, no alpha, 2 pixels wide: a segment of 3 raw bytes.
        let data = Data([0x30, 0x30, 1, 2, 3])
        #expect(throws: RDPError.self) {
            _ = try PlanarCodec.decode(data, width: 2, height: 1, bottomUp: false)
        }
    }

    @Test func aTruncatedPlaneIsRefused() {
        #expect(throws: RDPError.self) {
            _ = try PlanarCodec.decode(Data([0x20, 1, 2]), width: 2, height: 2, bottomUp: true)
        }
    }
}

/// Bitmaps encoded by FreeRDP's interleaved encoder; the hashes are of what
/// FreeRDP's own decoder makes of them, which this one has to match, with
/// every pixel opaque (FreeRDP leaves 24-bit pixels' alpha at zero).
@Suite("Interleaved codec")
struct InterleavedTests {

    @Test(arguments: [
        // 15 bits per pixel: checks, and lines like text.
        ("0884ff7fff7fff7fff7f000468ff7f840000000000000000003468000084ff7fff7fff7fff7f0034", 12, 20, 15,
         "f1bed7174dcf6f24e19e2272b2355a2b786eaab9d57b3a41d608bbd2070a2ab2"),
        // 24 bits per pixel: checks, lines, and runs with dither.
        ("810000006700000084000000000000000000000000000468ffffff24003468000000240034", 12, 20, 24,
         "4e346424ec428b9c0082e2ad0b96f5b227c0a2b9e9c14a89fb9c8c442193d9f3"),
        ("82000000000000e02b33221166554481cc66336057cc6633", 12, 20, 24,
         "c8326277570add412ea048dc1046579cff6608e18f7e823ab73b530508ef485b"),
    ])
    func decodesAsFreeRDPDoes(fixture: (String, Int, Int, Int, String)) throws {
        let (encoded, width, height, bitsPerPixel, expected) = fixture
        let decoded = try InterleavedCodec.decode(hex(encoded), width: width, height: height, bitsPerPixel: bitsPerPixel)
        #expect(sha256(decoded) == expected)
    }

    @Test func aBackgroundRunCopiesTheRowBelowAndAFollowingOneInsertsTheForeground() throws {
        // 24 bpp, 2 by 2. Colour image of 2 pixels for the first (bottom)
        // row, then a background run of 1, a background run of 1.
        let encoded = Data([0x82, 1, 2, 3, 4, 5, 6, 0x01, 0x01])
        let decoded = try InterleavedCodec.decode(encoded, width: 2, height: 2, bitsPerPixel: 24)
        // Bottom row: the two colours. Top row: the first copied, then the
        // second XORed with the foreground (white).
        #expect(Array(decoded[8..<16]) == [1, 2, 3, 0xFF, 4, 5, 6, 0xFF])
        let top: [UInt8] = [1, 2, 3, 0xFF, 0xFB, 0xFA, 0xF9, 0xFF]   // 4, 5, 6 XOR white
        #expect(Array(decoded[0..<8]) == top)
    }

    @Test func whiteAndBlackOrdersWriteOnePixel() throws {
        let decoded = try InterleavedCodec.decode(Data([0xFD, 0xFE]), width: 2, height: 1, bitsPerPixel: 16)
        #expect(Array(decoded) == [0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0xFF])
    }

    @Test func anOrderThatOverrunsTheBitmapIsRefused() {
        // A colour run of 5 into 4 pixels.
        #expect(throws: RDPError.self) {
            _ = try InterleavedCodec.decode(Data([0x65, 1, 2, 3]), width: 2, height: 2, bitsPerPixel: 24)
        }
    }

    @Test func uncompressedBitmapsAreStoredBottomUp() throws {
        let data = Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])   // 2 by 2, 24 bpp
        let decoded = try InterleavedCodec.decodeUncompressed(data, width: 2, height: 2, bitsPerPixel: 24, palette: nil)
        #expect(Array(decoded[0..<8]) == [7, 8, 9, 0xFF, 10, 11, 12, 0xFF])
    }

    /// With a depth of nothing, no bytes at all made up a whole bitmap.
    @Test(arguments: [0, 1, 4, 48])
    func anUncompressedBitmapOfAnotherDepthIsRefused(bitsPerPixel: Int) {
        #expect(throws: RDPError.unsupported("bitmaps of \(bitsPerPixel) bits per pixel")) {
            try InterleavedCodec.decodeUncompressed(
                Data(repeating: 0, count: 64), width: 2, height: 2, bitsPerPixel: bitsPerPixel, palette: nil)
        }
    }

    @Test func sixteenBitColoursSpreadToTheFullRange() {
        let white16 = InterleavedCodec.rgb(0xFFFF, bitsPerPixel: 16, palette: nil)
        let white15 = InterleavedCodec.rgb(0x7FFF, bitsPerPixel: 15, palette: nil)
        let black = InterleavedCodec.rgb(0, bitsPerPixel: 16, palette: nil)
        #expect([white16.0, white16.1, white16.2] == [255, 255, 255])
        #expect([white15.0, white15.1, white15.2] == [255, 255, 255])
        #expect([black.0, black.1, black.2] == [0, 0, 0])
    }
}

@Suite("Pointers")
struct PointerTests {

    @Test func analphaPointerKeepsItsAlpha() throws {
        // 1 by 1, 32 bpp, half-transparent red, no transparency mask set.
        let pointer = try Update.decodePointer(
            width: 1, height: 1, hotX: 0, hotY: 0, bitsPerPixel: 32,
            xor: Data([0, 0, 0xFF, 0x80]), and: Data([0, 0]))
        #expect(pointer.bgra == [0, 0, 0xFF, 0x80])
    }

    @Test func blackUnderTheMaskIsTransparentAndWhiteIsShownBlack() throws {
        // 2 by 1, 24 bpp: black, white; both under the mask.
        let pointer = try Update.decodePointer(
            width: 2, height: 1, hotX: 1, hotY: 0, bitsPerPixel: 24,
            xor: Data([0, 0, 0, 0xFF, 0xFF, 0xFF, 0, 0]), and: Data([0xC0, 0]))
        #expect(pointer.bgra == [0, 0, 0, 0, 0, 0, 0, 0xFF])
        #expect(pointer.hotspotX == 1)
    }

    @Test func aPointerPointsFromInsideItsPicture() throws {
        let pointer = try Update.decodePointer(
            width: 2, height: 2, hotX: 7, hotY: 2, bitsPerPixel: 32,
            xor: Data(repeating: 0xFF, count: 16), and: Data(repeating: 0, count: 4))
        #expect(pointer.hotspotX == 1)
        #expect(pointer.hotspotY == 1)
    }

    /// Which colours the sixteen are is not said. The first is black and the
    /// last white, and the shape is right.
    @Test func aPointerOfFourBitsHasTwoPixelsToAByte() throws {
        // 3 by 1: the first, the last and the ninth, and half a byte of nothing.
        let pointer = try Update.decodePointer(
            width: 3, height: 1, hotX: 0, hotY: 0, bitsPerPixel: 4,
            xor: Data([0x0F, 0x80]), and: Data([0x80, 0]))
        #expect(pointer.bgra == [0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0x88, 0x88, 0x88, 0xFF])
    }

    @Test func aMonochromePointerIsReadBottomUp() throws {
        // 1 by 2, 1 bpp: the bottom row (stored first) set, the top clear.
        let pointer = try Update.decodePointer(
            width: 1, height: 2, hotX: 0, hotY: 0, bitsPerPixel: 1,
            xor: Data([0x80, 0, 0x00, 0]), and: Data([0, 0, 0, 0]))
        #expect(Array(pointer.bgra[0..<4]) == [0, 0, 0, 0xFF])
        #expect(Array(pointer.bgra[4..<8]) == [0xFF, 0xFF, 0xFF, 0xFF])
    }
}

/// A small seeded generator, so the pictures are the same every run.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
