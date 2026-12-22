import Foundation
import RFBRendering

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
