import Synchronization

/// Samples of sound on their way from one thread to another. Neither waits
/// for the other, and neither takes memory for it: it is what a thread that
/// feeds a loudspeaker, or hears a microphone, may do.
///
/// One thread writes, and one reads.
public final class RDPSampleQueue: @unchecked Sendable {
    /// What is heard at one moment, on the left and on the right.
    public typealias Sample = SIMD2<Float>

    private let samples: UnsafeMutableBufferPointer<Sample>
    /// How many have been written and taken since it was made.
    private let written = Atomic<Int>(0)
    private let taken = Atomic<Int>(0)

    /// - Parameter room: How many may wait, at the least.
    public init(room: Int) {
        var capacity = 1
        while capacity < room { capacity *= 2 }
        samples = .allocate(capacity: capacity)
        samples.initialize(repeating: .zero)
    }

    deinit { samples.deallocate() }

    /// How many wait.
    public var count: Int { written.load(ordering: .acquiring) - taken.load(ordering: .relaxed) }

    /// Puts so many behind those that wait. What there is no room for is
    /// lost.
    public func write(_ count: Int, _ sample: (Int) -> Sample) {
        let end = written.load(ordering: .relaxed)
        let count = min(count, samples.count - (end - taken.load(ordering: .acquiring)))
        guard count > 0 else { return }
        for index in 0..<count { samples[(end + index) & (samples.count - 1)] = sample(index) }
        written.store(end + count, ordering: .releasing)
    }

    /// Takes so many out, or as many as there are.
    ///
    /// - Returns: How many that was.
    public func read(_ count: Int, _ body: (Int, Sample) -> Void) -> Int {
        let position = beginning
        let count = min(count, end - position)
        for index in 0..<count { body(index, self[position + index]) }
        take(until: position + count)
        return count
    }

    // MARK: For a reader that looks before it takes

    /// The first sample that waits, and the first that has not come. A
    /// sample keeps its number for as long as it waits.
    var beginning: Int { taken.load(ordering: .relaxed) }
    var end: Int { written.load(ordering: .acquiring) }
    subscript(index: Int) -> Sample { samples[index & (samples.count - 1)] }
    func take(until position: Int) { taken.store(position, ordering: .releasing) }
}
