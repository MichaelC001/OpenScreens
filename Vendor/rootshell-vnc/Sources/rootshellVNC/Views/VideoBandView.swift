import SwiftUI
import CoreVideo
import CoreMedia
import CoreImage
import Metal
import QuartzCore
import AVFoundation
import VideoToolbox
import RFBProtocol
import RFBRendering
import RFBTransport

/// GPU renderer for Apple's high-performance HEVC screen bands.
///
/// Each RTP SSRC is a horizontal band of the screen. The bands are stitched
/// into one IOSurface-backed frame before presentation. Apple follows the same
/// single-surface model for compound HEVC; independent display layers can
/// consume the change-gated bands at different times and expose seams or
/// transiently incomplete surfaces even when every decoded band is clean.
///
/// A stream of one band that is the whole picture needs no stitching. When
/// that band arrives as the decoder made it, it is shown as it is: nothing is
/// drawn again and nothing is copied on the way to the screen.
@MainActor
public final class VideoBandLayerRenderer {

    private let displayLayer = AVSampleBufferDisplayLayer()
    private(set) var hdrPresenter: HDRVideoPresenter?
    #if os(iOS)
    /// The screen hosting the video can differ from the phone's built-in panel.
    public weak var presentationScreen: UIScreen?
    #elseif canImport(AppKit)
    /// The window hosting the video, which may be moved to another screen.
    public weak var presentationWindow: NSWindow?
    #endif
    public private(set) var presentingHDR = false
    public var receivingHDR: Bool { bandBuffers.values.contains(where: HEVCDecoder.isHDRPicture) }

    private var displayHeadroom: Float? {
        #if os(iOS)
        presentationScreen.map { Float($0.currentEDRHeadroom) }
        #elseif canImport(AppKit)
        presentationWindow?.screen.map { Float($0.maximumExtendedDynamicRangeColorComponentValue) }
        #else
        nil
        #endif
    }

    /// Whether the app is in the background. iOS turns away whatever an app
    /// draws with the GPU there, and the pictures may still be wanted, for a
    /// Picture in Picture window. HDR pictures are left to the display layer
    /// then, which the system draws, and which shows them darker.
    var isAppInBackground = false {
        didSet {
            guard isAppInBackground != oldValue else { return }
            drawUndrawnHDRPicture()
        }
    }
    /// Whether the last picture is an HDR one that could not be drawn when it
    /// came, as nothing could be, and still is to be.
    private var isHDRPictureUndrawn = false

    /// Draws the last picture where that was not possible before, once it is.
    /// A desktop that has gone still would not send another to draw.
    private func drawUndrawnHDRPicture() {
        if hdrPresenter?.dropWaiting() == true { isHDRPictureUndrawn = true }
        guard isHDRPictureUndrawn, receivingHDR, let displayedBuffer,
              !isAppInBackground, !isPresentationSuspended,
              !VNCPresentationPolicy.isPresentationProhibited() else { return }
        let wasHDR = presentingHDR
        presentingHDR = presentHDR(displayedBuffer, at: nil)
        if presentingHDR && !wasHDR { displayLayer.sampleBufferRenderer.flush() }
        brightnessPresenter.setSource(displayedBuffer, gain: presentingHDR ? 1 : brightnessGain)
        reconcilePresentationPath()
    }

    private func presentHDR(_ frame: CVPixelBuffer, at time: UInt64?) -> Bool {
        guard receivingHDR else {
            hdrPresenter?.layer.removeFromSuperlayer()
            hdrPresenter = nil
            return false
        }
        guard !isAppInBackground else {
            isHDRPictureUndrawn = true
            return false
        }
        isHDRPictureUndrawn = false
        if hdrPresenter == nil, let presenter = HDRVideoPresenter() {
            presenter.layer.frame = containerLayer.bounds
            containerLayer.addSublayer(presenter.layer)
            hdrPresenter = presenter
        }
        return hdrPresenter?.render(frame, at: time, headroom: displayHeadroom) == true
    }
    private let brightnessPresenter = VNCBrightnessPresenter(contentsGravity: .resize)
    /// The layer the host view displays. Boosted IOSurface contents live on
    /// this same layer, preserving the renderer's one atomic display sublayer.
    public var containerLayer: CALayer { brightnessPresenter.layer }
    private let compositor = CompoundBandSurfaceCompositor()
    private var bandBuffers: [UInt32: CVPixelBuffer] = [:]
    private var previousBandBuffers: [UInt32: CVPixelBuffer] = [:]
    private var displayedBuffer: CVPixelBuffer?
    private var previousDisplayedBuffer: CVPixelBuffer?
    private var screenWidth: CGFloat = 0
    private var screenHeight: CGFloat = 0
    private var viewBounds: CGRect = .zero
    /// A media renegotiation can replace every SSRC. Retain the previous
    /// generation on screen while the server negotiates, then remove its
    /// layers in the same transaction that installs the first new frame.
    private var replaceLayersOnNextFrame = false
    /// Display pixel density. Hand-made CALayers default to 1.0, which renders
    /// at half resolution on a Retina display (blurry, "compressed"); this must
    /// track the screen's scale.
    private var pixelScale: CGFloat = 2
    /// How many pictures have been handed to the screen. A host can watch it
    /// to tell a moving picture from a still one.
    public private(set) var frameCommitCount: UInt64 = 0
    private(set) var streamGenerationCount: UInt64 = 0
    private(set) var lastCommitBandCount = 0
    private(set) var partialCommitCount: UInt64 = 0
    private var expectedBandCount = Int(AppleMediaVideoMode.negotiatedTilesPerFrame)
    private var brightnessGain = 1.0

    /// Called after a complete stitched surface has been committed. Consumers
    /// such as one-shot Vision analysis can inspect the exact full image
    /// without adding a second compositor or touching individual HEVC bands.
    var onFrameCommitted: ((CVPixelBuffer, UInt64) -> Void)?

    /// The picture now shown, itself and not a copy: the decoder's own
    /// picture, or the one the bands were stitched into. For a host that
    /// shows the picture somewhere else as well, such as a sample-buffer
    /// layer of its own. Nil until a stream has shown a picture.
    public var presentedPicture: CVPixelBuffer? { displayedBuffer }

    /// Called on the main actor with each picture as it is shown.
    ///
    /// The picture is the one given to the layer, not a copy, and it is not
    /// brightened. A decoder or stitching surface that is held is not
    /// written again until it is let go; the next pictures are made in
    /// others.
    public var onPicturePresented: ((CVPixelBuffer) -> Void)?

    var renderedBandCount: Int { bandBuffers.count }

    var renderedBandDimensions: [(width: Int, height: Int)] {
        bandBuffers.values.map {
            (CVPixelBufferGetWidth($0), CVPixelBufferGetHeight($0))
        }
    }

    public init() {
        containerLayer.masksToBounds = true
        containerLayer.contentsScale = pixelScale
        displayLayer.videoGravity = .resize
        displayLayer.masksToBounds = true
        displayLayer.contentsScale = pixelScale
        // A picture given a time is shown at that time on the host's uptime
        // clock, the one the playout times are worked out on. Only pictures
        // that are paced are given one; see `BandFrameCoalescer`.
        var timebase: CMTimebase?
        if BandFrameCoalescer.pacesPictures, CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &timebase) == noErr, let timebase {
            CMTimebaseSetTime(timebase, time: Self.uptime())
            CMTimebaseSetRate(timebase, rate: 1)
            displayLayer.controlTimebase = timebase
        }
        containerLayer.addSublayer(displayLayer)
    }

    private static func uptime() -> CMTime {
        CMTime(
            value: CMTimeValue(DispatchTime.now().uptimeNanoseconds),
            timescale: 1_000_000_000)
    }

    /// Pictures due this soon are shown at once: handing one to the layer
    /// and the layer putting it up take about that long anyway.
    private static let presentationLeadNanos: UInt64 = 1_000_000
    private static let longestWaitNanos: UInt64 = 150_000_000

    /// Sets the layer's clock to the host's again, before a stream starts.
    private func resynchroniseClock() {
        guard let timebase = displayLayer.controlTimebase else { return }
        CMTimebaseSetTime(timebase, time: Self.uptime())
        CMTimebaseSetRate(timebase, rate: 1)
    }

    /// Apply the host's global HDR brightness gain. The presenter internally
    /// forces this to neutral on pre-26 systems and retains the native
    /// AVSampleBufferDisplayLayer path when no boost is active.
    public func setBrightnessGain(_ gain: Double) {
        guard brightnessGain != gain else { return }
        brightnessGain = gain
        brightnessPresenter.setGain(presentingHDR ? 1 : gain)
        reconcilePresentationPath()
    }

    /// Set the backing scale to the host display's scale so the decoded frames
    /// render at native pixel density.
    public func setPixelScale(_ scale: CGFloat) {
        guard scale > 0, scale != pixelScale else { return }
        pixelScale = scale
        containerLayer.contentsScale = scale
        displayLayer.contentsScale = scale
    }

    public func setScreenSize(width: Int, height: Int) {
        screenWidth = CGFloat(width)
        screenHeight = CGFloat(height)
        layout()
    }

    public func configureExpectedBandCount(_ count: Int) {
        expectedBandCount = max(1, count)
    }

    public func reset() {
        bandBuffers.removeAll()
        previousBandBuffers.removeAll()
        displayedBuffer = nil
        previousDisplayedBuffer = nil
        compositor.reset()
        replaceLayersOnNextFrame = false
        hasPendingSuspendedBands = false
        if isPresentationSuspended || VNCPresentationPolicy.isPresentationProhibited() {
            // Connection setup/teardown can run while the device is locked
            // (background launch, reconnect). The flush and brightness or
            // presentation-path mutations are layer commits the secure gate
            // must cover too, so they wait for resume.
            pendingDisplayFlush = true
            pendingPresenterReset = true
            return
        }
        pendingDisplayFlush = false
        pendingPresenterReset = false
        displayLayer.sampleBufferRenderer.flush(
            removingDisplayedImage: true,
            completionHandler: nil)
        resynchroniseClock()
        brightnessPresenter.reset()
        brightnessPresenter.setGain(brightnessGain)
        reconcilePresentationPath()
    }

    public func beginStreamGeneration(
        expectedBandCount: Int = Int(AppleMediaVideoMode.negotiatedTilesPerFrame)
    ) {
        streamGenerationCount &+= 1
        self.expectedBandCount = expectedBandCount
        replaceLayersOnNextFrame = true
    }

    /// Push a synchronized screen-band set as one stitched display surface.
    /// `BandFrameCoalescer` freezes the inputs; the compositor then copies the
    /// retained static bands and dirty bands into a single atomic frame.
    /// - Parameter presentAt: When to show the picture, in host uptime
    ///   nanoseconds; nil, or a time already near, for at once.
    public func setBands(_ buffers: [UInt32: CVPixelBuffer], presentAt: UInt64? = nil) {
        guard !buffers.isEmpty else { return }
        if isPresentationSuspended || VNCPresentationPolicy.isPresentationProhibited() {
            recordBandsWhileSuspended(buffers)
            return
        }
        frameCommitCount &+= 1
        lastCommitBandCount = buffers.count
        if buffers.count != expectedBandCount {
            partialCommitCount &+= 1
        }
        performPendingDisplayFlushIfNeeded()
        if replaceLayersOnNextFrame {
            displayLayer.sampleBufferRenderer.flush(
                removingDisplayedImage: true,
                completionHandler: nil)
            bandBuffers.removeAll()
            previousBandBuffers.removeAll()
            displayedBuffer = nil
            previousDisplayedBuffer = nil
            compositor.reset()
            replaceLayersOnNextFrame = false
        }
        for (ssrc, pixelBuffer) in buffers {
            previousBandBuffers[ssrc] = bandBuffers[ssrc]
            bandBuffers[ssrc] = pixelBuffer
        }
        hasPendingSuspendedBands = false
        presentComposedFrame(presentAt: presentAt)
    }

    /// Stop committing frames to the display while the host is in a state
    /// where presentation could land inside the secure-mode lock snapshot.
    /// Decoded bands keep accumulating so the codec and generation state stay
    /// warm; clearing suspension composes one reconciling frame so the screen
    /// is fresh at unlock instead of stale until the next delta.
    public private(set) var isPresentationSuspended = false
    private var pendingDisplayFlush = false
    private var pendingPresenterReset = false
    private var hasPendingSuspendedBands = false

    public func setPresentationSuspended(_ suspended: Bool) {
        guard isPresentationSuspended != suspended else { return }
        isPresentationSuspended = suspended
        if suspended {
            // Discard queued-but-unpresented samples. Best-effort narrowing:
            // samples carry display-immediately timing so at most ~one frame
            // is in flight, mirroring the terminal path's accepted post-drain
            // residual window. The displayed image stays: removing it would
            // itself be a visible commit.
            displayLayer.sampleBufferRenderer.flush(
                removingDisplayedImage: false,
                completionHandler: nil)
            drawUndrawnHDRPicture()
        } else {
            presentPendingBandsAfterResume()
        }
    }

    /// Present bands retained while presentation was blocked by the host's
    /// global gate alone. Renderers on panes created while the gate was
    /// already armed never see a true-to-false transition of the instance
    /// flag, so `setPresentationSuspended(false)` is a guarded no-op there.
    public func presentPendingBandsIfAny() {
        guard !isPresentationSuspended else { return }
        presentPendingBandsAfterResume()
    }

    private func recordBandsWhileSuspended(_ buffers: [UInt32: CVPixelBuffer]) {
        if replaceLayersOnNextFrame {
            // Pure-state part of the renegotiation reset; the display-layer
            // flush is itself a layer commit, so it waits for resume.
            bandBuffers.removeAll()
            previousBandBuffers.removeAll()
            compositor.reset()
            replaceLayersOnNextFrame = false
            pendingDisplayFlush = true
        }
        for (ssrc, pixelBuffer) in buffers {
            previousBandBuffers[ssrc] = bandBuffers[ssrc]
            bandBuffers[ssrc] = pixelBuffer
        }
        hasPendingSuspendedBands = true
    }

    private func presentPendingBandsAfterResume() {
        // The instance flag can clear while the host-level gate is still
        // armed (a tab switch driven by remote traffic on a locked device).
        // Leave the pending state set; the next setBands that passes the
        // gate composes from the full retained band set.
        guard !VNCPresentationPolicy.isPresentationProhibited() else { return }
        performPendingDisplayFlushIfNeeded()
        guard hasPendingSuspendedBands, !bandBuffers.isEmpty else {
            drawUndrawnHDRPicture()
            return
        }
        hasPendingSuspendedBands = false
        frameCommitCount &+= 1
        lastCommitBandCount = bandBuffers.count
        presentComposedFrame()
    }

    /// Display-layer half of a renegotiation or full reset that arrived while
    /// suspended, deferred because the flush is itself a layer commit.
    private func performPendingDisplayFlushIfNeeded() {
        guard pendingDisplayFlush else { return }
        displayLayer.sampleBufferRenderer.flush(
            removingDisplayedImage: true,
            completionHandler: nil)
        displayedBuffer = nil
        previousDisplayedBuffer = nil
        pendingDisplayFlush = false
        if pendingPresenterReset {
            brightnessPresenter.reset()
            brightnessPresenter.setGain(brightnessGain)
            reconcilePresentationPath()
            pendingPresenterReset = false
        }
    }

    /// How many of the frames committed were a decoded picture shown as it
    /// was, with no stitched copy made of it.
    private(set) var directCommitCount: UInt64 = 0
    /// How many of the frames committed were given a time to be shown at,
    /// rather than shown at once.
    private(set) var pacedCommitCount: UInt64 = 0

    /// Whether a whole picture is shown as the decoder made it. It is until
    /// the layer has refused such pictures: from then on they are drawn
    /// again as BGRA first, which is what every layer was given before.
    ///
    /// The layer showed the decoder's pictures on every display and in every
    /// simulator they were tried on. This is for the ones they were not.
    private(set) var showsDecodedPicturesAsTheyAre = true
    private var lastCommitWasDecodedPicture = false
    private var decodedPictureFailureCount = 0
    private var firstDecodedPictureFailureNanos: UInt64 = 0
    /// A layer fails once when the app comes back from being put away, and
    /// is emptied and goes on. One that cannot show what it is given fails
    /// with every picture.
    private static let decodedPictureFailuresBeforeDrawingAgain = 3
    private static let decodedPictureFailureWindowNanos: UInt64 = 10_000_000_000
    private let log = VNCLogger(category: "VideoBandLayerRenderer")

    /// What the tests put in the place of the layer's own word and of the
    /// clock: they have no way to make a layer fail.
    var layerHasFailed: (() -> Bool)?
    var uptimeNanoseconds: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }

    private func noteLayerFailure() {
        guard showsDecodedPicturesAsTheyAre, lastCommitWasDecodedPicture else { return }
        let now = uptimeNanoseconds()
        if decodedPictureFailureCount == 0
            || now &- firstDecodedPictureFailureNanos > Self.decodedPictureFailureWindowNanos {
            decodedPictureFailureCount = 0
            firstDecodedPictureFailureNanos = now
        }
        decodedPictureFailureCount += 1
        guard decodedPictureFailureCount >= Self.decodedPictureFailuresBeforeDrawingAgain else {
            return
        }
        showsDecodedPicturesAsTheyAre = false
        log.warning(
            "The layer failed \(decodedPictureFailureCount) times with a decoded picture on it; "
                + "pictures are drawn again as BGRA from here on")
    }

    /// The one band, when it is the whole picture as the decoder made it.
    ///
    /// It has to be the picture's own size: a band with padding below the
    /// desktop is clipped by the stitching, and what is handed on afterwards
    /// has to be the desktop and no more.
    private func decodedWholePicture(width: Int, height: Int) -> CVPixelBuffer? {
        guard showsDecodedPicturesAsTheyAre,
              bandBuffers.count == 1,
              let only = bandBuffers.first?.value,
              CVPixelBufferGetWidth(only) == width,
              CVPixelBufferGetHeight(only) == height,
              HEVCDecoder.canPresentDirectly(only) else { return nil }
        return only
    }

    private func presentComposedFrame(presentAt: UInt64? = nil) {
        let width = Int(screenWidth)
        let height = Int(screenHeight)
        guard width > 0, height > 0 else { return }
        let videoRenderer = displayLayer.sampleBufferRenderer
        let layerFailed = layerHasFailed?() ?? (videoRenderer.status == .failed)
        if layerFailed {
            noteLayerFailure()
        }
        let frame: CVPixelBuffer
        if let decoded = decodedWholePicture(width: width, height: height) {
            frame = decoded
            directCommitCount &+= 1
            lastCommitWasDecodedPicture = true
        } else if let composed = compositor.compose(
            bands: bandBuffers,
            width: width,
            height: height) {
            frame = composed
            lastCommitWasDecodedPicture = false
        } else {
            return
        }

        // The display renderer can retain an enqueued sample beyond this call.
        // Keep two explicit generations as well so neither Core Animation nor
        // Core Image can observe a pool surface after it has been recycled.
        // A decoded picture is kept the same way, and the decoder makes its
        // next ones in other surfaces for as long as this one is held.
        previousDisplayedBuffer = displayedBuffer
        displayedBuffer = frame

        if layerFailed {
            videoRenderer.flush()
        }
        let now = DispatchTime.now().uptimeNanoseconds
        // A time further off than any playout delay is a clock gone wrong,
        // and is not waited for either.
        let timed = presentAt.flatMap {
            displayLayer.controlTimebase != nil
                && $0 > now &+ Self.presentationLeadNanos && $0 < now &+ Self.longestWaitNanos ? $0 : nil
        }
        if timed != nil {
            pacedCommitCount &+= 1
        }
        let wasHDR = presentingHDR
        presentingHDR = presentHDR(frame, at: timed)
        if presentingHDR && !wasHDR { videoRenderer.flush() }
        brightnessPresenter.setSource(frame, gain: presentingHDR ? 1 : brightnessGain)
        reconcilePresentationPath()
        if !presentingHDR, let sampleBuffer = Self.makeDisplaySample(from: frame, presentAt: timed) {
            videoRenderer.enqueue(sampleBuffer)
        }
        onFrameCommitted?(frame, streamGenerationCount)
        onPicturePresented?(frame)
    }

    /// Wrap an already-decoded image buffer without copying its pixels. The
    /// display-immediately attachment lets the coalescer control cadence while
    /// AVFoundation performs the correct YUV conversion and surface lifetime
    /// management.
    private static func makeDisplaySample(
        from pixelBuffer: CVPixelBuffer,
        presentAt: UInt64? = nil
    ) -> CMSampleBuffer? {
        var formatDescription: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription) == noErr,
              let formatDescription else {
            return nil
        }
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: presentAt.map {
                CMTime(value: CMTimeValue($0), timescale: 1_000_000_000)
            } ?? .invalid,
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer) == noErr,
              let sampleBuffer else {
            return nil
        }
        if presentAt == nil,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(
                CFArrayGetValueAtIndex(attachments, 0),
                to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(
                    kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sampleBuffer
    }

    /// Preserve the full range of the Mac's desktop, independent of the
    /// current brightness of the viewer's screen.
    public func hdrScreenshotImage() -> CIImage? {
        guard receivingHDR, let displayedBuffer else { return nil }
        return HDRVideoPresenter.desktopImage(displayedBuffer, headroom: nil, device: nil)
    }

    /// A library preview uses the same white level as the live desktop.
    /// Keep HDR highlights even if the screen has lost headroom at disconnect.
    public func hdrPreviewImage() -> CIImage? {
        guard receivingHDR, let displayedBuffer else { return nil }
        let headroom = displayHeadroom.flatMap { $0 > 1 ? $0 : nil }
        return HDRVideoPresenter.desktopImage(
            displayedBuffer, headroom: headroom, device: hdrPresenter?.layer.device)
    }

    /// The frame currently on screen as an image, for screenshots and
    /// previews. Nil until the first frame of a stream has been presented.
    public func snapshotImage() -> CGImage? {
        guard let displayedBuffer else { return nil }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(displayedBuffer, options: nil, imageOut: &image)
        return image
    }

    /// The host view's bounds. Drives aspect-fit layout.
    public func setViewBounds(_ bounds: CGRect) {
        viewBounds = bounds
        layout()
    }

    /// Position the one stitched desktop surface. Coded band padding has
    /// already been clipped by `CompoundBandSurfaceCompositor`.
    public func layout() {
        guard screenWidth > 0, screenHeight > 0, viewBounds.width > 0, viewBounds.height > 0 else { return }

        // Aspect-fit the native screen into the view.
        let scale = min(viewBounds.width / screenWidth, viewBounds.height / screenHeight)
        let fitWidth = screenWidth * scale
        let fitHeight = screenHeight * scale
        let originX = viewBounds.minX + (viewBounds.width - fitWidth) / 2
        let originY = viewBounds.minY + (viewBounds.height - fitHeight) / 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.frame = CGRect(x: originX, y: originY, width: fitWidth, height: fitHeight)
        displayLayer.frame = containerLayer.bounds
        hdrPresenter?.layer.frame = containerLayer.bounds
        CATransaction.commit()
    }

    private func reconcilePresentationPath() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        #if !os(visionOS)
        if #available(iOS 26.0, macCatalyst 26.0, macOS 26.0, *) {
            let hdr = displayedBuffer.map {
                CVPixelBufferGetPixelFormatType($0) == kCVPixelFormatType_64RGBAHalf
                    || HEVCDecoder.isHDRPicture($0)
            } ?? false
            let range: CALayer.DynamicRange = hdr ? .high : .standard
            if displayLayer.preferredDynamicRange != range {
                displayLayer.preferredDynamicRange = range
            }
        }
        #endif
        if displayedBuffer == nil {
            hdrPresenter?.layer.removeFromSuperlayer()
            hdrPresenter = nil
            presentingHDR = false
        }
        hdrPresenter?.layer.isHidden = !presentingHDR
        displayLayer.isHidden = presentingHDR || brightnessPresenter.isPresentingBoostedContent
        CATransaction.commit()
    }
}

/// Public replacement for the private stitched-output stage used by Apple's
/// compound HEVC pipeline. Input buffers are ordered by their monotonically
/// assigned SSRCs, placed top-to-bottom, and cropped to the negotiated desktop
/// height. Core Image performs both YCbCr/RGB conversion (when needed) and the
/// GPU copy into one IOSurface. SDR uses BGRA and HDR uses linear half-float P3.
private final class CompoundBandSurfaceCompositor {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let hdrSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    private let surfaces = VideoSurfacePool()

    func reset() { surfaces.reset() }

    func compose(
        bands: [UInt32: CVPixelBuffer],
        width: Int,
        height: Int
    ) -> CVPixelBuffer? {
        let hdr = bands.values.contains(where: HEVCDecoder.isHDRPicture)
        let format = hdr ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA
        guard !bands.isEmpty,
              let destination = surfaces.makeDestination(width: width, height: height, format: format)
        else { return nil }

        let outputBounds = CGRect(x: 0, y: 0, width: width, height: height)
        var frame = CIImage(color: .black).cropped(to: outputBounds)
        var top = 0

        for (_, pixelBuffer) in bands.sorted(by: { $0.key < $1.key }) {
            guard top < height else { break }
            let sourceWidth = CVPixelBufferGetWidth(pixelBuffer)
            let sourceHeight = CVPixelBufferGetHeight(pixelBuffer)
            let validHeight = min(sourceHeight, height - top)
            guard sourceWidth > 0, validHeight > 0 else { continue }

            // CIImage uses a bottom-left origin. The server's coded padding is
            // at the bottom of the last band, so retain the top valid rows.
            let source = CIImage(cvPixelBuffer: pixelBuffer)
            let crop = CGRect(
                x: source.extent.minX,
                y: source.extent.maxY - CGFloat(validHeight),
                width: min(CGFloat(width), source.extent.width),
                height: CGFloat(validHeight))
            let destinationBottom = height - top - validHeight
            let placed = source
                .cropped(to: crop)
                .transformed(by: CGAffineTransform(
                    translationX: -crop.minX,
                    y: CGFloat(destinationBottom) - crop.minY))
            frame = placed.composited(over: frame)
            top += sourceHeight
        }

        context.render(
            frame,
            to: destination,
            bounds: outputBounds,
            colorSpace: hdr ? hdrSpace : DrawnPictureColour.space)
        if hdr {
            CVBufferSetAttachment(destination, kCVImageBufferColorPrimariesKey,
                                  kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
            CVBufferSetAttachment(destination, kCVImageBufferTransferFunctionKey,
                                  kCVImageBufferTransferFunction_Linear, .shouldPropagate)
        } else {
            DrawnPictureColour.mark(destination)
        }
        return destination
    }
}

/// Convert the selected HDR frames for a standard-range sample-buffer layer.
/// Rendering stays off the main actor and never modifies the decoder's frame.
public actor SDRVideoRenderer {
    private let surfaces = VideoSurfacePool()
    // A standard P3 render target lets Core Image compress direct PQ input
    // again. Extended P3 keeps the mapped white at 1 until the final 8-bit
    // write. In the 0...1 interval both spaces use the same transfer curve.
    private let outputSpace = CGColorSpace(name: CGColorSpace.extendedDisplayP3)!
    private lazy var context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
        .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false
    ])

    public init() {}

    public nonisolated static func needsMapping(_ frame: CVPixelBuffer) -> Bool {
        // A direct frame is PQ. The compositor already decoded stitched
        // frames to half-float linear P3, still relative to 203 nits.
        HEVCDecoder.isHDRPicture(frame)
            || CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_64RGBAHalf
    }

    @MainActor private static let device = MTLCreateSystemDefaultDevice()

    @MainActor public func map(_ frame: CVPixelBuffer, maximumDimension: Int) async -> CVPixelBuffer? {
        guard Self.needsMapping(frame) else { return frame }
        let image = HDRVideoPresenter.desktopImage(frame, headroom: 1, device: Self.device)
        return await render(image, maximumDimension: maximumDimension)?.buffer
    }

    private func render(_ image: CIImage, maximumDimension: Int) -> SendablePixelBuffer? {
        let size = image.extent.size
        guard !Task.isCancelled, maximumDimension > 0, size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, CGFloat(maximumDimension) / max(size.width, size.height))
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        guard let output = surfaces.makeDestination(
            width: width, height: height, format: kCVPixelFormatType_32BGRA) else { return nil }
        let scaled = scale == 1 ? image : image.transformed(by: CGAffineTransform(
            scaleX: CGFloat(width) / size.width, y: CGFloat(height) / size.height),
            highQualityDownsample: true)
        context.render(scaled, to: output, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                       colorSpace: outputSpace)
        DrawnPictureColour.mark(output)
        return SendablePixelBuffer(output)
    }
}

/// Separate pools keep the stitched display and Picture in Picture from
/// recycling each other's surfaces or reallocating on each change of format.
private final class VideoSurfacePool {
    private var poolFormat: OSType = 0
    private var pool: CVPixelBufferPool?
    private var poolWidth = 0
    private var poolHeight = 0

    func reset() {
        pool = nil
        poolWidth = 0
        poolHeight = 0
    }

    func makeDestination(width: Int, height: Int, format: OSType) -> CVPixelBuffer? {
        if pool == nil || poolWidth != width || poolHeight != height || poolFormat != format {
            let poolAttributes: [String: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey as String: 4,
            ]
            let pixelAttributes: [String: Any] = [
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferPixelFormatTypeKey as String: format,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
            var newPool: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(
                kCFAllocatorDefault,
                poolAttributes as CFDictionary,
                pixelAttributes as CFDictionary,
                &newPool) == kCVReturnSuccess,
                  let newPool else { return nil }
            pool = newPool
            poolWidth = width
            poolHeight = height
            poolFormat = format
        }

        guard let pool else { return nil }
        var destination: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(
            kCFAllocatorDefault,
            pool,
            &destination) == kCVReturnSuccess else { return nil }
        return destination
    }
}

#if canImport(UIKit)
import UIKit

/// Hosts a ``VideoBandLayerRenderer`` and keeps its container layer sized.
private final class BandHostView: UIView {
    let renderer: VideoBandLayerRenderer

    init(renderer: VideoBandLayerRenderer) {
        self.renderer = renderer
        super.init(frame: .zero)
        backgroundColor = .black
        layer.addSublayer(renderer.containerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        #if os(iOS)
        renderer.presentationScreen = window?.windowScene?.screen
        #endif
        #if os(visionOS)
        let scale = traitCollection.displayScale
        #else
        let scale = window?.screen.scale ?? traitCollection.displayScale
        #endif
        if scale > 0 { renderer.setPixelScale(scale) }
        renderer.setViewBounds(bounds)
    }
}

/// SwiftUI wrapper that displays a session's decoded screen bands on the GPU.
public struct VideoBandView: UIViewRepresentable {
    private let renderer: VideoBandLayerRenderer
    private let brightnessGain: Double

    public init(renderer: VideoBandLayerRenderer, brightnessGain: Double = 1.0) {
        self.renderer = renderer
        self.brightnessGain = brightnessGain
    }

    public func makeUIView(context: Context) -> UIView {
        renderer.setBrightnessGain(brightnessGain)
        return BandHostView(renderer: renderer)
    }

    public func updateUIView(_ uiView: UIView, context: Context) {
        renderer.setBrightnessGain(brightnessGain)
    }
}
#endif
