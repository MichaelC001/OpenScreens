import Foundation
import Synchronization

/// Sound on its way from the network, which brings it in fits and starts, to
/// a loudspeaker, which has to have it without a gap.
///
/// Whoever talks to somebody through a session wants little of it to wait,
/// and whoever hears music wants it never to run dry. So as much waits as the
/// connection has shown to need: more once it ran dry, and less again when
/// that has not happened for a while. The clocks of the two computers are
/// never quite the same either. What gathers through that, or runs short, is
/// made up for by playing a little faster or slower for a moment, which
/// nobody hears.
///
/// One thread writes and one reads. Neither waits for the other, and reading
/// takes no memory: it is what a thread that feeds a loudspeaker may do.
public final class RDPSoundBuffer: @unchecked Sendable {
    public typealias Sample = RDPSampleQueue.Sample

    public let samplesPerSecond: Int

    private let samples: RDPSampleQueue
    /// Where the sound that was written last began, after a silence there.
    private let beginning = Atomic<Int>(0)
    /// How long the last piece was.
    private let pieceLength = Atomic<Int>(0)

    // In seconds.
    private static let firstMargin = 0.040
    private static let smallestMargin = 0.012
    private static let largestMargin = 0.300
    /// So much more than needed is not worth making up for bit by bit.
    private static let tooMuch = 0.300
    private static let fade = 0.004
    /// How much faster or slower it is played to make up for something, and
    /// how much faster for something larger, as when a loudspeaker took a
    /// while to start.
    private static let correction = 0.005
    private static let largeCorrection = 0.010

    public init(samplesPerSecond: Int) {
        self.samplesPerSecond = samplesPerSecond
        perSecond = Double(samplesPerSecond)
        samples = RDPSampleQueue(room: samplesPerSecond * 3)
        margin = Self.firstMargin * perSecond
        leastMargin = Self.smallestMargin * perSecond
        fadeLength = Int(Self.fade * perSecond)
        untilNextSecond = samplesPerSecond
    }

    // MARK: - Writing

    /// When the last piece began, and how long it was, in milliseconds.
    private var lastPiece: (time: UInt16, length: Int)?

    /// How much waits to be played.
    public var waiting: Duration { .microseconds(samples.count * 1_000_000 / samplesPerSecond) }

    /// Puts so many samples behind those that wait. What there is no room for
    /// is lost, which takes three seconds that nobody has read.
    ///
    /// - Parameter time: When the piece began, by the server's clock:
    ///   milliseconds that start over at 65,536.
    public func write(_ count: Int, time: UInt16, _ sample: (Int) -> Sample) {
        if let lastPiece, Int(time &- lastPiece.time) > lastPiece.length + 100 {
            beginning.store(samples.end, ordering: .relaxed)
        }
        lastPiece = (time, count * 1000 / samplesPerSecond)
        pieceLength.store(count, ordering: .relaxed)
        samples.write(count, sample)
    }

    /// Puts samples of 16 bits there, of one channel or of two in turn.
    public func write(plain sound: Data, channels: Int, time: UInt16) {
        sound.withUnsafeBytes { bytes in
            func value(_ index: Int) -> Float {
                Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32768
            }
            write(bytes.count / 2 / channels, time: time) { index in
                channels == 1 ? Sample(repeating: value(index)) : Sample(value(index * 2), value(index * 2 + 1))
            }
        }
    }

    // MARK: - Reading

    // All of this only the reader knows.

    private enum State {
        /// There is nothing to play.
        case dry
        /// There is, and it waits for so many samples to pass.
        case waiting(Int)
        case playing
    }
    private var state = State.dry
    private let perSecond: Double
    /// How much is to be there at the worst of moments, in samples.
    private var margin: Double
    /// Less than this did not do.
    private var leastMargin: Double
    /// For how many samples there has been nothing to play.
    private var silence = Int.max / 2
    /// For how many it has gone well.
    private var goodSpell = 0
    /// How many have been played since it began, with nothing missing.
    private var sinceStart = 0

    /// How fast it is played, and how far between two samples it is.
    private var rate = 1.0
    private var fraction = 0.0
    /// Whether enough has been made up for, and only the next whole sample is
    /// still to come.
    private var isMadeUpFor = false
    /// So many samples are to be left out next.
    private var leftOut = 0
    /// How many of the next samples are still to be faded in.
    private var fadeIn = 0
    private let fadeLength: Int

    /// How many more samples were taken than were played. The lowest levels
    /// are kept with it added, so that they stay true when something is made
    /// up for.
    private var ahead = 0
    private var lowest = Int.max
    /// The lowest levels of the last seconds, in turn.
    private var lowestLevels = (Int.max, Int.max, Int.max, Int.max)
    private var untilNextSecond: Int

    /// Fills both channels with the next samples, `stride` apart. Where there
    /// are none it is silence.
    ///
    /// - Returns: Whether there is anything to hear in it.
    @discardableResult
    public func read(
        _ count: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, stride: Int = 1
    ) -> Bool {
        func put(_ index: Int, _ sample: Sample) {
            left[index * stride] = sample.x
            right[index * stride] = sample.y
        }
        func fade(_ index: Int, _ gain: Float) {
            left[index * stride] *= gain
            right[index * stride] *= gain
        }
        let end = samples.end
        var position = samples.beginning
        defer { samples.take(until: position) }

        if case .dry = state, end > position { begin(at: position) }
        if case .waiting(let more) = state {
            let enough = Int(margin) + pieceLength.load(ordering: .relaxed)
            if more <= count / 2 || end - position >= enough {
                // What came all at once after the network stood still is not
                // played from its beginning. It would be late from then on.
                if silence < samplesPerSecond { position = max(position, end - enough) }
                start()
            }
        }
        guard case .playing = state else {
            if case .waiting(let more) = state { state = .waiting(more - count) }
            silence = min(silence + count, .max / 2)
            for index in 0..<count { put(index, .zero) }
            return false
        }

        let first = position
        if leftOut > 0, rate == 1, fraction == 0, end - position > leftOut + count {
            // From the one place over into the other.
            let length = min(fadeLength, count)
            for index in 0..<length {
                let gain = Float(index) / Float(length)
                put(index, samples[position + index] * (1 - gain) + samples[position + leftOut + index] * gain)
            }
            position += leftOut
            for index in length..<count { put(index, samples[position + index]) }
            position += count
            leftOut = 0
        } else {
            // The few thousandths of a second before it stops are played as
            // they are: there is nothing behind them to look at.
            if end - position < Int(Double(count) * rate) + 4 { (rate, fraction, isMadeUpFor) = (1, 0, false) }
            let playable = min(count, end - position)
            var index = 0
            while index < playable {
                if rate == 1, fraction == 0 {
                    for rest in index..<playable { put(rest, samples[position + rest - index]) }
                    position += playable - index
                    break
                }
                put(index, between(position))
                step(&position)
                index += 1
            }
            if playable < count {
                let length = min(fadeLength, playable)
                for index in 0..<length { fade(playable - length + index, Float(length - index) / Float(length + 1)) }
                for index in playable..<count { put(index, .zero) }
                state = .dry
                silence = count - playable
                return playable > 0
            }
        }
        if fadeIn > 0 {
            for index in 0..<min(fadeIn, count) { fade(index, Float(fadeLength - fadeIn + index) / Float(fadeLength)) }
            fadeIn = max(0, fadeIn - count)
        }

        ahead += position - first - count
        lowest = min(lowest, end - position + ahead)
        goodSpell += count
        sinceStart += count
        untilNextSecond -= count
        if untilNextSecond <= 0 {
            untilNextSecond += samplesPerSecond
            lookBack()
        }
        return true
    }

    /// The curve through four samples, at ``fraction`` between the middle two.
    private func between(_ position: Int) -> Sample {
        let a = samples[max(0, position - 1)], b = samples[position], c = samples[position + 1], d = samples[position + 2]
        let x = Float(fraction)
        let first: Sample = c - a
        let second: Sample = 2 * a - 5 * b + 4 * c - d
        let third: Sample = 3 * (b - c) + d - a
        return b + 0.5 * x * (first + x * (second + x * third))
    }

    private func step(_ position: inout Int) {
        position += 1
        fraction += rate - 1
        guard fraction < 0 || fraction >= 1 else { return }
        if fraction >= 1 { position += 1 }
        if isMadeUpFor {
            // On a sample there is, but for less than a hundredth.
            (rate, fraction, isMadeUpFor) = (1, 0, false)
        } else if fraction < 0 {
            position -= 1
            fraction += 1
        } else {
            fraction -= 1
        }
    }

    /// There is something to play again. When it is not a new sound, but one
    /// that was held up, so much more is to wait that this would have been
    /// covered. A network that stood still for longer than that cannot be
    /// helped, and nobody is to wait for it.
    private func begin(at position: Int) {
        if silence < samplesPerSecond, beginning.load(ordering: .relaxed) != position {
            goodSpell = 0
            let missing = Double(silence) < 0.250 * perSecond ? Double(silence) : 0
            leastMargin = min(margin + 0.005 * perSecond, Self.largestMargin * perSecond)
            margin = min(leastMargin + min(missing, 0.100 * perSecond), Self.largestMargin * perSecond)
        } else {
            silence = .max / 2
        }
        state = .waiting(Int(margin))
    }

    private func start() {
        state = .playing
        (rate, fraction, isMadeUpFor, leftOut, ahead) = (1, 0, false, 0, 0)
        sinceStart = 0
        fadeIn = fadeLength
        lowest = .max
        lowestLevels = (.max, .max, .max, .max)
        untilNextSecond = samplesPerSecond
    }

    /// Looks, once a second, at how little there was at the worst of moments.
    private func lookBack() {
        lowestLevels = (lowestLevels.1, lowestLevels.2, lowestLevels.3, lowest)
        lowest = .max

        // After half a minute without trouble less may do, and after five
        // what did not do once is worth another try.
        if goodSpell > 30 * samplesPerSecond {
            margin = max(leastMargin, margin - 0.001 * perSecond)
        }
        if goodSpell > 300 * samplesPerSecond {
            leastMargin = max(Self.smallestMargin * perSecond, leastMargin - 0.0005 * perSecond)
        }

        let least = min(lowestLevels.0, lowestLevels.1, lowestLevels.2, lowestLevels.3) - ahead
        let excess = Double(least) - margin
        // Not in the first seconds: a loudspeaker that woke late has all of
        // a short sound still to play, and is to play all of it.
        if excess > Self.tooMuch * perSecond, sinceStart > 4 * samplesPerSecond {
            leftOut = Int(excess)
            isMadeUpFor = rate != 1
        } else if rate == 1 {
            if excess > 0.010 * perSecond { rate = 1 + (excess > 0.060 * perSecond ? Self.largeCorrection : Self.correction) }
            if excess < -0.4 * margin { rate = 1 - Self.correction }
        } else if rate > 1 ? excess <= 0 : excess >= 0 {
            isMadeUpFor = true
        }
    }
}
