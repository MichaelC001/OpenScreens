import Foundation
import CoreGraphics
import RFBProtocol

/// A decoded remote cursor shape from the Cursor (-239) pseudo-encoding.
/// The pointer itself stays local (system pointer); this only carries the
/// shape the remote UI wants shown (I-beam, resize arrows, ...).
public struct RemoteCursor: @unchecked Sendable {
    public let image: CGImage
    /// Hotspot in cursor-image pixels (from the rect's x/y fields).
    public let hotspotX: Int
    public let hotspotY: Int
    /// Silhouette of the visible cursor pixels, hotspot at the origin, in
    /// cursor-image pixel units. UIPointerShape has no image variant, so the
    /// system pointer adopts this path instead.
    public let shapePath: CGPath
    /// About what it takes to keep this, in bytes.
    let memorySize: Int

    public var width: Int { image.width }
    public var height: Int { image.height }

    init(image: CGImage, hotspotX: Int, hotspotY: Int, silhouette: CursorSilhouette) {
        self.image = image
        self.hotspotX = hotspotX
        self.hotspotY = hotspotY
        shapePath = silhouette.path
        memorySize = image.bytesPerRow * image.height + silhouette.memorySize
    }
}

/// The outline of the pixels of a pointer that can be seen, put together from
/// the stretches of them in each row.
///
/// Each stretch is a rectangle in the path, which costs far more memory than
/// the pixels it stands for. A row of a pointer has one or two. A picture sent
/// as a pointer can have hundreds of thousands in all, 150 MB of them for five
/// kilobytes received, so past a limit the outline is the box around them.
struct CursorSilhouette {
    private static let maximumRuns = 16_384
    /// Measured with paths of this kind.
    private static let bytesPerRun = 300

    private let rects = CGMutablePath()
    private var runs = 0
    private var bounds = CGRect.null

    var isEmpty: Bool { runs == 0 }
    var path: CGPath {
        guard runs > Self.maximumRuns else { return rects.copy() ?? rects }
        return CGPath(rect: bounds, transform: nil)
    }
    var memorySize: Int { runs > Self.maximumRuns ? Self.bytesPerRun : runs * Self.bytesPerRun }

    /// Adds the visible pixels of row `y` from `start` up to `end`.
    mutating func addRun(y: Int, from start: Int, to end: Int) {
        let run = CGRect(x: start, y: y, width: end - start, height: 1)
        runs += 1
        bounds = bounds.union(run)
        if runs <= Self.maximumRuns { rects.addRect(run) }
    }
}

/// The pointer shapes a Mac sent, each under a number by which it asks for
/// the shape again.
///
/// It says nothing about how many it will name, or that one is not needed any
/// more. They are kept up to a limit that no use of a computer comes near,
/// and beyond it the one that was shown longest ago goes.
struct CursorCache {
    static let maximumMemorySize = 64 * 1024 * 1024

    private var entries: [UInt32: (cursor: RemoteCursor, lastUse: UInt64)] = [:]
    private var uses: UInt64 = 0
    private(set) var memorySize = 0

    mutating func store(_ cursor: RemoteCursor, as identifier: UInt32) {
        remove(identifier)
        uses += 1
        entries[identifier] = (cursor, uses)
        memorySize += cursor.memorySize
        while memorySize > Self.maximumMemorySize, entries.count > 1,
              let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse })?.key {
            remove(oldest)
        }
    }

    mutating func cursor(_ identifier: UInt32) -> RemoteCursor? {
        guard let entry = entries[identifier] else { return nil }
        uses += 1
        entries[identifier] = (entry.cursor, uses)
        return entry.cursor
    }

    private mutating func remove(_ identifier: UInt32) {
        guard let entry = entries.removeValue(forKey: identifier) else { return }
        memorySize -= entry.cursor.memorySize
    }
}

/// Outcome of a Cursor pseudo-encoding rect: either a new shape or an
/// explicit empty rect, which means "no cursor" (hide / revert to default).
public enum RemoteCursorUpdate: @unchecked Sendable {
    case shape(RemoteCursor)
    case hidden
}

/// Apple's CursorImageAlpha (1104) record. A record with a cursor installs a
/// new cache entry; a record without one selects an entry sent previously.
struct AppleRemoteCursorRecord: @unchecked Sendable {
    let identifier: UInt32
    let cursor: RemoteCursor?
}

public enum RemoteCursorDecoder {
    /// The largest pointer there is on a Mac, at its largest size and on the
    /// sharpest display, is a few hundred pixels.
    private static let maximumPixelCount = 1_024 * 1_024

    /// Decode a Cursor pseudo-encoding payload: width*height pixels in the
    /// negotiated pixel format followed by a left-to-right, MSB-first
    /// bitmask of ((width+7)/8) bytes per row. Returns nil for malformed
    /// payloads (the shape is cosmetic — never fail the update over it).
    public static func decode(
        rect: FramebufferRect,
        data: Data,
        pixelFormat: PixelFormat
    ) -> RemoteCursorUpdate? {
        let width = Int(rect.width)
        let height = Int(rect.height)
        guard width > 0, height > 0 else { return .hidden }
        guard width * height <= maximumPixelCount else { return nil }

        if rect.encoding == .xCursor {
            return decodeXCursor(rect: rect, data: data)
        }

        let bytesPerPixel = pixelFormat.bytesPerPixel
        guard bytesPerPixel == 4 else { return nil }
        let pixelBytes = width * height * bytesPerPixel
        let maskRowBytes = (width + 7) / 8
        guard data.count >= pixelBytes + maskRowBytes * height else { return nil }

        let redShift = Int(pixelFormat.redShift)
        let greenShift = Int(pixelFormat.greenShift)
        let blueShift = Int(pixelFormat.blueShift)
        let bigEndian = pixelFormat.bigEndian

        // Straight (non-premultiplied would need alphaInfo .last; alpha is
        // 0 or 255 here so premultiplied and straight coincide) RGBA output.
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        var silhouette = CursorSilhouette()
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let base = raw.baseAddress!
            let pixels = base
            let mask = base + pixelBytes
            for y in 0..<height {
                var runStart: Int?
                func closeRun(at endX: Int) {
                    guard let start = runStart else { return }
                    runStart = nil
                    silhouette.addRun(
                        y: y - Int(rect.y), from: start - Int(rect.x), to: endX - Int(rect.x))
                }
                for x in 0..<width {
                    let index = y * width + x
                    let src = pixels + index * bytesPerPixel
                    let value: UInt32
                    if bigEndian {
                        value = UInt32(src.load(fromByteOffset: 0, as: UInt8.self)) << 24
                            | UInt32(src.load(fromByteOffset: 1, as: UInt8.self)) << 16
                            | UInt32(src.load(fromByteOffset: 2, as: UInt8.self)) << 8
                            | UInt32(src.load(fromByteOffset: 3, as: UInt8.self))
                    } else {
                        value = UInt32(src.load(fromByteOffset: 3, as: UInt8.self)) << 24
                            | UInt32(src.load(fromByteOffset: 2, as: UInt8.self)) << 16
                            | UInt32(src.load(fromByteOffset: 1, as: UInt8.self)) << 8
                            | UInt32(src.load(fromByteOffset: 0, as: UInt8.self))
                    }
                    let maskByte = mask.load(
                        fromByteOffset: y * maskRowBytes + x / 8, as: UInt8.self)
                    let visible = maskByte & (0x80 >> UInt8(x % 8)) != 0
                    if visible {
                        if runStart == nil { runStart = x }
                    } else {
                        closeRun(at: x)
                    }

                    let out = index * 4
                    rgba[out] = UInt8((value >> UInt32(redShift)) & 0xFF)
                    rgba[out + 1] = UInt8((value >> UInt32(greenShift)) & 0xFF)
                    rgba[out + 2] = UInt8((value >> UInt32(blueShift)) & 0xFF)
                    rgba[out + 3] = visible ? 0xFF : 0x00
                }
                closeRun(at: width)
            }
        }
        guard !silhouette.isEmpty else { return .hidden }

        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(
                    rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent)
        else { return nil }

        return .shape(RemoteCursor(
            image: image,
            hotspotX: Int(rect.x),
            hotspotY: Int(rect.y),
            silhouette: silhouette))
    }

    /// Decode TightVNC's XCursor (-240) payload. Its first six bytes are
    /// foreground/background RGB triplets; source and mask bitmaps follow.
    private static func decodeXCursor(
        rect: FramebufferRect,
        data: Data
    ) -> RemoteCursorUpdate? {
        let width = Int(rect.width)
        let height = Int(rect.height)
        let rowBytes = (width + 7) / 8
        let bitmapBytes = rowBytes * height
        guard data.count >= 6 + bitmapBytes * 2 else { return nil }

        let foreground = (data[0], data[1], data[2])
        let background = (data[3], data[4], data[5])
        let sourceOffset = 6
        let maskOffset = sourceOffset + bitmapBytes
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        var silhouette = CursorSilhouette()

        for y in 0..<height {
            var runStart: Int?
            func closeRun(at endX: Int) {
                guard let start = runStart else { return }
                runStart = nil
                silhouette.addRun(
                    y: y - Int(rect.y), from: start - Int(rect.x), to: endX - Int(rect.x))
            }

            for x in 0..<width {
                let byteIndex = y * rowBytes + x / 8
                let bit: UInt8 = 0x80 >> UInt8(x % 8)
                let visible = data[maskOffset + byteIndex] & bit != 0
                let usesForeground = data[sourceOffset + byteIndex] & bit != 0
                let color = usesForeground ? foreground : background
                let output = (y * width + x) * 4
                rgba[output] = color.0
                rgba[output + 1] = color.1
                rgba[output + 2] = color.2
                rgba[output + 3] = visible ? 0xFF : 0x00

                if visible {
                    if runStart == nil { runStart = x }
                } else {
                    closeRun(at: x)
                }
            }
            closeRun(at: width)
        }

        guard !silhouette.isEmpty,
              let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(
                    rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent)
        else { return silhouette.isEmpty ? .hidden : nil }

        return .shape(RemoteCursor(
            image: image,
            hotspotX: Int(rect.x),
            hotspotY: Int(rect.y),
            silhouette: silhouette))
    }

    /// Decode Apple's CursorImageAlpha (1104) pseudo-encoding.
    ///
    /// The payload starts with a big-endian cache identifier and compressed
    /// byte count. A non-empty zlib stream expands to one BGRA word per pixel
    /// followed by a byte-per-pixel alpha plane. A zero byte count recalls the
    /// cursor already stored under the identifier.
    static func decodeAppleCursorRecord(
        rect: FramebufferRect,
        data: Data
    ) -> AppleRemoteCursorRecord? {
        guard rect.encoding == .unknown(1104), data.count >= 8 else {
            return nil
        }

        let identifier = readUInt32BE(data, at: 0)
        let compressedCount = Int(readUInt32BE(data, at: 4))
        guard compressedCount > 0 else {
            return AppleRemoteCursorRecord(
                identifier: identifier, cursor: nil)
        }
        guard compressedCount <= data.count - 8 else { return nil }

        let width = Int(rect.width)
        let height = Int(rect.height)
        let pixelCount = width * height
        guard pixelCount > 0, pixelCount <= maximumPixelCount else { return nil }
        let inflatedCount = pixelCount * 5

        let compressedStart = data.startIndex + 8
        let compressed = Data(
            data[compressedStart..<compressedStart + compressedCount])
        guard let inflater = try? RFBZlibStreamInflater(),
              let inflated = try? inflater.decompress(
                compressed, maxOutputSize: inflatedCount + 1),
              inflated.count == inflatedCount else { return nil }

        var bgra = Data(inflated.prefix(pixelCount * 4))
        let alphaOffset = pixelCount * 4
        var silhouette = CursorSilhouette()
        bgra.withUnsafeMutableBytes { output in
            inflated.withUnsafeBytes { source in
                guard let outputBase = output.baseAddress?
                        .assumingMemoryBound(to: UInt8.self),
                      let sourceBase = source.baseAddress?
                        .assumingMemoryBound(to: UInt8.self) else { return }

                for y in 0..<height {
                    var runStart: Int?
                    func closeRun(at endX: Int) {
                        guard let start = runStart else { return }
                        runStart = nil
                        silhouette.addRun(
                            y: y - Int(rect.y), from: start - Int(rect.x), to: endX - Int(rect.x))
                    }

                    for x in 0..<width {
                        let pixel = y * width + x
                        let alpha = sourceBase[alphaOffset + pixel]
                        outputBase[pixel * 4 + 3] = alpha
                        if alpha > 0 {
                            if runStart == nil { runStart = x }
                        } else {
                            closeRun(at: x)
                        }
                    }
                    closeRun(at: width)
                }
            }
        }

        guard let provider = CGDataProvider(data: bgra as CFData),
              let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Little.union(
                    CGBitmapInfo(rawValue: CGImageAlphaInfo.first.rawValue)),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent)
        else { return nil }

        return AppleRemoteCursorRecord(
            identifier: identifier,
            cursor: RemoteCursor(
                image: image,
                hotspotX: Int(rect.x),
                hotspotY: Int(rect.y),
                silhouette: silhouette))
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[data.startIndex + offset]) << 24
            | UInt32(data[data.startIndex + offset + 1]) << 16
            | UInt32(data[data.startIndex + offset + 2]) << 8
            | UInt32(data[data.startIndex + offset + 3])
    }
}
