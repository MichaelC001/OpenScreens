import AVFAudio
import Foundation
import RDP
import Testing
@testable import OpenScreensCore

/// The sound of a Remote Desktop session, on its way to the loudspeaker and
/// from the microphone. Nothing here is heard, and nothing is recorded.
@Suite("The sound of a session")
struct SessionAudioTests {
    private static let aac = RDPSoundFormat(
        tag: RDPSoundFormat.aac, channels: 2, samplesPerSecond: 44_100, bytesPerSecond: 12_000, blockSize: 4,
        bitsPerSample: 16)

    /// How often something goes from below nothing to above in a second, and
    /// how loud it gets.
    private static func tone(_ samples: some Collection<Float>, samplesPerSecond: Double) -> (frequency: Double, loudness: Float) {
        let crossings = zip(samples, samples.dropFirst()).count { $0 < 0 && $1 >= 0 }
        return (Double(crossings) / (Double(samples.count) / samplesPerSecond), samples.map(abs).max() ?? 0)
    }

    /// A tone on the left and another on the right, as Windows sends them:
    /// packets of AAC, with nothing around them.
    private static func packets(seconds: Double, left: Double, right: Double) throws -> [Data] {
        let plain = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let coded = try #require(SoundDecoder.aacFormat(aac))
        let encoder = try #require(AVAudioConverter(from: plain, to: coded))
        encoder.bitRate = 96_000
        var packets: [Data] = [], sample = 0
        while packets.count < Int(seconds * 44_100 / 1024) {
            let output = AVAudioCompressedBuffer(format: coded, packetCapacity: 1, maximumPacketSize: encoder.maximumOutputPacketSize)
            var error: NSError?
            nonisolated(unsafe) var next = sample
            encoder.convert(to: output, error: &error) { count, status in
                guard let input = AVAudioPCMBuffer(pcmFormat: plain, frameCapacity: count) else { return nil }
                input.frameLength = count
                for index in 0..<Int(count) {
                    let time = 2 * Double.pi * Double(next + index) / 44_100
                    input.floatChannelData![0][index] = Float(sin(time * left) * 0.5)
                    input.floatChannelData![1][index] = Float(sin(time * right) * 0.25)
                }
                next += Int(count)
                status.pointee = .haveData
                return input
            }
            sample = next
            try #require(error == nil)
            packets.append(Data(bytes: output.data, count: Int(output.byteLength)))
        }
        return packets
    }

    @Test func whatWindowsSendsIsDecoded() throws {
        let decoder = try #require(SoundDecoder(Self.aac))
        for (index, packet) in try Self.packets(seconds: 1.5, left: 440, right: 880).enumerated() {
            #expect(packet.count < 1000)
            decoder.add(packet, time: UInt16(index * 1024 * 1000 / 44_100))
        }
        #expect(decoder.buffer.waiting > .milliseconds(1400))
        var left = [Float](repeating: 0, count: 60_000), right = left
        decoder.buffer.read(1, left: &left, right: &right)
        decoder.buffer.read(60_000, left: &left, right: &right)
        // Without the beginning, where a decoder finds its feet.
        let first = Self.tone(left[10_000..<54_100], samplesPerSecond: 44_100)
        let second = Self.tone(right[10_000..<54_100], samplesPerSecond: 44_100)
        #expect(abs(first.frequency - 440) < 3 && abs(first.loudness - 0.5) < 0.05, "\(first)")
        #expect(abs(second.frequency - 880) < 3 && abs(second.loudness - 0.25) < 0.05, "\(second)")
    }

    @Test func whatIsNoSoundDoesNoHarm() throws {
        let decoder = try #require(SoundDecoder(Self.aac))
        for size in [0, 1, 7, 300, 5000] {
            decoder.add(Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 151 &+ 7) }), time: 0)
        }
        for packet in try Self.packets(seconds: 0.5, left: 440, right: 440) { decoder.add(packet, time: 0) }
        #expect(decoder.buffer.waiting > .milliseconds(300))
        let plain = try #require(SoundDecoder(.pcm16(channels: 2, samplesPerSecond: 44_100)))
        plain.add(Data([1]), time: 0)
        #expect(plain.buffer.waiting == .zero)
    }

    @Test func onlyWhatCanBePlayedIsAskedFor() {
        #expect(SessionAudio.canPlay(Self.aac))
        #expect(SessionAudio.canPlay(.pcm16(channels: 1, samplesPerSecond: 8000)))
        for (tag, channels, rate) in [(0x0002, 2, 44_100), (0x0031, 1, 8000), (0xA106, 6, 44_100), (0xA106, 2, 0)] {
            #expect(!SessionAudio.canPlay(RDPSoundFormat(
                tag: UInt16(tag), channels: channels, samplesPerSecond: rate, bytesPerSecond: 1, blockSize: 4, bitsPerSample: 4)))
        }
    }

    /// Windows may go over from one coding to another in the middle.
    @Test func anotherCodingGoesOnWhereTheLastWas() throws {
        let first = try #require(SoundDecoder(Self.aac))
        let second = try #require(SoundDecoder(.pcm16(channels: 2, samplesPerSecond: 44_100), goingOn: first.buffer))
        #expect(second.buffer === first.buffer)
        let third = try #require(SoundDecoder(.pcm16(channels: 2, samplesPerSecond: 48_000), goingOn: first.buffer))
        #expect(third.buffer !== first.buffer)
        #expect(third.buffer.samplesPerSecond == 48_000)
    }

    /// Pieces as they are delivered.
    private final class Pieces: @unchecked Sendable {
        private let lock = NSLock()
        private var pieces: [Data] = []
        var all: [Data] { lock.withLock { pieces } }
        func add(_ piece: Data) { lock.withLock { pieces.append(piece) } }

        /// The samples of the first channel.
        func samples(channels: Int) -> [Float] {
            all.flatMap { piece in
                piece.withUnsafeBytes { bytes in
                    stride(from: 0, to: bytes.count, by: 2 * channels).map {
                        Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self))) / 32768
                    }
                }
            }
        }
    }

    /// What a microphone gives, in one list of samples or in one for each
    /// channel.
    private static func heard(_ channels: [[Float]], interleaved: Bool, isVoice: Bool = false, by feed: MicrophoneFeed) {
        let count = channels[0].count
        let list = AudioBufferList.allocate(maximumBuffers: interleaved ? 1 : channels.count)
        defer { free(list.unsafeMutablePointer) }
        var memory: [UnsafeMutablePointer<Float>] = []
        defer { memory.forEach { $0.deallocate() } }
        for buffer in list.indices {
            let size = interleaved ? channels.count : 1
            let samples = UnsafeMutablePointer<Float>.allocate(capacity: count * size)
            memory.append(samples)
            for index in 0..<count {
                for channel in 0..<size { samples[index * size + channel] = channels[interleaved ? channel : buffer][index] }
            }
            list[buffer] = AudioBuffer(
                mNumberChannels: UInt32(size), mDataByteSize: UInt32(count * size * 4), mData: samples)
        }
        feed.hear(count, list.unsafePointer, isVoice: isVoice)
    }

    /// A microphone hears as many samples a second as it likes, and Windows
    /// asks for pieces of its own.
    @Test(arguments: [(48_000.0, 44_100, 2, 441), (16_000, 44_100, 2, 2048), (44_100, 16_000, 1, 160)])
    func whatAMicrophoneHearsIsCutIntoPieces(heard: Double, wanted: Int, channels: Int, samples: Int) async throws {
        let pieces = Pieces()
        let feed = MicrophoneFeed(
            .pcm16(channels: channels, samplesPerSecond: wanted), samplesInPiece: samples, deliver: pieces.add)
        feed.begin(samplesPerSecond: heard)
        for start in stride(from: 0, to: Int(heard), by: 512) {
            let tone = (0..<512).map { Float(sin(2 * .pi * 440 * Double(start + $0) / heard) * 0.5) }
            Self.heard([tone], interleaved: false, by: feed)
            // As fast as it can be taken: there is room for a second.
            if start % 4096 == 0 { try await Task.sleep(for: .milliseconds(1)) }
        }
        let whole = wanted / samples
        for _ in 0..<200 where pieces.all.count < whole - 3 { try await Task.sleep(for: .milliseconds(10)) }
        #expect((whole - 3...whole + 4).contains(pieces.all.count), "\(pieces.all.count) of \(whole)")
        #expect(pieces.all.allSatisfy { $0.count == samples * channels * 2 })
        let tone = Self.tone(pieces.samples(channels: channels).dropFirst(samples), samplesPerSecond: Double(wanted))
        #expect(abs(tone.frequency - 440) < 5 && abs(tone.loudness - 0.5) < 0.03, "\(tone)")
    }

    /// Without its echo a voice is in the first channel, whatever else comes.
    @Test(arguments: [(1, false), (2, false), (4, false), (1, true), (2, true), (4, true)], [true, false])
    func theFirstTwoChannelsAreHeard(given: (channels: Int, isVoice: Bool), interleaved: Bool) async throws {
        let (channels, isVoice) = given
        let pieces = Pieces()
        let feed = MicrophoneFeed(.pcm16(channels: 2, samplesPerSecond: 48_000), samplesInPiece: 480, deliver: pieces.add)
        feed.begin(samplesPerSecond: 48_000)
        for _ in 0..<4 {
            Self.heard(
                (0..<channels).map { [Float](repeating: Float($0 + 1) / 8, count: 480) },
                interleaved: interleaved, isVoice: isVoice, by: feed)
        }
        for _ in 0..<200 where pieces.all.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        let piece = try #require(pieces.all.last)
        let last = piece.suffix(4).map(\.self)
        let left = Int16(bitPattern: UInt16(last[0]) | UInt16(last[1]) << 8), right = Int16(bitPattern: UInt16(last[2]) | UInt16(last[3]) << 8)
        #expect(abs(Int(left) - 4096) < 3)
        #expect(abs(Int(right) - (channels == 1 || isVoice ? 4096 : 8192)) < 3)
    }

    /// The user may take their time to say whether the app may hear the
    /// microphone, and the program there may have given up by then. Nobody
    /// would turn the microphone off again.
    @Test func aMicrophoneAllowedTooLateStaysOff() async {
        let (questions, question) = AsyncStream.makeStream(of: Void.self)
        let (answers, answer) = AsyncStream.makeStream(of: Bool.self)
        let opened = Pieces()
        let audio = SessionAudio(mayRecord: {
            question.yield()
            for await answer in answers { return answer }
            return false
        }, makeChain: { _, feed, _, _ in
            // Instead of the real one.
            if feed != nil { opened.add(Data()) }
            throw AudioChain.NoDevice()
        })
        let microphone = audio.microphone
        var asked = questions.makeAsyncIterator()

        async let late = microphone.start(format: .pcm16(channels: 1, samplesPerSecond: 16_000), samplesInPiece: 160) { _ in }
        await asked.next()
        microphone.stop()
        answer.yield(true)
        #expect(await !late)
        #expect(opened.all.isEmpty)

        // One that is still wanted is opened.
        async let inTime = microphone.start(format: .pcm16(channels: 1, samplesPerSecond: 16_000), samplesInPiece: 160) { _ in }
        await asked.next()
        answer.yield(true)
        _ = await inTime
        #expect(opened.all.count == 1)
        microphone.stop()
    }

    /// The program there is told that there is no microphone, and does not
    /// record. One that is plugged in later is not opened for it.
    @Test func aMicrophoneThatIsNotThereIsNotWaitedFor() async throws {
        let opened = Pieces()
        let audio = SessionAudio(mayRecord: { true }, makeChain: { _, feed, _, _ in
            if feed != nil { opened.add(Data()) }
            throw AudioChain.NoDevice()
        })
        let records = await audio.microphone.start(
            format: .pcm16(channels: 1, samplesPerSecond: 16_000), samplesInPiece: 160) { _ in }
        #expect(!records)
        // The engine is tried again every two seconds while it is wanted.
        try await Task.sleep(for: .seconds(2.5))
        #expect(opened.all.count == 1)
    }

    /// A microphone and a loudspeaker that need no device, and which of them
    /// were opened.
    private final class Devices: @unchecked Sendable {
        private let lock = NSLock()
        private var recordings = 0
        var timesOpened: Int { lock.withLock { recordings } }

        func open(
            _ buffer: RDPSoundBuffer?, _ feed: MicrophoneFeed?, _ volume: Float,
            _ whenItChanges: @escaping @Sendable () -> Void
        ) throws -> AudioChain {
            if feed != nil { lock.withLock { recordings += 1 } }
            let engine = AVAudioEngine()
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            _ = engine.mainMixerNode
            try engine.start()
            return AudioChain(playing: buffer, recording: feed, on: engine)
        }
    }

    /// The user sees for as long as they are heard that they are, and can
    /// close the microphone without the program there giving up on it.
    @Test(.timeLimit(.minutes(1))) func whoeverIsHeardIsTold() async {
        let devices = Devices()
        let audio = SessionAudio(mayRecord: { true }, makeChain: devices.open)
        var uses = audio.microphoneUses.makeAsyncIterator()
        let microphone = audio.microphone
        func record() async -> Bool {
            await microphone.start(format: .pcm16(channels: 1, samplesPerSecond: 16_000), samplesInPiece: 160) { _ in }
        }

        #expect(await record())
        #expect(await uses.next() == .heard)
        #expect(devices.timesOpened == 1)

        audio.isMicrophoneMuted = true
        #expect(await uses.next() == .muted)
        audio.isMicrophoneMuted = false
        #expect(await uses.next() == .heard)
        #expect(devices.timesOpened == 2)

        // Out of sight nothing is heard, muted or not.
        audio.isSuspended = true
        #expect(await uses.next() == .off)
        audio.isSuspended = false
        #expect(await uses.next() == .heard)
        #expect(devices.timesOpened == 3)

        // A microphone the user closed stays closed for whoever is next.
        audio.isMicrophoneMuted = true
        #expect(await uses.next() == .muted)
        microphone.stop()
        #expect(await uses.next() == .off)
        #expect(await record())
        #expect(await uses.next() == .muted)
        #expect(devices.timesOpened == 3)
        microphone.stop()
        #expect(await uses.next() == .off)
    }

    /// One that cannot be had is not said to be on.
    @Test(.timeLimit(.minutes(1))) func aMicrophoneThatIsNotThereIsNotSaidToBeOn() async {
        let audio = SessionAudio(mayRecord: { true }, makeChain: { _, _, _, _ in throw AudioChain.NoDevice() })
        let uses = Task { () -> [MicrophoneUse] in
            var seen: [MicrophoneUse] = []
            for await use in audio.microphoneUses { seen.append(use) }
            return seen
        }
        let records = await audio.microphone.start(
            format: .pcm16(channels: 1, samplesPerSecond: 16_000), samplesInPiece: 160) { _ in }
        #expect(!records)
        uses.cancel()
        #expect(await uses.value.isEmpty)
    }

    /// The engine as it is, but for the loudspeaker.
    @Test func theEnginePlaysWhatWaits() throws {
        let engine = AVAudioEngine()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let decoder = try #require(SoundDecoder(.pcm16(channels: 1, samplesPerSecond: 44_100)))
        let tone = (0..<44_100).map { Int16(sin(2 * .pi * 440 * Double($0) / 44_100) * 16_384).littleEndian }
        decoder.add(tone.withUnsafeBufferPointer { Data(buffer: $0) }, time: 0)
        try AudioChain.connect(decoder.buffer, nil, in: engine, volume: 1, cancelsEcho: false)
        try engine.start()
        var left: [Float] = []
        let output = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        for _ in 0..<80 {
            #expect(try engine.renderOffline(512, to: output) == .success)
            left += UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength))
        }
        engine.stop()
        let heard = Self.tone(left[10_000..<34_000], samplesPerSecond: 48_000)
        #expect(abs(heard.frequency - 440) < 5 && heard.loudness > 0.3, "\(heard)")
    }
}
