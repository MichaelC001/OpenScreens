import Foundation

/// The capability sets of the Demand Active and Confirm Active PDUs: what
/// the server can send and what the client can take.
enum Capabilities {

    /// What the server's Demand Active says about it.
    struct Server: Equatable {
        var desktopWidth = 0
        var desktopHeight = 0
        var bitsPerPixel = 32
        var supportsFastPathOutput = false
        var inputFlags: UInt16 = 0
        var multifragmentMaxRequestSize: UInt32 = 0
        var virtualChannelChunkSize: UInt32 = 1600
        var surfaceCommands: UInt32 = 0
        var supportsFrameAcknowledge = false
        var largePointer: UInt16 = 0
        var supportsRefreshRect = false
        var supportsSuppressOutput = false

        var takesFastPathInput: Bool { inputFlags & (0x0008 | 0x0020) != 0 }
        var takesUnicode: Bool { inputFlags & 0x0010 != 0 }
        var takesHorizontalWheel: Bool { inputFlags & 0x0100 != 0 }
        var takesExtendedButtons: Bool { inputFlags & 0x0004 != 0 }

        static func parse(_ reader: inout WireReader, count: Int) throws -> Server {
            var server = Server()
            for _ in 0..<count {
                guard reader.remaining >= 4 else { break }
                let type = try reader.u16le("a capability set")
                let length = Int(try reader.u16le("a capability set"))
                guard length >= 4 else { throw RDPError.malformed("a capability set of \(length) bytes") }
                var set = try reader.sub(length - 4, "a capability set")
                switch type {
                case 0x0001:  // general
                    try set.skip(10)
                    let extraFlags = try set.u16le()
                    server.supportsFastPathOutput = extraFlags & 0x0001 != 0
                    if set.remaining >= 8 {
                        try set.skip(6)
                        server.supportsRefreshRect = try set.u8() != 0
                        server.supportsSuppressOutput = try set.u8() != 0
                    }
                case 0x0002:  // bitmap
                    server.bitsPerPixel = Int(try set.u16le())
                    try set.skip(6)
                    server.desktopWidth = Int(try set.u16le())
                    server.desktopHeight = Int(try set.u16le())
                case 0x000D:  // input
                    server.inputFlags = try set.u16le()
                case 0x0014:  // virtual channel
                    _ = try set.u32le()
                    // The protocol has it between these two, and one chunk
                    // has to fit the fields that say how long it is.
                    if set.remaining >= 4 { server.virtualChannelChunkSize = min(max(1600, try set.u32le()), 16_256) }
                case 0x001A:  // multifragment update
                    server.multifragmentMaxRequestSize = try set.u32le()
                case 0x001B:  // large pointer
                    server.largePointer = try set.u16le()
                case 0x001C:  // surface commands
                    server.surfaceCommands = try set.u32le()
                case 0x001E:  // frame acknowledge
                    server.supportsFrameAcknowledge = true
                default:
                    break
                }
            }
            return server
        }
    }

    /// The largest update the server is told it may send in parts: a whole
    /// desktop as it is, and what goes around it.
    static func largestUpdate(width: Int, height: Int) -> Int {
        max(0x10000, width * height * 4 + 16384)
    }

    /// The client's capability sets, and how many there are.
    static func client(
        width: Int, height: Int, keyboardLayout: UInt32
    ) -> (count: Int, bytes: [UInt8]) {
        var sets: [[UInt8]] = []
        func add(_ type: UInt16, _ body: (inout WireWriter) -> Void) {
            var w = WireWriter(capacity: 96)
            w.u16le(type)
            w.u16le(0)
            body(&w)
            w.patchU16le(at: 2, UInt16(w.count))
            sets.append(Array(w.data))
        }

        add(0x0001) { w in  // general
            #if os(iOS)
            w.u16le(5)               // OSMAJORTYPE_IOS
            #elseif os(macOS)
            w.u16le(6)               // OSMAJORTYPE_OSX
            #else
            w.u16le(4)               // OSMAJORTYPE_UNIX
            #endif
            w.u16le(0)
            w.u16le(0x0200)          // TS_CAPS_PROTOCOLVERSION
            w.u16le(0)
            w.u16le(0)               // compression types
            // FASTPATH_OUTPUT_SUPPORTED, LONG_CREDENTIALS_SUPPORTED,
            // AUTORECONNECT_SUPPORTED, ENC_SALTED_CHECKSUM,
            // NO_BITMAP_COMPRESSION_HDR
            w.u16le(0x041D)
            w.u16le(0)
            w.u16le(0)
            w.u16le(0)
            w.u8(1)                  // refresh rect
            w.u8(1)                  // suppress output
        }
        add(0x0002) { w in  // bitmap
            w.u16le(32)
            w.u16le(1); w.u16le(1); w.u16le(1)
            w.u16le(UInt16(width))
            w.u16le(UInt16(height))
            w.u16le(0)
            w.u16le(1)               // desktop resize
            w.u16le(1)               // bitmap compression
            w.u8(0)
            // DRAW_ALLOW_SKIP_ALPHA. Not colour subsampling or dynamic colour
            // fidelity: the picture keeps its colours exactly.
            w.u8(0x08)
            w.u16le(1)               // multiple rectangles
            w.u16le(0)
        }
        add(0x0003) { w in  // order: none, so everything comes as bitmaps
            w.zeros(16)
            w.u32le(0)
            w.u16le(1)
            w.u16le(20)
            w.u16le(0)
            w.u16le(1)
            w.u16le(0)
            w.u16le(0x002A)          // negotiate, zero bounds deltas, colour index
            w.zeros(32)
            w.u16le(0x06A1)
            w.u16le(0)
            w.u32le(0)
            w.u32le(480 * 480)
            w.u16le(0)
            w.u16le(0)
            w.u16le(0)
            w.u16le(0)
        }
        add(0x0013) { w in  // bitmap cache, revision 2, with no caches
            w.u16le(0)
            w.u8(0)
            w.u8(0)
            w.zeros(20)
            w.zeros(12)
        }
        add(0x000A) { w in  // colour table cache
            w.u16le(6)
            w.u16le(0)
        }
        add(0x0005) { w in  // control
            w.u16le(0); w.u16le(0); w.u16le(2); w.u16le(2)
        }
        add(0x0007) { w in  // window activation
            w.zeros(8)
        }
        add(0x0008) { w in  // pointer: colour and new (alpha) pointers
            w.u16le(1)
            w.u16le(25)
            w.u16le(25)
        }
        add(0x0009) { w in  // share
            w.u16le(0); w.u16le(0)
        }
        add(0x000D) { w in  // input
            // SCANCODES, MOUSEX, FASTPATH_INPUT, UNICODE, FASTPATH_INPUT2,
            // MOUSE_HWHEEL
            w.u16le(0x013D)
            w.u16le(0)
            w.u32le(keyboardLayout)
            w.u32le(4)
            w.u32le(0)
            w.u32le(12)
            w.zeros(64)
        }
        add(0x000C) { w in  // sound: beeps
            w.u16le(1); w.u16le(0)
        }
        add(0x000E) { w in  // font
            w.u16le(1); w.u16le(0)
        }
        add(0x000F) { w in  // brush
            w.u32le(0)
        }
        add(0x0010) { w in  // glyph cache: none
            w.zeros(40)
            w.u32le(0)
            w.u16le(0)
            w.u16le(0)
        }
        add(0x0011) { w in  // offscreen bitmap cache: none
            w.u32le(0); w.u16le(0); w.u16le(0)
        }
        add(0x0014) { w in  // virtual channel
            w.u32le(0)
            w.u32le(1600)
        }
        add(0x0019) { w in  // desktop composition
            w.u16le(1)
        }
        add(0x001A) { w in  // multifragment update: room for a whole screen
            w.u32le(UInt32(largestUpdate(width: width, height: height)))
        }
        add(0x001B) { w in  // large pointer: 96 and 384 pixels square
            w.u16le(0x0003)
        }
        add(0x001C) { w in  // surface commands
            // SET_SURFACE_BITS, FRAME_MARKER, STREAM_SURFACE_BITS
            w.u32le(0x0000_0052)
            w.u32le(0)
        }
        add(0x001D) { w in  // bitmap codecs: none beyond the classic ones
            w.u8(0)
        }
        add(0x001E) { w in  // frame acknowledge
            w.u32le(2)
        }
        return (sets.count, sets.flatMap { $0 })
    }
}
