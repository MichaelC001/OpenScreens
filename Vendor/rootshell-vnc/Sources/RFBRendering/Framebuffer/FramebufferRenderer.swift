import Foundation
import CoreGraphics
import CoreVideo
import ImageIO
import RFBProtocol

// MARK: - Rendering Errors

/// Errors that can occur during framebuffer rendering operations.
public enum RenderingError: Error, Sendable, LocalizedError {
    case insufficientData(expected: Int, got: Int)
    case decompressionFailed(String)
    case unsupportedEncoding(Encoding)
    case invalidTileData(String)

    public var errorDescription: String? {
        switch self {
        case .insufficientData(let expected, let got):
            return "Insufficient data: expected \(expected) bytes, got \(got)"
        case .decompressionFailed(let detail):
            return "Decompression failed: \(detail)"
        case .unsupportedEncoding(let encoding):
            return "Unsupported encoding: \(encoding)"
        case .invalidTileData(let detail):
            return "Invalid tile data: \(detail)"
        }
    }
}

/// Result of applying one complete server framebuffer update off the UI actor.
public struct FramebufferRenderBatchResult: @unchecked Sendable {
    public let image: CGImage?
    public let resizedWidth: UInt16?
    public let resizedHeight: UInt16?
    /// Non-nil only when this update carried a Cursor pseudo-encoding rect.
    public let cursorUpdate: RemoteCursorUpdate?
    public let issues: [String]
}

// MARK: - FramebufferRenderer

/// Applies decoded encoding data to the framebuffer.
public final class FramebufferRenderer: @unchecked Sendable {

    private let framebuffer: Framebuffer
    private let pixelFormat: PixelFormat
    private var rawDecoder: RawEncodingRenderer
    private var zlibDecoder: ZlibEncodingRenderer
    private var zrleDecoder: ZRLEEncodingRenderer
    private var tightDecoder: TightEncodingRenderer
    private var appleDCTDecoder: AppleAdaptiveDCTDecoder
    private var appleCursorCache = CursorCache()
    /// What has been written since the last surface frame was made. Like the
    /// decoders, it belongs to the one queue that applies updates.
    private var pendingDamage = FramebufferDamage.everything
    private let surfaceStore = FramebufferSurfaceStore()

    public init(framebuffer: Framebuffer, pixelFormat: PixelFormat) {
        self.framebuffer = framebuffer
        self.pixelFormat = pixelFormat
        self.rawDecoder = RawEncodingRenderer()
        self.zlibDecoder = ZlibEncodingRenderer()
        self.zrleDecoder = ZRLEEncodingRenderer()
        self.tightDecoder = TightEncodingRenderer()
        self.appleDCTDecoder = AppleAdaptiveDCTDecoder()
    }

    /// Apply a rectangle update to the framebuffer.
    /// `data` contains the encoding-specific payload.
    public func applyRect(rect: FramebufferRect, data: Data) throws {
        // Noted before decoding: a rectangle that fails part-way has still
        // written some of its pixels.
        noteDamage(for: rect, payload: data)
        switch rect.encoding {
        case .raw:
            rawDecoder.render(
                rect: rect, data: data,
                to: framebuffer, pixelFormat: pixelFormat
            )
        case .zlib:
            try zlibDecoder.render(
                rect: rect, data: data,
                to: framebuffer, pixelFormat: pixelFormat
            )
        case .zrle:
            try zrleDecoder.render(
                rect: rect, data: data,
                to: framebuffer, pixelFormat: pixelFormat
            )
        case .tight:
            try tightDecoder.render(
                rect: rect, data: data,
                to: framebuffer, pixelFormat: pixelFormat
            )
        case .appleMultiVariantScreenshare:
            try appleDCTDecoder.render(rect: rect, payload: data, to: framebuffer)
        default:
            throw RenderingError.unsupportedEncoding(rect.encoding)
        }
    }

    /// Apply every rectangle in one server update in wire order and snapshot
    /// once. Keeping this operation on a serial rendering queue preserves the
    /// persistent Zlib/ZRLE dictionary without blocking the main actor.
    ///
    /// Pass `snapshot: false` to apply rects without paying for the
    /// full-framebuffer image copy — the result's `image` is nil and the
    /// caller publishes a later snapshot instead.
    public func applyBatch(
        _ rects: [(FramebufferRect, Data)],
        snapshot takeSnapshot: Bool = true
    ) -> FramebufferRenderBatchResult {
        var resizedWidth: UInt16?
        var resizedHeight: UInt16?
        var cursorUpdate: RemoteCursorUpdate?
        var issues: [String] = []

        for (rect, data) in rects {
            switch rect.encoding {
            case .copyRect:
                guard data.count >= 4 else {
                    issues.append("CopyRect payload is shorter than 4 bytes")
                    continue
                }
                let srcX = UInt16(data[data.startIndex]) << 8
                    | UInt16(data[data.startIndex + 1])
                let srcY = UInt16(data[data.startIndex + 2]) << 8
                    | UInt16(data[data.startIndex + 3])
                applyCopyRect(rect: rect, srcX: srcX, srcY: srcY)

            case .desktopSize, .extendedDesktopSize:
                guard rect.isSuccessfulDesktopResize else { continue }
                handleDesktopResize(width: rect.width, height: rect.height)
                resizedWidth = rect.width
                resizedHeight = rect.height

            case .cursor, .xCursor:
                // Cosmetic: the local system pointer adopts this shape.
                // Never fail the update over a malformed cursor payload.
                if let update = RemoteCursorDecoder.decode(
                    rect: rect, data: data, pixelFormat: pixelFormat) {
                    cursorUpdate = update
                }

            case .unknown(let value) where value == 1104:
                // macOS sends alpha cursors through its own cached pseudo-
                // encoding. Empty records select an earlier cache entry.
                if let record = RemoteCursorDecoder.decodeAppleCursorRecord(
                    rect: rect, data: data) {
                    if let cursor = record.cursor {
                        appleCursorCache.store(cursor, as: record.identifier)
                    }
                    if let cursor = appleCursorCache.cursor(record.identifier) {
                        cursorUpdate = .shape(cursor)
                    }
                }

            case .lastRect, .encryptionInfo, .serverDisplayInfo,
                 .mediaStreamOffer, .mediaStreamAnswer, .qemuExtendedKeyEvent:
                break

            case .unknown(let value)
                where value == 1100 || value == 1101
                    || value == 1105 || value == 1107
                    || value == 1109 || value == 1110:
                // Capability/control rectangles are consumed by
                // TransportSession and carry no framebuffer pixels.
                break

            default:
                do {
                    try applyRect(rect: rect, data: data)
                } catch {
                    issues.append(
                        "Failed to apply rect (\(rect.encoding)): "
                            + error.localizedDescription)
                }
            }
        }

        return FramebufferRenderBatchResult(
            image: takeSnapshot ? snapshot() : nil,
            resizedWidth: resizedWidth,
            resizedHeight: resizedHeight,
            cursorUpdate: cursorUpdate,
            issues: issues)
    }

    /// Apply a CopyRect (data contains srcX, srcY as 2 UInt16s).
    public func applyCopyRect(rect: FramebufferRect, srcX: UInt16, srcY: UInt16) {
        pendingDamage.add(
            x: Int(rect.x), y: Int(rect.y),
            width: Int(rect.width), height: Int(rect.height))
        framebuffer.copyRect(
            srcX: Int(srcX),
            srcY: Int(srcY),
            dstX: Int(rect.x),
            dstY: Int(rect.y),
            width: Int(rect.width),
            height: Int(rect.height)
        )
    }

    /// Get a snapshot of the current framebuffer.
    public func snapshot() -> CGImage? {
        framebuffer.createImage()
    }

    /// A display surface holding the framebuffer as it is now, for a layer to
    /// show without the picture being copied again. Only what was written
    /// since that surface was last used is copied into it.
    ///
    /// Call it from the queue that applies updates. Nil when no surface could
    /// be made; `snapshot()` still works then.
    ///
    /// - Parameter region: The part of the framebuffer to show, for one
    ///   display of several. Nil shows all of it.
    public func makeSurfaceFrame(
        region: FramebufferDamage.Rect? = nil
    ) -> CVPixelBuffer? {
        let damage = pendingDamage
        pendingDamage = .nothing
        return surfaceStore.makeFrame(
            from: framebuffer, damage: damage, region: region)
    }

    /// Pixels copied to make the most recent surface frame.
    public var lastSurfaceFrameCopiedPixelCount: Int {
        surfaceStore.lastCopiedPixelCount
    }

    /// Handle desktop resize.
    public func handleDesktopResize(width: UInt16, height: UInt16) {
        framebuffer.resize(width: Int(width), height: Int(height))
        pendingDamage = .everything
    }

    private func noteDamage(for rect: FramebufferRect, payload: Data) {
        var width = Int(rect.width)
        var height = Int(rect.height)
        if rect.encoding == .appleMultiVariantScreenshare {
            if payload.count >= 5, payload[payload.startIndex + 4] == 2 {
                // Quantization tables: no pixels.
                return
            }
            // The codec draws whole 8 by 8 tiles, so a rectangle that is not
            // a multiple of eight is written past its right and bottom edges.
            width = (width + 7) / 8 * 8
            height = (height + 7) / 8 * 8
        }
        pendingDamage.add(x: Int(rect.x), y: Int(rect.y), width: width, height: height)
    }
}

// MARK: - Tight Encoding Renderer

/// Tight is the first portable classic-RFB fallback. It mixes
/// four persistent zlib streams with fill, palette, gradient and JPEG
/// subencodings, which lets a server send photographic/animated areas without
/// blocking later small UI updates behind a lossless full-screen rectangle.
///
/// Pixels are written straight into the framebuffer. A 4K screen is eight
/// million of them, and put together one at a time in a buffer of their own
/// they took a third of a second.
final class TightEncodingRenderer {
    private var inflaters: [RFBZlibStreamInflater?] = (0..<4).map { _ in
        try? RFBZlibStreamInflater()
    }

    func render(
        rect: FramebufferRect,
        data: Data,
        to framebuffer: Framebuffer,
        pixelFormat: PixelFormat
    ) throws {
        guard !data.isEmpty else {
            throw RenderingError.insufficientData(expected: 1, got: 0)
        }
        var offset = data.startIndex
        let control = data[offset]
        offset += 1
        for stream in 0..<4 where control & (1 << stream) != 0 {
            try inflaters[stream]?.reset()
        }

        let compression = control >> 4
        let compact = usesCompactPixels(pixelFormat)
        let tightPixelSize = compact ? 3 : pixelFormat.bytesPerPixel
        switch compression {
        case 8:
            let pixel = try readPixel(
                data, offset: &offset, size: tightPixelSize,
                compact: compact)
            framebuffer.fillRect(
                x: Int(rect.x), y: Int(rect.y),
                width: Int(rect.width), height: Int(rect.height),
                pixel: pixel)

        case 9:
            let length = try readCompactLength(data, offset: &offset)
            guard length > 0, offset + length <= data.endIndex else {
                throw RenderingError.insufficientData(
                    expected: length, got: data.endIndex - offset)
            }
            try renderJPEG(
                Data(data[offset..<offset + length]), rect: rect,
                to: framebuffer, pixelFormat: pixelFormat)

        case 0...7:
            switch framebuffer.bytesPerPixel {
            case 4:
                try renderBasic(
                    compression: compression, rect: rect, data: data,
                    offset: &offset, tightPixelSize: tightPixelSize,
                    compact: compact, to: framebuffer,
                    pixelFormat: pixelFormat, as: UInt32.self)
            case 2:
                try renderBasic(
                    compression: compression, rect: rect, data: data,
                    offset: &offset, tightPixelSize: tightPixelSize,
                    compact: compact, to: framebuffer,
                    pixelFormat: pixelFormat, as: UInt16.self)
            default:
                throw RenderingError.invalidTileData(
                    "Tight requires 16 or 32 bits per pixel")
            }

        default:
            throw RenderingError.invalidTileData(
                "Unsupported Tight compression control \(compression)")
        }
    }

    private func renderBasic<Pixel: FixedWidthInteger>(
        compression: UInt8,
        rect: FramebufferRect,
        data: Data,
        offset: inout Data.Index,
        tightPixelSize: Int,
        compact: Bool,
        to framebuffer: Framebuffer,
        pixelFormat: PixelFormat,
        as _: Pixel.Type
    ) throws {
        var filter: UInt8 = 0
        if compression & 0x04 != 0 {
            guard offset < data.endIndex else {
                throw RenderingError.insufficientData(expected: 1, got: 0)
            }
            filter = data[offset]
            offset += 1
        }

        let width = Int(rect.width)
        let height = Int(rect.height)
        var palette: [Pixel] = []
        let bytesPerRow: Int
        switch filter {
        case 0, 2:
            bytesPerRow = width * tightPixelSize
        case 1:
            guard offset < data.endIndex else {
                throw RenderingError.insufficientData(expected: 1, got: 0)
            }
            let count = Int(data[offset]) + 1
            offset += 1
            palette.reserveCapacity(256)
            for _ in 0..<count {
                let pixel = try readPixel(
                    data, offset: &offset, size: tightPixelSize,
                    compact: compact)
                palette.append(pixel.withUnsafeBytes { $0.loadUnaligned(as: Pixel.self) })
            }
            bytesPerRow = count == 2 ? (width + 7) / 8 : width
        default:
            throw RenderingError.invalidTileData(
                "Unsupported Tight filter \(filter)")
        }
        let uncompressedSize = bytesPerRow * height

        let filtered: Data
        if uncompressedSize < 12 {
            guard offset + uncompressedSize <= data.endIndex else {
                throw RenderingError.insufficientData(
                    expected: uncompressedSize, got: data.endIndex - offset)
            }
            filtered = Data(data[offset..<offset + uncompressedSize])
            offset += uncompressedSize
        } else {
            let compressedLength = try readCompactLength(data, offset: &offset)
            guard offset + compressedLength <= data.endIndex else {
                throw RenderingError.insufficientData(
                    expected: compressedLength, got: data.endIndex - offset)
            }
            let stream = Int(compression & 0x03)
            guard let inflater = inflaters[stream] else {
                throw RenderingError.decompressionFailed(
                    "Failed to initialize Tight zlib stream \(stream)")
            }
            filtered = try inflater.decompress(
                Data(data[offset..<offset + compressedLength]),
                maxOutputSize: uncompressedSize)
            offset += compressedLength
            guard filtered.count == uncompressedSize else {
                throw RenderingError.decompressionFailed(
                    "Tight decoded \(filtered.count) bytes; expected \(uncompressedSize)")
            }
        }

        filtered.withUnsafeBytes { bytes in
            guard let source = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            switch filter {
            case 1 where palette.count == 2:
                writeTwoColours(palette, source, bytesPerRow: bytesPerRow, rect: rect, to: framebuffer)
            case 1:
                writePalette(palette, source, bytesPerRow: bytesPerRow, rect: rect, to: framebuffer)
            case 2:
                writeGradient(
                    source, bytesPerRow: bytesPerRow, compact: compact, rect: rect,
                    to: framebuffer, pixelFormat: pixelFormat, as: Pixel.self)
            default:
                writePixels(
                    source, bytesPerRow: bytesPerRow, compact: compact, rect: rect,
                    to: framebuffer, as: Pixel.self)
            }
        }
    }

    // MARK: Filters

    /// Hands `body` each row of the rectangle that lies on the framebuffer,
    /// as far as it does.
    private func forEachRow<Pixel: FixedWidthInteger>(
        of rect: FramebufferRect,
        in framebuffer: Framebuffer,
        _ body: (_ row: Int, _ pixels: UnsafeMutablePointer<Pixel>, _ count: Int) -> Void
    ) {
        framebuffer.withUnsafeMutablePixelBytes { base, width, height, bytesPerRow, bytesPerPixel in
            let columns = min(Int(rect.width), width - Int(rect.x))
            let rows = min(Int(rect.height), height - Int(rect.y))
            guard columns > 0, rows > 0,
                  bytesPerPixel == MemoryLayout<Pixel>.size else { return }
            let start = base + Int(rect.y) * bytesPerRow + Int(rect.x) * bytesPerPixel
            for row in 0..<rows {
                body(
                    row,
                    (start + row * bytesPerRow).assumingMemoryBound(to: Pixel.self),
                    columns)
            }
        }
    }

    private func writePixels<Pixel: FixedWidthInteger>(
        _ source: UnsafePointer<UInt8>,
        bytesPerRow: Int,
        compact: Bool,
        rect: FramebufferRect,
        to framebuffer: Framebuffer,
        as _: Pixel.Type
    ) {
        forEachRow(of: rect, in: framebuffer) { (row, pixels: UnsafeMutablePointer<Pixel>, count) in
            let line = source + row * bytesPerRow
            guard compact else {
                memcpy(pixels, line, count * MemoryLayout<Pixel>.size)
                return
            }
            for column in 0..<count {
                pixels[column] = Self.compactPixel(line + column * 3)
            }
        }
    }

    private func writeTwoColours<Pixel: FixedWidthInteger>(
        _ palette: [Pixel],
        _ source: UnsafePointer<UInt8>,
        bytesPerRow: Int,
        rect: FramebufferRect,
        to framebuffer: Framebuffer
    ) {
        let first = palette[0]
        let difference = palette[0] ^ palette[1]
        forEachRow(of: rect, in: framebuffer) { (row, pixels: UnsafeMutablePointer<Pixel>, count) in
            let line = source + row * bytesPerRow
            for column in 0..<count {
                // The leftmost pixel is the most significant bit. Taken off
                // zero, it is a mask of all ones or none.
                let bit = Pixel(truncatingIfNeeded: line[column >> 3] >> UInt8(7 - column & 7) & 1)
                pixels[column] = first ^ (difference & (0 &- bit))
            }
        }
    }

    private func writePalette<Pixel: FixedWidthInteger>(
        _ palette: [Pixel],
        _ source: UnsafePointer<UInt8>,
        bytesPerRow: Int,
        rect: FramebufferRect,
        to framebuffer: Framebuffer
    ) {
        guard let last = palette.last else { return }
        // A whole table, so that no index needs looking at. One past the end
        // of the palette stands for its last colour.
        let table = palette + [Pixel](repeating: last, count: 256 - palette.count)
        table.withUnsafeBufferPointer { table in
            forEachRow(of: rect, in: framebuffer) { (row, pixels: UnsafeMutablePointer<Pixel>, count) in
                let line = source + row * bytesPerRow
                for column in 0..<count {
                    pixels[column] = table[Int(line[column])]
                }
            }
        }
    }

    /// What arrives is the difference from a guess: each colour of the pixel
    /// to the left and of the one above, less that of the one between them,
    /// and no less than none nor more than the most there can be.
    private func writeGradient<Pixel: FixedWidthInteger>(
        _ source: UnsafePointer<UInt8>,
        bytesPerRow: Int,
        compact: Bool,
        rect: FramebufferRect,
        to framebuffer: Framebuffer,
        pixelFormat: PixelFormat,
        as _: Pixel.Type
    ) {
        let red = Pixel(truncatingIfNeeded: pixelFormat.redShift)
        let green = Pixel(truncatingIfNeeded: pixelFormat.greenShift)
        let blue = Pixel(truncatingIfNeeded: pixelFormat.blueShift)
        let most = SIMD4<Int16>(
            Int16(truncatingIfNeeded: pixelFormat.redMax),
            Int16(truncatingIfNeeded: pixelFormat.greenMax),
            Int16(truncatingIfNeeded: pixelFormat.blueMax), 0)
        // The row above, behind one pixel of nothing for the first to look at.
        var above = [SIMD4<Int16>](repeating: .zero, count: Int(rect.width) + 1)
        above.withUnsafeMutableBufferPointer { above in
            forEachRow(of: rect, in: framebuffer) { (row, pixels: UnsafeMutablePointer<Pixel>, count) in
                let line = source + row * bytesPerRow
                var left = SIMD4<Int16>.zero
                var aboveLeft = SIMD4<Int16>.zero
                for column in 0..<count {
                    let difference: SIMD4<Int16>
                    if compact {
                        let bytes = line + column * 3
                        difference = SIMD4(Int16(bytes[0]), Int16(bytes[1]), Int16(bytes[2]), 0)
                    } else {
                        let value = UnsafeRawPointer(line).loadUnaligned(
                            fromByteOffset: column * MemoryLayout<Pixel>.size, as: Pixel.self)
                        difference = SIMD4(
                            Int16(truncatingIfNeeded: value >> red),
                            Int16(truncatingIfNeeded: value >> green),
                            Int16(truncatingIfNeeded: value >> blue), 0)
                    }
                    let up = above[column + 1]
                    let guess = (left &+ up &- aboveLeft).clamped(lowerBound: .zero, upperBound: most)
                    let colours = (guess &+ difference) & most
                    pixels[column] = compact
                        ? Pixel(truncatingIfNeeded: Self.opaquePixel(
                            red: UInt8(truncatingIfNeeded: colours[0]),
                            green: UInt8(truncatingIfNeeded: colours[1]),
                            blue: UInt8(truncatingIfNeeded: colours[2])))
                        : Pixel(truncatingIfNeeded: colours[0]) << red
                            | Pixel(truncatingIfNeeded: colours[1]) << green
                            | Pixel(truncatingIfNeeded: colours[2]) << blue
                    aboveLeft = up
                    above[column + 1] = colours
                    left = colours
                }
            }
        }
    }

    // MARK: JPEG

    /// A photograph. It is as large as its rectangle, and has eight bits to a
    /// colour whatever the framebuffer has.
    private func renderJPEG(
        _ jpeg: Data,
        rect: FramebufferRect,
        to framebuffer: Framebuffer,
        pixelFormat: PixelFormat
    ) throws {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw RenderingError.decompressionFailed("Invalid Tight JPEG image")
        }
        let width = Int(rect.width)
        let height = Int(rect.height)
        // Eight hundred bytes can say that they are a picture of any size,
        // and it is drawn at that size before it is made to fit.
        guard image.width == width, image.height == height else {
            throw RenderingError.invalidTileData(
                "Tight JPEG of \(image.width)x\(image.height) in a rectangle of \(width)x\(height)")
        }
        var pixels = Data(count: width * height * 4)
        let created = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let base = bytes.baseAddress,
                  let context = CGContext(
                    data: base, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                        | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard created else {
            throw RenderingError.decompressionFailed(
                "Could not create Tight JPEG bitmap")
        }
        guard framebuffer.bytesPerPixel == 2 else {
            framebuffer.update(
                x: Int(rect.x), y: Int(rect.y), width: width, height: height,
                data: pixels)
            return
        }
        /// Eight bits of a colour as the nearest of what the format has.
        func table(most: UInt16, shift: UInt8) -> [UInt16] {
            (0..<256).map { UInt16((UInt32($0) * UInt32(most) + 127) / 255) << shift }
        }
        let red = table(most: pixelFormat.redMax, shift: pixelFormat.redShift)
        let green = table(most: pixelFormat.greenMax, shift: pixelFormat.greenShift)
        let blue = table(most: pixelFormat.blueMax, shift: pixelFormat.blueShift)
        pixels.withUnsafeBytes { bytes in
            guard let source = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            forEachRow(of: rect, in: framebuffer) { (row, pixels: UnsafeMutablePointer<UInt16>, count) in
                let line = source + row * width * 4
                for column in 0..<count {
                    let bytes = line + column * 4
                    pixels[column] = red[Int(bytes[2])] | green[Int(bytes[1])] | blue[Int(bytes[0])]
                }
            }
        }
    }

    // MARK: Pixels

    /// Red, green and blue, one byte each, as a pixel of the framebuffer.
    @inline(__always)
    private static func compactPixel<Pixel: FixedWidthInteger>(_ bytes: UnsafePointer<UInt8>) -> Pixel {
        Pixel(truncatingIfNeeded: opaquePixel(red: bytes[0], green: bytes[1], blue: bytes[2]))
    }

    @inline(__always)
    private static func opaquePixel(red: UInt8, green: UInt8, blue: UInt8) -> UInt32 {
        0xFF00_0000 | UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue)
    }

    private func readPixel(
        _ data: Data,
        offset: inout Data.Index,
        size: Int,
        compact: Bool
    ) throws -> Data {
        guard offset + size <= data.endIndex else {
            throw RenderingError.insufficientData(
                expected: size, got: data.endIndex - offset)
        }
        defer { offset += size }
        if compact {
            return Data([data[offset + 2], data[offset + 1], data[offset], 0xFF])
        }
        return Data(data[offset..<offset + size])
    }

    private func readCompactLength(
        _ data: Data,
        offset: inout Data.Index
    ) throws -> Int {
        var value = 0
        for index in 0..<3 {
            guard offset < data.endIndex else {
                throw RenderingError.insufficientData(expected: 1, got: 0)
            }
            let byte = data[offset]
            offset += 1
            // All eight bits of the third byte belong to the length.
            if index == 2 { return value | Int(byte) << 14 }
            value |= Int(byte & 0x7F) << (7 * index)
            if byte & 0x80 == 0 { return value }
        }
        return value
    }

    private func usesCompactPixels(_ format: PixelFormat) -> Bool {
        format.bitsPerPixel == 32 && format.depth == 24 && format.trueColor
            && format.redMax == 255 && format.greenMax == 255
            && format.blueMax == 255
    }
}

// MARK: - Raw Encoding Renderer

/// Renders Raw encoding data to framebuffer.
/// Raw encoding is simply pixel data in left-to-right, top-to-bottom order.
struct RawEncodingRenderer {

    func render(
        rect: FramebufferRect,
        data: Data,
        to framebuffer: Framebuffer,
        pixelFormat: PixelFormat
    ) {
        framebuffer.update(
            x: Int(rect.x),
            y: Int(rect.y),
            width: Int(rect.width),
            height: Int(rect.height),
            data: data
        )
    }
}

// MARK: - Zlib Encoding Renderer

/// Renders Zlib encoding data to framebuffer.
/// Maintains a persistent zlib decompression stream across rectangles,
/// as required by the RFB specification.
final class ZlibEncodingRenderer {
    private let inflater = try? RFBZlibStreamInflater()

    func render(
        rect: FramebufferRect,
        data: Data,
        to framebuffer: Framebuffer,
        pixelFormat: PixelFormat
    ) throws {
        // Zlib encoding wire format: 4-byte length prefix, then zlib-compressed raw pixel data
        guard data.count >= 4 else {
            throw RenderingError.insufficientData(expected: 4, got: data.count)
        }

        let compressedLength = Int(data[data.startIndex]) << 24
            | Int(data[data.startIndex + 1]) << 16
            | Int(data[data.startIndex + 2]) << 8
            | Int(data[data.startIndex + 3])

        let compressedData = data.dropFirst(4)
        guard compressedData.count >= compressedLength else {
            throw RenderingError.insufficientData(
                expected: compressedLength,
                got: compressedData.count
            )
        }

        let compressedSlice = compressedData.prefix(compressedLength)
        guard let inflater else {
            throw RenderingError.decompressionFailed(
                "Failed to initialize system zlib stream")
        }
        let expectedSize = Int(rect.width) * Int(rect.height)
            * pixelFormat.bytesPerPixel
        let decompressed: Data
        do {
            decompressed = try inflater.decompress(
                Data(compressedSlice),
                maxOutputSize: expectedSize)
        } catch {
            throw RenderingError.decompressionFailed(error.localizedDescription)
        }
        guard decompressed.count == expectedSize else {
            throw RenderingError.decompressionFailed(
                "Zlib rectangle decoded \(decompressed.count) bytes; expected \(expectedSize)")
        }

        framebuffer.update(
            x: Int(rect.x),
            y: Int(rect.y),
            width: Int(rect.width),
            height: Int(rect.height),
            data: decompressed
        )
    }
}

// MARK: - ZRLE Encoding Renderer

/// Renders ZRLE (Zlib Run-Length Encoding) data to framebuffer.
/// ZRLE compresses tile-based data with a persistent zlib stream.
///
/// Wire format: 4-byte length, then zlib-compressed tile data.
/// Tile data is processed in 64x64 pixel tiles, left-to-right, top-to-bottom.
final class ZRLEEncodingRenderer {
    private let inflater = try? RFBZlibStreamInflater()

    func render(
        rect: FramebufferRect,
        data: Data,
        to framebuffer: Framebuffer,
        pixelFormat: PixelFormat
    ) throws {
        guard data.count >= 4 else {
            throw RenderingError.insufficientData(expected: 4, got: data.count)
        }

        let compressedLength = Int(data[data.startIndex]) << 24
            | Int(data[data.startIndex + 1]) << 16
            | Int(data[data.startIndex + 2]) << 8
            | Int(data[data.startIndex + 3])

        let compressedData = data.dropFirst(4)
        guard compressedData.count >= compressedLength else {
            throw RenderingError.insufficientData(
                expected: compressedLength,
                got: compressedData.count
            )
        }

        let compressedSlice = compressedData.prefix(compressedLength)
        guard let inflater else {
            throw RenderingError.decompressionFailed(
                "Failed to initialize system zlib stream")
        }
        let totalPixels = Int(rect.width) * Int(rect.height)
        let maximumTileBytes = totalPixels * pixelFormat.bytesPerPixel
            + totalPixels + 65_536
        let tileData: Data
        do {
            tileData = try inflater.decompress(
                Data(compressedSlice),
                maxOutputSize: maximumTileBytes)
        } catch {
            throw RenderingError.decompressionFailed(error.localizedDescription)
        }

        // ZRLE uses "CPIXELs" — for 32bpp true-colour with certain conditions,
        // CPIXELs are 3 bytes; otherwise they are bytesPerPixel bytes.
        let usesCompactPixel = pixelFormat.bitsPerPixel == 32
            && pixelFormat.trueColor
            && pixelFormat.depth <= 24
        let cpixelSize = usesCompactPixel ? 3 : pixelFormat.bytesPerPixel

        switch framebuffer.bytesPerPixel {
        case 4:
            try renderTiles(tileData, of: rect, pixelSize: cpixelSize, to: framebuffer, as: UInt32.self)
        case 2:
            try renderTiles(tileData, of: rect, pixelSize: cpixelSize, to: framebuffer, as: UInt16.self)
        default:
            throw RenderingError.invalidTileData("ZRLE requires 16 or 32 bits per pixel")
        }
    }

    /// Decodes straight from the inflated tiles into the framebuffer, under
    /// one lock. Put together tile by tile in buffers of their own, the
    /// pixels of a large screen took a tenth of a second.
    private func renderTiles<Pixel: FixedWidthInteger>(
        _ tileData: Data,
        of rect: FramebufferRect,
        pixelSize: Int,
        to framebuffer: Framebuffer,
        as _: Pixel.Type
    ) throws {
        let rectX = Int(rect.x)
        let rectY = Int(rect.y)
        let rectWidth = Int(rect.width)
        let rectHeight = Int(rect.height)
        try framebuffer.withUnsafeMutablePixelBytes {
            destination, framebufferWidth, framebufferHeight, bytesPerRow, bytesPerPixel in
            guard bytesPerPixel == MemoryLayout<Pixel>.size,
                  pixelSize == bytesPerPixel || (pixelSize == 3 && bytesPerPixel == 4),
                  rectX + rectWidth <= framebufferWidth,
                  rectY + rectHeight <= framebufferHeight else {
                throw RenderingError.invalidTileData(
                    "ZRLE rectangle lies outside the framebuffer")
            }

            try tileData.withUnsafeBytes { rawTileBytes in
                guard let source = rawTileBytes.baseAddress?
                    .assumingMemoryBound(to: UInt8.self) else {
                    if rectWidth == 0 || rectHeight == 0 { return }
                    throw RenderingError.invalidTileData("Empty ZRLE tile data")
                }

                let sourceCount = rawTileBytes.count
                var offset = 0
                var tileY = 0
                while tileY < rectHeight {
                    let tileHeight = min(64, rectHeight - tileY)
                    var tileX = 0

                    while tileX < rectWidth {
                        let tileWidth = min(64, rectWidth - tileX)
                        let tilePixels = tileWidth * tileHeight
                        guard offset < sourceCount else {
                            throw RenderingError.invalidTileData(
                                "Ran out of ZRLE tile data")
                        }
                        let subencoding = Int(source[offset])
                        offset += 1

                        /// Blue, green and red, one byte each.
                        @inline(__always)
                        func compactPixel(at bytes: UnsafePointer<UInt8>) -> Pixel {
                            Pixel(truncatingIfNeeded: UInt32(bytes[0])
                                | (UInt32(bytes[1]) << 8)
                                | (UInt32(bytes[2]) << 16)
                                | 0xFF00_0000)
                        }

                        @inline(__always)
                        func pixel(at sourceOffset: Int) -> Pixel {
                            pixelSize == 3
                                ? compactPixel(at: source + sourceOffset)
                                : UnsafeRawPointer(source + sourceOffset)
                                    .loadUnaligned(as: Pixel.self)
                        }

                        @inline(__always)
                        func destinationRow(_ row: Int) -> UnsafeMutablePointer<Pixel> {
                            destination.advanced(
                                by: (rectY + tileY + row) * bytesPerRow
                                    + (rectX + tileX) * bytesPerPixel)
                                .assumingMemoryBound(to: Pixel.self)
                        }

                        @inline(__always)
                        func writeRun(
                            _ value: Pixel,
                            startingAt start: Int,
                            count: Int
                        ) {
                            var remaining = count
                            var position = start
                            while remaining > 0 {
                                let row = position / tileWidth
                                let column = position % tileWidth
                                let span = min(remaining, tileWidth - column)
                                let rowPointer = destinationRow(row)
                                for index in 0..<span {
                                    rowPointer[column + index] = value
                                }
                                position += span
                                remaining -= span
                            }
                        }

                        switch subencoding {
                        case 0:
                            let needed = tilePixels * pixelSize
                            guard offset + needed <= sourceCount else {
                                throw RenderingError.invalidTileData(
                                    "Raw tile needs \(needed) bytes")
                            }
                            for row in 0..<tileHeight {
                                let rowPointer = destinationRow(row)
                                let line = source + offset + row * tileWidth * pixelSize
                                guard pixelSize == 3 else {
                                    memcpy(rowPointer, line, tileWidth * pixelSize)
                                    continue
                                }
                                for column in 0..<tileWidth {
                                    rowPointer[column] = compactPixel(at: line + column * 3)
                                }
                            }
                            offset += needed

                        case 1:
                            guard offset + pixelSize <= sourceCount else {
                                throw RenderingError.invalidTileData(
                                    "Solid tile needs \(pixelSize) bytes")
                            }
                            let value = pixel(at: offset)
                            offset += pixelSize
                            writeRun(value, startingAt: 0, count: tilePixels)

                        case 2...16:
                            let paletteSize = subencoding
                            let paletteByteCount = paletteSize * pixelSize
                            guard offset + paletteByteCount <= sourceCount else {
                                throw RenderingError.invalidTileData(
                                    "Palette needs \(paletteByteCount) bytes")
                            }
                            var palette = [Pixel](
                                repeating: 0, count: paletteSize)
                            for index in 0..<paletteSize {
                                palette[index] = pixel(at: offset + index * pixelSize)
                            }
                            offset += paletteByteCount

                            let bitsPerIndex: Int
                            switch paletteSize {
                            case 2: bitsPerIndex = 1
                            case 3...4: bitsPerIndex = 2
                            default: bitsPerIndex = 4
                            }
                            let indicesPerByte = 8 / bitsPerIndex
                            let mask = (1 << bitsPerIndex) - 1
                            let bytesForRow = (tileWidth * bitsPerIndex + 7) / 8
                            guard offset + bytesForRow * tileHeight <= sourceCount else {
                                throw RenderingError.invalidTileData(
                                    "Ran out of packed palette data")
                            }

                            for row in 0..<tileHeight {
                                let rowPointer = destinationRow(row)
                                let packedRow = offset + row * bytesForRow
                                for column in 0..<tileWidth {
                                    let packed = Int(source[
                                        packedRow + column / indicesPerByte])
                                    let position = column % indicesPerByte
                                    let shift = (indicesPerByte - 1 - position)
                                        * bitsPerIndex
                                    let index = (packed >> shift) & mask
                                    rowPointer[column] = index < palette.count
                                        ? palette[index] : 0
                                }
                            }
                            offset += bytesForRow * tileHeight

                        case 128:
                            var pixelsWritten = 0
                            while pixelsWritten < tilePixels {
                                guard offset + pixelSize <= sourceCount else {
                                    throw RenderingError.invalidTileData(
                                        "RLE ran out of pixel data")
                                }
                                let value = pixel(at: offset)
                                offset += pixelSize
                                var runLength = 1
                                var foundRunEnd = false
                                while offset < sourceCount {
                                    let byte = Int(source[offset])
                                    offset += 1
                                    runLength += byte
                                    if byte != 255 {
                                        foundRunEnd = true
                                        break
                                    }
                                }
                                guard foundRunEnd else {
                                    throw RenderingError.invalidTileData(
                                        "RLE has an incomplete run")
                                }
                                let clippedRun = min(
                                    runLength, tilePixels - pixelsWritten)
                                writeRun(
                                    value,
                                    startingAt: pixelsWritten,
                                    count: clippedRun)
                                pixelsWritten += clippedRun
                            }

                        case 130...255:
                            let paletteSize = subencoding - 128
                            let paletteByteCount = paletteSize * pixelSize
                            guard offset + paletteByteCount <= sourceCount else {
                                throw RenderingError.invalidTileData(
                                    "RLE palette needs \(paletteByteCount) bytes")
                            }
                            var palette = [Pixel](
                                repeating: 0, count: paletteSize)
                            for index in 0..<paletteSize {
                                palette[index] = pixel(at: offset + index * pixelSize)
                            }
                            offset += paletteByteCount

                            var pixelsWritten = 0
                            while pixelsWritten < tilePixels {
                                guard offset < sourceCount else {
                                    throw RenderingError.invalidTileData(
                                        "Palette RLE ran out of data")
                                }
                                let indexByte = Int(source[offset])
                                offset += 1
                                let paletteIndex = indexByte & 0x7F
                                let value = paletteIndex < palette.count
                                    ? palette[paletteIndex] : 0
                                var runLength = 1
                                if indexByte & 0x80 != 0 {
                                    var foundRunEnd = false
                                    while offset < sourceCount {
                                        let byte = Int(source[offset])
                                        offset += 1
                                        runLength += byte
                                        if byte != 255 {
                                            foundRunEnd = true
                                            break
                                        }
                                    }
                                    guard foundRunEnd else {
                                        throw RenderingError.invalidTileData(
                                            "Palette RLE has an incomplete run")
                                    }
                                }
                                let clippedRun = min(
                                    runLength, tilePixels - pixelsWritten)
                                writeRun(
                                    value,
                                    startingAt: pixelsWritten,
                                    count: clippedRun)
                                pixelsWritten += clippedRun
                            }

                        default:
                            throw RenderingError.invalidTileData(
                                "Invalid ZRLE subencoding: \(subencoding)")
                        }

                        tileX += 64
                    }
                    tileY += 64
                }
            }
        }
    }
}
