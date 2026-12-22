import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Observation
import OpenScreensCore
import UniformTypeIdentifiers

enum HDRDesktopImage {
    private static let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    static let context = CIContext(options: [
        .workingColorSpace: linearP3, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false
    ])

    static func render(_ image: CIImage) -> CGImage? {
        let bounds = CGRect(x: image.extent.minX, y: image.extent.minY,
                            width: max(1, image.extent.width.rounded()),
                            height: max(1, image.extent.height.rounded()))
        guard let linear = context.createCGImage(image, from: bounds, format: .RGBAh, colorSpace: linearP3)
        else { return nil }
        let headroom: Float
        if #available(macOS 26, *) {
            headroom = linear.calculatedContentHeadroom
        } else {
            headroom = peakComponent(of: CIImage(cgImage: linear))
        }
        return CGImageCreateCopyWithContentHeadroom(max(1, headroom), linear)
    }

    // macOS 15 lacks calculatedContentHeadroom. Measure the brightest
    // component in linear P3 without reading the full image back to the CPU.
    static func peakComponent(of image: CIImage) -> Float {
        let peak = image.applyingFilter("CIAreaMaximum", parameters: [
            kCIInputExtentKey: CIVector(cgRect: image.extent)
        ])
        var pixel = SIMD4<Float>()
        context.render(peak, toBitmap: &pixel, rowBytes: MemoryLayout<SIMD4<Float>>.stride,
                       bounds: peak.extent, format: .RGBAf, colorSpace: linearP3)
        return max(pixel.x, pixel.y, pixel.z)
    }
}

/// Last-seen pictures of saved computers, shown on their library cards.
///
/// Previews are small JPEGs or 10-bit HDR HEICs in the app's own storage. They exist purely
/// for recognition, are never synced, and can be turned off entirely.
@Observable
public final class PreviewStore {
    /// The store the app keeps on disk. ``AppModel/previews`` is the one to
    /// use: a model that keeps nothing on disk has a store of its own.
    public static let shared = PreviewStore()

    /// Bumped whenever a preview changes so views showing one reload it.
    public private(set) var revision = 0

    @ObservationIgnored private let directory: URL?
    /// What has been looked for so far, nil where there was nothing: the
    /// library asks for the picture of every card each time it is drawn.
    @ObservationIgnored private var cache: [UUID: CGImage?] = [:]

    /// Longest edge of a stored preview, in pixels.
    public static let maximumDimension = 960

    /// - Parameter directory: Where the previews are kept. With none they
    ///   are kept in memory and gone with the store, which is what a model
    ///   that touches no disk wants: a test, or a preview in Xcode.
    public init(directory: URL? = StorageLocation.previewsDirectory) {
        self.directory = directory
    }

    private func url(for id: UUID, hdr: Bool) -> URL? {
        directory?.appending(path: id.uuidString).appendingPathExtension(hdr ? "heic" : "jpg")
    }

    public func image(for id: UUID) -> CGImage? {
        _ = revision
        if let known = cache[id] { return known }
        let image = storedImage(for: id)
        cache[id] = .some(image)
        return image
    }

    private func storedImage(for id: UUID) -> CGImage? {
        if let url = url(for: id, hdr: true), FileManager.default.fileExists(atPath: url.path),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let decoded = CGImageSourceCreateImageAtIndex(source, 0, [
               kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR,
               kCGImageSourceShouldAllowFloat: true
           ] as CFDictionary),
           let image = HDRDesktopImage.render(CIImage(cgImage: decoded)) {
            return image
        }
        guard let url = url(for: id, hdr: false),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    public func save(_ image: CGImage, for id: UUID) {
        guard let scaled = Self.downscaled(image, maximumDimension: Self.maximumDimension) else { return }
        store(scaled, for: id, hdr: false)
    }

    /// Scale in linear light and tag the actual peak of the thumbnail. A
    /// desktop with a white document may use very little HDR headroom.
    func saveHDR(_ image: CIImage, for id: UUID) {
        let longest = max(image.extent.width, image.extent.height)
        guard longest.isFinite, longest > 0 else { return }
        let ratio = min(1, CGFloat(Self.maximumDimension) / longest)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio), highQualityDownsample: true)
        guard let preview = HDRDesktopImage.render(scaled) else { return }
        store(preview, for: id, hdr: true)
    }

    private func store(_ image: CGImage, for id: UUID, hdr: Bool) {
        if let destinationURL = url(for: id, hdr: hdr) {
            if hdr {
                guard let pq = CGColorSpace(name: CGColorSpace.displayP3_PQ),
                      let data = try? HDRDesktopImage.context.heif10Representation(
                          of: CIImage(cgImage: image), colorSpace: pq, options: [:]),
                      (try? data.write(to: destinationURL, options: .atomic)) != nil else { return }
            } else {
                guard Self.writeJPEG(image, to: destinationURL) else { return }
            }
            // Previews show remote screen contents; keep them out of backups.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableURL = destinationURL
            try? mutableURL.setResourceValues(values)
            if let previous = url(for: id, hdr: !hdr) {
                try? FileManager.default.removeItem(at: previous)
            }
        }
        cache[id] = image
        revision += 1
    }

    private static func writeJPEG(_ image: CGImage, to destinationURL: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: 0.8,
        ] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    public func remove(for id: UUID) {
        for hdr in [true, false] {
            if let url = url(for: id, hdr: hdr) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        cache[id] = .some(nil)
        revision += 1
    }

    public func removeAll() {
        if let directory, let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil) {
            for url in urls {
                try? FileManager.default.removeItem(at: url)
            }
        }
        cache.removeAll()
        revision += 1
    }

    static func downscaled(_ image: CGImage, maximumDimension: Int) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > 0 else { return nil }
        let ratio = min(1, Double(maximumDimension) / Double(longest))
        let width = max(1, Int((Double(image.width) * ratio).rounded()))
        let height = max(1, Int((Double(image.height) * ratio).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// Encodes screenshots for saving and sharing.
public enum ScreenshotEncoder {
    struct File {
        let data: Data
        let type: UTType
        let name: String
    }

    static func file(_ image: CGImage, for computerName: String, scale: CGFloat = 2) -> File? {
        if image.colorSpace?.name == CGColorSpace.extendedLinearDisplayP3,
           let p3 = CGColorSpace(name: CGColorSpace.displayP3) {
            // Give SDR readers an explicit base with 1.0 at desktop white.
            // The gain map restores the original highlight levels in HDR.
            let hdr = CIImage(cgImage: image)
            let dpi = 72.0 * Double(max(1, scale))
            let base = hdr.applyingFilter("CIColorClamp").settingProperties([
                kCGImagePropertyDPIWidth as String: dpi, kCGImagePropertyDPIHeight as String: dpi
            ])
            let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
            if let data = HDRDesktopImage.context.heifRepresentation(
                of: base, format: .RGBA8, colorSpace: p3,
                options: [.hdrImage: hdr, .hdrGainMapAsRGB: true, quality: 0.98]) {
                return File(data: data, type: .heic, name: fileName(for: computerName, type: .heic))
            }
        }
        guard let data = pngData(image, scale: scale) else { return nil }
        return File(data: data, type: .png, name: fileName(for: computerName))
    }

    /// PNG data for an image, tagged with the pixel density it was captured at
    /// so it opens at the right physical size.
    public static func pngData(_ image: CGImage, scale: CGFloat = 2) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        let dpi = 72.0 * Double(max(1, scale))
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    public static func fileName(for computerName: String, date: Date = .now, type: UTType = .png) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = String(
            localized: "yyyy-MM-dd 'at' HH.mm.ss",
            comment: "The date in the name of a screenshot file, as a date format: only the word in quotes is to be translated, or left out.")
        let safeName = computerName
            .components(separatedBy: CharacterSet(charactersIn: "/:\\"))
            .joined(separator: "-")
        return "\(safeName) \(formatter.string(from: date)).\(type.preferredFilenameExtension ?? "png")"
    }
}
