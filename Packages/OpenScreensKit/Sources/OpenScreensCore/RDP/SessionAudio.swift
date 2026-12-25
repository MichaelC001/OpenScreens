import AVFAudio
import Foundation
import RDP

/// What a session does with this device's microphone.
public enum MicrophoneUse: Sendable {
    /// Nothing on the other computer records, or there is nothing to record
    /// with. The microphone is closed.
    case off
    /// A program there hears what is said here.
    case heard
    /// One would, and the user has closed the microphone to it.
    case muted
}

/// The sound of a Remote Desktop session on this device: what programs there
/// play comes out here, and what they record is heard here.
///
/// It outlives the connections of a session. The sound goes into a buffer on
/// whichever thread brings it, and the audio engine takes it from there on a
/// thread of its own. Starting and stopping the engine takes a while, and is
/// done on a queue nobody waits for.
public final class SessionAudio: @unchecked Sendable {

    public convenience init() { self.init(mayRecord: Self.askToRecord, makeChain: AudioChain.init) }

    /// - Parameters:
    ///   - mayRecord: Whether the user lets the app hear the microphone. They
    ///     may be asked, and take their time to answer.
    ///   - makeChain: Opens a loudspeaker, a microphone or both.
    init(mayRecord: @escaping @Sendable () async -> Bool, makeChain: @escaping MakeChain) {
        self.mayRecord = mayRecord
        self.makeChain = makeChain
        (microphoneUses, microphoneUse) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        #if DEBUG
        // For looking at a session where nobody is to hear it.
        volume = ProcessInfo.processInfo.environment["OPENSCREENS_SILENT"] == "1" ? 0 : 1
        #else
        volume = 1
        #endif
        observeSystem()
    }

    typealias MakeChain = (RDPSoundBuffer?, MicrophoneFeed?, Float, @escaping @Sendable () -> Void) throws -> AudioChain

    /// What becomes of the microphone, whenever that changes. The user is to
    /// see it, for as long as somebody else can hear them.
    public let microphoneUses: AsyncStream<MicrophoneUse>

    private let microphoneUse: AsyncStream<MicrophoneUse>.Continuation
    private let mayRecord: @Sendable () async -> Bool
    private let makeChain: MakeChain
    private let volume: Float
    private let queue = DispatchQueue(label: "com.burakgon.openscreens.session-audio", qos: .userInitiated)
    private let lock = NSLock()

    // Guarded by `lock`.
    private var decoder: SoundDecoder?
    private var feed: MicrophoneFeed?
    /// Counts what is said about recording. Whoever wants to record may have
    /// to wait for the user first, and knows by it whether that still holds.
    private var recordingTurn = 0
    private var isSuspendedNow = false
    private var isMutedNow = false
    /// How long it takes from the engine to the ear. Nil while there is no
    /// engine, and nothing is heard.
    private var latency: Duration?
    private var lastPiece = ContinuousClock.now
    /// Whether the engine is to run, as of the last time it was looked at.
    private var isPlaying = false

    // Only used on `queue`.
    private var chains: [AudioChain] = []
    private var lastFailure: ContinuousClock.Instant?
    private var lastMicrophoneUse = MicrophoneUse.off
    private var observers: [any NSObjectProtocol] = []

    /// How long nothing has to come for the loudspeaker to be let go of,
    /// which keeps a computer from going to sleep.
    private static let patience = Duration.seconds(10)

    /// Whether the session is out of sight, and neither to be heard nor to
    /// hear anything.
    public var isSuspended: Bool {
        get { lock.withLock { isSuspendedNow } }
        set { change(\.isSuspendedNow, to: newValue) }
    }

    /// Whether the microphone is kept closed although a program there
    /// records. It goes on recording and hears nothing, and the user may
    /// have it hear them again.
    public var isMicrophoneMuted: Bool {
        get { lock.withLock { isMutedNow } }
        set { change(\.isMutedNow, to: newValue) }
    }

    private func change(_ state: ReferenceWritableKeyPath<SessionAudio, Bool>, to value: Bool) {
        let changed = lock.withLock {
            defer { self[keyPath: state] = value }
            return self[keyPath: state] != value
        }
        if changed { queue.async { self.update() } }
    }

    // MARK: Playing

    /// Whether sound of this kind can be played: samples as they are, and
    /// AAC, which Windows sends in much smaller pieces and so sooner.
    static func canPlay(_ format: RDPSoundFormat) -> Bool {
        format.isPlain || SoundDecoder.aacFormat(format) != nil
    }

    fileprivate func play(_ sound: Data, format: RDPSoundFormat, time: UInt16) -> Duration {
        let (delay, starts) = lock.withLock { () -> (Duration, Bool) in
            guard !isSuspendedNow else { return (.zero, false) }
            var starts = !isPlaying
            if decoder?.format != format {
                // Another coding of the same samples goes on in the same buffer.
                let next = SoundDecoder(format, goingOn: decoder?.buffer)
                starts = starts || next?.buffer !== decoder?.buffer
                decoder = next
            }
            guard let decoder else { return (.zero, false) }
            decoder.add(sound, time: time)
            lastPiece = .now
            isPlaying = true
            return (latency.map { decoder.buffer.waiting + $0 } ?? .zero, starts)
        }
        if starts { queue.async { self.update() } }
        return delay
    }

    fileprivate func endPlaying() {
        lock.withLock {
            decoder = nil
            isPlaying = false
        }
        queue.async { self.update() }
    }

    /// Lets go of the loudspeaker when nothing has come for a while.
    private func rest() {
        let isDone = lock.withLock { () -> Bool in
            guard isPlaying, .now - lastPiece >= Self.patience else { return false }
            isPlaying = false
            return true
        }
        if isDone { update() }
    }

    // MARK: Recording

    /// Whether the user has let the app hear the microphone. Asks, when they
    /// have not been asked.
    public static func askToRecord() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// Whether they have said that it may not.
    public static var mayNotRecord: Bool {
        AVAudioApplication.shared.recordPermission == .denied
    }

    fileprivate func startRecording(
        _ format: RDPSoundFormat, samplesInPiece: Int, deliver: @escaping @Sendable (Data) -> Void
    ) async -> Bool {
        let turn = lock.withLock {
            recordingTurn += 1
            return recordingTurn
        }
        guard await mayRecord() else { return false }
        let feed = MicrophoneFeed(format, samplesInPiece: samplesInPiece, deliver: deliver)
        // The program there may have given up while the user was asked. The
        // microphone would then be on, and nobody there to turn it off.
        let isStillWanted = lock.withLock { () -> Bool in
            guard turn == recordingTurn else { return false }
            self.feed = feed
            return true
        }
        guard isStillWanted else { return false }
        return await withCheckedContinuation { continuation in
            queue.async {
                self.update()
                let isClosed = self.lock.withLock { self.isSuspendedNow || self.isMutedNow }
                let records = isClosed || self.chains.contains { $0.feed === feed }
                if !records { self.giveUp(feed) }
                continuation.resume(returning: records)
            }
        }
    }

    /// There is no microphone, or it cannot be had, and the program there is
    /// told so. Tried again like a loudspeaker, one that is plugged in later
    /// would be on with nobody recording.
    private func giveUp(_ feed: MicrophoneFeed) {
        lock.withLock { if self.feed === feed { self.feed = nil } }
        #if os(iOS)
        AudioChain.endCall()
        #endif
        // What is to be played had to wait for it, where one engine does both.
        lastFailure = nil
        update()
    }

    fileprivate func endRecording() {
        lock.withLock {
            recordingTurn += 1
            feed = nil
        }
        queue.async { self.update() }
    }

    // MARK: The engine

    /// Has what is to be played and recorded played and recorded, and nothing
    /// else.
    ///
    /// - Parameter again: Also when it is already, because the device it is
    ///   done with is another one now.
    private func update(again: Bool = false) {
        defer { tellOfMicrophone() }
        let (buffer, feed) = lock.withLock {
            isSuspendedNow ? (nil, nil) : (isPlaying ? decoder?.buffer : nil, isMutedNow ? nil : self.feed)
        }
        #if os(iOS)
        // One engine for both. What it plays is then left out of what it
        // hears, which on a phone would be a loud echo otherwise.
        let wanted = buffer == nil && feed == nil ? [] : [(buffer, feed)]
        #else
        // A Mac's loudspeaker and microphone are often two devices, which
        // come and go each on its own.
        let wanted = [(buffer, nil), (nil, feed)].filter { $0.0 != nil || $0.1 != nil }
        #endif
        let isRight = chains.count == wanted.count
            && zip(chains, wanted).allSatisfy { $0.buffer === $1.0 && $0.feed === $1.1 }
        guard again || !isRight else { return }
        // Not over and over, where there is nothing to play it with.
        if let lastFailure, .now - lastFailure < .seconds(2), feed == nil {
            queue.asyncAfter(deadline: .now() + 2) { self.update() }
            return
        }
        lastFailure = nil

        #if os(iOS)
        let recorded = chains.contains { $0.feed != nil }
        #endif
        chains.forEach { $0.stop() }
        chains = []
        #if os(iOS)
        if recorded, feed == nil { AudioChain.endCall() }
        #endif
        for (buffer, feed) in wanted {
            do {
                chains.append(try makeChain(buffer, feed, volume) { [weak self, queue] in
                    queue.async { [weak self] in self?.lookAgain() }
                })
            } catch {
                lastFailure = .now
            }
        }
        let latency = chains.first { $0.buffer != nil }?.latency
        lock.withLock { self.latency = latency }
        if buffer != nil { queue.asyncAfter(deadline: .now() + 10) { self.lookWhetherToRest() } }
        if lastFailure != nil { queue.asyncAfter(deadline: .now() + 2) { self.update() } }
    }

    /// Goes by what is open, and not by what was asked for: it is never said
    /// to be closed while it is not.
    private func tellOfMicrophone() {
        let wouldRecord = lock.withLock { isMutedNow && !isSuspendedNow && feed != nil }
        let use: MicrophoneUse = chains.contains { $0.feed != nil } ? .heard : wouldRecord ? .muted : .off
        guard use != lastMicrophoneUse else { return }
        lastMicrophoneUse = use
        microphoneUse.yield(use)
    }

    private func lookWhetherToRest() {
        rest()
        if lock.withLock({ isPlaying }) { queue.asyncAfter(deadline: .now() + 5) { self.lookWhetherToRest() } }
    }

    /// Headphones were put in or taken out, or a call came. The engine has
    /// stopped then, and is made again for what there is now.
    private func lookAgain() {
        guard chains.contains(where: { !$0.isRunning }) else { return }
        update(again: true)
    }

    private func observeSystem() {
        #if os(iOS)
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.mediaServicesWereResetNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] in
                let kind = ($0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
                guard kind != .began else { return }
                self?.queue.async { [weak self] in self?.lookAgain() }
            })
        }
        #endif
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        chains.forEach { $0.stop() }
        microphoneUse.finish()
    }

    // MARK: For the client

    /// What the Remote Desktop client plays the sound with.
    var player: any RDPSoundPlayer { Player(audio: self) }
    /// And what it records with.
    var microphone: any RDPMicrophone { Microphone(audio: self) }

    private struct Player: RDPSoundPlayer {
        let audio: SessionAudio
        func canPlay(_ format: RDPSoundFormat) -> Bool { SessionAudio.canPlay(format) }
        func play(_ sound: Data, format: RDPSoundFormat, time: UInt16) -> Duration {
            audio.play(sound, format: format, time: time)
        }
        // What waits is played, and the loudspeaker let go of in a while.
        func pause() {}
        func stop() { audio.endPlaying() }
    }

    private struct Microphone: RDPMicrophone {
        let audio: SessionAudio
        func canRecord(_ format: RDPSoundFormat) -> Bool { format.isPlain }
        func start(
            format: RDPSoundFormat, samplesInPiece: Int, deliver: @escaping @Sendable (Data) -> Void
        ) async -> Bool {
            await audio.startRecording(format, samplesInPiece: samplesInPiece, deliver: deliver)
        }
        func stop() { audio.endRecording() }
    }
}

/// Turns sound of one kind into samples that wait to be played.
final class SoundDecoder {
    let format: RDPSoundFormat
    let buffer: RDPSoundBuffer
    /// For what is not samples already.
    private let converter: AVAudioConverter?
    private let decoded: AVAudioPCMBuffer?

    /// How many samples a packet of AAC has.
    private static let samplesInPacket = 1024

    static func aacFormat(_ format: RDPSoundFormat) -> AVAudioFormat? {
        guard format.tag == RDPSoundFormat.aac, (1...2).contains(format.channels),
              (8000...48_000).contains(format.samplesPerSecond) else { return nil }
        var description = AudioStreamBasicDescription(
            mSampleRate: Double(format.samplesPerSecond), mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: UInt32(samplesInPacket), mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(format.channels), mBitsPerChannel: 0, mReserved: 0)
        return AVAudioFormat(streamDescription: &description)
    }

    /// - Parameter buffer: One that is being played from, to go on with when
    ///   it is for as many samples a second.
    init?(_ format: RDPSoundFormat, goingOn buffer: RDPSoundBuffer? = nil) {
        self.format = format
        self.buffer = buffer.flatMap { $0.samplesPerSecond == format.samplesPerSecond ? $0 : nil }
            ?? RDPSoundBuffer(samplesPerSecond: format.samplesPerSecond)
        guard !format.isPlain else {
            (converter, decoded) = (nil, nil)
            return
        }
        guard let coded = Self.aacFormat(format),
              let plain = AVAudioFormat(
                standardFormatWithSampleRate: coded.sampleRate, channels: coded.channelCount),
              let converter = AVAudioConverter(from: coded, to: plain),
              let decoded = AVAudioPCMBuffer(pcmFormat: plain, frameCapacity: UInt32(Self.samplesInPacket * 2))
        else { return nil }
        (self.converter, self.decoded) = (converter, decoded)
    }

    func add(_ sound: Data, time: UInt16) {
        guard let converter, let decoded else {
            buffer.write(plain: sound, channels: format.channels, time: time)
            return
        }
        guard !sound.isEmpty else { return }
        let packet = AVAudioCompressedBuffer(
            format: converter.inputFormat, packetCapacity: 1, maximumPacketSize: sound.count)
        sound.copyBytes(to: packet.data.assumingMemoryBound(to: UInt8.self), count: sound.count)
        packet.byteLength = UInt32(sound.count)
        packet.packetCount = 1
        packet.packetDescriptions?.pointee = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(sound.count))

        nonisolated(unsafe) var next: AVAudioCompressedBuffer? = packet
        var error: NSError?
        decoded.frameLength = 0
        converter.convert(to: decoded, error: &error) { _, status in
            defer { next = nil }
            status.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
        guard let channels = decoded.floatChannelData, decoded.frameLength > 0 else { return }
        let left = channels[0], right = channels[format.channels - 1]
        buffer.write(Int(decoded.frameLength), time: time) { RDPSoundBuffer.Sample(left[$0], right[$0]) }
    }
}

/// Turns what a microphone hears into pieces of the kind that is wanted.
final class MicrophoneFeed: @unchecked Sendable {
    private let format: RDPSoundFormat
    private let sizeOfPiece: Int
    private let deliver: @Sendable (Data) -> Void

    private let queue = DispatchQueue(label: "com.burakgon.openscreens.microphone", qos: .userInteractive)
    /// Tells the queue that the microphone heard something, without waiting.
    private let heard: any DispatchSourceUserDataAdd
    private let samples = RDPSampleQueue(room: 48_000)

    // Only used on `queue`.
    private var converter: AVAudioConverter?
    private var input: AVAudioPCMBuffer?
    private var piece = Data()

    init(_ format: RDPSoundFormat, samplesInPiece: Int, deliver: @escaping @Sendable (Data) -> Void) {
        self.format = format
        self.deliver = deliver
        sizeOfPiece = max(1, samplesInPiece) * format.blockSize
        heard = DispatchSource.makeUserDataAddSource(queue: queue)
        heard.setEventHandler { [weak self] in self?.convert() }
        heard.activate()
    }

    deinit { heard.cancel() }

    /// The microphone gives so many samples a second from now on.
    func begin(samplesPerSecond: Double) {
        queue.sync {
            let heard = AVAudioFormat(standardFormatWithSampleRate: samplesPerSecond, channels: 2)
            let wanted = AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: Double(format.samplesPerSecond),
                channels: UInt32(format.channels), interleaved: true)
            guard let heard, let wanted else { return }
            converter = AVAudioConverter(from: heard, to: wanted)
            input = AVAudioPCMBuffer(pcmFormat: heard, frameCapacity: 4096)
            _ = samples.read(.max) { _, _ in }
        }
    }

    /// Takes what was heard, of the first two channels of however many there
    /// are, or of the one twice. It may be called where nothing may be
    /// waited for.
    ///
    /// - Parameter isVoice: Whether the echo has been taken out. That gives
    ///   one voice, in the first channel, and what others there are may have
    ///   the echo in them still.
    func hear(_ count: Int, _ list: UnsafePointer<AudioBufferList>, isVoice: Bool = false) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let first = buffers.first, let left = first.mData?.assumingMemoryBound(to: Float.self) else { return }
        let stride = Int(first.mNumberChannels)
        var right = left
        if !isVoice {
            if stride > 1 { right = left + 1 }
            if buffers.count > 1, let second = buffers[1].mData { right = second.assumingMemoryBound(to: Float.self) }
        }
        samples.write(count) { RDPSampleQueue.Sample(left[$0 * stride], right[$0 * stride]) }
        heard.add(data: 1)
    }

    private func convert() {
        guard let converter, let input, let channels = input.floatChannelData else { return }
        while samples.count > 0 {
            guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: 4096) else { return }
            nonisolated(unsafe) let (input, left, right) = (input, channels[0], channels[1])
            var error: NSError?
            converter.convert(to: output, error: &error) { [samples] wanted, status in
                let count = samples.read(min(Int(wanted), Int(input.frameCapacity))) {
                    left[$0] = $1.x
                    right[$0] = $1.y
                }
                input.frameLength = UInt32(count)
                status.pointee = count > 0 ? .haveData : .noDataNow
                return count > 0 ? input : nil
            }
            guard error == nil, let bytes = output.int16ChannelData?[0] else { return }
            piece.append(contentsOf: UnsafeRawBufferPointer(start: bytes, count: Int(output.frameLength) * format.blockSize))
            while piece.count >= sizeOfPiece {
                deliver(Data(piece.prefix(sizeOfPiece)))
                piece = Data(piece.dropFirst(sizeOfPiece))
            }
        }
    }
}

/// An audio engine that plays from a buffer, or records into a feed, or both.
final class AudioChain {
    let buffer: RDPSoundBuffer?
    let feed: MicrophoneFeed?
    /// How long it takes from the engine to the ear.
    let latency: Duration
    private let engine: AVAudioEngine
    private var observer: (any NSObjectProtocol)?

    var isRunning: Bool { engine.isRunning }

    struct NoDevice: Error {}

    init(
        playing buffer: RDPSoundBuffer?, recording feed: MicrophoneFeed?, volume: Float,
        whenItChanges: @escaping @Sendable () -> Void
    ) throws {
        self.buffer = buffer
        self.feed = feed
        #if os(iOS)
        try Self.prepareSession(records: feed != nil)
        #endif
        do {
            engine = try Self.start(buffer, feed, volume: volume, cancelsEcho: Self.cancelsEcho)
        } catch where feed != nil && Self.cancelsEcho {
            // With an echo is better than not at all.
            engine = try Self.start(buffer, feed, volume: volume, cancelsEcho: false)
        }
        let seconds = buffer == nil ? 0 : engine.outputNode.presentationLatency
        latency = .milliseconds(Int(min(max(0, seconds), 2) * 1000))
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in
            whenItChanges()
        }
    }

    /// One on an engine that is set up already.
    init(playing buffer: RDPSoundBuffer?, recording feed: MicrophoneFeed?, on engine: AVAudioEngine) {
        self.buffer = buffer
        self.feed = feed
        self.engine = engine
        latency = .zero
    }

    func stop() {
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
        engine.stop()
    }

    #if os(iOS)
    private static let cancelsEcho = true

    private static func prepareSession(records: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        if records {
            try session.setCategory(
                .playAndRecord, mode: .voiceChat, options: [.mixWithOthers, .allowBluetoothHFP, .defaultToSpeaker])
        } else {
            // As the sound of a Mac is played.
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }
        try? session.setPreferredIOBufferDuration(0.01)
        try session.setActive(true)
    }

    /// Headphones that sound as they do on the telephone while somebody
    /// speaks into them go back to how they play music.
    static func endCall() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
    }
    #else
    private static let cancelsEcho = false
    #endif

    private static func start(
        _ buffer: RDPSoundBuffer?, _ feed: MicrophoneFeed?, volume: Float, cancelsEcho: Bool
    ) throws -> AVAudioEngine {
        let engine = AVAudioEngine()
        try connect(buffer, feed, in: engine, volume: volume, cancelsEcho: cancelsEcho)
        engine.prepare()
        try engine.start()
        return engine
    }

    static func connect(
        _ buffer: RDPSoundBuffer?, _ feed: MicrophoneFeed?, in engine: AVAudioEngine, volume: Float,
        cancelsEcho: Bool
    ) throws {
        if let feed {
            let input = engine.inputNode
            if cancelsEcho { try input.setVoiceProcessingEnabled(true) }
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32 else { throw NoDevice() }
            feed.begin(samplesPerSecond: format.sampleRate)
            // A tap would bring a tenth of a second at a time, and be as much
            // later than this.
            let sink = AVAudioSinkNode { _, count, list in
                feed.hear(Int(count), list, isVoice: cancelsEcho)
                return noErr
            }
            engine.attach(sink)
            engine.connect(input, to: sink, format: format)
        }
        if let buffer {
            guard engine.outputNode.outputFormat(forBus: 0).channelCount > 0,
                  let format = AVAudioFormat(standardFormatWithSampleRate: Double(buffer.samplesPerSecond), channels: 2)
            else { throw NoDevice() }
            let source = AVAudioSourceNode(format: format) { isSilence, _, count, list in
                let buffers = UnsafeMutableAudioBufferListPointer(list)
                guard buffers.count == 2, let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                      let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
                isSilence.pointee = ObjCBool(!buffer.read(Int(count), left: left, right: right))
                return noErr
            }
            engine.attach(source)
            engine.connect(source, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.outputVolume = volume
        }
    }
}
