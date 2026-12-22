import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import RFBTestServer
import Testing
import UniformTypeIdentifiers
@testable import OpenScreensUI

/// Where the last-seen pictures of screens are kept, and where they are not.
struct PreviewStoreTests {
    @Test func screenshotKeepsHDRHighlightsAndHasAWhiteSDRBase() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        func patch(_ level: CGFloat, x: CGFloat) throws -> CIImage {
            let color = try #require(CIColor(red: level, green: level, blue: level, alpha: 1, colorSpace: space))
            return CIImage(color: color).cropped(to: CGRect(x: x, y: 0, width: 512, height: 256))
        }
        let desktop = try patch(1, x: 0).composited(over: patch(3.1, x: 512))
        #expect(abs(HDRDesktopImage.peakComponent(of: desktop) - 3.1) < 0.01)
        let image = try #require(HDRDesktopImage.render(desktop))
        let file = try #require(ScreenshotEncoder.file(image, for: "Remote/Mac", scale: 3))
        #expect(file.type == .heic)
        #expect(file.name.hasSuffix(".heic"))
        #expect(!file.name.contains("/"))
        let source = try #require(CGImageSourceCreateWithData(file.data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.heic.identifier)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        #expect(properties?[kCGImagePropertyDPIWidth as String] as? Int == 216)
        var readings = [(kCGImageSourceDecodeToSDR, Float(1))]
        #if !targetEnvironment(simulator)
        // A simulator reads any such file as black when it is asked for HDR.
        readings.append((kCGImageSourceDecodeToHDR, Float(3.1)))
        #endif
        for (mode, peak) in readings {
            let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceDecodeRequest: mode, kCGImageSourceShouldAllowFloat: true
            ] as CFDictionary))
            #expect(decoded.width == 1024)
            #expect(decoded.height == 256)
            for (x, expected) in [(256, Float(1)), (768, peak)] {
                var pixel = SIMD4<Float>()
                HDRDesktopImage.context.render(CIImage(cgImage: decoded), toBitmap: &pixel, rowBytes: 16,
                    bounds: CGRect(x: x, y: 128, width: 1, height: 1), format: .RGBAf, colorSpace: space)
                #expect(abs(pixel.x - expected) < expected * 0.03)
            }
        }
        let sdr = try #require(DemoDesktop.testCard())
        let png = try #require(ScreenshotEncoder.file(sdr, for: "PC"))
        #expect(png.type == .png)
        #expect(png.name.hasSuffix(".png"))
        #expect(png.data.starts(with: [137, 80, 78, 71]))
    }

    /// A folder of the test's own, removed by the caller.
    private func scratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensPreviews-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func files(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    @Test func aStoreWithAFolderKeepsItsPreviewsThere() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID()
        let image = try #require(DemoDesktop.testCard())

        PreviewStore(directory: directory).save(image, for: id)

        #expect(try files(in: directory) == ["\(id.uuidString).jpg"])
        // Another store on the same folder finds it, as the next launch does.
        let found = try #require(PreviewStore(directory: directory).image(for: id))
        #expect(found.width == 320)
        #expect(found.height == 200)
    }

    @Test func aStoreWithoutAFolderKeepsThemInMemory() throws {
        let store = PreviewStore(directory: nil)
        let id = UUID()
        let image = try #require(DemoDesktop.testCard())
        let revision = store.revision

        store.save(image, for: id)

        let found = try #require(store.image(for: id))
        #expect(found.width == 320)
        #expect(found.height == 200)
        // Views showing a preview reload when this moves.
        #expect(store.revision == revision + 1)
        #expect(store.image(for: UUID()) == nil)

        store.remove(for: id)
        #expect(store.image(for: id) == nil)
    }

    @Test func hdrWhiteAndHighlightsSurviveScalingAndReopening() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID()
        let store = PreviewStore(directory: directory)
        let space = try #require(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        let context = CIContext(options: [.workingColorSpace: space])
        func patch(_ value: CGFloat, x: CGFloat) throws -> CIImage {
            let color = try #require(CIColor(red: value, green: value, blue: value, alpha: 1, colorSpace: space))
            return CIImage(color: color).cropped(to: CGRect(x: x, y: 0, width: 960, height: 1080))
        }
        let hdr = try patch(1, x: 0).composited(over: patch(3.1, x: 960))
        let sdr = try #require(DemoDesktop.testCard())
        store.save(sdr, for: id)
        store.saveHDR(hdr, for: id)
        let name = "\(id.uuidString).heic"
        #expect(try files(in: directory) == [name])
        let url = directory.appending(path: name)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let encoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, [
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR
        ] as CFDictionary))
        #expect(encoded.bitsPerComponent >= 10)
        for reader in [store, PreviewStore(directory: directory)] {
            let preview = try #require(reader.image(for: id))
            #expect(preview.width == 960)
            #expect(preview.height == 540)
            #expect(preview.contentHeadroom > 3)
            let image = CIImage(cgImage: preview)
            for (x, level) in [(240, Float(1)), (720, Float(3.1))] {
                var pixel = SIMD4<Float>()
                context.render(image, toBitmap: &pixel, rowBytes: 16,
                    bounds: CGRect(x: x, y: 270, width: 1, height: 1), format: .RGBAf, colorSpace: space)
                for channel in 0..<3 {
                    #expect(abs(pixel[channel] - level) < level * 0.03)
                }
            }
        }
        store.save(sdr, for: id)
        #expect(try files(in: directory) == ["\(id.uuidString).jpg"])
        store.saveHDR(hdr, for: id)
        store.remove(for: id)
        #expect(try files(in: directory).isEmpty)
    }

    @Test func removingAPreviewTakesItsFile() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreviewStore(directory: directory)
        let kept = UUID()
        let removed = UUID()
        let image = try #require(DemoDesktop.testCard())
        store.save(image, for: kept)
        store.save(image, for: removed)

        store.remove(for: removed)

        #expect(try files(in: directory) == ["\(kept.uuidString).jpg"])
        #expect(store.image(for: removed) == nil)
        #expect(store.image(for: kept) != nil)
    }

    @Test func clearingRemovesEveryPreview() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreviewStore(directory: directory)
        let ids = [UUID(), UUID()]
        let image = try #require(DemoDesktop.testCard())
        for id in ids { store.save(image, for: id) }

        store.removeAll()

        #expect(try files(in: directory).isEmpty)
        for id in ids { #expect(store.image(for: id) == nil) }

        // A store that has no folder forgets what it holds just the same.
        let inMemory = PreviewStore(directory: nil)
        inMemory.save(image, for: ids[0])
        inMemory.removeAll()
        #expect(inMemory.image(for: ids[0]) == nil)
    }

    /// Every card without a picture had its file looked for each time the
    /// library was drawn.
    @Test func aPictureThatIsNotThereIsLookedForOnce() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreviewStore(directory: directory)
        let id = UUID()
        let image = try #require(DemoDesktop.testCard())
        #expect(store.image(for: id) == nil)

        // Put there behind the store's back, which nothing in the app does.
        PreviewStore(directory: directory).save(image, for: id)
        #expect(store.image(for: id) == nil)

        // What the store does itself it knows about.
        store.save(image, for: id)
        #expect(store.image(for: id) != nil)
        store.remove(for: id)
        #expect(store.image(for: id) == nil)
        PreviewStore(directory: directory).save(image, for: id)
        store.removeAll()
        #expect(try files(in: directory).isEmpty)
        #expect(store.image(for: id) == nil)
    }

    @Test func aLargeScreenIsKeptSmall() throws {
        let store = PreviewStore(directory: nil)
        let id = UUID()
        let image = try #require(DemoDesktop.testCard(width: 3840, height: 2400))

        store.save(image, for: id)

        let found = try #require(store.image(for: id))
        #expect(found.width == PreviewStore.maximumDimension)
        #expect(found.height == 600)
    }
}
