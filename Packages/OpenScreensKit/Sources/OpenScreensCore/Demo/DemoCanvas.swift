import CoreGraphics
import CoreText
import Foundation
import RFBProtocol
import Synchronization

/// The picture of the demo computer: drawn in points from its top left
/// corner, and kept in pixels the way a session is sent them, which is blue,
/// green, red and a byte that says nothing.
final class DemoCanvas {
    let width: Int
    let height: Int
    let scale: CGFloat
    /// Nil when there is no memory for a picture so large, which then stays
    /// black.
    private let context: CGContext?
    /// They draw one after the other. Of three or more pictures drawn at the
    /// same time, Core Graphics now and then leaves a part of a shape in
    /// another one, as of macOS 27.3.
    private static let turn = Mutex(())

    /// In points.
    var bounds: CGRect {
        CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale)
    }

    init(width: Int, height: Int, scale: CGFloat) {
        self.width = width
        self.height = height
        self.scale = scale
        context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.drawFromTheTop(height: height, scale: scale)
    }

    /// The whole pixels some points take up, in points again.
    func aligned(_ rect: CGRect) -> CGRect {
        CGRect(
            x: rect.minX * scale, y: rect.minY * scale,
            width: rect.width * scale, height: rect.height * scale)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
            .applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
    }

    /// Draws only what is within `rect`, and gives the pixels of it.
    ///
    /// - Parameter rect: Whole pixels, as ``aligned(_:)`` gives them.
    func redraw(_ rect: CGRect, _ draw: (CGContext) -> Void) -> (FramebufferRect, Data) {
        let x = Int((rect.minX * scale).rounded()), y = Int((rect.minY * scale).rounded())
        let columns = Int((rect.width * scale).rounded()), rows = Int((rect.height * scale).rounded())
        var pixels = Data()
        if let context, let base = context.data {
            context.saveGState()
            context.clip(to: rect)
            Self.turn.withLock { _ in draw(context) }
            context.restoreGState()
            pixels.reserveCapacity(columns * rows * 4)
            for row in y..<(y + rows) {
                pixels.append(
                    base.advanced(by: (row * width + x) * 4).assumingMemoryBound(to: UInt8.self),
                    count: columns * 4)
            }
        } else {
            pixels = Data(count: columns * rows * 4)
        }
        return (FramebufferRect(
            x: UInt16(clamping: x), y: UInt16(clamping: y),
            width: UInt16(clamping: columns), height: UInt16(clamping: rows), encoding: .raw), pixels)
    }
}

extension CGContext {
    /// Has everything drawn in points from the top left corner.
    func drawFromTheTop(height: Int, scale: CGFloat) {
        translateBy(x: 0, y: CGFloat(height))
        scaleBy(x: scale, y: -scale)
        textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    }

    func fill(_ rect: CGRect, _ color: CGColor, radius: CGFloat = 0) {
        setFillColor(color)
        if radius > 0 {
            let radius = min(radius, rect.width / 2, rect.height / 2)
            addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            fillPath()
        } else {
            fill([rect])
        }
    }

    /// Writes one line, cut short where it is longer than there is room for.
    ///
    /// - Parameter alignment: Where in `rect` it goes: 0 at the left, 1 at
    ///   the right. It is always in the middle of its height.
    func write(_ text: String, in rect: CGRect, _ style: DemoStyle, alignment: CGFloat = 0) {
        let whole = CTLineCreateWithAttributedString(style.attributed(text))
        let line = CTLineGetTypographicBounds(whole, nil, nil, nil) > rect.width
            ? CTLineCreateTruncatedLine(
                whole, rect.width, .end, CTLineCreateWithAttributedString(style.attributed("…"))) ?? whole
            : whole
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        textPosition = CGPoint(
            x: rect.minX + (rect.width - width) * alignment,
            y: rect.midY + (CTFontGetAscent(style.font) - CTFontGetDescent(style.font)) / 2)
        CTLineDraw(line, self)
    }
}

/// How a piece of text looks. Neither a font nor a colour ever changes.
struct DemoStyle: @unchecked Sendable {
    let font: CTFont
    let color: CGColor

    init(_ size: CGFloat, bold: Bool = false, _ color: CGColor) {
        font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        self.color = color
    }

    func width(of text: String) -> CGFloat {
        CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed(text)), nil, nil, nil)
    }

    func attributed(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ])
    }
}

/// Text in lines of a width, to draw and to find a place in. Places are
/// counted as `NSString` does.
struct DemoText {
    private struct Line {
        let line: CTLine
        let range: Range<Int>
        /// Where its last character is, without the end of a paragraph.
        let end: Int
    }

    private let lines: [Line]
    private let baseline: CGFloat
    let lineHeight: CGFloat

    var height: CGFloat { CGFloat(lines.count) * lineHeight }

    init(_ text: String, _ style: DemoStyle, width: CGFloat) {
        lineHeight = (CTFontGetSize(style.font) * 1.4).rounded()
        baseline = (lineHeight + CTFontGetAscent(style.font) - CTFontGetDescent(style.font)) / 2
        let string = text as NSString
        let typesetter = CTTypesetterCreateWithAttributedString(style.attributed(text))
        var lines: [Line] = []
        var start = 0
        while start < string.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, max(1, width)))
            let next = min(start + count, string.length)
            let endsParagraph = string.character(at: next - 1) == 0x0A
            lines.append(Line(
                line: CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count)),
                range: start..<next, end: endsParagraph ? next - 1 : next))
            start = next
        }
        // The line after the last end of a paragraph, where writing goes on.
        if lines.last.map({ $0.end < $0.range.upperBound }) ?? true {
            lines.append(Line(
                line: CTLineCreateWithAttributedString(style.attributed("")), range: start..<start, end: start))
        }
        self.lines = lines
    }

    /// Draws the lines that can be seen.
    func draw(in context: CGContext, at origin: CGPoint) {
        let visible = context.boundingBoxOfClipPath
        for (index, line) in lines.enumerated() {
            let top = origin.y + CGFloat(index) * lineHeight
            guard top < visible.maxY, top + lineHeight > visible.minY else { continue }
            context.textPosition = CGPoint(x: origin.x, y: top + baseline)
            CTLineDraw(line.line, context)
        }
    }

    /// The place in the text that is nearest to a point.
    func index(at point: CGPoint) -> Int {
        let line = lines[min(max(0, Int((point.y / lineHeight).rounded(.down))), lines.count - 1)]
        guard !line.range.isEmpty else { return line.range.lowerBound }
        let index = CTLineGetStringIndexForPosition(line.line, CGPoint(x: point.x, y: 0))
        return min(max(index, line.range.lowerBound), line.end)
    }

    /// Where the next character goes at a place in the text.
    func caret(at index: Int) -> CGRect {
        let number = lines.firstIndex { $0.range.contains(index) } ?? lines.count - 1
        let x = CTLineGetOffsetForStringIndex(lines[number].line, index, nil)
        return CGRect(x: x, y: CGFloat(number) * lineHeight, width: 2, height: lineHeight)
    }

    /// What is behind the characters of a part of the text.
    func backgrounds(of part: Range<Int>) -> [CGRect] {
        lines.enumerated().compactMap { number, line in
            let part = part.clamped(to: line.range)
            guard !part.isEmpty else { return nil }
            let left = CTLineGetOffsetForStringIndex(line.line, part.lowerBound, nil)
            let right = CTLineGetOffsetForStringIndex(line.line, min(part.upperBound, line.end), nil)
            // The end of a paragraph shows that it is taken too.
            let end = part.upperBound > line.end ? max(right, left) + 6 : right
            return CGRect(
                x: min(left, end), y: CGFloat(number) * lineHeight, width: abs(end - left), height: lineHeight)
        }
    }
}
