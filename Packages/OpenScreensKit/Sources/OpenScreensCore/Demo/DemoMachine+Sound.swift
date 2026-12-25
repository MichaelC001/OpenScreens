import Foundation
import RDP

/// What is heard of the demo computer, and what it hears.
extension DemoMachine {

    enum Sound { case tune, recording }

    struct Playing {
        let sound: Sound
        /// When the first sample was due.
        var began: ContinuousClock.Instant
        /// How many samples have been handed over.
        var sent = 0
        /// How much of it there is, for what comes to an end.
        let length: Int?

        var samplesPerSecond: Int { sound == .tune ? DemoTune.samplesPerSecond : DemoMachine.recordedSamplesPerSecond }

        /// What is heard at a moment. The loudspeaker is a little behind.
        func heard(at time: ContinuousClock.Instant) -> Int {
            max(0, Int(((time - began) / .seconds(1) - 0.08) * Double(samplesPerSecond)))
        }
    }

    enum Recorder: Equatable {
        case empty
        /// The user may be asked first whether the app may hear them.
        case asking
        case recording(since: ContinuousClock.Instant)
        case full
        /// They have said no, or there is no microphone.
        case refused
    }

    static let recordedSamplesPerSecond = 16_000
    private static let samplesInPiece = 640
    /// A recording is for hearing oneself, and is no longer than this.
    static let longestRecording = Duration.seconds(10)

    var isRecording: Bool {
        if case .recording = recorder { return true }
        return false
    }

    /// Takes what this device has to play with and to record with. Either
    /// may be nothing, as the settings of the session have it.
    func use(player: (any RDPSoundPlayer)?, microphone: (any RDPMicrophone)?) {
        if player == nil { self.player?.stop() }
        if microphone == nil { stopRecording() }
        self.player = player
        self.microphone = microphone
        redraw(.music)
        redraw(.recorder)
    }

    // MARK: Playing

    func play(_ sound: Sound, at time: ContinuousClock.Instant = .now) {
        guard sound == .tune || !recording.isEmpty else { return }
        stopRecording()
        playing = Playing(sound: sound, began: time, length: sound == .tune ? nil : recording.count / 2)
        redraw(.music)
        redraw(.recorder)
        keepTime()
    }

    func stopPlaying() {
        guard playing != nil else { return }
        playing = nil
        player?.pause()
        redraw(.music)
        redraw(.recorder)
        keepTime()
    }

    /// Hands over what is due, and shows what is heard by now.
    func sound(until time: ContinuousClock.Instant) {
        if case .recording(let since) = recorder {
            if time - since >= Self.longestRecording { stopRecording() }
            redraw(.recorder)
        }
        guard var playing else { return }
        let perSecond = Double(playing.samplesPerSecond)
        // In pieces, as they come from a network, and a little early.
        let piece = playing.samplesPerSecond / 25
        var due = Int((time - playing.began) / .seconds(1) * perSecond) + 2 * piece
        if due - playing.sent > playing.samplesPerSecond / 2 {
            // The app was not running meanwhile. It goes on from there.
            playing.began += .seconds(Double(due - playing.sent - 2 * piece) / perSecond)
            due = playing.sent + 2 * piece
        }
        while playing.sent + piece <= due, playing.sent < playing.length ?? .max {
            let start = playing.sent
            let format: RDPSoundFormat
            let samples: Data
            switch playing.sound {
            case .tune:
                format = .pcm16(channels: 2, samplesPerSecond: DemoTune.samplesPerSecond)
                samples = player == nil ? Data() : tune.samples(from: start, count: piece)
            case .recording:
                format = .pcm16(channels: 1, samplesPerSecond: Self.recordedSamplesPerSecond)
                samples = recording.subdata(in: start * 2..<min((start + piece) * 2, recording.count))
            }
            let begins = playing.began - began + .seconds(Double(start) / perSecond)
            _ = player?.play(
                samples, format: format,
                time: UInt16(truncatingIfNeeded: Int(begins / .milliseconds(1))))
            playing.sent += piece
        }
        self.playing = playing
        if let length = playing.length, playing.heard(at: time) >= length {
            stopPlaying()
        } else {
            redraw(playing.sound == .tune ? .music : .recorder)
        }
    }

    // MARK: Recording

    func startRecording() {
        guard let microphone, recorder != .asking, !isRecording else { return }
        stopPlaying()
        recorder = .asking
        recording = Data()
        loudness = []
        redraw(.recorder)
        // They are heard in the order they come.
        let (pieces, heard) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingNewest(100))
        self.heard = heard
        Task {
            let records = await microphone.start(
                format: .pcm16(channels: 1, samplesPerSecond: Self.recordedSamplesPerSecond),
                samplesInPiece: Self.samplesInPiece) { heard.yield($0) }
            if records, recorder == .asking {
                recorder = .recording(since: .now)
                keepTime()
                redraw(.recorder)
                for await piece in pieces { hear(piece) }
            } else if recorder == .asking {
                stopRecording()
                recorder = .refused
            }
        }
    }

    func hear(_ piece: Data) {
        guard isRecording else { return }
        recording.append(piece)
        let sum = piece.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count - 1, by: 2).reduce(0.0) { sum, offset in
                let sample = Double(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)))
                return sum + sample * sample
            }
        }
        // As the ear has it: what is a tenth as loud is not a tenth as high.
        let level = 20 * log10(max(1, (sum / Double(max(1, piece.count / 2))).squareRoot()) / 32_768)
        loudness.append(min(1, max(0, 1 + level / 55)))
    }

    func stopRecording() {
        guard recorder == .asking || isRecording else { return }
        // It holds for a start that still waits for the user's answer, too.
        microphone?.stop()
        heard?.finish()
        heard = nil
        recorder = recording.isEmpty ? .empty : .full
        redraw(.recorder)
        keepTime()
    }
}
