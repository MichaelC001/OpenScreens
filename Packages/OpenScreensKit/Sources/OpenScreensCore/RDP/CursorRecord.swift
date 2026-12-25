import Foundation
import RDP
import RFBProtocol

/// The shape of a pointer the way the engine takes one from a Mac: Apple's
/// CursorImageAlpha record (pseudo-encoding 1104), which has a cache id, then
/// zlib holding BGRA and a separate alpha plane. An empty record recalls an
/// id sent before.
enum CursorRecord {
    /// No pointer at all.
    static var hidden: (FramebufferRect, Data) {
        (FramebufferRect(x: 0, y: 0, width: 0, height: 0, encoding: .cursor), Data())
    }

    /// - Parameter isKnown: Whether this very shape was sent before, by the
    ///   same id.
    static func rect(_ pointer: RDPPointer, id: UInt32, isKnown: Bool = false) -> (FramebufferRect, Data) {
        guard pointer.width > 0, pointer.height > 0 else { return hidden }
        var payload = Data()
        payload.append(contentsOf: bigEndian(id))
        if isKnown {
            payload.append(contentsOf: bigEndian(0))
        } else {
            let count = pointer.width * pointer.height
            var raw = [UInt8](repeating: 0, count: count * 5)
            for i in 0..<count {
                raw[i * 4] = pointer.bgra[i * 4]
                raw[i * 4 + 1] = pointer.bgra[i * 4 + 1]
                raw[i * 4 + 2] = pointer.bgra[i * 4 + 2]
                raw[i * 4 + 3] = 0xFF
                raw[count * 4 + i] = pointer.bgra[i * 4 + 3]
            }
            let compressed = zlibStored(raw)
            payload.append(contentsOf: bigEndian(UInt32(compressed.count)))
            payload.append(contentsOf: compressed)
        }
        return (FramebufferRect(
            x: UInt16(clamping: pointer.hotspotX), y: UInt16(clamping: pointer.hotspotY),
            width: UInt16(clamping: pointer.width), height: UInt16(clamping: pointer.height),
            encoding: .unknown(1104)), payload)
    }

    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }

    /// A zlib stream of stored blocks: pointers are small, and a decoder
    /// that inflates takes it as it is.
    static func zlibStored(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x78, 0x01]
        var offset = 0
        repeat {
            let count = min(65535, data.count - offset)
            out.append(offset + count == data.count ? 1 : 0)
            out += [UInt8(count & 0xFF), UInt8(count >> 8), UInt8(~count & 0xFF), UInt8((~count >> 8) & 0xFF)]
            out += data[offset..<offset + count]
            offset += count
        } while offset < data.count
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        out += bigEndian(b << 16 | a)
        return out
    }
}
