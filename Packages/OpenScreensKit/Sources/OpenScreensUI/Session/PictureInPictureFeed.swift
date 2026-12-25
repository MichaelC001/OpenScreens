import CoreVideo
import OpenScreensCore
import QuartzCore
import rootshellVNC

/// Hands a Picture in Picture window the pictures a session shows, as they
/// are shown, no closer together than the window wants them.
///
/// SDR surfaces pass straight through. HDR pictures are mapped to desktop
/// white after pacing, so skipped pictures cost no conversion. In the
/// background they pass through as well; see ``isInBackground``. With two
/// displays it is the first display's picture.
///
/// Pictures are taken as the session shows them, so a still screen costs
/// nothing. One that comes before its turn waits for it, unless a newer one
/// takes its place, and is handed on when its turn comes: the window does
/// not stop short of the last picture shown. See ``PictureInPicturePacer``.
/// Nothing is handed on while the engine's presentation policy forbids
/// drawing, as it does while the device may be locked.
final class PictureInPictureFeed {
    /// How far apart pictures are handed on, in seconds: zero for every one
    /// as it comes, nil for none at all.
    var interval: TimeInterval? {
        didSet {
            guard interval != oldValue else { return }
            follow()
        }
    }

    /// Whether the app is in the background. iOS turns away whatever an app
    /// draws with the GPU there, and with it the mapping of HDR pictures, so
    /// that nothing or anything at all would be in what came of it. The
    /// window is given the pictures as they are then. The system maps them
    /// for it, darker than they are mapped here.
    var isInBackground = false {
        didSet {
            guard isInBackground != oldValue, let lastHDR else { return }
            // Whatever was made of it on the way out may not have been drawn.
            cancelConversion()
            hand(lastHDR)
        }
    }

    /// Whether the other computer hears this device's microphone. The
    /// session's screen says so, and is out of sight while the window is
    /// looked at, so the pictures say it as well.
    var isMicrophoneHeard = false {
        didSet {
            guard isMicrophoneHeard != oldValue, let last,
                  !VNCPresentationPolicy.isPresentationProhibited() else { return }
            pass(last)
        }
    }

    private weak var session: RemoteSession?
    private let give: (CVPixelBuffer) -> Void
    private let mark = MicrophoneMark()
    /// The last picture handed on, as it is without the mark.
    private var last: CVPixelBuffer?
    private var pacer = PictureInPicturePacer<CVPixelBuffer>(interval: 0)
    /// Hands on the picture waiting, when its turn comes.
    private var turn: Task<Void, Never>?
    private let converter = SDRVideoRenderer()
    private var conversion: Task<Void, Never>?
    private var nextHDR: CVPixelBuffer?
    /// The last picture handed on, where it was an HDR one, as it came.
    private var lastHDR: CVPixelBuffer?
    /// Keep enough detail to enlarge a still desktop without another frame.
    /// Bound the cost of tone mapping 4K and larger desktops.
    private static let maximumDimension = 2560
    /// Whether the session tells this feed of each picture it shows.
    private var isFollowing = false

    /// - Parameter give: What to do with each picture handed on, on the main
    ///   actor.
    init(session: RemoteSession, give: @escaping (CVPixelBuffer) -> Void) {
        self.session = session
        self.give = give
    }

    isolated deinit {
        turn?.cancel()
        conversion?.cancel()
    }

    private func follow() {
        guard let interval else {
            stopFollowing()
            return
        }
        pacer.interval = interval
        guard !isFollowing else {
            // At another rate, the picture waiting is due at another time.
            scheduleTurn(again: true)
            return
        }
        guard let engine = session?.engine else { return }
        isFollowing = true
        engine.videoBandRenderer.onPicturePresented = { [weak self] picture in
            self?.offer(picture)
        }
        engine.framebufferPresenter.onPicturePresented = { [weak self] picture in
            self?.offer(picture)
        }
        // What is on the screen now: a still screen shows no other.
        if let picture = presentedPicture {
            offer(picture)
        }
    }

    private func stopFollowing() {
        guard isFollowing else { return }
        isFollowing = false
        session?.engine.videoBandRenderer.onPicturePresented = nil
        session?.engine.framebufferPresenter.onPicturePresented = nil
        turn?.cancel()
        turn = nil
        cancelConversion()
        lastHDR = nil
        last = nil
        pacer.reset()
    }

    /// The picture on the session's own screen now, or on its first
    /// display's.
    private var presentedPicture: CVPixelBuffer? {
        guard let engine = session?.engine else { return nil }
        return engine.isHighPerformanceMode
            ? engine.videoBandRenderer.presentedPicture
            : engine.framebufferPresenter.presentedPicture
    }

    /// The session showed `picture`.
    private func offer(_ picture: CVPixelBuffer) {
        if let picture = pacer.offer(picture, at: CACurrentMediaTime()) {
            hand(picture)
        }
        scheduleTurn()
    }

    private func hand(_ picture: CVPixelBuffer) {
        // Nothing may be drawn while the device may be locked, a window of
        // the system's included: the process is killed for it. The session
        // shows nothing then either, and what it shows once it may again
        // comes here as any picture does.
        guard !VNCPresentationPolicy.isPresentationProhibited() else { return }
        let isHDR = SDRVideoRenderer.needsMapping(picture)
        lastHDR = isHDR ? picture : nil
        guard isHDR, !isInBackground else {
            cancelConversion()
            pass(picture)
            return
        }
        // A busy GPU may take longer than a frame. Keep at most the
        // current conversion and the newest waiting picture.
        guard conversion == nil else {
            nextHDR = picture
            return
        }
        conversion = Task { [weak self, converter] in
            guard !Task.isCancelled else { return }
            guard !VNCPresentationPolicy.isPresentationProhibited() else {
                self?.cancelConversion()
                return
            }
            let mapped = await converter.map(picture, maximumDimension: Self.maximumDimension)
            guard let self, !Task.isCancelled else { return }
            conversion = nil
            let next = nextHDR
            nextHDR = nil
            guard !VNCPresentationPolicy.isPresentationProhibited() else { return }
            if let mapped { pass(mapped) }
            if let next, isFollowing { hand(next) }
        }
    }

    private func pass(_ picture: CVPixelBuffer) {
        last = picture
        give(isMicrophoneHeard ? mark.on(picture) ?? picture : picture)
    }

    private func cancelConversion() {
        conversion?.cancel()
        conversion = nil
        nextHDR = nil
    }

    /// Hands on the picture waiting once its turn has come.
    private func scheduleTurn(again: Bool = false) {
        if again {
            turn?.cancel()
            turn = nil
        }
        guard turn == nil, let due = pacer.dueTime else { return }
        turn = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, due - CACurrentMediaTime())))
            guard !Task.isCancelled, let self else { return }
            turn = nil
            if let picture = pacer.take(at: CACurrentMediaTime()) {
                hand(picture)
            }
            scheduleTurn()
        }
    }
}
