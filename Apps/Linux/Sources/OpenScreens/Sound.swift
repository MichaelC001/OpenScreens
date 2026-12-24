import CGtk
import Foundation
import RDP

// The sound of a session: what programs on the PC play is heard here, and
// what they record is what the microphone here hears. It goes through the
// desktop's own sound server, PulseAudio or PipeWire.

/// Sound going to the loudspeaker, or coming from the microphone.
private final class SoundStream {
    enum Direction: Int32 {
        case playback = 1, recording
    }

    enum Samples: Int32 {
        case int16 = 3
        case float = 5

        var size: Int { self == .int16 ? 2 : 4 }
    }

    private struct Library: @unchecked Sendable {
        let new: cpulse_new
        let free: cpulse_free
        let write: cpulse_write
        let read: cpulse_read
        let latency: cpulse_get_latency

        /// Nil on a computer without it, which has no sound then.
        static let shared: Library? = {
            guard let library = dlopen("libpulse-simple.so.0", RTLD_NOW),
                  let new = dlsym(library, "pa_simple_new"), let free = dlsym(library, "pa_simple_free"),
                  let write = dlsym(library, "pa_simple_write"), let read = dlsym(library, "pa_simple_read"),
                  let latency = dlsym(library, "pa_simple_get_latency") else { return nil }
            return Library(
                new: unsafeBitCast(new, to: cpulse_new.self), free: unsafeBitCast(free, to: cpulse_free.self),
                write: unsafeBitCast(write, to: cpulse_write.self), read: unsafeBitCast(read, to: cpulse_read.self),
                latency: unsafeBitCast(latency, to: cpulse_get_latency.self))
        }()
    }

    private let library: Library
    private let stream: OpaquePointer

    /// - Parameters:
    ///   - buffered: How many samples the sound server is to keep to play. A
    ///     thread that brings more waits until there is room.
    ///   - piece: How many samples there are to a piece.
    init?(
        _ direction: Direction, _ samples: Samples, channels: Int, samplesPerSecond: Int, buffered: Int, piece: Int
    ) {
        guard let library = Library.shared else { return nil }
        let size = samples.size * channels
        var spec = cpulse_sample_spec(
            format: samples.rawValue, rate: UInt32(samplesPerSecond), channels: UInt8(channels))
        var attributes = cpulse_buffer_attr(
            maxlength: .max, tlength: UInt32(buffered * size), prebuf: .max, minreq: UInt32(piece * size),
            fragsize: UInt32(piece * size))
        guard let stream = library.new(
            nil, "OpenScreens", direction.rawValue, nil, "Remote Desktop", &spec, nil, &attributes, nil) else { return nil }
        self.library = library
        self.stream = stream
    }

    deinit { library.free(stream) }

    /// Waits until there is room for them.
    func write(_ bytes: UnsafeRawBufferPointer) -> Bool {
        library.write(stream, bytes.baseAddress, bytes.count, nil) == 0
    }

    /// Waits until there are so many.
    func read(_ count: Int) -> Data? {
        var data = Data(count: count)
        let isRead = data.withUnsafeMutableBytes { library.read(stream, $0.baseAddress, count, nil) == 0 }
        return isRead ? data : nil
    }

    /// How long it is until what is written now is heard.
    var latency: Duration { .microseconds(Int64(clamping: min(library.latency(stream, nil), 2_000_000))) }
}

/// Plays what the PC sends. The pieces come from the network when they will,
/// and wait in a buffer; a thread takes them from there as they are played.
final class Loudspeaker: RDPSoundPlayer, @unchecked Sendable {
    private let lock = NSLock()

    // Guarded by `lock`.
    /// What is played. Another one, or none, and the thread that plays it ends.
    private var buffer: RDPSoundBuffer?
    private var isPlaying = false
    private var latency = Duration.zero
    private var lastPiece = ContinuousClock.now
    private var lastFailure: ContinuousClock.Instant?

    /// How long nothing has to come for the loudspeaker to be let go of.
    private static let patience = Duration.seconds(10)

    func canPlay(_ format: RDPSoundFormat) -> Bool { format.isPlain }

    func play(_ sound: Data, format: RDPSoundFormat, time: UInt16) -> Duration {
        lock.lock()
        defer { lock.unlock() }
        if let lastFailure {
            // Not over and over, where there is nothing to play it with.
            guard .now - lastFailure > .seconds(2) else { return .zero }
            self.lastFailure = nil
        }
        if buffer?.samplesPerSecond != format.samplesPerSecond {
            buffer = RDPSoundBuffer(samplesPerSecond: format.samplesPerSecond)
            isPlaying = false
        }
        guard let buffer else { return .zero }
        buffer.write(plain: sound, channels: format.channels, time: time)
        lastPiece = .now
        if !isPlaying {
            isPlaying = true
            Thread.detachNewThread { self.feed(buffer) }
        }
        return buffer.waiting + latency
    }

    /// What waits is played, and the loudspeaker let go of in a while.
    func pause() {}

    func stop() {
        lock.withLock {
            buffer = nil
            isPlaying = false
        }
    }

    /// Whether the thread that plays this is to go on.
    private func isWanted(_ buffer: RDPSoundBuffer) -> Bool {
        lock.withLock {
            guard self.buffer === buffer, isPlaying else { return false }
            if .now - lastPiece > Self.patience { isPlaying = false }
            return isPlaying
        }
    }

    private func feed(_ buffer: RDPSoundBuffer) {
        // A hundredth of a second at a time, and four of them with the sound
        // server.
        let count = buffer.samplesPerSecond / 100
        guard let stream = SoundStream(
            .playback, .float, channels: 2, samplesPerSecond: buffer.samplesPerSecond, buffered: count * 4, piece: count)
        else { return failed(buffer) }
        let samples = UnsafeMutableBufferPointer<Float>.allocate(capacity: count * 2)
        defer { samples.deallocate() }
        var pieces = 0
        while isWanted(buffer) {
            buffer.read(count, left: samples.baseAddress!, right: samples.baseAddress! + 1, stride: 2)
            guard stream.write(UnsafeRawBufferPointer(samples)) else { return failed(buffer) }
            if pieces % 50 == 10 {
                let latency = stream.latency
                lock.withLock { self.latency = latency }
            }
            pieces += 1
        }
    }

    /// There is no sound server, or it is gone. It is looked for again with
    /// a piece that comes later.
    private func failed(_ buffer: RDPSoundBuffer) {
        lock.withLock {
            guard self.buffer === buffer else { return }
            self.buffer = nil
            isPlaying = false
            latency = .zero
            lastFailure = .now
        }
    }
}

/// Hears for programs on the PC while they record.
final class Microphone: RDPMicrophone, @unchecked Sendable {
    private let lock = NSLock()
    /// Counts the recordings, so that one that is over knows. Guarded by `lock`.
    private var current = 0

    func canRecord(_ format: RDPSoundFormat) -> Bool { format.isPlain }

    func start(
        format: RDPSoundFormat, samplesInPiece: Int, deliver: @escaping @Sendable (Data) -> Void
    ) async -> Bool {
        let recording = lock.withLock {
            current += 1
            return current
        }
        return await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                // The sound server makes it into what the PC wants.
                let stream = SoundStream(
                    .recording, .int16, channels: format.channels, samplesPerSecond: format.samplesPerSecond,
                    buffered: 0, piece: samplesInPiece)
                continuation.resume(returning: stream != nil)
                while self.lock.withLock({ self.current == recording }),
                      let piece = stream?.read(samplesInPiece * format.blockSize) {
                    deliver(piece)
                }
            }
        }
    }

    func stop() { lock.withLock { current += 1 } }
}
