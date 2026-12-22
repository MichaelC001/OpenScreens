import Foundation

/// A pointer shape, decoded: BGRA with straight alpha, top row first.
public struct RDPPointer: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var hotspotX: Int
    public var hotspotY: Int
    public var bgra: [UInt8]

    public init(width: Int, height: Int, hotspotX: Int, hotspotY: Int, bgra: [UInt8]) {
        self.width = width
        self.height = height
        self.hotspotX = hotspotX
        self.hotspotY = hotspotY
        self.bgra = bgra
    }
}

/// What the server draws, read from fast-path and slow-path update PDUs.
enum Update {
    struct Bitmap {
        var destination: RDPRect
        var width: Int
        var height: Int
        var bitsPerPixel: Int
        var compressed: Bool
        var data: Data
    }

    case bitmaps([Bitmap])
    case palette([UInt32])
    case surfaceBits(destination: RDPRect, codec: UInt8, bitsPerPixel: Int, width: Int, height: Int, data: Data)
    case frameMarker(begins: Bool, frame: UInt32)
    case pointerHidden
    case pointerDefault
    case pointerPosition(x: Int, y: Int)
    case pointer(RDPPointer, cacheIndex: Int)
    case cachedPointer(index: Int)
    case ignored

    // MARK: Fast path

    /// The updates of one fast-path PDU, reassembling fragments across PDUs.
    struct FastPathReader {
        private var fragments: [UInt8: Data] = [:]
        /// How many bytes of updates still in parts are kept.
        private(set) var mostBytes = 1 << 20

        /// Keeps as much as the largest update the server was told it can
        /// send in parts, and a megabyte for whatever comes between those:
        /// the largest pointer takes 600 KB.
        mutating func makeRoom(forUpdatesOf bytes: Int) { mostBytes = bytes + (1 << 20) }

        private mutating func keep(_ part: Data, of code: UInt8) throws {
            fragments[code, default: Data()].append(part)
            guard fragments.values.reduce(0, { $0 + $1.count }) <= mostBytes else {
                throw RDPError.malformed("an update of more than \(mostBytes) bytes")
            }
        }

        mutating func read(_ body: Data) throws -> [Update] {
            var updates: [Update] = []
            var r = WireReader(body)
            while r.remaining >= 3 {
                let header = try r.u8("a fast-path update header")
                let code = header & 0x0F
                let fragmentation = (header >> 4) & 0x03
                if (header >> 6) & 0x03 == 0x02 {
                    let compression = try r.u8()
                    guard compression & 0x20 == 0 else {
                        throw RDPError.unsupported("a compressed fast-path update")
                    }
                }
                let size = Int(try r.u16le("a fast-path update size"))
                let data = try r.bytes(size, "a fast-path update")
                switch fragmentation {
                case 0:  // single
                    updates += try Update.parseFastPath(code: code, Data(data))
                case 2:  // first
                    fragments[code] = nil
                    try keep(data, of: code)
                case 3:  // next
                    guard fragments[code] != nil else { throw RDPError.malformed("a fragment with no first one") }
                    try keep(data, of: code)
                default:  // last
                    guard var whole = fragments.removeValue(forKey: code) else {
                        throw RDPError.malformed("a last fragment with no first one")
                    }
                    whole.append(data)
                    updates += try Update.parseFastPath(code: code, whole)
                }
            }
            return updates
        }
    }

    static func parseFastPath(code: UInt8, _ data: Data) throws -> [Update] {
        var r = WireReader(data)
        switch code {
        case 0x1: return [try parseBitmapUpdate(&r)]
        case 0x2: return [try parsePalette(&r)]
        case 0x4: return try parseSurfaceCommands(&r)
        case 0x5: return [.pointerHidden]
        case 0x6: return [.pointerDefault]
        case 0x8: return [.pointerPosition(x: Int(try r.u16le()), y: Int(try r.u16le()))]
        case 0x9: return [try parseColorPointer(&r, bitsPerPixel: 24)]
        case 0xA: return [.cachedPointer(index: Int(try r.u16le()))]
        case 0xB:
            let bitsPerPixel = Int(try r.u16le("the pointer depth"))
            return [try parseColorPointer(&r, bitsPerPixel: bitsPerPixel)]
        case 0xC: return [try parseLargePointer(&r)]
        default: return []   // orders, synchronize
        }
    }

    // MARK: Slow path

    static func parseSlowPathUpdate(_ data: Data) throws -> Update {
        var peek = WireReader(data)
        let updateType = try peek.u16le("the update type")
        var r = WireReader(data)
        switch updateType {
        case 0x0001: return try parseBitmapUpdate(&r)
        case 0x0002: return try parsePalette(&r)
        default: return .ignored
        }
    }

    static func parseSlowPathPointer(_ data: Data) throws -> Update {
        var r = WireReader(data)
        let messageType = try r.u16le("the pointer message type")
        _ = try r.u16le()
        switch messageType {
        case 0x0001:
            return try r.u32le("the system pointer") == 0 ? .pointerHidden : .pointerDefault
        case 0x0003:
            return .pointerPosition(x: Int(try r.u16le()), y: Int(try r.u16le()))
        case 0x0006:
            return try parseColorPointer(&r, bitsPerPixel: 24)
        case 0x0007:
            return .cachedPointer(index: Int(try r.u16le()))
        case 0x0008:
            let bitsPerPixel = Int(try r.u16le("the pointer depth"))
            return try parseColorPointer(&r, bitsPerPixel: bitsPerPixel)
        case 0x0009:
            return try parseLargePointer(&r)
        default:
            return .ignored
        }
    }

    // MARK: Bitmaps

    static func parseBitmapUpdate(_ r: inout WireReader) throws -> Update {
        _ = try r.u16le("the update type")
        let count = Int(try r.u16le("the rectangle count"))
        var bitmaps: [Bitmap] = []
        bitmaps.reserveCapacity(count)
        for _ in 0..<count {
            let left = Int(try r.u16le("a bitmap rectangle"))
            let top = Int(try r.u16le())
            let right = Int(try r.u16le())
            let bottom = Int(try r.u16le())
            let width = Int(try r.u16le())
            let height = Int(try r.u16le())
            let bitsPerPixel = Int(try r.u16le())
            let flags = try r.u16le()
            let length = Int(try r.u16le())
            let compressed = flags & 0x0001 != 0
            var data: Data
            if compressed, flags & 0x0400 == 0 {
                // TS_CD_HEADER, then the compressed body.
                guard length >= 8 else { throw RDPError.malformed("a compressed bitmap header") }
                _ = try r.u16le()
                let bodySize = Int(try r.u16le())
                _ = try r.u16le()
                _ = try r.u16le()
                data = try r.bytes(length - 8, "a compressed bitmap")
                if bodySize < data.count { data = data.prefix(bodySize) }
            } else {
                data = try r.bytes(length, "a bitmap")
            }
            bitmaps.append(Bitmap(
                destination: RDPRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1),
                width: width, height: height, bitsPerPixel: bitsPerPixel,
                compressed: compressed, data: data))
        }
        return .bitmaps(bitmaps)
    }

    static func parsePalette(_ r: inout WireReader) throws -> Update {
        _ = try r.u16le()
        _ = try r.u16le()
        let count = Int(try r.u32le("the palette size"))
        guard count <= 256 else { throw RDPError.malformed("a palette of \(count) colours") }
        var colours: [UInt32] = []
        for _ in 0..<count {
            let red = UInt32(try r.u8()), green = UInt32(try r.u8()), blue = UInt32(try r.u8())
            colours.append(red << 16 | green << 8 | blue)
        }
        return .palette(colours)
    }

    // MARK: Surface commands

    /// One update carries one or more of these: a whole frame, say, from the
    /// marker it starts with to the one it ends with.
    static func parseSurfaceCommands(_ r: inout WireReader) throws -> [Update] {
        var updates: [Update] = []
        while r.remaining >= 2 {
            let type = try r.u16le("a surface command")
            switch type {
            case 0x0001, 0x0006:
                let left = Int(try r.u16le()), top = Int(try r.u16le())
                let right = Int(try r.u16le()), bottom = Int(try r.u16le())
                let bitsPerPixel = Int(try r.u8())
                let flags = try r.u8()
                _ = try r.u8()
                let codec = try r.u8()
                let width = Int(try r.u16le()), height = Int(try r.u16le())
                let length = Int(try r.u32le())
                if flags & 0x01 != 0 { try r.skip(24) }
                let data = try r.bytes(length, "surface bits")
                updates.append(.surfaceBits(
                    destination: RDPRect(x: left, y: top, width: right - left, height: bottom - top),
                    codec: codec, bitsPerPixel: bitsPerPixel, width: width, height: height, data: data))
            case 0x0004:
                let action = try r.u16le()
                let frame = try r.u32le()
                updates.append(.frameMarker(begins: action == 0, frame: frame))
            default:
                throw RDPError.unsupported("surface command \(type)")
            }
        }
        return updates
    }

    // MARK: Pointers

    static func parseColorPointer(_ r: inout WireReader, bitsPerPixel: Int) throws -> Update {
        let cacheIndex = Int(try r.u16le("the pointer cache index"))
        let hotX = Int(try r.u16le()), hotY = Int(try r.u16le())
        let width = Int(try r.u16le()), height = Int(try r.u16le())
        let andLength = Int(try r.u16le())
        let xorLength = Int(try r.u16le())
        let xor = try r.bytes(xorLength, "the pointer's colour mask")
        let and = try r.bytes(andLength, "the pointer's transparency mask")
        return try pointer(
            width: width, height: height, hotX: hotX, hotY: hotY,
            bitsPerPixel: bitsPerPixel, xor: xor, and: and, cacheIndex: cacheIndex)
    }

    static func parseLargePointer(_ r: inout WireReader) throws -> Update {
        let bitsPerPixel = Int(try r.u16le("the pointer depth"))
        let cacheIndex = Int(try r.u16le())
        let hotX = Int(try r.u16le()), hotY = Int(try r.u16le())
        let width = Int(try r.u16le()), height = Int(try r.u16le())
        let andLength = Int(try r.u32le())
        let xorLength = Int(try r.u32le())
        let xor = try r.bytes(xorLength, "the pointer's colour mask")
        let and = try r.bytes(andLength, "the pointer's transparency mask")
        return try pointer(
            width: width, height: height, hotX: hotX, hotY: hotY,
            bitsPerPixel: bitsPerPixel, xor: xor, and: and, cacheIndex: cacheIndex)
    }

    /// A pointer in a form that is not known is left out, and the one before
    /// it stays. It is no reason to end a session.
    private static func pointer(
        width: Int, height: Int, hotX: Int, hotY: Int,
        bitsPerPixel: Int, xor: Data, and: Data, cacheIndex: Int
    ) throws -> Update {
        guard [1, 4, 8, 16, 24, 32].contains(bitsPerPixel) else { return .ignored }
        return .pointer(try decodePointer(
            width: width, height: height, hotX: hotX, hotY: hotY,
            bitsPerPixel: bitsPerPixel, xor: xor, and: and), cacheIndex: cacheIndex)
    }

    /// A Windows pointer is a colour mask and a transparency mask, both
    /// stored from the bottom row up, each row padded to two bytes. Where
    /// the transparency bit is set, black means "nothing" and white means
    /// "the screen inverted", which an image cannot be: that is drawn black.
    static func decodePointer(
        width: Int, height: Int, hotX: Int, hotY: Int,
        bitsPerPixel: Int, xor: Data, and: Data
    ) throws -> RDPPointer {
        guard width > 0, height > 0, width <= 384, height <= 384 else {
            return RDPPointer(width: 0, height: 0, hotspotX: 0, hotspotY: 0, bgra: [])
        }
        let xorStride = ((width * bitsPerPixel + 15) / 16) * 2
        let andStride = ((width + 15) / 16) * 2
        guard xor.count >= xorStride * height else { throw RDPError.truncated("a pointer's colour mask") }
        let hasAndMask = and.count >= andStride * height
        let xorBytes = Array(xor)
        let andBytes = Array(and)

        // A 32-bit pointer whose alpha is all zero is an old-style one.
        var usesAlpha = false
        if bitsPerPixel == 32 {
            for row in 0..<height where !usesAlpha {
                for x in 0..<width where xorBytes[row * xorStride + x * 4 + 3] != 0 {
                    usesAlpha = true
                    break
                }
            }
        }

        var bgra = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let stored = height - 1 - y
            for x in 0..<width {
                let andBit = hasAndMask && andBytes[stored * andStride + x / 8] & (0x80 >> UInt8(x % 8)) != 0
                var b: UInt8 = 0, g: UInt8 = 0, r: UInt8 = 0, a: UInt8 = 0xFF
                let o = stored * xorStride
                switch bitsPerPixel {
                case 32:
                    b = xorBytes[o + x * 4]; g = xorBytes[o + x * 4 + 1]; r = xorBytes[o + x * 4 + 2]
                    a = usesAlpha ? xorBytes[o + x * 4 + 3] : 0xFF
                case 24:
                    b = xorBytes[o + x * 3]; g = xorBytes[o + x * 3 + 1]; r = xorBytes[o + x * 3 + 2]
                case 16:
                    let p = UInt32(xorBytes[o + x * 2]) | UInt32(xorBytes[o + x * 2 + 1]) << 8
                    (r, g, b) = InterleavedCodec.rgb(p, bitsPerPixel: 16, palette: nil)
                case 8:
                    let value = xorBytes[o + x]
                    (r, g, b) = (value, value, value)
                case 4:
                    let pair = xorBytes[o + x / 2]
                    let value = (x % 2 == 0 ? pair >> 4 : pair & 0x0F) * 17
                    (r, g, b) = (value, value, value)
                default:  // 1
                    let set = xorBytes[o + x / 8] & (0x80 >> UInt8(x % 8)) != 0
                    (r, g, b) = set ? (255, 255, 255) : (0, 0, 0)
                }
                if andBit, !(usesAlpha && a != 0) {
                    let isBlack = r == 0 && g == 0 && b == 0
                    if isBlack {
                        a = 0
                    } else {
                        // Inverting, or XOR with a colour: shown as black.
                        (r, g, b, a) = (0, 0, 0, 0xFF)
                    }
                }
                let out = (y * width + x) * 4
                bgra[out] = b; bgra[out + 1] = g; bgra[out + 2] = r; bgra[out + 3] = a
            }
        }
        // A point outside the picture is moved to its edge. GTK takes no
        // such pointer, and the one before would stay up.
        return RDPPointer(
            width: width, height: height,
            hotspotX: min(hotX, width - 1), hotspotY: min(hotY, height - 1), bgra: bgra)
    }
}
