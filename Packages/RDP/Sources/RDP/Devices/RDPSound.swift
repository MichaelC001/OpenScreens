import Foundation

/// A kind of sound: how it is coded, and how much of it there is to a second
/// (`WAVEFORMATEX`).
public struct RDPSoundFormat: Sendable, Hashable {
    /// The number the coding is registered by.
    public var tag: UInt16
    public var channels: Int
    public var samplesPerSecond: Int
    public var bytesPerSecond: Int
    /// The smallest piece there is of it: a sample of every channel, or a
    /// packet of a coding that has packets.
    public var blockSize: Int
    public var bitsPerSample: Int
    /// What a decoder needs to know besides.
    public var extra: Data

    /// Samples as they are.
    public static let pcm: UInt16 = 0x0001
    /// AAC, as Windows 8 and later send it.
    public static let aac: UInt16 = 0xA106

    public init(
        tag: UInt16, channels: Int, samplesPerSecond: Int, bytesPerSecond: Int, blockSize: Int,
        bitsPerSample: Int, extra: Data = Data()
    ) {
        self.tag = tag
        self.channels = channels
        self.samplesPerSecond = samplesPerSecond
        self.bytesPerSecond = bytesPerSecond
        self.blockSize = blockSize
        self.bitsPerSample = bitsPerSample
        self.extra = extra
    }

    /// Samples of 16 bits, as they are.
    public static func pcm16(channels: Int, samplesPerSecond: Int) -> RDPSoundFormat {
        RDPSoundFormat(
            tag: pcm, channels: channels, samplesPerSecond: samplesPerSecond,
            bytesPerSecond: samplesPerSecond * channels * 2, blockSize: channels * 2, bitsPerSample: 16)
    }

    /// Whether these are samples of 16 bits of one or two channels, which
    /// any player and any microphone can do.
    public var isPlain: Bool {
        tag == Self.pcm && bitsPerSample == 16 && (1...2).contains(channels) && blockSize == channels * 2
            && (8000...192_000).contains(samplesPerSecond)
    }

    /// Reads the kinds a server has, and keeps those that are wanted. The
    /// answer is a list of the same shape, in a message with room for so many.
    static func list(
        _ r: inout WireReader, count: Int, where isWanted: (RDPSoundFormat) -> Bool
    ) throws -> [RDPSoundFormat] {
        // One takes 18 bytes at the least.
        guard count <= r.remaining / 18 else { throw RDPError.malformed("\(count) kinds of sound") }
        let formats = try (0..<count).map { _ in try RDPSoundFormat(&r) }
        return Array(formats.filter { $0.extra.count <= 256 && isWanted($0) }.prefix(64))
    }

    init(_ r: inout WireReader) throws {
        tag = try r.u16le("a kind of sound")
        channels = Int(try r.u16le())
        samplesPerSecond = Int(try r.u32le())
        bytesPerSecond = Int(try r.u32le())
        blockSize = Int(try r.u16le())
        bitsPerSample = Int(try r.u16le())
        extra = Data(try r.bytes(Int(try r.u16le())))
    }

    func write(_ w: inout WireWriter) {
        w.u16le(tag)
        w.u16le(UInt16(channels))
        w.u32le(UInt32(samplesPerSecond))
        w.u32le(UInt32(bytesPerSecond))
        w.u16le(UInt16(blockSize))
        w.u16le(UInt16(bitsPerSample))
        w.u16le(UInt16(extra.count))
        w.bytes(extra)
    }
}

/// Where the sound of a session comes out.
public protocol RDPSoundPlayer: Sendable {
    /// Whether it can play sound of this kind. The server is told, and
    /// sends no other.
    func canPlay(_ format: RDPSoundFormat) -> Bool

    /// Takes a piece of sound, to play behind those it has. It is called in
    /// the order the sound came, and does not wait.
    ///
    /// - Parameter time: When it began, by the server's clock: milliseconds
    ///   that start over at 65,536. It tells a sound that begins from one
    ///   that the network held up.
    /// - Returns: How long it will be until this piece has been played. The
    ///   server is told, which is how a film there keeps to its sound.
    func play(_ sound: Data, format: RDPSoundFormat, time: UInt16) -> Duration

    /// The server has nothing more to play for now. What there is, is still
    /// played.
    func pause()

    /// The session is over.
    func stop()
}

/// What a program on the server hears when it records.
public protocol RDPMicrophone: Sendable {
    /// Whether it can give sound of this kind.
    func canRecord(_ format: RDPSoundFormat) -> Bool

    /// Starts to record, and hands over what it hears in pieces of this many
    /// samples. When it already records, it goes on in the new way.
    ///
    /// - Returns: Whether it does. The user may not have allowed it.
    func start(
        format: RDPSoundFormat, samplesInPiece: Int, deliver: @escaping @Sendable (Data) -> Void
    ) async -> Bool

    /// Stops. It may be called while ``start(format:samplesInPiece:deliver:)``
    /// still waits, for the user to allow it, and holds for that one too.
    func stop()
}
