import Foundation

/// The clipboard channel ([MS-RDPECLIP]), for text.
///
/// Each side announces the formats on its clipboard and hands the data over
/// when the other asks for it. The client asks for the server's text as soon
/// as it is announced, so text copied there is here at once; it hands its
/// own over when the server pastes it.
struct ClipboardChannel {
    let channel: UInt16

    private var longFormatNames = false
    private var localText: String?
    private var ready = false
    /// The formats asked for, oldest first. The data comes back in that
    /// order, and does not say what it is in.
    private var requested: [UInt32] = []

    static let unicodeText: UInt32 = 13
    static let text: UInt32 = 1

    enum Message: UInt16 {
        case monitorReady = 0x0001
        case formatList = 0x0002
        case formatListResponse = 0x0003
        case formatDataRequest = 0x0004
        case formatDataResponse = 0x0005
        case temporaryDirectory = 0x0006
        case capabilities = 0x0007
        case lock = 0x000A
        case unlock = 0x000B
    }

    init(channel: UInt16) { self.channel = channel }

    static func pdu(_ type: Message, flags: UInt16 = 0, _ body: [UInt8] = []) -> [UInt8] {
        var w = WireWriter(capacity: body.count + 8)
        w.u16le(type.rawValue)
        w.u16le(flags)
        w.u32le(UInt32(body.count))
        w.bytes(body)
        return Array(w.data)
    }

    /// A message from the server: what to send back, and the server's text
    /// when this message brought it. Of a text too long to keep, only the
    /// beginning is there, and none of it is taken: whoever pasted it would
    /// not know that the rest was missing.
    mutating func receive(_ message: Data, isCutShort: Bool = false) throws -> (replies: [[UInt8]], text: String?) {
        var r = WireReader(message)
        let type = try r.u16le("a clipboard message")
        let flags = try r.u16le()
        let length = Int(try r.u32le())
        let body = try r.bytes(min(length, r.remaining))
        switch Message(rawValue: type) {
        case .capabilities:
            var caps = WireReader(body)
            let count = Int(try caps.u16le())
            _ = try caps.u16le()
            for _ in 0..<count where caps.remaining >= 4 {
                let setType = try caps.u16le()
                let setLength = Int(try caps.u16le())
                var set = try caps.sub(max(0, setLength - 4))
                if setType == 1, set.remaining >= 8 {
                    _ = try set.u32le()
                    longFormatNames = try set.u32le() & 0x02 != 0
                }
            }
            return ([], nil)

        case .monitorReady:
            ready = true
            var capabilities = WireWriter(capacity: 16)
            capabilities.u16le(1)
            capabilities.u16le(0)
            capabilities.u16le(1)            // CB_CAPSTYPE_GENERAL
            capabilities.u16le(12)
            capabilities.u32le(2)            // CB_CAPS_VERSION_2
            capabilities.u32le(longFormatNames ? 0x02 : 0)
            return ([Self.pdu(.capabilities, Array(capabilities.data)), formatList()], nil)

        case .formatList:
            let formats = try parseFormats(body)
            var replies = [Self.pdu(.formatListResponse, flags: 0x0001)]
            if let format = [Self.unicodeText, Self.text].first(where: formats.contains) {
                // A server that never answers is not to fill the memory.
                if requested.count == 64 { requested.removeFirst() }
                requested.append(format)
                replies.append(dataRequest(format))
            }
            return (replies, nil)

        case .formatDataRequest:
            var request = WireReader(body)
            let format = try request.u32le("the requested format")
            guard let localText, format == Self.unicodeText || format == Self.text else {
                return ([Self.pdu(.formatDataResponse, flags: 0x0002)], nil)
            }
            let data = format == Self.unicodeText
                ? localText.utf16LEBytesWithNull
                : Array(localText.utf8) + [0]
            return ([Self.pdu(.formatDataResponse, flags: 0x0001, data)], nil)

        case .formatDataResponse:
            guard !requested.isEmpty else { return ([], nil) }
            let format = requested.removeFirst()
            guard flags & 0x0001 != 0, !isCutShort else { return ([], nil) }
            let text = format == Self.unicodeText
                ? String.decodingUTF16LE(body)
                // CF_TEXT is in the server's ANSI code page; ASCII reads
                // the same in all of them.
                : String(decoding: body.prefix { $0 != 0 }, as: UTF8.self)
            return ([], text.replacingOccurrences(of: "\r\n", with: "\n"))

        default:
            return ([], nil)
        }
    }

    /// The local clipboard now holds this text.
    mutating func offer(text: String) -> [[UInt8]] {
        localText = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        return ready ? [formatList()] : []
    }

    private func formatList() -> [UInt8] {
        guard localText != nil else { return Self.pdu(.formatList) }
        var w = WireWriter(capacity: 40)
        w.u32le(Self.unicodeText)
        if longFormatNames {
            w.u16le(0)                   // no name
        } else {
            w.zeros(32)
        }
        return Self.pdu(.formatList, Array(w.data))
    }

    private func dataRequest(_ format: UInt32) -> [UInt8] {
        var w = WireWriter(capacity: 4)
        w.u32le(format)
        return Self.pdu(.formatDataRequest, Array(w.data))
    }

    private func parseFormats(_ body: Data) throws -> Set<UInt32> {
        var formats = Set<UInt32>()
        var r = WireReader(body)
        if longFormatNames {
            while r.remaining >= 6 {
                formats.insert(try r.u32le())
                // The name, up to and including its null.
                while r.remaining >= 2, try r.u16le() != 0 {}
            }
        } else {
            while r.remaining >= 36 {
                formats.insert(try r.u32le())
                try r.skip(32)
            }
        }
        return formats
    }
}
