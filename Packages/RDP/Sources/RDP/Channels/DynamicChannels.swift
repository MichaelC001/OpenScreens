import Foundation

/// Dynamic virtual channels ([MS-RDPEDYC]), carried on the static channel
/// `drdynvc`, and those this client opens on them: display control
/// ([MS-RDPEDISP]), which is how a desktop is made to fit a window, and
/// whatever others it is told to listen to.
struct DynamicChannels {
    let channel: UInt16

    static let displayControlName = "Microsoft::Windows::RDS::DisplayControl"

    /// The names besides display control that a server may open.
    private let listeners: Set<String>

    /// A channel that is open, and a message on it that comes in several
    /// parts.
    private struct Open {
        var name: String
        var fragment: (total: Int, data: Data)?
    }
    private var open: [UInt32: Open] = [:]
    /// How long such a message may be. The longest a server sends is a list
    /// of the kinds of sound it has.
    private static let longestMessage = 64 << 10

    enum Event: Equatable {
        case reply([UInt8])
        case opened(String)
        /// One the server would have opened. Nobody listens to it here.
        case refused(String)
        case message(String, Data)
        case closed(String)
    }

    private var displayCapsReceived = false
    private var maximumArea = 8192 * 8192

    private struct Layout: Equatable {
        var width: Int
        var height: Int
        var scale: Int
        var deviceScale: Int
    }
    private var wanted: Layout?
    private var sent: Layout?

    init(channel: UInt16, listeners: Set<String> = []) {
        self.channel = channel
        self.listeners = listeners
    }

    var displayControlIsOpen: Bool { id(of: Self.displayControlName) != nil && displayCapsReceived }

    private func id(of name: String) -> UInt32? { open.first { $0.value.name == name }?.key }

    /// A message from the server, and what comes of it.
    mutating func receive(_ message: Data) throws -> [Event] {
        var r = WireReader(message)
        let header = try r.u8("a dynamic channel header")
        let command = header >> 4
        let idSize = Int(header & 0x03)
        let lengthSize = Int((header >> 2) & 0x03)
        switch command {
        case 0x05:  // capabilities
            _ = try r.u8()
            let version = try r.u16le("the dynamic channel version")
            // Version 3 would let the server compress; 2 keeps it plain.
            var w = WireWriter(capacity: 4)
            w.u8(0x50)
            w.u8(0)
            w.u16le(min(version, 2))
            return [.reply(Array(w.data))]

        case 0x01:  // create
            let id = try Self.readID(&r, size: idSize)
            let name = String(decoding: r.rest().prefix { $0 != 0 }, as: UTF8.self)
            let isAccepted = name == Self.displayControlName || listeners.contains(name)
            var w = WireWriter(capacity: 12)
            w.u8(0x10 | UInt8(Self.idSizeCode(id)))
            Self.writeID(&w, id)
            w.i32le(isAccepted ? 0 : Int32(bitPattern: 0xC000_0001))
            guard isAccepted else { return [.reply(Array(w.data)), .refused(name)] }
            // There is one of each: a new one takes the place of the last.
            if let old = self.id(of: name) { open[old] = nil }
            open[id] = Open(name: name)
            return [.reply(Array(w.data)), .opened(name)]

        case 0x02:  // data, first of several
            let id = try Self.readID(&r, size: idSize)
            let total: Int
            switch lengthSize {
            case 0: total = Int(try r.u8())
            case 1: total = Int(try r.u16le())
            default: total = Int(try r.u32le())
            }
            guard open[id] != nil else { return [] }
            guard total <= Self.longestMessage else {
                throw RDPError.malformed("a dynamic channel message of \(total) bytes")
            }
            open[id]!.fragment = (total, r.rest())
            return try complete(id)

        case 0x03:  // data
            let id = try Self.readID(&r, size: idSize)
            guard let channel = open[id] else { return [] }
            guard channel.fragment != nil else { return try receive(r.rest(), on: channel.name) }
            open[id]!.fragment!.data.append(r.rest())
            return try complete(id)

        case 0x04:  // close
            let id = try Self.readID(&r, size: idSize)
            var w = WireWriter(capacity: 5)
            w.u8(0x40 | UInt8(Self.idSizeCode(id)))
            Self.writeID(&w, id)
            guard let channel = open.removeValue(forKey: id) else { return [.reply(Array(w.data))] }
            if channel.name == Self.displayControlName { displayCapsReceived = false }
            return [.reply(Array(w.data)), .closed(channel.name)]

        default:
            return []
        }
    }

    private mutating func complete(_ id: UInt32) throws -> [Event] {
        guard let channel = open[id], let whole = channel.fragment, whole.data.count >= whole.total else { return [] }
        open[id]!.fragment = nil
        return try receive(whole.data.prefix(whole.total), on: channel.name)
    }

    private mutating func receive(_ message: Data, on name: String) throws -> [Event] {
        guard name == Self.displayControlName else { return [.message(name, message)] }
        try receiveDisplayControl(message)
        return []
    }

    /// The most a message takes with its header, which is one chunk of a
    /// static channel.
    private static let largestPart = 1600

    /// A message to the server, in as many parts as it takes.
    func message(_ message: [UInt8], on name: String) -> [[UInt8]] {
        guard let id = id(of: name) else { return [] }
        func part(_ command: UInt8, _ size: Int?, _ bytes: ArraySlice<UInt8>) -> [UInt8] {
            var w = WireWriter(capacity: bytes.count + 9)
            w.u8(command << 4 | (size == nil ? 0 : 2 << 2) | UInt8(Self.idSizeCode(id)))
            Self.writeID(&w, id)
            if let size { w.u32le(UInt32(size)) }
            w.bytes(bytes)
            return Array(w.data)
        }
        guard message.count > Self.largestPart - 5 else { return [part(0x3, nil, message[...])] }
        var rest = message[...]
        var parts = [part(0x2, message.count, rest.prefix(Self.largestPart - 9))]
        rest = rest.dropFirst(Self.largestPart - 9)
        while !rest.isEmpty {
            parts.append(part(0x3, nil, rest.prefix(Self.largestPart - 5)))
            rest = rest.dropFirst(Self.largestPart - 5)
        }
        return parts
    }

    private mutating func receiveDisplayControl(_ data: Data) throws {
        var r = WireReader(data)
        let type = try r.u32le("a display control message")
        _ = try r.u32le()
        if type == 0x0000_0005 {
            let monitors = Double(try r.u32le())
            let factorA = Double(try r.u32le())
            let factorB = Double(try r.u32le())
            // As large as a server may say they are, an Int does not hold
            // all three multiplied.
            maximumArea = Int(min(8192 * 8192, max(200 * 200, factorA * factorB * max(1, monitors))))
            displayCapsReceived = true
        }
    }

    // MARK: Display layout

    mutating func wantLayout(width: Int, height: Int, scalePercent: Int, deviceScale: Int) {
        var width = width, height = height
        // Keep within the area the server allows, in proportion.
        if width * height > maximumArea {
            let factor = (Double(maximumArea) / Double(width * height)).squareRoot()
            width = Int(Double(width) * factor) & ~1
            height = Int(Double(height) * factor)
        }
        wanted = Layout(
            width: min(8192, max(200, width)) & ~1, height: min(8192, max(200, height)),
            scale: min(500, max(100, scalePercent)), deviceScale: deviceScale)
    }

    /// Accepts the size the session has now, so it is not asked for again.
    mutating func noteCurrentSize(width: Int, height: Int, scalePercent: Int, deviceScale: Int) {
        if sent == nil {
            sent = Layout(width: width, height: height, scale: scalePercent, deviceScale: deviceScale)
        }
    }

    /// The monitor layout PDU for the size wanted, once the channel is open
    /// and when it differs from what was sent last.
    mutating func takeLayoutMessages() -> [[UInt8]] {
        guard displayControlIsOpen, let wanted, wanted != sent else { return [] }
        sent = wanted
        var layout = WireWriter(capacity: 56)
        layout.u32le(0x0000_0002)
        layout.u32le(16 + 40)
        layout.u32le(40)
        layout.u32le(1)
        layout.u32le(0x0000_0001)            // primary
        layout.i32le(0)
        layout.i32le(0)
        layout.u32le(UInt32(wanted.width))
        layout.u32le(UInt32(wanted.height))
        // Millimetres at 96 pixels to the inch, before scaling.
        layout.u32le(UInt32(Double(wanted.width) * 25.4 / 96 * 100 / Double(wanted.scale)))
        layout.u32le(UInt32(Double(wanted.height) * 25.4 / 96 * 100 / Double(wanted.scale)))
        layout.u32le(0)
        layout.u32le(UInt32(wanted.scale))
        layout.u32le(UInt32(wanted.deviceScale))
        return message(Array(layout.data), on: Self.displayControlName)
    }

    // MARK: Channel ids

    private static func readID(_ r: inout WireReader, size: Int) throws -> UInt32 {
        switch size {
        case 0: return UInt32(try r.u8("a channel id"))
        case 1: return UInt32(try r.u16le("a channel id"))
        default: return try r.u32le("a channel id")
        }
    }

    private static func idSizeCode(_ id: UInt32) -> Int {
        id <= 0xFF ? 0 : (id <= 0xFFFF ? 1 : 2)
    }

    private static func writeID(_ w: inout WireWriter, _ id: UInt32) {
        switch idSizeCode(id) {
        case 0: w.u8(UInt8(id))
        case 1: w.u16le(UInt16(id))
        default: w.u32le(id)
        }
    }
}
