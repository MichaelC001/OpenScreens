import Foundation
import RFBRendering

/// Says what to do about a display whose pictures keep coming and are not
/// shown.
///
/// Each picture is made from those before it, and a Mac sends one key frame,
/// the first, however often it is asked for another. A few seconds of lost
/// pictures can be stood in for. After a longer outage, or with a decoder
/// that had to be made again and so has no pictures, every picture that comes
/// is made from one that is not there, and none of them is shown again. Only
/// a new stream, which starts with a key frame, brings the picture back.
struct VideoStreamWatch {
    enum Action: Equatable {
        case none
        /// The decoder is given pictures and gives none back.
        case rebuildDecoder
        /// Nothing done to the decoder can help.
        case askForNewStream
    }

    /// How long pictures may come with none shown before the stream is asked
    /// for again. A computer that does answer a request for a key frame has
    /// answered by then, and so has a decoder that only had to be made again.
    static let patienceNanos: UInt64 = 2_000_000_000
    /// Longer than asking for the stream takes, to the end of what is done
    /// when nothing comes of it.
    static let restNanos: UInt64 = 10_000_000_000

    /// Whether a stream is asked for again that has yet to show its first
    /// picture. The first display's start is watched over elsewhere.
    let coversTheStart: Bool

    private var output = DecodeOutputStallDetector()
    private var pictures = DecodeOutputStallDetector(
        stallThresholdNanos: patienceNanos, recoveryCooldownNanos: restNanos)

    init(coversTheStart: Bool) {
        self.coversTheStart = coversTheStart
    }

    /// Told, a few times a second, how many pictures of the stream have come,
    /// have been given to the decoder, and have been shown.
    mutating func observe(
        arrived: UInt64,
        submitted: UInt64,
        shown: UInt64,
        nowNanos: UInt64
    ) -> Action {
        // Both are told every time, so that both know how far it had come.
        let decoderIsStuck = output.observe(
            submittedFrameCount: submitted, deliveredFrameCount: shown, nowNanos: nowNanos)
        let nothingIsShown = pictures.observe(
            submittedFrameCount: arrived, deliveredFrameCount: shown, nowNanos: nowNanos)
        if nothingIsShown, shown > 0 || coversTheStart { return .askForNewStream }
        return decoderIsStuck ? .rebuildDecoder : .none
    }

    /// For while nothing is expected to be shown. What came meanwhile is not
    /// held against the stream.
    mutating func startAgain() {
        self = Self(coversTheStart: coversTheStart)
    }
}

enum VideoStreamRecovery {
    /// Has `manager` make its failed decoder again, for as long as it takes.
    /// Answers whether there is a new one.
    ///
    /// The manager turns down a second one soon after the first, as it has
    /// to, and making one can fail while an iPhone keeps its decoder from an
    /// app. Asked only once, a display stayed as it was for the rest of the
    /// session: a failure is reported once, and nothing asked again.
    static func rebuildFailedDecoder(
        of manager: VideoStreamManager,
        on queue: DispatchQueue,
        attempts: Int = 8,
        pause: Duration = .milliseconds(150)
    ) async -> Bool {
        for attempt in 1...attempts {
            guard manager.isStreamActive, manager.hasLatchedDecoderFailure else { return false }
            let rebuilt = await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: manager.recoverDecoderInSession()) }
            }
            if rebuilt { return true }
            try? await Task.sleep(for: pause * attempt)
        }
        return false
    }
}
