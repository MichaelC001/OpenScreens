import Foundation

/// The microphone here as a recording device there ([MS-RDPEAI]), over the
/// dynamic channel `AUDIO_INPUT`.
///
/// The server opens it when a program there begins to record, and closes it
/// when none does any more. In between, and at no other time, sound is sent.
struct MicrophoneChannel {
    static let name = "AUDIO_INPUT"

    /// What the server was told can be recorded, by the place it goes by.
    private(set) var formats: [RDPSoundFormat] = []

    enum Event: Equatable {
        case reply([UInt8])
        /// Record, in pieces of this many samples, and answer whether that
        /// worked with ``opened(_:)``.
        case record(RDPSoundFormat, samplesInPiece: Int)
    }

    private enum Message: UInt8 {
        case version = 0x01
        case formats = 0x02
        case open = 0x03
        case openReply = 0x04
        case incoming = 0x05
        case data = 0x06
        case formatChange = 0x07
    }

    private static func pdu(_ message: Message, _ body: (inout WireWriter) -> Void = { _ in }) -> [UInt8] {
        var w = WireWriter(capacity: 64)
        w.u8(message.rawValue)
        body(&w)
        return Array(w.data)
    }

    private var samplesInPiece = 0

    mutating func receive(_ message: Data, canRecord: (RDPSoundFormat) -> Bool) throws -> [Event] {
        var r = WireReader(message)
        switch Message(rawValue: try r.u8("a microphone message")) {
        case .version:
            let version = try r.u32le("the version of the microphone channel")
            return [.reply(Self.pdu(.version) { $0.u32le(min(2, version)) })]

        case .formats:
            let count = Int(try r.u32le("the kinds of sound the server takes"))
            _ = try r.u32le()
            formats = try RDPSoundFormat.list(&r, count: count, where: canRecord)
            var reply = Self.pdu(.formats) { w in
                w.u32le(UInt32(formats.count))
                w.u32le(0)
                formats.forEach { $0.write(&w) }
            }
            let size = UInt32(reply.count)
            for i in 0..<4 { reply[5 + i] = UInt8(truncatingIfNeeded: size >> (8 * i)) }
            return [.reply(Self.pdu(.incoming)), .reply(reply)]

        case .open:
            samplesInPiece = Int(try r.u32le("a request to record"))
            return try change(to: try r.u32le())

        case .formatChange:
            return try change(to: try r.u32le("another kind of sound"))

        case .openReply, .incoming, .data, nil:
            return []
        }
    }

    private func change(to index: UInt32) throws -> [Event] {
        guard formats.indices.contains(Int(index)) else {
            throw RDPError.malformed("a recording of a kind that was not agreed on")
        }
        let format = formats[Int(index)]
        // A second at the most, whatever was asked for.
        let samples = samplesInPiece > 0 ? min(samplesInPiece, format.samplesPerSecond) : format.samplesPerSecond / 100
        return [.reply(Self.pdu(.formatChange) { $0.u32le(index) }), .record(format, samplesInPiece: samples)]
    }

    /// Whether recording has begun. Access denied is what it is called when
    /// the user has not let the app use the microphone.
    static func opened(_ succeeded: Bool) -> [UInt8] {
        pdu(.openReply) { $0.u32le(succeeded ? 0 : 0x8007_0005) }
    }

    /// A piece of what was recorded.
    static func sound(_ data: Data) -> [[UInt8]] {
        [pdu(.incoming), pdu(.data) { $0.bytes(data) }]
    }
}
