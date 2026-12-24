import Foundation
import Testing
@testable import RDP

/// Sound that came over a network, as a loudspeaker asks for it.
@Suite("Sound that waits to be played")
struct SoundBufferTests {

    /// A network that brings pieces of one tone, and a loudspeaker that plays
    /// them, in a time of their own.
    ///
    /// The tone goes round in a circle, the left channel for one direction
    /// and the right for the other. So what was played says how loud it is,
    /// and which moment of the tone it is from.
    private struct Room {
        static let rate = 8000
        static let turn = 2 * Double.pi * 100 / Double(rate)

        let buffer = RDPSoundBuffer(samplesPerSecond: Room.rate)
        /// How many samples the loudspeaker asks for at a time.
        var asked = 85
        var played: [RDPSoundBuffer.Sample] = []
        /// How much waited after each of these.
        var waited: [Double] = []

        /// Pieces of so many samples, each with the moment it began there,
        /// and the moment it got here.
        mutating func play(_ pieces: [(length: Int, sent: Double, came: Double)], until end: Double) {
            var next = 0, sample = 0
            var time = Double(played.count) / Double(Self.rate)
            while time < end {
                while next < pieces.count, pieces[next].came <= time {
                    let piece = pieces[next]
                    buffer.write(piece.length, time: UInt16(truncatingIfNeeded: Int(piece.sent * 1000))) {
                        let angle = Self.turn * Double(sample + $0)
                        return RDPSoundBuffer.Sample(Float(cos(angle)), Float(sin(angle)))
                    }
                    sample += piece.length
                    next += 1
                }
                var left = [Float](repeating: 9, count: asked), right = left
                buffer.read(asked, left: &left, right: &right)
                played += zip(left, right).map { RDPSoundBuffer.Sample($0, $1) }
                waited.append(buffer.waiting / .seconds(1))
                time = Double(played.count) / Double(Self.rate)
            }
        }

        /// Where it was not as loud as it is, for how long, in seconds.
        var gaps: [(at: Double, length: Double)] {
            var gaps: [(Int, Int)] = []
            for (index, sample) in played.enumerated() where (sample * sample).sum() < 0.98 {
                if let last = gaps.last, last.1 == index { gaps[gaps.count - 1].1 += 1 } else { gaps.append((index, index + 1)) }
            }
            return gaps.map { (Double($0.0) / Double(Self.rate), Double($0.1 - $0.0) / Double(Self.rate)) }
        }

        /// How fast it was played from one sample to the next.
        func speeds(from start: Double, to end: Double) -> [Double] {
            let part = played[Int(start * Double(Self.rate))..<Int(end * Double(Self.rate))]
            return zip(part, part.dropFirst()).map { a, b in
                Double(atan2(a.x * b.y - a.y * b.x, (a * b).sum())) / Self.turn
            }
        }

        /// How much waited at the most, and at the least.
        func waiting(from start: Double, to end: Double) -> (least: Double, most: Double) {
            let part = waited[Int(start * Double(Self.rate)) / asked..<Int(end * Double(Self.rate)) / asked]
            return (part.min()!, part.max()!)
        }
    }

    /// Pieces that follow each other without a pause, held up by so much each.
    private static func pieces(
        _ length: Int, from start: Double = 0, seconds: Double, clock: Double = 1, heldUp: (Double) -> Double = { _ in 0.010 }
    ) -> [(length: Int, sent: Double, came: Double)] {
        let duration = Double(length) / Double(Room.rate) * clock
        var last = 0.0
        return stride(from: start, to: start + seconds, by: duration).map { sent in
            // None overtakes another.
            last = max(last, sent + duration + heldUp(sent))
            return (length, sent, last)
        }
    }

    @Test(arguments: [186, 1486]) func whatComesInTimeIsPlayedAsItIs(length: Int) throws {
        var room = Room()
        room.play(Self.pieces(length, seconds: 20), until: 19)
        #expect(room.gaps.count == 1, "only before it begins")
        let beginning = try #require(room.gaps.first).length
        let first = Double(length) / Double(Room.rate) + 0.010
        #expect(beginning - first < 0.060)
        // From the first sample to the last, and none twice.
        #expect(room.speeds(from: beginning + 0.01, to: 19).allSatisfy { abs($0 - 1) < 0.0005 })
        #expect(room.waiting(from: 1, to: 19).most - Double(length) / Double(Room.rate) < 0.060)
    }

    /// The first time that more was held up than waited, there is a gap. It
    /// is made for more of the same to be covered.
    @Test func moreWaitsOnceItRanDry() {
        var random = Xorshift(seed: 7)
        var room = Room()
        room.play(Self.pieces(186, seconds: 60) { _ in Double.random(in: 0...0.100, using: &random) }, until: 59)
        #expect(room.gaps.count <= 4, "\(room.gaps)")
        #expect(!room.gaps.contains { $0.at > 10 }, "\(room.gaps)")
        #expect(room.waiting(from: 20, to: 59).most < 0.250)
        #expect(room.speeds(from: 20, to: 59).allSatisfy { (0.994...1.006).contains($0) })
    }

    /// What was held up for a second is not played a second late from then on.
    @Test func afterANetworkStoodStillItIsNotLate() throws {
        var room = Room()
        room.play(Self.pieces(186, seconds: 20) { (5..<5.8).contains($0) ? 5.8 - $0 : 0.010 }, until: 19)
        #expect(room.gaps.count == 2, "\(room.gaps)")
        let gap = try #require(room.gaps.last)
        #expect((0.7..<0.85).contains(gap.length), "\(gap)")
        #expect(room.waiting(from: 6, to: 19).most < 0.110)
    }

    /// Two clocks are never the same. One that is wrong by 300 in a million is
    /// a bad one, and in ten minutes that comes to 0.18 seconds.
    @Test(arguments: [1.0003, 0.9997]) func clocksThatDifferDoNotMatter(clock: Double) {
        var room = Room()
        room.play(Self.pieces(186, seconds: 600, clock: clock), until: 599)
        #expect(room.gaps.count == 1, "\(room.gaps)")
        let waiting = room.waiting(from: 1, to: 599)
        #expect(waiting.most < 0.100 && waiting.least > 0.002, "\(waiting)")
        let speeds = room.speeds(from: 1, to: 599)
        #expect(speeds.allSatisfy { (0.994...1.006).contains($0) })
        // Nearly always it is played exactly as it came.
        #expect(speeds.count { abs($0 - 1) < 0.001 } > speeds.count * 8 / 10)
    }

    /// Between the sounds of a system there is nothing, and that is no fault
    /// of the network's.
    @Test func aPauseIsNoTrouble() {
        var room = Room()
        for index in 0..<20 {
            let start = Double(index) * 0.9
            room.play(Self.pieces(186, from: start, seconds: 0.4), until: start + 0.9)
        }
        #expect(room.gaps.count == 21 || room.gaps.count == 20, "\(room.gaps.count)")
        // The last one begins as soon as the first did.
        let pauses = room.gaps.dropFirst().map(\.length)
        #expect(pauses.allSatisfy { $0 < 0.55 }, "\(pauses)")
        #expect(room.waited.max()! < 0.100)
    }

    /// A server that sends a second of sound at once has it played, and not
    /// all of it a second late.
    @Test func whatIsFarTooMuchIsLeftOutInOnePlace() {
        var room = Room()
        room.play(Self.pieces(186, seconds: 20) { $0 < 1 ? 0.010 - $0 : 0.010 - 1 }, until: 18)
        #expect(room.waiting(from: 0.5, to: 4).least > 0.7)
        #expect(room.waiting(from: 8, to: 18).most < 0.100)
        // Without a click: it goes over from the one place to the other in
        // four thousandths of a second.
        #expect(room.gaps.count <= 2 && room.gaps.dropFirst().allSatisfy { $0.length < 0.005 }, "\(room.gaps)")
        let steps = zip(room.played, room.played.dropFirst()).map { abs(($1 - $0).max()) }
        #expect(steps.max()! < Float(Room.turn) + 2 / (0.004 * Float(Room.rate)), "\(steps.max()!)")
    }

    /// The loudspeaker is let go of when it has been quiet for a while, and
    /// takes a moment to be there again. That moment is not cut out of the
    /// sound that woke it, whatever was played before.
    @Test func aLoudspeakerThatWakesLateLeavesNothingOut() throws {
        var room = Room()
        room.play(Self.pieces(186, seconds: 3), until: 13)
        // Seven seconds later there are three more of sound, and it takes 0.7
        // for anybody to ask for them. Then all is there that came by then.
        let sound = Self.pieces(186, from: 20, seconds: 3).map { ($0.length, $0.sent, max(13, $0.came - 7.7)) }
        room.play(sound, until: 17)
        let begin = 13 * Room.rate
        let heard = try #require(room.played[begin...].firstIndex { ($0 * $0).sum() > 0.98 })
        let gaps = room.gaps.filter { $0.at * Double(Room.rate) > Double(heard) }
        let end = try #require(gaps.first).at
        #expect(end - Double(heard) / Double(Room.rate) > 2.95, "\(end - Double(heard) / Double(Room.rate)) s of 3")
        let speeds = room.speeds(from: Double(heard) / Double(Room.rate) + 0.01, to: end - 0.01)
        #expect(speeds.allSatisfy { (0.985...1.015).contains($0) }, "\(speeds.max()!)")
    }

    /// Whoever reads after a long time finds the beginning, and room is made.
    @Test func whatNobodyReadsIsLost() {
        let buffer = RDPSoundBuffer(samplesPerSecond: 8000)
        for index in 0..<100 { buffer.write(1000, time: UInt16(index * 125)) { _ in .one } }
        #expect(buffer.waiting < .seconds(5))
        var left = [Float](repeating: 0, count: 100), right = left
        #expect(buffer.read(100, left: &left, right: &right))
        #expect(left[50] > 0.9 && right[50] > 0.9)
    }

    @Test func samplesOfOneChannelAreHeardOnBothSides() {
        for channels in 1...2 {
            let buffer = RDPSoundBuffer(samplesPerSecond: 8000)
            let values: [Int16] = (0..<4000).map { $0 % 2 == 0 ? 16_384 : -8192 }
            // From the middle of something, and not at an even address.
            let data = Data([0]) + values.withUnsafeBufferPointer { Data(buffer: $0) }
            buffer.write(plain: data.dropFirst(), channels: channels, time: 0)
            var both = [Float](repeating: 0, count: 1000)
            for _ in 0..<2 {
                both.withUnsafeMutableBufferPointer {
                    _ = buffer.read(500, left: $0.baseAddress!, right: $0.baseAddress! + 1, stride: 2)
                }
            }
            let (left, right) = (both[600], both[601])
            #expect(channels == 1 ? left == right : (left == 0.5 && right == -0.25))
            #expect(abs(left) == 0.5 || abs(left) == 0.25)
        }
    }
}

/// Numbers that look random and are the same every time.
private struct Xorshift: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}
