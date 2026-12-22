import CoreImage
import CoreVideo
import Metal
import QuartzCore

/// Present the Mac's PQ video through an extended-range Metal layer.
/// Linear P3 keeps 1.0 at desktop white and allows values above it.
@MainActor
final class HDRVideoPresenter {
    let layer = CAMetalLayer()
    private let queue: MTLCommandQueue
    private let context: CIContext
    private let space: CGColorSpace
    // Core Image decodes PQ into linear P3 relative to 203 nits. The Mac
    // encodes desktop white at 100 nits, which must reach EDR 1.0.
    private static let desktopWhiteNits: Float = 100
    private static let whiteGain = Float(203) / desktopWhiteNits
    private static let peak = Float(1000) / desktopWhiteNits
    // Map only the interval above desktop white into the available headroom.
    // The curve starts with unit slope and reaches the display peak at 1000
    // nits. Scale RGB together to keep the hue of saturated highlights.
    private static let desktopKernel = try? CIKernel.kernels(withMetalString: """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        [[ stitchable ]] float4 desktopEDR(coreimage::sample_t pixel, float gain,
                                           float sourceRange, float targetRange) {
            float3 rgb = pixel.rgb * gain;
            float peak = max(1.0f, max(rgb.r, max(rgb.g, rgb.b)));
            float excess = min(peak - 1.0f, sourceRange);
            float divisor = targetRange + excess * (1.0f - targetRange / sourceRange);
            float mapped = excess * targetRange / max(divisor, 0.00001f);
            return float4(rgb * ((1.0f + mapped) / peak), pixel.a);
        }
        """).first as? CIColorKernel
    /// How many pictures are drawn at once. For the tests to take from.
    let inFlight = DispatchSemaphore(value: 3)
    /// The newest picture, where it came while as many were being drawn.
    private var waiting: (picture: CVPixelBuffer, headroom: Float?)?
    /// Told of each picture that is drawn. For the tests: what is in a
    /// drawable cannot be read back from the layer.
    var onDraw: ((CVPixelBuffer) -> Void)?

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        else { return nil }
        self.queue = queue
        self.space = space
        context = CIContext(mtlCommandQueue: queue, options: [
            .workingColorSpace: space, .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false
        ])
        layer.device = device
        layer.pixelFormat = .rgba16Float
        layer.framebufferOnly = false
        layer.colorspace = space
        layer.contentsGravity = .resize
        layer.actions = ["bounds": NSNull(), "position": NSNull(), "drawableSize": NSNull()]
        #if !os(visionOS)
        layer.wantsExtendedDynamicRangeContent = true
        // The drawable already holds what the display is to show, with 1.0 at
        // desktop white. macOS, told what the picture was mastered for, maps
        // it once more, and white came out at half of the white around it.
        layer.toneMapMode = .never
        #endif
    }

    /// Normalize once at the final linear render, after any band stitching.
    /// Applying this to the encoded PQ samples would distort the tone curve.
    static func desktopImage(_ frame: CVPixelBuffer, headroom: Float?, device: MTLDevice?) -> CIImage {
        let source = CIImage(cvPixelBuffer: frame)
        if let headroom, headroom < Self.peak, device?.supportsDynamicLibraries == true,
           let mapped = Self.desktopKernel?.apply(extent: source.extent, arguments: [
               source, Self.whiteGain, Self.peak - 1, max(0, headroom - 1)
           ]) {
            return mapped
        }
        return source.applyingFilter("CIExposureAdjust", parameters: [
            kCIInputEVKey: log2(Self.whiteGain)
        ])
    }

    func encode(_ frame: CVPixelBuffer, to texture: MTLTexture, on command: MTLCommandBuffer,
                headroom: Float? = nil) {
        let image = Self.desktopImage(frame, headroom: headroom, device: command.device)
        context.render(image, to: texture, commandBuffer: command,
                       bounds: image.extent, colorSpace: space)
    }

    func render(_ frame: CVPixelBuffer, at time: UInt64?, headroom: Float?) -> Bool {
        let size = CGSize(width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame))
        guard size.width > 0, size.height > 0 else { return false }
        if layer.drawableSize != size { layer.drawableSize = size }
        waiting = nil
        // Not waited for here, or touches would be stalled behind the GPU.
        // The picture is drawn once one of the others is done, unless a newer
        // one has taken its place. It may be the last for a long time: a
        // desktop that has gone still sends no other.
        guard inFlight.wait(timeout: .now()) == .success else {
            waiting = (frame, headroom)
            return true
        }
        guard let command = queue.makeCommandBuffer(), let drawable = layer.nextDrawable() else {
            inFlight.signal()
            return false
        }
        encode(frame, to: drawable.texture, on: command, headroom: headroom)
        if let time {
            command.present(drawable, atTime: Double(time) / 1_000_000_000)
        } else {
            command.present(drawable)
        }
        command.addCompletedHandler { [inFlight, weak self] _ in
            inFlight.signal()
            Task { @MainActor in self?.drawWaiting() }
        }
        command.commit()
        onDraw?(frame)
        return true
    }

    private func drawWaiting() {
        guard let waiting, !VNCPresentationPolicy.isPresentationProhibited() else { return }
        _ = render(waiting.picture, at: nil, headroom: waiting.headroom)
    }

    /// Leaves the picture that is waiting undrawn, for when nothing may be
    /// drawn any more.
    /// - Returns: Whether there was one.
    @discardableResult
    func dropWaiting() -> Bool {
        defer { waiting = nil }
        return waiting != nil
    }
}
