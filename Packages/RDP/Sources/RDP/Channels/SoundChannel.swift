import Foundation

/// The sound of the session ([MS-RDPEA]): what kinds of it the two sides can
/// both do, and then piece after piece, each of which the server wants to
/// hear back about.
///
/// It comes on the static channel `rdpsnd` or on a dynamic one, whichever the
/// server likes. Windows does both, xrdp the first, GNOME only the second.
struct SoundChannel {
    static let name = "rdpsnd"
    static let dynamicName = "AUDIO_PLAYBACK_DVC"

    /// What the server was told can be played. A piece says which by its
    /// place here.
    private(set) var formats: [RDPSoundFormat] = []
    /// The beginning of a piece whose rest comes in a message of its own.
    private var beginning: Piece?

    /// A piece of sound.
    struct Piece: Equatable {
        var format: RDPSoundFormat
        var data: Data
        /// How the server knows it, and when it was sent, by its clock.
        var block: UInt8
        var time: UInt16
        /// How long it says the piece is, when the rest is to come.
        fileprivate var length = 0
    }

    enum Event: Equatable {
        case reply([UInt8])
        case piece(Piece)
        /// Nothing more is to come for now.
        case stopped
    }

    private enum Message: UInt8 {
        case close = 0x01
        case wave = 0x02
        case waveConfirm = 0x05
        case training = 0x06
        case formats = 0x07
        case qualityMode = 0x0C
        case wave2 = 0x0D
    }

    /// The version of Windows 8 and every one since.
    static let version: UInt16 = 8

    private static func pdu(_ message: Message, _ body: (inout WireWriter) -> Void) -> [UInt8] {
        var w = WireWriter(capacity: 64)
        w.u8(message.rawValue)
        w.u8(0)
        w.u16le(0)
        body(&w)
        w.patchU16le(at: 2, UInt16(w.count - 4))
        return Array(w.data)
    }

    /// - Parameter canPlay: Which of the kinds the server has can be played.
    mutating func receive(_ message: Data, canPlay: (RDPSoundFormat) -> Bool) throws -> [Event] {
        // The rest of a piece has no header, only room where one would be.
        if var piece = beginning {
            beginning = nil
            piece.data.append(message.dropFirst(4).prefix(piece.length - piece.data.count))
            return [.piece(piece)]
        }
        var r = WireReader(message)
        let type = try r.u8("a sound message")
        _ = try r.u8()
        let length = Int(try r.u16le())
        switch Message(rawValue: type) {
        case .formats:
            _ = try r.bytes(14, "the kinds of sound the server has")
            let count = Int(try r.u16le())
            _ = try r.u8()
            let serverVersion = try r.u16le()
            _ = try r.u8()
            formats = try RDPSoundFormat.list(&r, count: count, where: canPlay)
            var replies = [Self.pdu(.formats) { w in
                w.u32le(formats.isEmpty ? 0 : 0x0000_0001)      // sound can be played
                w.u32le(0xFFFF_FFFF)
                w.u32le(0)
                w.u16le(0)                                      // not over UDP
                w.u16le(UInt16(formats.count))
                w.u8(0)
                w.u16le(Self.version)
                w.u8(0)
                formats.forEach { $0.write(&w) }
            }]
            if serverVersion >= 6 {
                replies.append(Self.pdu(.qualityMode) { w in
                    w.u16le(0)                                  // as good as the network allows
                    w.u16le(0)
                })
            }
            return replies.map(Event.reply)

        case .training:
            let time = try r.u16le("a sound training message")
            let size = try r.u16le()
            return [.reply(Self.pdu(.training) { w in
                w.u16le(time)
                w.u16le(size)
            })]

        case .wave:
            // The first four bytes of the sound, and how long all of it is.
            guard var piece = try piece(&r) else { return [] }
            piece.length = length - 8
            piece.data = Data(Array(try r.bytes(4, "the beginning of a sound")))
            guard piece.length > 4 else { return [.piece(piece)] }
            beginning = piece
            return []

        case .wave2:
            guard var piece = try piece(&r) else { return [] }
            _ = try r.u32le("a sound")
            // A copy, which begins at 0 as whoever plays it may expect.
            piece.data = Data(Array(r.rest()))
            return [.piece(piece)]

        case .close:
            return [.stopped]

        case .waveConfirm, .qualityMode, nil:
            return []
        }
    }

    private func piece(_ r: inout WireReader) throws -> Piece? {
        let time = try r.u16le("a sound")
        let format = Int(try r.u16le())
        let block = try r.u8()
        try r.skip(3)
        guard formats.indices.contains(format) else { throw RDPError.malformed("a sound of a kind that was not agreed on") }
        return Piece(format: formats[format], data: Data(), block: block, time: time)
    }

    /// Tells the server that a piece has been played, or will have been when
    /// it has been here for so many milliseconds.
    static func confirm(_ piece: Piece, after milliseconds: Int) -> [UInt8] {
        pdu(.waveConfirm) { w in
            w.u16le(piece.time &+ UInt16(truncatingIfNeeded: milliseconds))
            w.u8(piece.block)
            w.u8(0)
        }
    }
}
