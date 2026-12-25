import CoreGraphics
import CoreVideo

/// The sign that the other computer hears this device's microphone, put on
/// a picture for a Picture in Picture window.
///
/// Such a window shows pictures and nothing else, so whatever is to be seen
/// in it has to be in them. The processor draws it: an app in the background
/// may not use the GPU.
final class MicrophoneMark {
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero

    /// A copy of the picture with the sign in its lower right corner, where
    /// the window has no buttons of its own. Nil for a picture in a coding
    /// other than the one of a session that has a microphone.
    func on(_ picture: CVPixelBuffer) -> CVPixelBuffer? {
        guard CVPixelBufferGetPixelFormatType(picture) == kCVPixelFormatType_32BGRA,
              let copy = copy(of: picture) else { return nil }
        CVPixelBufferLockBaseAddress(copy, [])
        defer { CVPixelBufferUnlockBaseAddress(copy, []) }
        let width = CVPixelBufferGetWidth(copy), height = CVPixelBufferGetHeight(copy)
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(copy), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(copy), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        draw(in: Self.place(width: width, height: height), of: context)
        return copy
    }

    /// Where it goes, from the lower left corner. The window is a small one
    /// whatever the size of the desktop in it, so this goes by the picture.
    static func place(width: Int, height: Int) -> CGRect {
        let side = CGFloat(min(width, height)) / 7
        return CGRect(x: CGFloat(width) - side * 1.25, y: side * 0.25, width: side, height: side)
    }

    /// A white microphone on red.
    private func draw(in place: CGRect, of context: CGContext) {
        context.translateBy(x: place.minX, y: place.minY)
        context.scaleBy(x: place.width, y: place.height)
        context.setFillColor(red: 1, green: 0.22, blue: 0.24, alpha: 1)
        context.setStrokeColor(gray: 1, alpha: 1)
        context.setLineWidth(0.05)
        context.addEllipse(in: CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: 0.025, dy: 0.025))
        context.drawPath(using: .fillStroke)

        context.setFillColor(gray: 1, alpha: 1)
        context.addPath(CGPath(
            roundedRect: CGRect(x: 0.39, y: 0.44, width: 0.22, height: 0.38),
            cornerWidth: 0.11, cornerHeight: 0.11, transform: nil))
        context.fillPath()
        context.setLineWidth(0.06)
        context.setLineCap(.round)
        context.addArc(
            center: CGPoint(x: 0.5, y: 0.53), radius: 0.2, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
        context.move(to: CGPoint(x: 0.5, y: 0.33))
        context.addLine(to: CGPoint(x: 0.5, y: 0.22))
        context.move(to: CGPoint(x: 0.39, y: 0.22))
        context.addLine(to: CGPoint(x: 0.61, y: 0.22))
        context.strokePath()
    }

    /// The picture is on the session's own screen too, and stays as it is.
    private func copy(of picture: CVPixelBuffer) -> CVPixelBuffer? {
        let size = CGSize(width: CVPixelBufferGetWidth(picture), height: CVPixelBufferGetHeight(picture))
        if pool == nil || poolSize != size {
            pool = nil
            poolSize = size
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: Int(size.width),
                kCVPixelBufferHeightKey: Int(size.height),
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
            ] as CFDictionary, &pool)
        }
        var made: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let made
        else { return nil }
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        CVPixelBufferLockBaseAddress(made, [])
        defer {
            CVPixelBufferUnlockBaseAddress(made, [])
            CVPixelBufferUnlockBaseAddress(picture, .readOnly)
        }
        guard let from = CVPixelBufferGetBaseAddress(picture), let to = CVPixelBufferGetBaseAddress(made)
        else { return nil }
        let fromRow = CVPixelBufferGetBytesPerRow(picture), toRow = CVPixelBufferGetBytesPerRow(made)
        for row in 0..<Int(size.height) {
            memcpy(to + row * toRow, from + row * fromRow, Int(size.width) * 4)
        }
        CVBufferPropagateAttachments(picture, made)
        return made
    }
}
