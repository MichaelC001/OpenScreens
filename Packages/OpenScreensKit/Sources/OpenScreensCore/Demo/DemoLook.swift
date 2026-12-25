import CoreGraphics
import CoreText
import Foundation
import RDP

/// The colours and letters of the demo computer. It looks like no system
/// there is, so that nobody takes it for one.
enum DemoLook {
    static func color(_ red: Int, _ green: Int, _ blue: Int, _ opacity: CGFloat = 1) -> CGColor {
        CGColor(
            srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: opacity)
    }

    static let white = color(255, 255, 255)
    static let paper = color(253, 253, 251)
    static let ink = color(27, 30, 41)
    static let faint = color(104, 110, 126)
    static let line = color(27, 30, 41, 0.12)
    static let selected = color(255, 205, 96, 0.6)

    static let writing = DemoStyle(16, ink)
    static let body = DemoStyle(15, ink)
    static let heading = DemoStyle(16, bold: true, ink)
    static let small = DemoStyle(13, faint)
    static let windowTitle = DemoStyle(14, bold: true, ink)
    static let label = DemoStyle(11.5, white)

    /// The colours to draw with in Sketch.
    static let colors = [
        ink, color(214, 63, 74), color(233, 145, 32), color(36, 146, 104), color(52, 105, 205),
    ]

    /// Each from the top to the bottom.
    static let backgrounds = [
        [color(34, 40, 92), color(24, 118, 132)],
        [color(92, 38, 78), color(226, 124, 84)],
        [color(20, 66, 62), color(116, 156, 92)],
    ]
}

extension DemoMachine.Program {
    var name: String {
        switch self {
        case .welcome: String(localized: "Welcome")
        case .notes:
            // The app's own Notes are remarks about a computer, which is
            // another word in other languages.
            String(localized: "demo.notes", defaultValue: "Notes", comment: "A program to write in, on the demo computer.")
        case .sketch: String(localized: "Sketch")
        case .music: String(localized: "Music")
        case .recorder: String(localized: "Recorder")
        }
    }

    /// The character it is known by. Sketch has a line drawn by hand.
    var sign: String? {
        switch self {
        case .welcome: "?"
        case .notes: "¶"
        case .sketch: nil
        case .music: "♪"
        case .recorder: "●"
        }
    }

    var color: CGColor {
        switch self {
        case .welcome: DemoLook.color(92, 88, 201)
        case .notes: DemoLook.color(214, 142, 24)
        case .sketch: DemoLook.color(36, 146, 104)
        case .music: DemoLook.color(47, 122, 196)
        case .recorder: DemoLook.color(204, 66, 78)
        }
    }

    /// How large its window is where there is room for it.
    var size: CGSize {
        switch self {
        case .welcome: CGSize(width: 384, height: 500)
        case .notes, .sketch: CGSize(width: 384, height: 312)
        case .music, .recorder: CGSize(width: 384, height: 224)
        }
    }
}

/// The text of the first window: what this is, what there is to try, and
/// how to get to a computer of one's own.
enum DemoWelcome {
    struct Piece {
        let text: DemoText
        let top: CGFloat
        let indent: CGFloat
    }

    private enum Paragraph {
        case heading(String), body(String), point(String)
    }

    private static var paragraphs: [Paragraph] {
        [
            .heading(String(localized: "A computer to try things on")),
            .body(String(localized: "OpenScreens draws this desktop itself, on this device. There is no other computer, and nothing you do here is sent anywhere.")),
            .heading(String(localized: "What to try")),
        ] + pointing + [
            .point(String(localized: "Write in Notes. Copy text here and paste it in another app, or the other way round.")),
            .point(music),
            .point(String(localized: "Turn on the microphone in Connection Settings and record yourself in Recorder.")),
            .heading(String(localized: "Your own computer")),
            .point(String(localized: "Mac: turn on Screen Sharing in System Settings › General › Sharing.")),
            .point(String(localized: "Windows: turn on Remote Desktop in Settings › System.")),
            .point(String(localized: "Linux and Raspberry Pi: turn on Remote Desktop or a VNC server.")),
            .body(String(localized: "Then add the computer to the library in OpenScreens.")),
        ]
    }

    /// What fingers do is not to be seen anywhere, and a mouse is known.
    private static var pointing: [Paragraph] {
        #if os(iOS)
        [
            .point(String(localized: "Tap to click. Tap with two fingers for a menu, and drag with two to scroll this text.")),
            .point(String(localized: "Touch and hold, then drag, to move a window by its title or to draw in Sketch.")),
        ]
        #else
        [.point(String(localized: "Drag a window by its title, scroll this text, draw in Sketch, right-click for a menu."))]
        #endif
    }

    private static var music: String {
        #if os(iOS)
        String(localized: "Play the tune in Music and start Picture in Picture. You can see and hear this desktop while you use another app.")
        #else
        String(localized: "Play the tune in Music. It is heard here, as the sound of a remote computer is.")
        #endif
    }

    static func pieces(width: CGFloat) -> [Piece] {
        var top: CGFloat = 16
        return paragraphs.enumerated().map { index, paragraph in
            let piece: Piece
            switch paragraph {
            case .heading(let text):
                if index > 0 { top += 10 }
                piece = Piece(text: DemoText(text, DemoLook.heading, width: width), top: top, indent: 0)
            case .body(let text):
                piece = Piece(text: DemoText(text, DemoLook.body, width: width), top: top, indent: 0)
            case .point(let text):
                piece = Piece(text: DemoText(text, DemoLook.body, width: width - 16), top: top, indent: 16)
            }
            top += piece.text.height + 6
            return piece
        }
    }
}

/// The shapes the pointer has on the demo computer.
enum DemoPointer: UInt32, Sendable {
    case arrow = 1, text, cross

    /// Its picture for a desktop with so many pixels to the point.
    func picture(scale: CGFloat) -> RDPPointer {
        let size = CGSize(width: 22, height: 24)
        let width = Int(size.width * scale), height = Int(size.height * scale)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return }
            context.drawFromTheTop(height: height, scale: scale)
            draw(in: context)
        }
        // A session is sent the colours as they are, not dimmed by how much
        // can be seen through them.
        for pixel in stride(from: 0, to: pixels.count, by: 4) where pixels[pixel + 3] > 0 {
            for part in pixel..<pixel + 3 {
                pixels[part] = UInt8(min(255, Int(pixels[part]) * 255 / Int(pixels[pixel + 3])))
            }
        }
        let hotspot = hotspot
        return RDPPointer(
            width: width, height: height, hotspotX: Int(hotspot.x * scale), hotspotY: Int(hotspot.y * scale),
            bgra: pixels)
    }

    private var hotspot: CGPoint { self == .arrow ? CGPoint(x: 2, y: 2) : CGPoint(x: 11, y: 12) }

    private func draw(in context: CGContext) {
        let path = CGMutablePath()
        switch self {
        case .arrow:
            path.addLines(between: [(2, 2), (2, 18.5), (6, 15), (8.8, 21), (11.6, 19.7), (8.9, 13.8), (14, 13.4)]
                .map { CGPoint(x: $0.0, y: $0.1) })
            path.closeSubpath()
        case .text:
            path.addLines(between: [CGPoint(x: 11, y: 5), CGPoint(x: 11, y: 19)])
            for y in [4.0, 20.0] { path.addLines(between: [CGPoint(x: 8, y: y), CGPoint(x: 14, y: y)]) }
        case .cross:
            path.addLines(between: [CGPoint(x: 11, y: 4), CGPoint(x: 11, y: 20)])
            path.addLines(between: [CGPoint(x: 3, y: 12), CGPoint(x: 19, y: 12)])
        }
        context.setLineJoin(.round)
        context.setLineCap(.round)
        context.addPath(path)
        context.setStrokeColor(self == .arrow ? DemoLook.ink : DemoLook.white)
        context.setLineWidth(self == .arrow ? 2.4 : 4)
        context.strokePath()
        context.addPath(path)
        if self == .arrow {
            context.setFillColor(DemoLook.white)
            context.fillPath()
        } else {
            context.setStrokeColor(DemoLook.ink)
            context.setLineWidth(1.6)
            context.strokePath()
        }
    }
}
