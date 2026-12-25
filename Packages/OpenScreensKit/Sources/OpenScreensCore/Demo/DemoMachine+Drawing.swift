import CoreGraphics
import CoreText
import Foundation

/// How the demo computer looks.
extension DemoMachine {

    /// Draws everything that is within a region.
    func draw(_ region: CGRect, in context: CGContext) {
        // Nothing can be seen of what is behind a window.
        let covering = windows.lastIndex { $0.frame.insetBy(dx: 12, dy: 12).contains(region) }
        if covering == nil {
            drawBackground(in: context)
            drawLauncher(in: context)
        }
        for (index, window) in windows.enumerated().dropFirst(covering ?? 0)
        where window.frame.insetBy(dx: -8, dy: -8).intersects(region) {
            draw(window, isFront: index == windows.count - 1, in: context)
        }
        drawMenu(in: context)
        drawKeys(in: context)
    }

    // MARK: The desktop

    private func drawBackground(in context: CGContext) {
        let bounds = canvas.bounds
        if let gradient = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: DemoLook.backgrounds[background] as CFArray, locations: nil) {
            context.drawLinearGradient(
                gradient, start: bounds.origin, end: CGPoint(x: bounds.maxX * 0.4, y: bounds.maxY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        let side = max(bounds.width, bounds.height)
        for (x, y, size) in [(0.92, 0.1, 0.62), (0.05, 0.75, 0.5), (0.7, 0.95, 0.36)] {
            let size = side * size
            context.fill(
                CGRect(
                    x: bounds.width * x - size / 2, y: bounds.height * y - size / 2, width: size, height: size),
                DemoLook.color(255, 255, 255, 0.05), radius: size / 2)
        }
        // A short desktop has no room for it above its windows.
        guard room.minY > 60 else { return }
        context.write(
            String(localized: "Demo Computer"),
            in: CGRect(x: 18, y: 12, width: bounds.width - 36, height: 28), DemoStyle(21, bold: true, DemoLook.white))
        context.write(
            String(localized: "Part of OpenScreens. Nothing here leaves this device."),
            in: CGRect(x: 18, y: 39, width: bounds.width - 36, height: 18),
            DemoStyle(13, DemoLook.color(255, 255, 255, 0.8)))
    }

    private func drawLauncher(in context: CGContext) {
        context.fill(launcher, DemoLook.color(0, 0, 0, 0.22), radius: 18)
        for program in Program.allCases {
            let button = launcherButton(program)
            let tile = CGRect(x: button.midX - 20, y: button.minY + 8, width: 40, height: 40)
            drawSign(of: program, in: tile, context)
            if pressed == .launcher(program) { context.fill(tile, DemoLook.color(0, 0, 0, 0.25), radius: 11) }
            context.write(
                program.name, in: CGRect(x: button.minX + 2, y: tile.maxY + 3, width: button.width - 4, height: 16),
                DemoLook.label, alignment: 0.5)
        }
    }

    private func drawSign(of program: Program, in tile: CGRect, _ context: CGContext) {
        context.fill(tile, program.color, radius: tile.width * 0.28)
        if let sign = program.sign {
            context.write(sign, in: tile, DemoStyle(tile.width * 0.54, bold: true, DemoLook.white), alignment: 0.5)
        } else {
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: tile.minX + tile.width * x, y: tile.minY + tile.height * y)
            }
            context.move(to: point(0.22, 0.62))
            context.addCurve(to: point(0.5, 0.5), control1: point(0.32, 0.2), control2: point(0.42, 0.24))
            context.addCurve(to: point(0.78, 0.36), control1: point(0.58, 0.78), control2: point(0.68, 0.8))
            context.setStrokeColor(DemoLook.white)
            context.setLineWidth(tile.width * 0.09)
            context.setLineCap(.round)
            context.strokePath()
        }
    }

    private func drawMenu(in context: CGContext) {
        guard let menu else { return }
        drawSheet(menuFrame, radius: 10, in: context)
        for (index, entry) in menu.entries.enumerated() {
            let frame = menuEntry(index)
            if pressed == .menu(entry) {
                context.fill(frame.insetBy(dx: 6, dy: 0), DemoLook.line, radius: 7)
            }
            let title = switch entry {
            case .cut: String(localized: "Cut")
            case .copy: String(localized: "Copy")
            case .paste: String(localized: "Paste")
            case .selectAll: String(localized: "Select All")
            case .changeBackground: String(localized: "Change Background")
            }
            context.write(
                title, in: frame.insetBy(dx: 16, dy: 0),
                DemoStyle(15, canChoose(entry) ? DemoLook.ink : DemoLook.color(27, 30, 41, 0.35)))
        }
    }

    /// The keys that were pressed together, for whoever wants to know what
    /// arrives of a shortcut.
    private func drawKeys(in context: CGContext) {
        guard let keysShown else { return }
        let style = DemoStyle(15, bold: true, DemoLook.white)
        let widths = keysShown.names.map { max(34, style.width(of: $0) + 20) }
        let total = widths.reduce(0, +) + CGFloat(widths.count - 1) * 6
        var x = keysFrame.midX - total / 2
        context.fill(
            CGRect(x: x - 8, y: keysFrame.minY, width: total + 16, height: 46), DemoLook.color(20, 22, 30, 0.88),
            radius: 13)
        for (name, width) in zip(keysShown.names, widths) {
            let key = CGRect(x: x, y: keysFrame.minY + 7, width: width, height: 32)
            context.fill(key, DemoLook.color(255, 255, 255, 0.18), radius: 7)
            context.write(name, in: key, style, alignment: 0.5)
            x += width + 6
        }
    }

    // MARK: Windows

    /// Something that lies on top, with a shadow that takes no work.
    private func drawSheet(_ frame: CGRect, radius: CGFloat, in context: CGContext) {
        for width in stride(from: 6.0, through: 1, by: -1) {
            context.fill(
                frame.insetBy(dx: -width, dy: -width).offsetBy(dx: 0, dy: 1.5), DemoLook.color(0, 0, 0, 0.045),
                radius: radius + width)
        }
        context.fill(frame, DemoLook.paper, radius: radius)
    }

    private func draw(_ window: Window, isFront: Bool, in context: CGContext) {
        let program = window.program
        drawSheet(window.frame, radius: 12, in: context)
        context.saveGState()
        context.addPath(CGPath(roundedRect: window.frame, cornerWidth: 12, cornerHeight: 12, transform: nil))
        context.clip()

        let tint = program.color.copy(alpha: isFront ? 0.2 : 0.08) ?? DemoLook.line
        context.fill(window.title, tint)
        let tile = CGRect(x: window.title.minX + 9, y: window.title.midY - 11, width: 22, height: 22)
        drawSign(of: program, in: tile, context)
        context.write(
            program.name,
            in: CGRect(
                x: tile.maxX + 8, y: window.title.minY,
                width: window.close.minX - tile.maxX - 12, height: window.title.height),
            isFront ? DemoLook.windowTitle : DemoStyle(14, DemoLook.faint))

        if pressed == .close(program) {
            context.fill(window.close.insetBy(dx: 7, dy: 7), DemoLook.line, radius: 12)
        }
        let cross = window.close.insetBy(dx: 14.5, dy: 14.5)
        context.setStrokeColor(isFront ? DemoLook.ink : DemoLook.faint)
        context.setLineWidth(1.6)
        context.strokeLineSegments(between: [
            CGPoint(x: cross.minX, y: cross.minY), CGPoint(x: cross.maxX, y: cross.maxY),
            CGPoint(x: cross.maxX, y: cross.minY), CGPoint(x: cross.minX, y: cross.maxY),
        ])

        context.clip(to: window.content)
        switch program {
        case .welcome: drawWelcome(in: window.content, context)
        case .notes: drawNotes(in: window.content, isFront: isFront, context)
        case .sketch: drawSketch(in: window, context)
        case .music: drawMusic(in: window, context)
        case .recorder: drawRecorder(in: window, context)
        }
        context.restoreGState()
    }

    private func drawWelcome(in content: CGRect, _ context: CGContext) {
        let top = content.minY - scrolled[.welcome, default: 0]
        for piece in welcomeText {
            if piece.indent > 0 {
                context.fill(
                    CGRect(
                        x: content.minX + 20, y: top + piece.top + piece.text.lineHeight / 2 - 2.5, width: 5, height: 5),
                    Program.welcome.color, radius: 2.5)
            }
            piece.text.draw(in: context, at: CGPoint(x: content.minX + 18 + piece.indent, y: top + piece.top))
        }
        drawScroller(in: content, of: .welcome, height: (welcomeText.last.map { $0.top + $0.text.height } ?? 0) + 18, context)
    }

    private func drawNotes(in content: CGRect, isFront: Bool, _ context: CGContext) {
        let origin = CGPoint(x: content.minX + 14, y: content.minY + 14 - scrolled[.notes, default: 0])
        if notes.text.isEmpty {
            context.write(
                String(localized: "Write something here"),
                in: CGRect(x: origin.x, y: origin.y, width: content.width - 28, height: notesText.lineHeight),
                DemoStyle(16, DemoLook.color(27, 30, 41, 0.35)))
        }
        for rect in notesText.backgrounds(of: notes.selection) {
            context.fill(rect.offsetBy(dx: origin.x, dy: origin.y), DemoLook.selected)
        }
        notesText.draw(in: context, at: origin)
        if isFront, notes.selection.isEmpty, showsCaret {
            context.fill(
                notesText.caret(at: notes.caret).offsetBy(dx: origin.x - 1, dy: origin.y).insetBy(dx: 0, dy: 1),
                Program.notes.color, radius: 1)
        }
        drawScroller(in: content, of: .notes, height: notesText.height + 28, context)
    }

    /// Says where in a longer text one is.
    private func drawScroller(
        in content: CGRect, of program: Program, height: CGFloat, _ context: CGContext
    ) {
        guard height > content.height else { return }
        let track = content.height - 8
        let length = max(28, track * content.height / height)
        let progress = scrolled[program, default: 0] / (height - content.height)
        context.fill(
            CGRect(
                x: content.maxX - 7, y: content.minY + 4 + (track - length) * progress, width: 4, height: length),
            DemoLook.color(27, 30, 41, 0.28), radius: 2)
    }

    private func drawSketch(in window: Window, _ context: CGContext) {
        let paper = window.paper
        if strokes.isEmpty {
            context.write(
                String(localized: "Draw something here"), in: paper, DemoStyle(16, DemoLook.color(27, 30, 41, 0.35)),
                alignment: 0.5)
        }
        context.saveGState()
        context.clip(to: paper)
        context.translateBy(x: paper.minX, y: paper.minY)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(4)
        for stroke in strokes {
            context.setStrokeColor(DemoLook.colors[stroke.color])
            context.beginPath()
            context.addLines(between: stroke.points.count > 1 ? stroke.points : stroke.points + stroke.points)
            context.strokePath()
        }
        context.restoreGState()
        drawBar(in: window, context)
        for case (.color(let index), let frame) in window.buttons {
            let dot = frame.insetBy(dx: 8, dy: 8)
            context.fill(dot, DemoLook.colors[index], radius: dot.width / 2)
            if index == color {
                context.setStrokeColor(DemoLook.colors[index])
                context.setLineWidth(2)
                context.strokeEllipse(in: dot.insetBy(dx: -4, dy: -4))
            }
        }
        drawCapsule(.clear, String(localized: "Clear"), in: window, isEnabled: !strokes.isEmpty, context)
    }

    private func drawMusic(in window: Window, _ context: CGContext) {
        let isPlaying = playing?.sound == .tune
        let heard = isPlaying ? playing?.heard(at: .now) : nil
        drawLevels(
            heard.map(tune.levels) ?? Array(repeating: 0, count: DemoTune.bars),
            in: window.paper.insetBy(dx: 18, dy: 14), Program.music.color, context)
        drawBar(in: window, context)
        drawCapsule(
            .play, isPlaying ? String(localized: "Stop") : String(localized: "Play"), in: window, isEnabled: true,
            context)
        let time = Double(heard ?? 0) / Double(DemoTune.samplesPerSecond)
        context.write(
            player == nil ? String(localized: "Sound is off in Connection Settings") : Self.time(time),
            in: window.status(after: 1), DemoLook.small, alignment: 1)
    }

    private func drawRecorder(in window: Window, _ context: CGContext) {
        let paper = window.paper.insetBy(dx: 18, dy: 14)
        let notice: String? = switch recorder {
        case _ where microphone == nil:
            String(localized: "To be heard here, turn on “Use This Device's Microphone” in Connection Settings.")
        case .refused:
            String(localized: "The microphone could not be used. OpenScreens may not be allowed to, or there is none.")
        case .empty: String(localized: "Record a few seconds and play them back. They are kept in memory only, until the session ends.")
        case .asking, .recording, .full: nil
        }
        if let notice {
            DemoText(notice, DemoLook.body, width: paper.width).draw(in: context, at: paper.origin)
        } else {
            // The latest are at the right, as many as there is room for.
            let count = Int(paper.width / 7)
            let progress = playing?.sound == .recording ? playing?.heard(at: .now) : nil
            let last = progress.map { min(loudness.count, $0 * 25 / Self.recordedSamplesPerSecond + 1) } ?? loudness.count
            let levels = Array(loudness.prefix(last).suffix(count))
            drawLevels(
                Array(repeating: 0, count: count - levels.count) + levels, in: paper, Program.recorder.color, context)
        }
        drawBar(in: window, context)
        let isBusy = isRecording || recorder == .asking
        drawCapsule(
            .record, isBusy ? String(localized: "Stop") : String(localized: "Record"), in: window,
            isEnabled: microphone != nil, context)
        drawCapsule(
            .playBack, playing?.sound == .recording ? String(localized: "Stop") : String(localized: "Play"),
            in: window, isEnabled: !recording.isEmpty && !isBusy, context)
        context.write(
            Self.time(Double(recording.count / 2) / Double(Self.recordedSamplesPerSecond)),
            in: window.status(after: 2), DemoLook.small, alignment: 1)
    }

    private static func time(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded(.down)).formatted(.time(pattern: .minuteSecond))
    }

    private func drawLevels(_ levels: [Double], in frame: CGRect, _ color: CGColor, _ context: CGContext) {
        let step = frame.width / CGFloat(max(1, levels.count))
        let width = max(2, step * 0.66)
        for (index, level) in levels.enumerated() {
            let height = max(width, frame.height * level)
            context.fill(
                CGRect(
                    x: frame.minX + CGFloat(index) * step + (step - width) / 2, y: frame.maxY - height,
                    width: width, height: height),
                level > 0.02 ? color : DemoLook.line, radius: min(4, width / 2))
        }
    }

    private func drawBar(in window: Window, _ context: CGContext) {
        context.fill(CGRect(x: window.bar.minX, y: window.bar.minY, width: window.bar.width, height: 1), DemoLook.line)
    }

    private func drawCapsule(
        _ button: Button, _ title: String, in window: Window, isEnabled: Bool, _ context: CGContext
    ) {
        guard let frame = window.buttons.first(where: { $0.button == button })?.frame else { return }
        let color = isEnabled ? window.program.color : DemoLook.color(27, 30, 41, 0.18)
        context.fill(frame, color, radius: 10)
        if pressed == .button(button), isEnabled { context.fill(frame, DemoLook.color(0, 0, 0, 0.2), radius: 10) }
        context.write(title, in: frame.insetBy(dx: 6, dy: 0), DemoStyle(14, bold: true, DemoLook.white), alignment: 0.5)
    }
}

/// Where things are in the windows that have a bar of buttons.
extension DemoMachine.Window {
    var bar: CGRect {
        CGRect(x: content.minX, y: content.maxY - 52, width: content.width, height: 52)
    }

    /// The rest: what is drawn on, or what shows how loud it is.
    var paper: CGRect {
        CGRect(x: content.minX, y: content.minY, width: content.width, height: content.height - 52)
    }

    var buttons: [(button: DemoMachine.Button, frame: CGRect)] {
        func capsule(_ index: Int) -> CGRect {
            CGRect(x: bar.minX + 12 + CGFloat(index) * 108, y: bar.minY + 9, width: 100, height: 35)
        }
        switch program {
        case .welcome, .notes: return []
        case .sketch:
            return DemoLook.colors.indices.map {
                (.color($0), CGRect(x: bar.minX + 10 + CGFloat($0) * 42, y: bar.minY + 5, width: 42, height: 42))
            } + [(.clear, CGRect(x: bar.maxX - 96, y: bar.minY + 9, width: 84, height: 35))]
        case .music: return [(.play, capsule(0))]
        case .recorder: return [(.record, capsule(0)), (.playBack, capsule(1))]
        }
    }

    /// Where there is room to say something, beside so many buttons.
    func status(after count: Int) -> CGRect {
        let left = bar.minX + 20 + CGFloat(count) * 108
        return CGRect(x: left, y: bar.minY, width: bar.maxX - 14 - left, height: bar.height)
    }
}
