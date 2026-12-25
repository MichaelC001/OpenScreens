import Foundation

/// The tune the demo computer plays. It is this project's own, written down
/// here note by note, and goes round and round.
///
/// It is worked out as it is played, a short piece at a time, so there is no
/// recording of it to keep.
struct DemoTune: Sendable {
    static let samplesPerSecond = 44_100
    /// How many bars show what is heard, from low notes to high ones.
    static let bars = 16

    private struct Note {
        /// In seconds from the beginning.
        let start: Double
        let frequency: Double
        let loudness: Double
        /// How fast it dies away.
        let decay: Double
        /// How much of it comes from the right, from 0 to 1.
        let right: Double
        let bar: Int
    }

    private static let beat = 60.0 / 92
    private static let beatsInBar = 4
    /// Nothing of a note is heard after this.
    private static let longest = 3.0

    /// The keys of a piano held down in each bar, from the lowest: 60 is the
    /// middle C.
    private static let chords = [
        [50, 57, 61, 64, 66], [47, 54, 57, 62, 66], [43, 50, 54, 59, 62], [45, 52, 54, 59, 64],
        [42, 49, 52, 57, 61], [43, 50, 57, 59, 66], [40, 47, 50, 55, 59], [45, 52, 55, 62, 64],
    ]
    /// Which of them are struck, twice to a beat.
    private static let pattern = [0, 2, 3, 4, 3, 2, 3, 1]
    /// And what goes on above: the beat of the bar, and the key.
    private static let melody: [[(beat: Double, key: Int)]] = [
        [(0, 78), (1.5, 76), (2, 69)],
        [(0.5, 71), (1, 74), (2, 78), (3.5, 76)],
        [(0, 74), (2.5, 71), (3, 69)],
        [(0, 76)],
        [(0, 81), (1.5, 78), (2, 76)],
        [(0.5, 74), (1, 76), (2, 71)],
        [(0, 76), (1, 74), (2, 71), (3, 74)],
        [(0, 76), (2.5, 69), (3, 71)],
    ]

    private let notes: [Note]
    /// In samples.
    let length = Int(Double(chords.count * beatsInBar) * beat * Double(samplesPerSecond))

    init() {
        func note(bar: Int, beat: Double, key: Int, loudness: Double, decay: Double) -> Note {
            Note(
                start: (Double(bar * Self.beatsInBar) + beat) * Self.beat,
                frequency: 440 * pow(2, Double(key - 69) / 12),
                loudness: loudness, decay: decay,
                right: min(max(0.5 + Double(key - 60) / 60, 0.2), 0.8),
                bar: min(max((key - 40) * Self.bars / 42, 0), Self.bars - 1))
        }
        notes = Self.chords.enumerated().flatMap { bar, keys in
            Self.pattern.enumerated().map { step, index in
                note(bar: bar, beat: Double(step) / 2, key: keys[index],
                     loudness: index == 0 ? 0.16 : 0.09, decay: 2.2)
            }
        } + Self.melody.enumerated().flatMap { bar, notes in
            notes.map { note(bar: bar, beat: $0.beat, key: $0.key, loudness: 0.13, decay: 1.6) }
        }
    }

    /// The notes heard at a moment, and for how long each has been. The last
    /// ones of a round are heard into the next.
    private func sounding(at sample: Int) -> [(note: Note, age: Double)] {
        let round = Double(length) / Double(Self.samplesPerSecond)
        let now = Double(sample % length) / Double(Self.samplesPerSecond)
        return notes.compactMap { note in
            var age = now - note.start
            if age < 0, sample >= length { age += round }
            return age < 0 || age > Self.longest ? nil : (note, age)
        }
    }

    /// So many samples of it, of 16 bits, for the left and the right in turn.
    func samples(from start: Int, count: Int) -> Data {
        var mix = [Double](repeating: 0, count: count * 2)
        let step = 1 / Double(Self.samplesPerSecond)
        // A note that begins within the piece is looked for at its end.
        for (note, age) in sounding(at: start + count) {
            let firstAge = age - Double(count) * step
            let turn = 2 * Double.pi * note.frequency
            for index in max(0, Int((-firstAge / step).rounded(.up)))..<max(0, count) {
                let age = firstAge + Double(index) * step
                // Struck softly, and bright only at first.
                let loudness = note.loudness * min(1, age / 0.006) * exp(-age * note.decay)
                    * min(1, (Self.longest - age) / 0.1)
                let value = loudness * (sin(turn * age)
                    + 0.35 * exp(-age * 5) * sin(2 * turn * age)
                    + 0.12 * exp(-age * 9) * sin(3 * turn * age))
                mix[index * 2] += value * (1 - note.right)
                mix[index * 2 + 1] += value * note.right
            }
        }
        var data = Data(capacity: count * 4)
        for value in mix {
            let sample = Int16((max(-1, min(1, value * 1.5)) * 32_767).rounded())
            withUnsafeBytes(of: sample.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// How high each bar stands at a moment, from 0 to 1.
    func levels(at sample: Int) -> [Double] {
        var levels = [Double](repeating: 0, count: Self.bars)
        for (note, age) in sounding(at: sample) {
            let level = min(1, note.loudness * 6) * exp(-age * note.decay)
            levels[note.bar] = max(levels[note.bar], level)
            // The bars beside it are taken along.
            for side in [note.bar - 1, note.bar + 1] where levels.indices.contains(side) {
                levels[side] = max(levels[side], level * 0.45)
            }
        }
        return levels
    }
}
