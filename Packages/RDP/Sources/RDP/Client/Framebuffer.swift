import Foundation

/// A rectangle of the desktop, in pixels.
public struct RDPRect: Equatable, Hashable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var isEmpty: Bool { width <= 0 || height <= 0 }
    public var maxX: Int { x + width }
    public var maxY: Int { y + height }
    var area: Int { isEmpty ? 0 : width * height }

    func union(_ other: RDPRect) -> RDPRect {
        if isEmpty { return other }
        if other.isEmpty { return self }
        let minX = min(x, other.x), minY = min(y, other.y)
        return RDPRect(x: minX, y: minY, width: max(maxX, other.maxX) - minX, height: max(maxY, other.maxY) - minY)
    }

    func intersection(_ other: RDPRect) -> RDPRect {
        let minX = max(x, other.x), minY = max(y, other.y)
        let w = min(maxX, other.maxX) - minX, h = min(maxY, other.maxY) - minY
        return w > 0 && h > 0 ? RDPRect(x: minX, y: minY, width: w, height: h) : RDPRect(x: 0, y: 0, width: 0, height: 0)
    }

    func touches(_ other: RDPRect) -> Bool {
        x <= other.maxX && other.x <= maxX && y <= other.maxY && other.y <= maxY
    }
}

/// The desktop as the client has it: 32-bit BGRA, top row first, and what
/// has changed since it was last looked at.
struct Framebuffer {
    private(set) var width: Int
    private(set) var height: Int
    private(set) var pixels: [UInt8]
    private var damage: [RDPRect] = []

    /// Whether a desktop of this size is one to keep. The protocol lets a
    /// server name any up to 65535 by 65535, which is 16 GB of pixels. As many
    /// as 8192 by 8192 are kept, the most this client asks for, in whatever
    /// shape: several screens side by side are wider than that.
    static func canHold(width: Int, height: Int) -> Bool { width * height <= 8192 * 8192 }

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
        // Opaque black until the server draws.
        for i in stride(from: 3, to: pixels.count, by: 4) { pixels[i] = 0xFF }
    }

    var bounds: RDPRect { RDPRect(x: 0, y: 0, width: width, height: height) }
    var hasDamage: Bool { !damage.isEmpty }

    /// Copies a decoded bitmap (BGRA, `sourceWidth` pixels to a row) to the
    /// desktop, clipped to `destination` and to the desktop itself.
    mutating func blit(_ source: [UInt8], sourceWidth: Int, to destination: RDPRect) {
        let clipped = destination.intersection(bounds)
        guard !clipped.isEmpty else { return }
        let skipX = clipped.x - destination.x
        let skipY = clipped.y - destination.y
        let rowBytes = clipped.width * 4
        let sourceRows = source.count / (sourceWidth * 4)
        pixels.withUnsafeMutableBytes { out in
            source.withUnsafeBytes { src in
                for row in 0..<clipped.height {
                    let sourceRow = skipY + row
                    guard sourceRow < sourceRows else { break }
                    let from = (sourceRow * sourceWidth + skipX) * 4
                    let to = ((clipped.y + row) * width + clipped.x) * 4
                    out.baseAddress!.advanced(by: to)
                        .copyMemory(from: src.baseAddress!.advanced(by: from), byteCount: rowBytes)
                }
            }
        }
        note(clipped)
    }

    mutating func fill(_ rect: RDPRect, b: UInt8, g: UInt8, r: UInt8) {
        let clipped = rect.intersection(bounds)
        guard !clipped.isEmpty else { return }
        pixels.withUnsafeMutableBufferPointer { out in
            for row in clipped.y..<clipped.maxY {
                var o = (row * width + clipped.x) * 4
                for _ in 0..<clipped.width {
                    out[o] = b; out[o + 1] = g; out[o + 2] = r; out[o + 3] = 0xFF
                    o += 4
                }
            }
        }
        note(clipped)
    }

    /// Moves a rectangle of the desktop, as a scroll does.
    mutating func copy(from source: RDPRect, toX x: Int, toY y: Int) {
        let destination = RDPRect(x: x, y: y, width: source.width, height: source.height).intersection(bounds)
        let from = RDPRect(x: source.x + (destination.x - x), y: source.y + (destination.y - y),
                           width: destination.width, height: destination.height).intersection(bounds)
        guard !from.isEmpty, from.width == destination.width, from.height == destination.height else { return }
        let rowBytes = from.width * 4
        let rows = Array(0..<from.height)
        let ordered = destination.y > from.y ? rows.reversed() : rows
        pixels.withUnsafeMutableBytes { buffer in
            for row in ordered {
                let s = ((from.y + row) * width + from.x) * 4
                let d = ((destination.y + row) * width + destination.x) * 4
                buffer.baseAddress!.advanced(by: d).copyMemory(
                    from: UnsafeRawPointer(buffer.baseAddress!.advanced(by: s)), byteCount: rowBytes)
            }
        }
        note(destination)
    }

    mutating func noteEverything() {
        damage = [bounds]
    }

    private mutating func note(_ rect: RDPRect) {
        // Merge into a rectangle it overlaps or borders, so a picture drawn
        // as many tiles goes out as a few rectangles.
        var merged = rect
        var index = 0
        while index < damage.count {
            if damage[index].touches(merged) {
                merged = merged.union(damage.remove(at: index))
                index = 0
            } else {
                index += 1
            }
        }
        damage.append(merged)
        if damage.count > 24 {
            damage = [damage.reduce(damage[0]) { $0.union($1) }]
        }
    }

    /// What changed since the last call, and the pixels of each change.
    mutating func takeDamage() -> [(RDPRect, Data)] {
        let rects = damage
        damage.removeAll(keepingCapacity: true)
        return rects.map { ($0, pixelData(in: $0)) }
    }

    func pixelData(in rect: RDPRect) -> Data {
        let rowBytes = rect.width * 4
        var data = Data(count: rowBytes * rect.height)
        data.withUnsafeMutableBytes { out in
            pixels.withUnsafeBytes { src in
                for row in 0..<rect.height {
                    out.baseAddress!.advanced(by: row * rowBytes).copyMemory(
                        from: src.baseAddress!.advanced(by: ((rect.y + row) * width + rect.x) * 4),
                        byteCount: rowBytes)
                }
            }
        }
        return data
    }
}
