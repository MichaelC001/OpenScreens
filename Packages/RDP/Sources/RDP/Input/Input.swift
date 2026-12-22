import Foundation

/// One input event for the server.
public enum RDPInputEvent: Equatable, Sendable {
    /// A key by its PC/AT (set 1) scan code. `extended` is the E0 prefix.
    case scancode(UInt8, extended: Bool, released: Bool)
    /// The E1 prefix, which only Pause uses.
    case scancodeExtended1(UInt8, released: Bool)
    /// A UTF-16 code unit, typed whatever the keyboard layout.
    case unicode(UInt16, released: Bool)
    /// PTRFLAGS_* and a position in desktop pixels.
    case mouse(flags: UInt16, x: Int, y: Int)
    /// PTRXFLAGS_* for the fourth and fifth buttons.
    case extendedMouse(flags: UInt16, x: Int, y: Int)
    /// The state of Scroll, Num, Caps and Kana Lock.
    case synchronize(toggles: UInt32)
}

extension RDPInputEvent {
    /// A key or a button let go of.
    var isRelease: Bool {
        switch self {
        case .scancode(_, _, let released), .scancodeExtended1(_, let released), .unicode(_, let released):
            return released
        case .mouse(let flags, _, _):
            let buttons = PointerFlags.button1 | PointerFlags.button2 | PointerFlags.button3
            return flags & buttons != 0 && flags & PointerFlags.down == 0
        case .extendedMouse(let flags, _, _):
            return flags & PointerFlags.xDown == 0
        case .synchronize:
            return false
        }
    }
}

public enum PointerFlags {
    public static let horizontalWheel: UInt16 = 0x0400
    public static let wheel: UInt16 = 0x0200
    public static let wheelNegative: UInt16 = 0x0100
    public static let move: UInt16 = 0x0800
    public static let down: UInt16 = 0x8000
    public static let button1: UInt16 = 0x1000
    public static let button2: UInt16 = 0x2000
    public static let button3: UInt16 = 0x4000
    public static let xDown: UInt16 = 0x8000
    public static let xButton1: UInt16 = 0x0001
    public static let xButton2: UInt16 = 0x0002
}

enum InputPDU {

    /// As many events as one PDU can hold: a fast-path one counts them in a
    /// byte.
    static let mostEvents = 255

    /// A fast-path input PDU holding the events.
    static func fastPath(_ events: [RDPInputEvent]) -> Data {
        var body = WireWriter(capacity: events.count * 7)
        for event in events {
            switch event {
            case let .scancode(code, extended, released):
                body.u8(0 << 5 | (released ? 0x01 : 0) | (extended ? 0x02 : 0))
                body.u8(code)
            case let .scancodeExtended1(code, released):
                body.u8(0 << 5 | (released ? 0x01 : 0) | 0x04)
                body.u8(code)
            case let .unicode(unit, released):
                body.u8(4 << 5 | (released ? 0x01 : 0))
                body.u16le(unit)
            case let .mouse(flags, x, y):
                body.u8(1 << 5)
                body.u16le(flags)
                body.u16le(UInt16(clamping: max(0, x)))
                body.u16le(UInt16(clamping: max(0, y)))
            case let .extendedMouse(flags, x, y):
                body.u8(2 << 5)
                body.u16le(flags)
                body.u16le(UInt16(clamping: max(0, x)))
                body.u16le(UInt16(clamping: max(0, y)))
            case let .synchronize(toggles):
                body.u8(3 << 5 | UInt8(toggles & 0x1F))
            }
        }
        // Up to fifteen events are counted in the header; more, in a byte
        // after the length.
        let count = events.count
        let countInHeader = count <= 15 ? count : 0
        let countByte = countInHeader == 0 ? 1 : 0
        var length = 1 + 1 + countByte + body.count
        if length > 0x7F { length += 1 }
        var w = WireWriter(capacity: length)
        w.u8(UInt8(countInHeader << 2))
        if length > 0x7F {
            w.u8(0x80 | UInt8(length >> 8))
            w.u8(UInt8(length & 0xFF))
        } else {
            w.u8(UInt8(length))
        }
        if countByte == 1 { w.u8(UInt8(count)) }
        w.bytes(body.data)
        return w.data
    }

    /// The same events as a slow-path Input PDU body, for a server that does
    /// not take fast-path input.
    static func slowPathBody(_ events: [RDPInputEvent]) -> [UInt8] {
        var w = WireWriter(capacity: 4 + events.count * 12)
        w.u16le(UInt16(events.count))
        w.u16le(0)
        for event in events {
            w.u32le(0)  // event time
            switch event {
            case let .scancode(code, extended, released):
                w.u16le(0x0004)
                w.u16le((extended ? 0x0100 : 0) | (released ? 0x8000 : 0))
                w.u16le(UInt16(code))
                w.u16le(0)
            case let .scancodeExtended1(code, released):
                w.u16le(0x0004)
                w.u16le(0x0200 | (released ? 0x8000 : 0))
                w.u16le(UInt16(code))
                w.u16le(0)
            case let .unicode(unit, released):
                w.u16le(0x0005)
                w.u16le(released ? 0x8000 : 0)
                w.u16le(unit)
                w.u16le(0)
            case let .mouse(flags, x, y):
                w.u16le(0x8001)
                w.u16le(flags)
                w.u16le(UInt16(clamping: max(0, x)))
                w.u16le(UInt16(clamping: max(0, y)))
            case let .extendedMouse(flags, x, y):
                w.u16le(0x8002)
                w.u16le(flags)
                w.u16le(UInt16(clamping: max(0, x)))
                w.u16le(UInt16(clamping: max(0, y)))
            case let .synchronize(toggles):
                w.u16le(0x0000)
                w.u16le(0)
                w.u32le(toggles)
            }
        }
        return Array(w.data)
    }
}
