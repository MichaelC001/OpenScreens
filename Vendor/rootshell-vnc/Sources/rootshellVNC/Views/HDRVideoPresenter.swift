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
    private let inFlight = DispatchSemaphore(value: 3)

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
        #if os(iOS)
        // The linear drawable already contains display-relative EDR values.
        layer.toneMapMode = .never
        #else
        if CAEDRMetadata.isAvailable {
            // Screen Sharing sends no mastering metadata. Use the Mac's
            // 100-nit desktop white with a nominal 1000-nit highlight peak.
            layer.edrMetadata = .hdr10(minLuminance: 0.0005, maxLuminance: 1000,
                                       opticalOutputScale: Self.desktopWhiteNits)
        }
        #endif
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
        // Drop a late frame instead of stalling touch delivery behind the GPU.
        guard inFlight.wait(timeout: .now()) == .success else { return true }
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
        command.addCompletedHandler { [inFlight] _ in inFlight.signal() }
        command.commit()
        return true
    }
}
