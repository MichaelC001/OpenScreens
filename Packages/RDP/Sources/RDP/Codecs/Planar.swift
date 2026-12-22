import Foundation

/// The planar codec, "RDP 6.0 Bitmap Compression" ([MS-RDPEGDI] 2.2.2.5.1),
/// which servers compress 32-bit bitmaps with: each colour, and alpha, as a
/// plane of its own, every row but the first as the difference from the row
/// before, and runs of the same difference counted.
enum PlanarCodec {

    /// Decodes a bitmap of `width` by `height` pixels into BGRA, top row
    /// first. A bitmap update stores its rows from the bottom up, which
    /// `bottomUp` undoes.
    static func decode(_ data: Data, width: Int, height: Int, bottomUp: Bool) throws -> [UInt8] {
        guard width > 0, height > 0, !data.isEmpty else {
            throw RDPError.malformed("an empty planar bitmap")
        }
        return try data.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> [UInt8] in
            let src = source.bindMemory(to: UInt8.self)
            let header = src[0]
            let colourLossLevel = Int(header & 0x07)
            let subsampled = header & 0x08 != 0
            let runLength = header & 0x10 != 0
            let hasAlpha = header & 0x20 == 0
            guard !(subsampled && colourLossLevel == 0) else {
                throw RDPError.malformed("a planar bitmap subsamples RGB")
            }

            let planeSize = width * height
            let subWidth = (width + 1) / 2
            let subHeight = (height + 1) / 2
            let chromaWidth = subsampled ? subWidth : width
            let chromaHeight = subsampled ? subHeight : height

            var offset = 1
            func plane(width w: Int, height h: Int) throws -> [UInt8] {
                if runLength {
                    let (plane, used) = try decodeRunLengthPlane(src, from: offset, width: w, height: h)
                    offset += used
                    return plane
                }
                guard src.count - offset >= w * h else {
                    throw RDPError.truncated("a planar bitmap's raw plane")
                }
                let plane = Array(src[offset..<offset + w * h])
                offset += w * h
                return plane
            }

            let alpha = hasAlpha
                ? try plane(width: width, height: height) : [UInt8](repeating: 0xFF, count: planeSize)
            let first = try plane(width: width, height: height)
            let second = try plane(width: chromaWidth, height: chromaHeight)
            let third = try plane(width: chromaWidth, height: chromaHeight)

            if colourLossLevel == 0 {
                return join(
                    blue: third, green: second, red: first, alpha: alpha,
                    width: width, height: height, bottomUp: bottomUp)
            }

            // YCoCg, with the chroma halved and shifted by the colour loss
            // level when it was stored.
            let shift = colourLossLevel - 1
            var output = [UInt8](repeating: 0, count: planeSize * 4)
            output.withUnsafeMutableBufferPointer { out in
                for storedRow in 0..<height {
                    let row = bottomUp ? height - 1 - storedRow : storedRow
                    var o = row * width * 4
                    let rowStart = storedRow * width
                    let chromaRow = (subsampled ? storedRow / 2 : storedRow) * chromaWidth
                    for x in 0..<width {
                        let chromaIndex = chromaRow + (subsampled ? x / 2 : x)
                        let y = Int(first[rowStart + x])
                        let co = Int(Int8(truncatingIfNeeded: Int(second[chromaIndex]) << shift))
                        let cg = Int(Int8(truncatingIfNeeded: Int(third[chromaIndex]) << shift))
                        out[o] = UInt8(clamping: y - co - cg)
                        out[o + 1] = UInt8(clamping: y + cg)
                        out[o + 2] = UInt8(clamping: y + co - cg)
                        out[o + 3] = alpha[rowStart + x]
                        o += 4
                    }
                }
            }
            return output
        }
    }

    /// The picture whose planes these are. Each pixel is written whole, in a
    /// loop with nothing to decide in it, so that the compiler can have
    /// several done at a time.
    private static func join(
        blue: [UInt8], green: [UInt8], red: [UInt8], alpha: [UInt8],
        width: Int, height: Int, bottomUp: Bool
    ) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: width * height * 4)
        output.withUnsafeMutableBytes { output in
            let pixels = output.bindMemory(to: UInt32.self)
            blue.withUnsafeBufferPointer { b in green.withUnsafeBufferPointer { g in
                red.withUnsafeBufferPointer { r in alpha.withUnsafeBufferPointer { a in
                    for row in 0..<height {
                        let from = row * width
                        let to = (bottomUp ? height - 1 - row : row) * width
                        for x in 0..<width {
                            let pixel = UInt32(b[from + x]) | UInt32(g[from + x]) << 8
                                | UInt32(r[from + x]) << 16 | UInt32(a[from + x]) << 24
                            pixels[to + x] = pixel.littleEndian
                        }
                    }
                } }
            } }
        }
        return output
    }

    /// One plane: each row a run of segments, each segment some literal
    /// bytes and then a run of the last one. After the first row the bytes
    /// are differences from the row above, kept in sign-magnitude form.
    static func decodeRunLengthPlane(
        _ src: UnsafeBufferPointer<UInt8>, from start: Int, width: Int, height: Int
    ) throws -> (plane: [UInt8], used: Int) {
        var plane = [UInt8](repeating: 0, count: width * height)
        var p = start
        try plane.withUnsafeMutableBufferPointer { out in
            for row in 0..<height {
                let base = row * width
                let previous = base - width
                var x = 0
                var value: UInt8 = 0
                while x < width {
                    guard p < src.count else { throw RDPError.truncated("a planar run-length plane") }
                    let control = src[p]
                    p += 1
                    var run = Int(control & 0x0F)
                    var raw = Int(control >> 4)
                    if run == 1 {
                        run = raw + 16
                        raw = 0
                    } else if run == 2 {
                        run = raw + 32
                        raw = 0
                    }
                    guard x + raw + run <= width else {
                        throw RDPError.malformed("a planar run goes past the end of its row")
                    }
                    guard src.count - p >= raw else { throw RDPError.truncated("a planar run-length plane") }
                    if row == 0 {
                        for i in 0..<raw {
                            value = src[p + i]
                            out[base + x + i] = value
                        }
                        for i in raw..<raw + run { out[base + x + i] = value }
                    } else {
                        for i in 0..<raw {
                            let coded = src[p + i]
                            value = coded & 1 != 0 ? ~(coded >> 1) : coded >> 1
                            out[base + x + i] = out[previous + x + i] &+ value
                        }
                        // With no difference it is the row above again.
                        if value == 0, run > 0 {
                            (out.baseAddress! + base + x + raw)
                                .update(from: out.baseAddress! + previous + x + raw, count: run)
                        } else {
                            for i in raw..<raw + run { out[base + x + i] = out[previous + x + i] &+ value }
                        }
                    }
                    p += raw
                    x += raw + run
                }
            }
        }
        return (plane, p - start)
    }

    // MARK: Encoding

    /// Encodes BGRA, top row first, as a planar bitmap without alpha, run
    /// length coded and lossless. For the test server; a client never
    /// encodes.
    static func encode(bgra: [UInt8], width: Int, height: Int, bottomUp: Bool) -> [UInt8] {
        var output: [UInt8] = [0x10 | 0x20]   // RLE, no alpha, no colour loss
        for channel in [2, 1, 0] {
            var plane = [UInt8](repeating: 0, count: width * height)
            for storedRow in 0..<height {
                let row = bottomUp ? height - 1 - storedRow : storedRow
                for x in 0..<width {
                    plane[storedRow * width + x] = bgra[(row * width + x) * 4 + channel]
                }
            }
            output += encodeRunLengthPlane(plane, width: width, height: height)
        }
        return output
    }

    static func encodeRunLengthPlane(_ plane: [UInt8], width: Int, height: Int) -> [UInt8] {
        var output: [UInt8] = []
        for row in 0..<height {
            // The bytes to code: the row itself, or its differences.
            var symbols = [UInt8](repeating: 0, count: width)
            for x in 0..<width {
                let value = plane[row * width + x]
                if row == 0 {
                    symbols[x] = value
                } else {
                    let delta = Int(value) - Int(plane[(row - 1) * width + x])
                    let wrapped = delta > 127 ? delta - 256 : (delta < -128 ? delta + 256 : delta)
                    symbols[x] = wrapped >= 0 ? UInt8(wrapped << 1) : UInt8(((-wrapped - 1) << 1) | 1)
                }
            }
            // Segments of up to 15 literals; a run repeats the last literal,
            // so each run follows at least one literal. Every segment here
            // is literals only, then a run of at most 15, which keeps the
            // encoder simple and the decoder fully exercised.
            var x = 0
            while x < width {
                var raw = min(15, width - x)
                // Stop the literals where a run of the last one begins.
                var runAfter = 0
                for i in 0..<raw {
                    var length = 0
                    while x + i + 1 + length < width, length < 15,
                          symbols[x + i + 1 + length] == symbols[x + i] {
                        length += 1
                    }
                    if length >= 3 {
                        raw = i + 1
                        runAfter = length
                        break
                    }
                }
                output.append(UInt8(raw << 4 | (runAfter >= 3 ? runAfter : 0)))
                if runAfter < 3 { runAfter = 0 }
                output += symbols[x..<x + raw]
                x += raw + runAfter
            }
        }
        return output
    }
}

/// For the probe, which compares this decoder with another.
package enum PlanarDebug {
    package static func decode(_ data: Data, width: Int, height: Int) throws -> [UInt8] {
        try PlanarCodec.decode(Data(data), width: width, height: height, bottomUp: true)
    }
}
