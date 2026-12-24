import Foundation
import Testing
@testable import RDP

/// What a server says about sound, either way.
private enum SoundServer {
    static let aac = RDPSoundFormat(
        tag: RDPSoundFormat.aac, channels: 2, samplesPerSecond: 44_100, bytesPerSecond: 12_000, blockSize: 4, bitsPerSample: 16)
    static let adpcm = RDPSoundFormat(
        tag: 2, channels: 2, samplesPerSecond: 44_100, bytesPerSecond: 44_359, blockSize: 2048, bitsPerSample: 4,
        extra: Data(repeating: 7, count: 32))
    static let pcm = RDPSoundFormat.pcm16(channels: 2, samplesPerSecond: 44_100)

    static func pdu(_ type: UInt8, _ body: (inout WireWriter) -> Void = { _ in }) -> [UInt8] {
        var w = WireWriter()
        w.u8(type); w.u8(0); w.u16le(0)
        body(&w)
        w.patchU16le(at: 2, UInt16(w.count - 4))
        return Array(w.data)
    }

    static func formats(_ formats: [RDPSoundFormat], version: UInt16 = 8, count: UInt16? = nil) -> [UInt8] {
        pdu(0x07) { w in
            w.zeros(14); w.u16le(count ?? UInt16(formats.count)); w.u8(0); w.u16le(version); w.u8(0)
            formats.forEach { $0.write(&w) }
        }
    }

    static func wave2(_ sound: [UInt8], format: UInt16 = 0, block: UInt8, time: UInt16 = 100) -> [UInt8] {
        pdu(0x0D) { w in
            w.u16le(time); w.u16le(format); w.u8(block); w.zeros(3); w.u32le(12_345); w.bytes(sound)
        }
    }

    /// The older way: the first four bytes with a header, and the rest in a
    /// message of its own.
    static func wave(_ sound: [UInt8], format: UInt16 = 0, block: UInt8, time: UInt16 = 100) -> [[UInt8]] {
        var header = pdu(0x02) { w in
            w.u16le(time); w.u16le(format); w.u8(block); w.zeros(3); w.bytes(sound.prefix(4))
        }
        let length = sound.count + 8
        header[2] = UInt8(length & 0xFF)
        header[3] = UInt8(length >> 8)
        return [header, [0, 0, 0, 0] + sound.dropFirst(4)]
    }

    static func confirmed(block: UInt8, time: UInt16) -> [UInt8] {
        [0x05, 0, 4, 0, UInt8(time & 0xFF), UInt8(time >> 8), block, 0]
    }
}

@Suite("The channel for sound")
struct SoundChannelTests {

    private func agreed(_ canPlay: @escaping (RDPSoundFormat) -> Bool = \.isPlain) throws -> SoundChannel {
        var channel = SoundChannel()
        _ = try channel.receive(
            Data(SoundServer.formats([SoundServer.aac, SoundServer.adpcm, SoundServer.pcm])), canPlay: canPlay)
        return channel
    }

    @Test func whatCanBePlayedIsAgreedOn() throws {
        var channel = SoundChannel()
        let events = try channel.receive(
            Data(SoundServer.formats([SoundServer.aac, SoundServer.adpcm, SoundServer.pcm])), canPlay: \.isPlain)
        guard case .reply(let formats)? = events.first, events.count == 2 else { Issue.record("\(events)"); return }
        var r = WireReader(Data(formats))
        #expect(try r.u16le() == 7)
        #expect(Int(try r.u16le()) == r.remaining)
        #expect(try r.u32le() == 1)                             // it is alive
        try r.skip(10)
        #expect(try r.u16le() == 1)
        try r.skip(1)
        #expect(try r.u16le() == 8)
        try r.skip(1)
        #expect(try RDPSoundFormat(&r) == SoundServer.pcm)
        #expect(r.isAtEnd)
        #expect(events.last == .reply([0x0C, 0, 4, 0, 0, 0, 0, 0]))

        // To a server before Windows 7 the last would mean nothing.
        #expect(try channel.receive(Data(SoundServer.formats([SoundServer.pcm], version: 5)), canPlay: \.isPlain).count == 1)
        #expect(try channel.receive(Data(SoundServer.pdu(0x06) { w in w.u16le(77); w.u16le(1024) }), canPlay: \.isPlain) == [
            .reply([0x06, 0, 4, 0, 77, 0, 0, 4]),
        ])
    }

    @Test func soundComesInOneMessageOrInTwo() throws {
        var channel = try agreed()
        let sound = [UInt8](0..<100)
        for message in [SoundServer.wave2(sound, block: 3)] {
            guard case .piece(let piece)? = try channel.receive(Data(message), canPlay: \.isPlain).first else { Issue.record(); return }
            #expect(Array(piece.data) == sound && piece.block == 3 && piece.time == 100 && piece.format == SoundServer.pcm)
        }
        let parts = SoundServer.wave(sound, block: 4)
        #expect(try channel.receive(Data(parts[0]), canPlay: \.isPlain).isEmpty)
        guard case .piece(let piece)? = try channel.receive(Data(parts[1]), canPlay: \.isPlain).first else { Issue.record(); return }
        #expect(Array(piece.data) == sound && piece.block == 4)
        // One so short that there is no second.
        #expect(try channel.receive(Data(SoundServer.wave([1, 2, 3, 4], block: 5)[0]), canPlay: \.isPlain).count == 1)
        #expect(try channel.receive(Data(SoundServer.pdu(0x01)), canPlay: \.isPlain) == [.stopped])
        #expect(SoundChannel.confirm(piece, after: 65_500) == SoundServer.confirmed(block: 4, time: 64))
    }

    @Test func soundOfAnotherKindThanAgreedIsRefused() throws {
        var channel = try agreed()
        #expect(throws: RDPError.malformed("a sound of a kind that was not agreed on")) {
            try channel.receive(Data(SoundServer.wave2([1, 2, 3, 4], format: 1, block: 1)), canPlay: \.isPlain)
        }
        // A list that says it is longer than it is.
        #expect(throws: RDPError.malformed("65535 kinds of sound")) {
            try channel.receive(Data(SoundServer.formats([SoundServer.pcm], count: .max)), canPlay: \.isPlain)
        }
    }
}

@Suite("The channel for the microphone")
struct MicrophoneChannelTests {

    static func formats(_ formats: [RDPSoundFormat]) -> Data {
        var w = WireWriter()
        w.u8(2); w.u32le(UInt32(formats.count)); w.u32le(0)
        formats.forEach { $0.write(&w) }
        return w.data
    }

    static func open(samples: UInt32, format: UInt32) -> Data {
        var w = WireWriter()
        w.u8(3); w.u32le(samples); w.u32le(format)
        SoundServer.pcm.write(&w)
        return w.data
    }

    @Test func aRecordingBeginsWhenAProgramThereAsksForOne() throws {
        var channel = MicrophoneChannel()
        #expect(try channel.receive(Data([1, 2, 0, 0, 0]), canRecord: \.isPlain) == [.reply([1, 2, 0, 0, 0])])
        let events = try channel.receive(Self.formats([SoundServer.aac, SoundServer.pcm]), canRecord: \.isPlain)
        guard events.count == 2, case .reply(let formats) = events[1] else { Issue.record("\(events)"); return }
        #expect(events[0] == .reply([5]))
        #expect(Array(formats[0..<9]) == [2, 1, 0, 0, 0, 27, 0, 0, 0])
        #expect(formats.count == 27)

        #expect(try channel.receive(Self.open(samples: 441, format: 0), canRecord: \.isPlain) == [
            .reply([7, 0, 0, 0, 0]), .record(SoundServer.pcm, samplesInPiece: 441),
        ])
        #expect(MicrophoneChannel.opened(true) == [4, 0, 0, 0, 0])
        #expect(MicrophoneChannel.opened(false) == [4, 5, 0, 7, 0x80])
        #expect(MicrophoneChannel.sound(Data([1, 2])) == [[5], [6, 1, 2]])

        // A piece is as long as asked for, within reason.
        for (asked, given) in [(0, 441), (.max, 44_100)] as [(UInt32, Int)] {
            #expect(try channel.receive(Self.open(samples: asked, format: 0), canRecord: \.isPlain).last
                == .record(SoundServer.pcm, samplesInPiece: given))
        }
        #expect(throws: RDPError.malformed("a recording of a kind that was not agreed on")) {
            try channel.receive(Self.open(samples: 441, format: 1), canRecord: \.isPlain)
        }
    }
}

/// Plays into a list.
private final class TestPlayer: RDPSoundPlayer, @unchecked Sendable {
    private let lock = NSLock()
    private var state = (pieces: [Data](), pauses: 0, stops: 0)
    var pieces: [Data] { lock.withLock { state.pieces } }
    var pauses: Int { lock.withLock { state.pauses } }
    var stops: Int { lock.withLock { state.stops } }

    func canPlay(_ format: RDPSoundFormat) -> Bool { format.isPlain }
    func play(_ sound: Data, format: RDPSoundFormat, time: UInt16) -> Duration {
        lock.withLock { state.pieces.append(sound) }
        return .milliseconds(50)
    }
    func pause() { lock.withLock { state.pauses += 1 } }
    func stop() { lock.withLock { state.stops += 1 } }
}

/// Hears what a test says into it.
private final class TestMicrophone: RDPMicrophone, @unchecked Sendable {
    private let lock = NSLock()
    private let isAllowed: Bool
    private var deliver: (@Sendable (Data) -> Void)?
    private var state = (starts: [Int](), stops: 0)
    var starts: [Int] { lock.withLock { state.starts } }
    var stops: Int { lock.withLock { state.stops } }
    var isRecording: Bool { lock.withLock { deliver != nil } }

    init(isAllowed: Bool = true) { self.isAllowed = isAllowed }
    func canRecord(_ format: RDPSoundFormat) -> Bool { format.isPlain }
    func start(format: RDPSoundFormat, samplesInPiece: Int, deliver: @escaping @Sendable (Data) -> Void) async -> Bool {
        lock.withLock {
            state.starts.append(samplesInPiece)
            if isAllowed { self.deliver = deliver }
        }
        return isAllowed
    }
    func stop() {
        lock.withLock {
            deliver = nil
            state.stops += 1
        }
    }
    func hear(_ sound: [UInt8]) { lock.withLock { deliver }?(Data(sound)) }
}

/// Sound in whole sessions, against a server kept in memory.
@Suite("Sound in a session", .timeLimit(.minutes(1)))
struct SoundSessionTests {

    @Test func soundIsPlayedAndTheServerToldWhen() async throws {
        let player = TestPlayer()
        let session = try await TestSession.start(devices: RDPDevices(player: player))
        let channel = TestServer.soundChannel
        try await session.server.sendMessage(on: channel, SoundServer.formats([SoundServer.pcm]))
        for _ in 0..<2 { _ = try await session.server.nextMessage(on: channel) }
        for index in 0..<3 {
            try await session.server.sendMessage(on: channel, SoundServer.wave2([UInt8(index), 0, 0, 0], block: UInt8(index)))
        }
        for index in 0..<3 {
            // By its clock, as long after it was sent as it takes to play.
            #expect(try await session.server.nextMessage(on: channel) == SoundServer.confirmed(block: UInt8(index), time: 150))
        }
        #expect(player.pieces.map { $0[0] } == [0, 1, 2])
        try await session.server.sendMessage(on: channel, SoundServer.pdu(0x01))
        #expect(await comesTrue { player.pauses == 1 })
        #expect(player.stops == 0)
        #expect(await session.client.statistics.soundPieces == 3)
        await session.client.disconnect()
        #expect(await comesTrue { player.stops == 1 })
    }

    /// The flags in the client info: INFO_NOAUDIOPLAYBACK,
    /// INFO_REMOTECONSOLEAUDIO and INFO_AUDIOCAPTURE.
    @Test func theServerKnowsWhereTheSoundIsToBe() throws {
        func flags(there: Bool, here: Bool) throws -> UInt32 {
            var configuration = RDPConfiguration(host: "pc", username: "a", password: "b")
            configuration.playsSoundThere = there
            var r = WireReader(Data(ClientData.clientInfo(configuration: configuration, autoLogon: true, playsSound: here)))
            try r.skip(8)
            return try r.u32le() & 0x0008_2000
        }
        #expect(try flags(there: false, here: false) == 0x0008_0000)
        #expect(try flags(there: true, here: false) == 0x0000_2000)
        #expect(try flags(there: true, here: true) == 0)
    }

    /// The other channels do without sound.
    @Test func theServerKnowsWhetherThereIsSound() async throws {
        for (player, microphone) in [(false, false), (true, false), (true, true)] {
            let session = try await TestSession.start(devices: RDPDevices(
                player: player ? TestPlayer() : nil, microphone: microphone ? TestMicrophone() : nil))
            var r = WireReader(Data(await session.server.clientInfo))
            try r.skip(8)
            let flags = try r.u32le()
            #expect((flags & 0x0008_0000 == 0) == player)
            #expect((flags & 0x0020_0000 != 0) == microphone)
            if !player {
                try await session.server.sendMessage(on: TestServer.soundChannel, SoundServer.formats([SoundServer.pcm]))
                try await session.server.sendShareData(.playSound, [UInt8](repeating: 0, count: 8))
                #expect(await session.events.include { if case .bell = $0 { true } else { false } })
                #expect(await session.client.queuedBytes == 0)
            }
            await session.client.disconnect()
        }
    }

    // MARK: The microphone

    private let dynamic = TestServer.dynamicChannel
    private static let create = [0x10, 9] + Array("AUDIO_INPUT".utf8) + [0]

    /// A message on the microphone's channel, once the test server has it.
    private func send(_ message: Data, _ session: TestSession) async throws {
        try await session.server.sendMessage(on: dynamic, [0x30, 9] + message)
    }

    /// The next message there, without its header.
    private func next(_ session: TestSession) async throws -> [UInt8] {
        let message = try await session.server.nextMessage(on: dynamic)
        #expect(message[0] == 0x30 && message[1] == 9)
        return Array(message.dropFirst(2))
    }

    private func beginRecording(_ session: TestSession) async throws {
        try await session.server.sendMessage(on: dynamic, Self.create)
        #expect(try await session.server.nextMessage(on: dynamic) == [0x10, 9, 0, 0, 0, 0])
        try await send(MicrophoneChannelTests.formats([SoundServer.pcm]), session)
        #expect(try await next(session) == [5])
        _ = try await next(session)
        try await send(MicrophoneChannelTests.open(samples: 441, format: 0), session)
        #expect(try await next(session) == [7, 0, 0, 0, 0])
    }

    @Test func theMicrophoneIsOnlyOnWhileAProgramThereRecords() async throws {
        let microphone = TestMicrophone()
        let session = try await TestSession.start(devices: RDPDevices(microphone: microphone))
        try await session.server.sendMessage(on: dynamic, Self.create)
        _ = try await session.server.nextMessage(on: dynamic)
        try await send(MicrophoneChannelTests.formats([SoundServer.pcm]), session)
        for _ in 0..<2 { _ = try await next(session) }
        #expect(microphone.starts.isEmpty, "a channel alone is no recording")

        try await beginRecording(session)
        #expect(try await next(session) == [4, 0, 0, 0, 0])
        #expect(microphone.starts == [441])
        microphone.hear([1, 2, 3, 4])
        #expect(try await next(session) == [5])
        #expect(try await next(session) == [6, 1, 2, 3, 4])

        try await session.server.sendMessage(on: dynamic, [0x40, 9])
        #expect(try await session.server.nextMessage(on: dynamic) == [0x40, 9])
        #expect(await comesTrue { !microphone.isRecording && microphone.stops == 1 })
        await session.client.disconnect()
        #expect(microphone.stops == 1)
    }

    @Test func theMicrophoneIsOffAfterTheSession() async throws {
        for closes in [true, false] {
            let microphone = TestMicrophone()
            let session = try await TestSession.start(devices: RDPDevices(microphone: microphone))
            try await beginRecording(session)
            #expect(try await next(session) == [4, 0, 0, 0, 0])
            #expect(microphone.isRecording)
            if closes { await session.client.disconnect() } else { await session.stream.close() }
            #expect(await comesTrue { !microphone.isRecording })
        }
    }

    @Test func aMicrophoneTheUserKeepsToThemselvesIsAnError() async throws {
        let session = try await TestSession.start(devices: RDPDevices(microphone: TestMicrophone(isAllowed: false)))
        try await beginRecording(session)
        #expect(try await next(session) == [4, 5, 0, 7, 0x80])
        await session.client.disconnect()
    }

    /// Who listens wants to hear what is said now, not what was said before
    /// the network stopped.
    @Test func whatCannotBeSentInTimeIsLeftOut() async throws {
        let microphone = TestMicrophone()
        let session = try await TestSession.start(devices: RDPDevices(microphone: microphone))
        try await beginRecording(session)
        #expect(try await next(session) == [4, 0, 0, 0, 0])
        await session.stream.outgoing.holdUp()
        for index in 0..<2_000 {
            microphone.hear([UInt8](repeating: UInt8(index % 200), count: 1764))
            if index % 100 == 0 { try await Task.sleep(for: .milliseconds(2)) }
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await session.client.queuedBytes < 100_000)     // of 3.5 MB
        await session.stream.outgoing.letThrough()
        var last: UInt8 = 0, pieces = 0
        while last != 199 {
            let message = try await session.server.nextMessage(on: dynamic)
            if message.count > 1000 { (last, pieces) = (message.last!, pieces + 1) }
        }
        #expect(pieces < 200)
        await session.client.disconnect()
    }
}
