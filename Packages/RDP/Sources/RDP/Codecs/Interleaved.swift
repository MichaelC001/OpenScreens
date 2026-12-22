import Foundation

/// Interleaved run-length encoding ([MS-RDPBCGR] 2.2.9.1.1.3.1.2.4), which
/// servers compress bitmaps of 8, 15, 16 and 24 bits per pixel with.
///
/// Rows are stored from the bottom up, and most orders are relative to the
/// row decoded before: a background run copies it, a foreground run copies
/// it with the foreground colour XORed in.
enum InterleavedCodec {

    /// Decodes into BGRA, top row first.
    static func decode(
        _ data: Data, width: Int, height: Int, bitsPerPixel: Int, palette: [UInt32]? = nil
    ) throws -> [UInt8] {
        let bytesPerPixel: Int
        let white: UInt32
        switch bitsPerPixel {
        case 8: bytesPerPixel = 1; white = 0xFF
        case 15: bytesPerPixel = 2; white = 0x7FFF
        case 16: bytesPerPixel = 2; white = 0xFFFF
        case 24: bytesPerPixel = 3; white = 0xFF_FFFF
        default: throw RDPError.unsupported("interleaved bitmaps of \(bitsPerPixel) bits per pixel")
        }
        guard width > 0, height > 0 else { throw RDPError.malformed("an empty bitmap") }
        var pixels = [UInt32](repeating: 0, count: width * height)
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            try pixels.withUnsafeMutableBufferPointer { dst in
                try decompress(
                    raw.bindMemory(to: UInt8.self), into: dst, rowDelta: width,
                    bytesPerPixel: bytesPerPixel, white: white)
            }
        }
        return convert(pixels, width: width, height: height, bitsPerPixel: bitsPerPixel, palette: palette)
    }

    private static func decompress(
        _ src: UnsafeBufferPointer<UInt8>, into dst: UnsafeMutableBufferPointer<UInt32>,
        rowDelta: Int, bytesPerPixel: Int, white: UInt32
    ) throws {
        var s = 0
        var d = 0
        let end = dst.count
        var foreground = white
        var insertForeground = false
        var firstLine = true

        func readPixel() throws -> UInt32 {
            guard src.count - s >= bytesPerPixel else { throw RDPError.truncated("an interleaved pixel") }
            var value: UInt32 = 0
            for i in 0..<bytesPerPixel { value |= UInt32(src[s + i]) << (8 * UInt32(i)) }
            s += bytesPerPixel
            return value
        }
        func byte() throws -> UInt8 {
            guard s < src.count else { throw RDPError.truncated("an interleaved order") }
            defer { s += 1 }
            return src[s]
        }
        func room(_ count: Int) throws {
            guard count >= 0, end - d >= count else {
                throw RDPError.malformed("an interleaved bitmap overruns its size")
            }
        }
        func above(_ index: Int) -> UInt32 { firstLine ? 0 : dst[index - rowDelta] }
        func foregroundBackground(_ mask: UInt8, bits: Int) throws {
            try room(bits)
            for bit in 0..<bits {
                let base = above(d)
                dst[d] = mask & (1 << UInt8(bit)) != 0 ? base ^ foreground : base
                d += 1
            }
        }

        while s < src.count {
            if firstLine, d >= rowDelta {
                firstLine = false
                insertForeground = false
            }
            let header = src[s]
            let code: UInt8
            if header & 0xC0 != 0xC0 {
                code = header >> 5
            } else if header & 0xF0 == 0xF0 {
                code = header
            } else {
                code = header >> 4
            }

            // The run length, and the bytes the order's header takes.
            func runLength() throws -> Int {
                switch code {
                case 0x02:  // REGULAR_FGBG_IMAGE
                    let length = Int(header & 0x1F)
                    s += 1
                    return length == 0 ? Int(try byte()) + 1 : length * 8
                case 0x0D:  // LITE_SET_FG_FGBG_IMAGE
                    let length = Int(header & 0x0F)
                    s += 1
                    return length == 0 ? Int(try byte()) + 1 : length * 8
                case 0x00, 0x01, 0x03, 0x04:
                    let length = Int(header & 0x1F)
                    s += 1
                    return length == 0 ? Int(try byte()) + 32 : length
                case 0x0C, 0x0E:
                    let length = Int(header & 0x0F)
                    s += 1
                    return length == 0 ? Int(try byte()) + 16 : length
                default:  // MEGA_MEGA: a 16-bit length follows
                    s += 1
                    let low = Int(try byte())
                    let high = Int(try byte())
                    return high << 8 | low
                }
            }

            switch code {
            case 0x00, 0xF0:  // background run
                var length = try runLength()
                try room(length)
                if insertForeground, length > 0 {
                    dst[d] = above(d) ^ foreground
                    d += 1
                    length -= 1
                }
                for _ in 0..<length {
                    dst[d] = above(d)
                    d += 1
                }
                insertForeground = true
                continue

            case 0x01, 0xF1, 0x0C, 0xF6:  // foreground run, maybe setting the colour
                let length = try runLength()
                if code == 0x0C || code == 0xF6 { foreground = try readPixel() }
                try room(length)
                for _ in 0..<length {
                    dst[d] = above(d) ^ foreground
                    d += 1
                }

            case 0x0E, 0xF8:  // dithered run: two colours, alternating
                let length = try runLength()
                let a = try readPixel()
                let b = try readPixel()
                try room(length * 2)
                for _ in 0..<length {
                    dst[d] = a
                    dst[d + 1] = b
                    d += 2
                }

            case 0x03, 0xF3:  // colour run
                let length = try runLength()
                let colour = try readPixel()
                try room(length)
                for _ in 0..<length {
                    dst[d] = colour
                    d += 1
                }

            case 0x02, 0xF2, 0x0D, 0xF7:  // foreground and background bitmask
                var length = try runLength()
                if code == 0x0D || code == 0xF7 { foreground = try readPixel() }
                while length > 8 {
                    try foregroundBackground(try byte(), bits: 8)
                    length -= 8
                }
                if length > 0 {
                    try foregroundBackground(try byte(), bits: length)
                }

            case 0x04, 0xF4:  // colour image: literal pixels
                let length = try runLength()
                try room(length)
                for _ in 0..<length {
                    dst[d] = try readPixel()
                    d += 1
                }

            case 0xF9:
                s += 1
                try foregroundBackground(0x03, bits: 8)
            case 0xFA:
                s += 1
                try foregroundBackground(0x05, bits: 8)
            case 0xFD:
                s += 1
                try room(1)
                dst[d] = white
                d += 1
            case 0xFE:
                s += 1
                try room(1)
                dst[d] = 0
                d += 1

            default:
                throw RDPError.malformed(String(format: "an interleaved order 0x%02x", header))
            }
            insertForeground = false
        }
    }

    /// Pixels in their stored depth, bottom row first, to BGRA top row first.
    static func convert(
        _ pixels: [UInt32], width: Int, height: Int, bitsPerPixel: Int, palette: [UInt32]?
    ) -> [UInt8] {
        var output = [UInt8](repeating: 0xFF, count: width * height * 4)
        output.withUnsafeMutableBufferPointer { out in
            for storedRow in 0..<height {
                let row = height - 1 - storedRow
                var o = row * width * 4
                for x in 0..<width {
                    let p = pixels[storedRow * width + x]
                    let (r, g, b) = Self.rgb(p, bitsPerPixel: bitsPerPixel, palette: palette)
                    out[o] = b
                    out[o + 1] = g
                    out[o + 2] = r
                    o += 4
                }
            }
        }
        return output
    }

    @inline(__always)
    static func rgb(_ p: UInt32, bitsPerPixel: Int, palette: [UInt32]?) -> (UInt8, UInt8, UInt8) {
        switch bitsPerPixel {
        case 24, 32:
            return (UInt8(truncatingIfNeeded: p >> 16), UInt8(truncatingIfNeeded: p >> 8), UInt8(truncatingIfNeeded: p))
        case 16:
            let r = UInt8((p >> 11) & 0x1F), g = UInt8((p >> 5) & 0x3F), b = UInt8(p & 0x1F)
            return (r << 3 | r >> 2, g << 2 | g >> 4, b << 3 | b >> 2)
        case 15:
            let r = UInt8((p >> 10) & 0x1F), g = UInt8((p >> 5) & 0x1F), b = UInt8(p & 0x1F)
            return (r << 3 | r >> 2, g << 3 | g >> 2, b << 3 | b >> 2)
        default:
            let entry = palette.flatMap { Int(p) < $0.count ? $0[Int(p)] : nil } ?? (p << 16 | p << 8 | p)
            return (UInt8(truncatingIfNeeded: entry >> 16), UInt8(truncatingIfNeeded: entry >> 8), UInt8(truncatingIfNeeded: entry))
        }
    }

    /// Uncompressed bitmap data, bottom row first, to BGRA top row first.
    static func decodeUncompressed(
        _ data: Data, width: Int, height: Int, bitsPerPixel: Int, palette: [UInt32]?
    ) throws -> [UInt8] {
        guard [8, 15, 16, 24, 32].contains(bitsPerPixel) else {
            throw RDPError.unsupported("bitmaps of \(bitsPerPixel) bits per pixel")
        }
        let bytesPerPixel = (bitsPerPixel + 7) / 8
        let rowBytes = width * bytesPerPixel
        guard data.count >= rowBytes * height else {
            throw RDPError.truncated("an uncompressed bitmap")
        }
        var output = [UInt8](repeating: 0xFF, count: width * height * 4)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let src = raw.bindMemory(to: UInt8.self)
            output.withUnsafeMutableBufferPointer { out in
                for storedRow in 0..<height {
                    let row = height - 1 - storedRow
                    var s = storedRow * rowBytes
                    var o = row * width * 4
                    for _ in 0..<width {
                        var p: UInt32 = 0
                        for i in 0..<bytesPerPixel { p |= UInt32(src[s + i]) << (8 * UInt32(i)) }
                        s += bytesPerPixel
                        let (r, g, b) = rgb(p, bitsPerPixel: bitsPerPixel, palette: palette)
                        out[o] = b
                        out[o + 1] = g
                        out[o + 2] = r
                        o += 4
                    }
                }
            }
        }
        return output
    }
}

/// For the probe, which compares this decoder with another.
package enum InterleavedDebug {
    package static func decode(_ data: Data, width: Int, height: Int, bitsPerPixel: Int) throws -> [UInt8] {
        try InterleavedCodec.decode(Data(data), width: width, height: height, bitsPerPixel: bitsPerPixel)
    }
}
