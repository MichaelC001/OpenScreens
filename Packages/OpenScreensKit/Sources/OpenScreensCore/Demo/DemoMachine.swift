import CoreGraphics
import Foundation
import RDP
import RFBProtocol

/// The demo computer as it runs: a desktop with a few programs to try what a
/// session does. There is text to write and to copy, something to draw on,
/// a tune to hear and a recorder to speak to.
///
/// It goes on through the connections of a session, as a real one would.
actor DemoMachine {

    enum Program: Int, CaseIterable, Sendable {
        case welcome, notes, sketch, music, recorder
    }

    /// Something in a window that is pressed.
    enum Button: Equatable, Sendable {
        case color(Int), clear, play, record, playBack
    }

    enum MenuEntry: Equatable, Sendable {
        case cut, copy, paste, selectAll, changeBackground
    }

    /// What is under the pointer.
    enum Target: Equatable, Sendable {
        case background
        case launcher(Program)
        case title(Program)
        case close(Program)
        case content(Program)
        case button(Button)
        /// An entry of the menu that is open, or anything else while it is.
        case menu(MenuEntry?)
    }

    struct Window: Equatable, Sendable {
        let program: Program
        var frame: CGRect

        static let titleHeight: CGFloat = 38
        var title: CGRect {
            CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: Self.titleHeight)
        }
        var close: CGRect {
            CGRect(x: frame.maxX - Self.titleHeight, y: frame.minY, width: Self.titleHeight, height: Self.titleHeight)
        }
        var content: CGRect {
            CGRect(
                x: frame.minX, y: frame.minY + Self.titleHeight,
                width: frame.width, height: frame.height - Self.titleHeight)
        }
    }

    struct Stroke: Sendable {
        let color: Int
        /// From the corner of what is drawn on.
        var points: [CGPoint]
    }

    /// What has changed since it was last asked for.
    struct Update: Sendable {
        /// The size of the desktop in pixels, when it is another one.
        var size: (width: Int, height: Int)?
        var pieces: [(FramebufferRect, Data)] = []
        var pointer: (id: UInt32, shape: RDPPointer)?
        /// Text that a program put on the clipboard.
        var copied: String?
    }

    // MARK: State

    var canvas: DemoCanvas
    /// From the one furthest back to the one in front.
    var windows: [Window] = []
    /// Those that Show Desktop has put away.
    private var putAway: [Window] = []
    /// Whether nobody has moved, opened or closed a window yet, so that they
    /// may still be put where they go best.
    private var isAsArranged = true

    var background = 0
    var menu: (at: CGPoint, entries: [MenuEntry])?
    var pressed: Target?
    /// How far each program is scrolled, in points.
    var scrolled: [Program: CGFloat] = [:]
    /// The combination of keys that was pressed last, while it is shown.
    var keysShown: (names: [String], until: ContinuousClock.Instant)?

    var notes = DemoNotes()
    var notesText: DemoText
    var welcomeText: [DemoWelcome.Piece] = []
    var strokes: [Stroke] = []
    var color = 0

    let tune = DemoTune()
    var playing: Playing?
    var recorder = Recorder.empty
    var recording = Data()
    /// How loud the recording is, in pieces of it.
    var loudness: [Double] = []
    /// Where the microphone puts what it hears.
    var heard: AsyncStream<Data>.Continuation?
    var player: (any RDPSoundPlayer)?
    var microphone: (any RDPMicrophone)?
    let began = ContinuousClock.now

    private var dirty: [CGRect] = []
    private var hasNewSize = true
    private var pointerShape = DemoPointer.arrow
    private var sentPointer: DemoPointer?
    private var clipboard = ""
    private var copied: String?

    private enum Drag { case window(CGSize), text, stroke }
    private var drag: Drag?
    private var buttons: UInt8 = 0
    private var held: Set<UInt32> = []
    private var lastPress: (at: CGPoint, time: ContinuousClock.Instant, count: Int)?

    /// Told whenever there is something for ``takeUpdate()``. Nil while
    /// nobody looks.
    private var changed: (@Sendable () -> Void)?
    /// How often it was shown to somebody.
    private var timesShown = 0
    private var clock: Task<Void, Never>?

    init() {
        let own = DemoComputer.ownDesktop
        canvas = Self.canvas(own.size, scalePercent: own.scalePercent)
        notesText = DemoText("", DemoLook.writing, width: 1)
    }

    private static func canvas(_ size: CGSize, scalePercent: Int) -> DemoCanvas {
        DemoCanvas(width: Int(size.width), height: Int(size.height), scale: max(1, CGFloat(scalePercent) / 100))
    }

    // MARK: Being shown

    /// Begins to be shown, or goes on being shown to somebody else.
    ///
    /// - Returns: What to ``hide(_:)`` it with.
    func show(_ changed: @escaping @Sendable () -> Void) -> Int {
        self.changed = changed
        timesShown += 1
        hasNewSize = true
        sentPointer = nil
        if windows.isEmpty, putAway.isEmpty, isAsArranged { arrange() }
        keepTime()
        return timesShown
    }

    /// Whoever it was shown to does not look or listen any more.
    ///
    /// A session that connects again leaves the old connection as it opens
    /// the new one, and either may be first: what is shown to somebody else
    /// by now stays as it is.
    func hide(_ time: Int) {
        guard time == timesShown else { return }
        changed = nil
        clock?.cancel()
        clock = nil
        stopRecording()
        stopPlaying()
        player?.stop()
        held = []
        buttons = 0
        drag = nil
        pressed = nil
    }

    /// Makes the desktop another size.
    func resize(to size: CGSize, scalePercent: Int) {
        guard size.width >= 1, size.height >= 1,
              canvas.width != Int(size.width) || canvas.height != Int(size.height)
                || Int((canvas.scale * 100).rounded()) != scalePercent else { return }
        canvas = Self.canvas(size, scalePercent: scalePercent)
        hasNewSize = true
        menu = nil
        sentPointer = nil
        if isAsArranged {
            arrange()
        } else {
            windows = windows.map { Window(program: $0.program, frame: fitted($0.frame, for: $0.program)) }
            putAway = putAway.map { Window(program: $0.program, frame: fitted($0.frame, for: $0.program)) }
            layOutText()
        }
        changed?()
    }

    func takeUpdate() -> Update {
        var update = Update()
        let whole = canvas.aligned(canvas.bounds)
        if hasNewSize {
            hasNewSize = false
            update.size = (canvas.width, canvas.height)
            dirty = [whole]
        }
        for region in Self.merged(dirty.map(canvas.aligned)) where !region.isEmpty {
            update.pieces.append(canvas.redraw(region) { draw(region, in: $0) })
        }
        dirty = []
        if pointerShape != sentPointer {
            sentPointer = pointerShape
            // Its picture is another one at another scale.
            let id = pointerShape.rawValue << 16 | UInt32((canvas.scale * 100).rounded())
            update.pointer = (id, pointerShape.picture(scale: canvas.scale))
        }
        (update.copied, copied) = (copied, nil)
        return update
    }

    /// Fewer and larger ones for those that are over one another, or many.
    static func merged(_ regions: [CGRect]) -> [CGRect] {
        var result: [CGRect] = []
        for region in regions {
            var region = region
            while let index = result.firstIndex(where: { $0.intersects(region) }) {
                region = region.union(result.remove(at: index))
            }
            result.append(region)
        }
        return result.count > 6 ? [result.reduce(.null) { $0.union($1) }] : result
    }

    /// Has a part of the desktop drawn again.
    func redraw(_ rect: CGRect) {
        dirty.append(rect)
        changed?()
    }

    func redraw(_ program: Program) {
        if let window = window(program) { redraw(window.frame.insetBy(dx: -8, dy: -8)) }
    }

    func redrawAll() { redraw(canvas.bounds) }

    // MARK: Windows

    func window(_ program: Program) -> Window? { windows.first { $0.program == program } }

    /// Where windows go.
    var room: CGRect {
        let bounds = canvas.bounds
        let top: CGFloat = bounds.height < 520 ? 8 : 68
        return CGRect(
            x: 8, y: top, width: max(120, bounds.width - 16),
            height: max(120, launcher.minY - 8 - top))
    }

    /// The row of buttons that open the programs.
    var launcher: CGRect {
        let bounds = canvas.bounds
        let width = min(bounds.width - 16, 440)
        return CGRect(x: bounds.midX - width / 2, y: bounds.maxY - 82, width: width, height: 74)
    }

    func launcherButton(_ program: Program) -> CGRect {
        let width = launcher.width / CGFloat(Program.allCases.count)
        return CGRect(
            x: launcher.minX + CGFloat(program.rawValue) * width, y: launcher.minY,
            width: width, height: launcher.height)
    }

    private func fitted(_ frame: CGRect, for program: Program) -> CGRect {
        let room = room
        let width = min(program.size.width, room.width), height = min(program.size.height, room.height)
        return CGRect(
            x: min(max(frame.minX, room.minX), room.maxX - width),
            y: min(max(frame.minY, room.minY), room.maxY - height),
            width: width, height: height)
    }

    /// Opens as many of the programs as there is room for, side by side.
    private func arrange() {
        let room = room
        let columns = max(1, Int(room.width / 360)), rows = max(1, Int(room.height / 300))
        let cell = CGSize(width: room.width / CGFloat(columns), height: room.height / CGFloat(rows))
        func place(_ program: Program, column: Int, row: Int, rows: Int = 1) -> Window {
            let size = CGSize(
                width: min(program.size.width, cell.width - 8),
                height: min(program.size.height, cell.height * CGFloat(rows) - 8))
            return Window(program: program, frame: CGRect(
                x: room.minX + (CGFloat(column) + 0.5) * cell.width - size.width / 2,
                y: room.minY + (CGFloat(row) + CGFloat(rows) / 2) * cell.height - size.height / 2,
                width: size.width, height: size.height))
        }
        // The welcome has the first column to itself, where there are others.
        let others = Program.allCases.dropFirst().prefix(columns > 1 ? (columns - 1) * rows : rows - 1)
        windows = others.enumerated().reversed().map { index, program in
            columns > 1
                ? place(program, column: 1 + index / rows, row: index % rows)
                : place(program, column: 0, row: index + 1)
        } + [place(.welcome, column: 0, row: 0, rows: columns > 1 ? rows : 1)]
        layOutText()
    }

    func open(_ program: Program) {
        if !putAway.isEmpty { showDesktop() }
        if window(program) == nil {
            isAsArranged = false
            let room = room
            // A little further along than the last, so that it can be seen.
            let step = CGFloat(windows.count % 4) * 22
            windows.insert(Window(program: program, frame: fitted(
                CGRect(
                    x: room.midX - program.size.width / 2 + step, y: room.minY + step,
                    width: program.size.width, height: program.size.height),
                for: program)), at: 0)
            layOutText()
        }
        bringForward(program)
    }

    private func bringForward(_ program: Program) {
        guard let index = windows.firstIndex(where: { $0.program == program }) else { return }
        // The title of the one that was in front looks different, too.
        for window in [windows[index], windows.last].compactMap(\.self) { redraw(window.program) }
        windows.append(windows.remove(at: index))
    }

    private func close(_ program: Program) {
        guard windows.contains(where: { $0.program == program }) else { return }
        redraw(program)
        windows.removeAll { $0.program == program }
        isAsArranged = false
        if program == .music, playing?.sound == .tune { stopPlaying() }
        if program == .recorder {
            stopRecording()
            if playing?.sound == .recording { stopPlaying() }
        }
        if let front = windows.last { redraw(front.program) }
    }

    private func showDesktop() {
        (windows, putAway) = (putAway, windows)
        redrawAll()
    }

    /// Breaks the text into lines again: it is another text, or there is
    /// another width for it.
    private func layOutText() {
        if let window = window(.notes) {
            notesText = DemoText(notes.text, DemoLook.writing, width: window.content.width - 28)
        }
        if let window = window(.welcome) {
            welcomeText = DemoWelcome.pieces(width: window.content.width - 36)
        }
        for program in [Program.notes, .welcome] { scroll(program, by: 0) }
    }

    /// How tall everything in a window is, for those that scroll.
    private func contentHeight(_ program: Program) -> CGFloat {
        switch program {
        case .notes: notesText.height + 28
        case .welcome: (welcomeText.last.map { $0.top + $0.text.height } ?? 0) + 18
        default: 0
        }
    }

    private func scroll(_ program: Program, by delta: CGFloat) {
        guard let window = window(program) else { return }
        let most = max(0, contentHeight(program) - window.content.height)
        let before = scrolled[program, default: 0]
        scrolled[program] = min(max(0, before - delta), most)
        if scrolled[program] != before { redraw(window.content) }
    }

    // MARK: The pointer

    /// - Parameters:
    ///   - buttons: Which are down, in RFB's bits: 1 the left one, 4 the
    ///     right one.
    ///   - x: In pixels, as `y`.
    func pointer(buttons: UInt8, x: Int, y: Int, at time: ContinuousClock.Instant = .now) {
        let point = CGPoint(x: (CGFloat(x) + 0.5) / canvas.scale, y: (CGFloat(y) + 0.5) / canvas.scale)
        let before = self.buttons
        self.buttons = buttons
        if buttons & 1 != 0, before & 1 != 0 { drag(to: point) }
        if buttons & 1 != 0, before & 1 == 0 { press(at: point, time) }
        if buttons & 1 == 0, before & 1 != 0 { release(at: point) }
        if buttons & 4 != 0, before & 4 == 0 { openMenu(at: point) }
        guard drag == nil else { return }
        let shape: DemoPointer = switch target(at: point) {
        case .content(.notes): .text
        case .content(.sketch): .cross
        default: .arrow
        }
        if shape != pointerShape {
            pointerShape = shape
            changed?()
        }
    }

    func target(at point: CGPoint) -> Target {
        if let menu {
            let entry = menu.entries.indices.first { menuEntry($0).contains(point) }
            return .menu(entry.map { menu.entries[$0] })
        }
        if let window = windows.last(where: { $0.frame.contains(point) }) {
            if window.close.contains(point) { return .close(window.program) }
            if window.title.contains(point) { return .title(window.program) }
            if let button = window.buttons.first(where: { $0.frame.contains(point) }) { return .button(button.button) }
            return .content(window.program)
        }
        if let program = Program.allCases.first(where: { launcherButton($0).contains(point) }) {
            return .launcher(program)
        }
        return .background
    }

    private func press(at point: CGPoint, _ time: ContinuousClock.Instant) {
        var count = 1
        if let lastPress, time - lastPress.time < .milliseconds(450),
           hypot(lastPress.at.x - point.x, lastPress.at.y - point.y) < 12 {
            count = lastPress.count + 1
        }
        lastPress = (point, time, count)

        let target = target(at: point)
        pressed = target
        if case .menu = target {
            redrawMenu()
            return
        }
        if let window = windows.last(where: { $0.frame.contains(point) }) {
            bringForward(window.program)
            switch target {
            case .title:
                drag = .window(CGSize(width: point.x - window.frame.minX, height: point.y - window.frame.minY))
            case .content(.notes):
                let index = notesText.index(at: inNotes(point, window))
                switch count {
                case 1:
                    notes.move(to: index, selecting: held.contains(Keysym.shiftLeft) || held.contains(Keysym.shiftRight))
                    drag = .text
                case 2: notes.selectWord(at: index)
                default: notes.selectParagraph(at: index)
                }
            case .content(.sketch) where window.paper.contains(point):
                draw(to: point, in: window, isNew: true)
                drag = .stroke
            default: break
            }
            redraw(window.program)
        } else {
            redraw(launcher)
        }
    }

    private func drag(to point: CGPoint) {
        switch drag {
        case .window(let offset):
            guard let window = windows.last else { return }
            isAsArranged = false
            redraw(window.program)
            let frame = CGRect(
                origin: CGPoint(x: point.x - offset.width, y: point.y - offset.height), size: window.frame.size)
            windows[windows.count - 1].frame = fitted(frame, for: window.program)
            redraw(window.program)
        case .text:
            guard let window = window(.notes) else { return }
            notes.move(to: notesText.index(at: inNotes(point, window)), selecting: true)
            showCaret()
            redraw(window.content)
        case .stroke:
            guard let window = window(.sketch) else { return }
            draw(to: point, in: window, isNew: false)
        case nil: break
        }
    }

    private func release(at point: CGPoint) {
        let target = target(at: point)
        defer {
            drag = nil
            pressed = nil
        }
        if case .menu(let entry) = pressed {
            redrawMenu()
            menu = nil
            if let entry, target == .menu(entry) { choose(entry) }
            return
        }
        if case .launcher = pressed { redraw(launcher) }
        guard drag == nil, target == pressed else {
            if let front = windows.last { redraw(front.program) }
            return
        }
        switch target {
        case .launcher(let program): open(program)
        case .close(let program): close(program)
        case .button(let button): press(button)
        default: break
        }
    }

    private func press(_ button: Button) {
        switch button {
        case .color(let color): self.color = color
        case .clear: strokes = []
        case .play: playing?.sound == .tune ? stopPlaying() : play(.tune)
        case .record: isRecording ? stopRecording() : startRecording()
        case .playBack: playing?.sound == .recording ? stopPlaying() : play(.recording)
        }
        if let front = windows.last { redraw(front.program) }
    }

    /// Where a point is in the text of Notes.
    private func inNotes(_ point: CGPoint, _ window: Window) -> CGPoint {
        CGPoint(
            x: point.x - window.content.minX - 14,
            y: point.y - window.content.minY - 14 + scrolled[.notes, default: 0])
    }

    private func draw(to point: CGPoint, in window: Window, isNew: Bool) {
        let paper = window.paper
        let place = CGPoint(x: point.x - paper.minX, y: point.y - paper.minY)
        if isNew || strokes.isEmpty {
            strokes.append(Stroke(color: color, points: [place]))
        } else if let last = strokes[strokes.count - 1].points.last, last != place {
            strokes[strokes.count - 1].points.append(place)
        }
        // Whoever draws on and on loses what was drawn first.
        while strokes.reduce(0, { $0 + $1.points.count }) > 20_000, strokes.count > 1 { strokes.removeFirst() }
        let ends = strokes[strokes.count - 1].points.suffix(2).map { CGRect(origin: $0, size: .zero) }
        let changed = ends.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -4, dy: -4)
        redraw(changed.offsetBy(dx: paper.minX, dy: paper.minY).intersection(paper))
    }

    func scroll(_ event: AppleScrollEvent) {
        let point = CGPoint(x: CGFloat(event.x) / canvas.scale, y: CGFloat(event.y) / canvas.scale)
        guard menu == nil, let window = windows.last(where: { $0.frame.contains(point) }) else { return }
        // A trackpad and a finger say how far, and a wheel how many notches.
        let isExact = event.flags.contains(.continuous)
        scroll(window.program, by: isExact ? CGFloat(event.pointDeltaY) : CGFloat(event.deltaY) * 36)
    }

    // MARK: The menu

    private func openMenu(at point: CGPoint) {
        if menu != nil { redrawMenu() }
        menu = nil
        let entries: [MenuEntry]
        switch target(at: point) {
        case .content(.notes):
            bringForward(.notes)
            entries = [.cut, .copy, .paste, .selectAll]
        case .background: entries = [.changeBackground]
        default: return
        }
        let size = CGSize(width: Self.menuWidth, height: CGFloat(entries.count) * Self.menuEntryHeight + 12)
        let bounds = canvas.bounds
        menu = (CGPoint(
            x: max(4, min(point.x, bounds.maxX - size.width - 4)),
            y: max(4, min(point.y, bounds.maxY - size.height - 4))), entries)
        redrawMenu()
    }

    static let menuWidth: CGFloat = 200
    static let menuEntryHeight: CGFloat = 36

    func menuEntry(_ index: Int) -> CGRect {
        guard let menu else { return .null }
        return CGRect(
            x: menu.at.x, y: menu.at.y + 6 + CGFloat(index) * Self.menuEntryHeight,
            width: Self.menuWidth, height: Self.menuEntryHeight)
    }

    var menuFrame: CGRect {
        guard let menu else { return .null }
        return CGRect(
            x: menu.at.x, y: menu.at.y, width: Self.menuWidth,
            height: CGFloat(menu.entries.count) * Self.menuEntryHeight + 12)
    }

    private func redrawMenu() { redraw(menuFrame.insetBy(dx: -8, dy: -8)) }

    func canChoose(_ entry: MenuEntry) -> Bool {
        switch entry {
        case .cut, .copy: !notes.selection.isEmpty
        case .paste: !clipboard.isEmpty
        case .selectAll: !notes.text.isEmpty
        case .changeBackground: true
        }
    }

    private func choose(_ entry: MenuEntry) {
        guard canChoose(entry) else { return }
        switch entry {
        case .cut:
            copy()
            change { $0.delete() }
        case .copy: copy()
        case .paste: change { [clipboard] in $0.insert(clipboard) }
        case .selectAll: change { $0.selectAll() }
        case .changeBackground:
            background = (background + 1) % DemoLook.backgrounds.count
            redrawAll()
        }
    }

    // MARK: The clipboard

    /// Text was copied on the device this is shown on.
    func setClipboard(_ text: String) { clipboard = text }

    private func copy() {
        guard !notes.selection.isEmpty else { return }
        clipboard = notes.selectedText
        copied = clipboard
        changed?()
    }

    // MARK: Keys

    func key(_ keysym: UInt32, isDown: Bool, at time: ContinuousClock.Instant = .now) {
        if Keysym.isModifier(keysym) {
            if isDown { held.insert(keysym) } else { held.remove(keysym) }
            return
        }
        guard isDown else { return }
        let holdsShift = isHeld(Keysym.shiftLeft, Keysym.shiftRight)
        let holdsControl = isHeld(Keysym.controlLeft, Keysym.controlRight)
        let holdsCommand = isHeld(Keysym.superLeft, Keysym.superRight)
        let holdsAlt = isHeld(Keysym.altLeft, Keysym.altRight, Keysym.metaLeft, Keysym.metaRight)
        let character = Keysym.scalar(of: keysym).map(String.init)

        if holdsControl || holdsCommand || holdsAlt || (character == nil && !Self.writes(keysym)) {
            let modifiers = [(holdsControl, "Ctrl"), (holdsAlt, "Alt"), (holdsShift, "Shift"), (holdsCommand, "Super")]
            show(modifiers.filter(\.0).map(\.1) + [Self.name(of: keysym)], at: time)
        }
        if keysym == Keysym.escape, menu != nil {
            redrawMenu()
            menu = nil
            return
        }
        switch (character?.lowercased(), keysym) {
        case (_, Keysym.tab) where holdsAlt:
            if windows.count > 1, let last = windows.first { bringForward(last.program) }
        case (_, Keysym.function(4)) where holdsAlt:
            if let front = windows.last { close(front.program) }
        case ("d", _) where holdsCommand && !holdsControl && !holdsAlt: showDesktop()
        case ("c", _) where holdsControl || holdsCommand: copy()
        case ("x", _) where holdsControl || holdsCommand: choose(.cut)
        case ("v", _) where holdsControl || holdsCommand: change { [clipboard] in $0.insert(clipboard) }
        case ("a", _) where holdsControl || holdsCommand: change { $0.selectAll() }
        case ("z", _) where holdsControl || holdsCommand: change { $0.undo() }
        case (_, Keysym.home) where holdsControl: move(.start, selecting: holdsShift)
        case (_, Keysym.end) where holdsControl: move(.end, selecting: holdsShift)
        case (_?, _):
            guard let character, !holdsControl, !holdsCommand, !holdsAlt else { return }
            // Whoever just begins to write means to write.
            if windows.last?.program != .notes { open(.notes) }
            change { $0.insert(character) }
        default: edit(with: keysym, selecting: holdsShift)
        }
    }

    private func isHeld(_ keys: UInt32...) -> Bool { !held.isDisjoint(with: keys) }

    /// What the keys do that type nothing.
    private func edit(with keysym: UInt32, selecting: Bool) {
        switch keysym {
        case Keysym.returnKey, Keysym.keypadEnter: change { $0.insert("\n") }
        case Keysym.tab: change { $0.insert("\t") }
        case Keysym.backspace: change { $0.delete() }
        case Keysym.delete: change { $0.delete(forward: true) }
        case Keysym.left: move(.left, selecting: selecting)
        case Keysym.right: move(.right, selecting: selecting)
        case Keysym.up: move(.up, selecting: selecting)
        case Keysym.down: move(.down, selecting: selecting)
        case Keysym.home: move(.lineStart, selecting: selecting)
        case Keysym.end: move(.lineEnd, selecting: selecting)
        case Keysym.pageUp, Keysym.pageDown:
            guard let front = windows.last else { return }
            scroll(front.program, by: front.content.height * (keysym == Keysym.pageUp ? 0.9 : -0.9))
        default: break
        }
    }

    /// Those of them that writing takes, which are not worth pointing out.
    private static func writes(_ keysym: UInt32) -> Bool {
        [Keysym.returnKey, Keysym.keypadEnter, Keysym.tab, Keysym.backspace, Keysym.delete,
         Keysym.left, Keysym.right, Keysym.up, Keysym.down].contains(keysym)
    }

    private static func name(of keysym: UInt32) -> String {
        if keysym == Keysym.space { return SpecialKey.space.title }
        if let scalar = Keysym.scalar(of: keysym) { return String(scalar).uppercased() }
        if (Keysym.f1..<Keysym.f1 + 24).contains(keysym) { return "F\(keysym - Keysym.f1 + 1)" }
        return SpecialKey.allCases.first { $0.keysym == keysym }?.title ?? "?"
    }

    /// Edits what is written in Notes, if that is where keys go.
    private func change(_ edit: (inout DemoNotes) -> Void) {
        guard windows.last?.program == .notes, let window = window(.notes) else { return }
        let before = notes.text
        edit(&notes)
        if notes.text != before {
            notesText = DemoText(notes.text, DemoLook.writing, width: window.content.width - 28)
        }
        showCaret()
        redraw(window.content)
    }

    private func move(_ step: DemoNotes.Step, selecting: Bool) {
        change { [notesText] in $0.move(step, selecting: selecting, in: notesText) }
    }

    /// Scrolls Notes to where the next character goes.
    private func showCaret() {
        guard let window = window(.notes) else { return }
        let caret = notesText.caret(at: notes.caret)
        let top = scrolled[.notes, default: 0]
        if caret.minY < top {
            scroll(.notes, by: top - caret.minY)
        } else if caret.maxY + 28 > top + window.content.height {
            scroll(.notes, by: top + window.content.height - caret.maxY - 28)
        }
    }

    private func show(_ names: [String], at time: ContinuousClock.Instant) {
        redraw(keysFrame)
        keysShown = (names, time + .seconds(2))
        redraw(keysFrame)
    }

    /// Where the keys are shown.
    var keysFrame: CGRect {
        let bounds = canvas.bounds
        return CGRect(x: bounds.minX, y: 8, width: bounds.width, height: 48)
    }

    // MARK: Time

    /// Goes by the clock for what moves by itself: often while something is
    /// heard, and otherwise as the mark in Notes goes on and off.
    func keepTime() {
        clock?.cancel()
        guard changed != nil else { return }
        let pace: Duration = playing != nil || isRecording ? .milliseconds(40) : .milliseconds(530)
        clock = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: pace) } catch { return }
                await self?.tick()
            }
        }
    }

    /// Whether the mark in Notes is to be seen just now.
    var showsCaret: Bool {
        guard playing == nil, !isRecording else { return true }
        return ((ContinuousClock.now - began) / .milliseconds(1060)).truncatingRemainder(dividingBy: 1) < 0.5
    }

    func tick(at time: ContinuousClock.Instant = .now) {
        sound(until: time)
        if let keysShown, keysShown.until <= time {
            self.keysShown = nil
            redraw(keysFrame)
        }
        if playing == nil, !isRecording, let window = windows.last, window.program == .notes {
            let caret = notesText.caret(at: notes.caret)
            redraw(caret.offsetBy(
                dx: window.content.minX + 14, dy: window.content.minY + 14 - scrolled[.notes, default: 0]))
        }
    }
}
