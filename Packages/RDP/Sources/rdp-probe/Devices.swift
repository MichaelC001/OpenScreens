import Foundation
import RDP

// What the probe lets a server use, from the environment:
//
//   RDP_FOLDERS="Papers=/some/folder,Photos=/another:ro"
//   RDP_SOUND=what-was-played.wav
//   RDP_MICROPHONE=440        a tone to record, in hertz

/// Keeps the sound of a session, with the silence there was in it.
final class SoundFile: RDPSoundPlayer, @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var file: FileHandle?
    private var format: RDPSoundFormat?
    private var count = 0
    private var began: Date?
    private let logs = ProcessInfo.processInfo.environment["RDP_LOG"] == "1"

    init(path: String) { url = URL(fileURLWithPath: path) }

    func canPlay(_ format: RDPSoundFormat) -> Bool {
        if logs { say("\(stamp())   sound: the server has \(format)") }
        return kinds.contains(String(format.tag)) || kinds.contains("\(format.tag)@\(format.bytesPerSecond)")
            || kinds.isEmpty && format.isPlain
    }
    /// RDP_SOUND_KINDS="41222@24000,1" takes these in place of plain samples.
    private let kinds = (ProcessInfo.processInfo.environment["RDP_SOUND_KINDS"] ?? "").split(separator: ",").map(String.init)

    func play(_ sound: Data, format: RDPSoundFormat, time: UInt16) -> Duration {
        lock.lock()
        defer { lock.unlock() }
        if logs { say("\(stamp())   sound: \(sound.count) bytes at \(format.bytesPerSecond) a second, sent at \(time)") }
        if self.format == nil { start(format) }
        guard let file, format == self.format, let began else { return .zero }
        // As far into the file as it is into the session.
        let elapsed = Int(Date().timeIntervalSince(began) * Double(format.samplesPerSecond)) * format.blockSize
        if elapsed > count + format.bytesPerSecond / 4 {
            file.write(Data(count: elapsed - count))
            count = elapsed
        }
        file.write(sound)
        count += sound.count
        return .milliseconds(100)
    }

    func pause() {}

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard let file, let format else { return }
        try? file.seek(toOffset: 0)
        file.write(Self.header(format, count: count))
        try? file.close()
        self.file = nil
    }

    private func start(_ format: RDPSoundFormat) {
        self.format = format
        began = Date()
        _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        file = try? FileHandle(forWritingTo: url)
        file?.write(Self.header(format, count: 0))
    }

    private static func header(_ format: RDPSoundFormat, count: Int) -> Data {
        var data = Data()
        func text(_ text: String) { data.append(contentsOf: text.utf8) }
        func number<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        text("RIFF"); number(UInt32(36 + count)); text("WAVEfmt "); number(UInt32(16))
        number(UInt16(1)); number(UInt16(format.channels)); number(UInt32(format.samplesPerSecond))
        number(UInt32(format.bytesPerSecond)); number(UInt16(format.blockSize)); number(UInt16(format.bitsPerSample))
        text("data"); number(UInt32(count))
        return data
    }
}

/// Something to record that is easy to know again.
final class Tone: RDPMicrophone, @unchecked Sendable {
    private let frequency: Double
    private let queue = DispatchQueue(label: "rdp-probe.tone")
    private var timer: DispatchSourceTimer?

    init(frequency: Double) { self.frequency = frequency }

    func canRecord(_ format: RDPSoundFormat) -> Bool {
        if ProcessInfo.processInfo.environment["RDP_LOG"] == "1" { say("\(stamp())   microphone: the server has \(format)") }
        return format.isPlain
    }

    func start(
        format: RDPSoundFormat, samplesInPiece: Int, deliver: @escaping @Sendable (Data) -> Void
    ) async -> Bool {
        queue.sync {
            timer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: Double(samplesInPiece) / Double(format.samplesPerSecond))
            let phase = Phase()
            timer.setEventHandler { [frequency] in
                var piece = Data(capacity: samplesInPiece * format.blockSize)
                for _ in 0..<samplesInPiece {
                    let value = Int16(sin(phase.value) * 12_000)
                    phase.value += 2 * .pi * frequency / Double(format.samplesPerSecond)
                    for _ in 0..<format.channels { withUnsafeBytes(of: value.littleEndian) { piece.append(contentsOf: $0) } }
                }
                deliver(piece)
            }
            self.timer = timer
            timer.resume()
        }
        return true
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }

    private final class Phase { var value = 0.0 }
}

extension RDPDevices {
    /// What the environment says may be used.
    static func fromEnvironment(_ environment: [String: String]) -> RDPDevices {
        RDPDevices(
            player: environment["RDP_SOUND"].map(SoundFile.init(path:)),
            microphone: environment["RDP_MICROPHONE"].flatMap(Double.init).map(Tone.init(frequency:)),
            folders: folders(environment["RDP_FOLDERS"] ?? ""))
    }

    static func folders(_ text: String) -> [RDPFolder] {
        text.split(separator: ",").compactMap { entry in
            let parts = entry.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            let isReadOnly = parts[1].hasSuffix(":ro")
            let path = isReadOnly ? String(parts[1].dropLast(3)) : parts[1]
            return RDPFolder(name: parts[0], path: path, isReadOnly: isReadOnly)
        }
    }
}
