import CoreGraphics
import ImageIO
import Foundation
import RDP
import RFBProtocol
import Synchronization
import Testing
@testable import OpenScreensCore

/// The computer that is in the app: what its programs do with what a session
/// sends them, and what it is sent back.
@Suite struct DemoMachineTests {

    /// A machine with a desktop of so many points, at two pixels to each.
    private static func machine(_ size: CGSize = CGSize(width: 1280, height: 800)) async -> DemoMachine {
        let machine = DemoMachine()
        await machine.resize(to: CGSize(width: size.width * 2, height: size.height * 2), scalePercent: 200)
        _ = await machine.show {}
        return machine
    }

    private func click(_ machine: DemoMachine, _ point: CGPoint, buttons: UInt8 = 1, times: Int = 1) async {
        for _ in 0..<times {
            await machine.pointer(buttons: buttons, x: Int(point.x * 2), y: Int(point.y * 2))
            await machine.pointer(buttons: 0, x: Int(point.x * 2), y: Int(point.y * 2))
        }
    }

    private func type(_ text: String, on machine: DemoMachine) async {
        for keysym in Keysym.keysyms(for: text) {
            await machine.key(keysym, isDown: true)
            await machine.key(keysym, isDown: false)
        }
    }

    private func press(_ keysym: UInt32, holding modifiers: UInt32..., on machine: DemoMachine) async {
        for modifier in modifiers { await machine.key(modifier, isDown: true) }
        await machine.key(keysym, isDown: true)
        await machine.key(keysym, isDown: false)
        for modifier in modifiers.reversed() { await machine.key(modifier, isDown: false) }
    }

    /// A session that connects again leaves the old connection as it opens the
    /// new one, and either may be first.
    @Test func itIsHiddenOnlyByWhoeverItIsShownTo() async {
        let machine = DemoMachine()
        let told = Mutex(0)
        let old = await machine.show {}
        let new = await machine.show { told.withLock { $0 += 1 } }
        await machine.hide(old)
        await type("a", on: machine)
        let count = told.withLock { $0 }
        #expect(count > 0)
        await machine.hide(new)
        await type("b", on: machine)
        #expect(told.withLock { $0 } == count)
    }

    // MARK: Writing

    @Test func whatIsTypedIsWrittenInNotes() async {
        let machine = await Self.machine()
        await type("Merhaba 👋🏽 dünya\nikinci satır", on: machine)
        #expect(await machine.notes.text == "Merhaba 👋🏽 dünya\nikinci satır")
        #expect(await machine.windows.last?.program == .notes)
        // One key takes the whole of a character, however it is made up.
        await press(Keysym.home, holding: Keysym.controlLeft, on: machine)
        for _ in 0..<9 { await press(Keysym.right, on: machine) }
        await press(Keysym.backspace, on: machine)
        #expect(await machine.notes.text == "Merhaba  dünya\nikinci satır")
    }

    @Test(arguments: [Keysym.controlLeft, Keysym.superLeft])
    func textIsCopiedAndPastedBothWays(modifier: UInt32) async {
        let machine = await Self.machine()
        await type("one two", on: machine)
        await press(Keysym.left, holding: Keysym.controlLeft, Keysym.shiftLeft, on: machine)
        await press(Keysym.home, on: machine)
        for _ in 0..<3 { await press(Keysym.right, holding: Keysym.shiftLeft, on: machine) }
        #expect(await machine.notes.selectedText == "one")
        _ = await machine.takeUpdate()
        await press(Keysym.character("c"), holding: modifier, on: machine)
        #expect(await machine.takeUpdate().copied == "one")
        #expect(await machine.takeUpdate().copied == nil)

        await machine.setClipboard("from the phone")
        await press(Keysym.character("v"), holding: modifier, on: machine)
        #expect(await machine.notes.text == "from the phone two")
        await press(Keysym.character("z"), holding: modifier, on: machine)
        #expect(await machine.notes.text == "one two")
        await press(Keysym.character("a"), holding: modifier, on: machine)
        await press(Keysym.character("x"), holding: modifier, on: machine)
        #expect(await machine.notes.text.isEmpty)
        #expect(await machine.takeUpdate().copied == "one two")
    }

    @Test func wordsAndLinesAreSelectedWithThePointer() async throws {
        let machine = await Self.machine()
        await type("first word\nsecond", on: machine)
        let content = try #require(await machine.window(.notes)).content
        let word = CGPoint(x: content.minX + 70, y: content.minY + 24)
        await click(machine, word, times: 2)
        #expect(await machine.notes.selectedText == "word")
        await click(machine, word)
        #expect(await machine.notes.selectedText == "first word\n")
    }

    @Test func aRightClickOpensAMenu() async throws {
        let machine = await Self.machine()
        await type("something", on: machine)
        let content = try #require(await machine.window(.notes)).content
        await click(machine, CGPoint(x: content.midX, y: content.midY), buttons: 4)
        #expect(await machine.menu?.entries == [.cut, .copy, .paste, .selectAll])
        let entry = await machine.menuEntry(3)
        await click(machine, CGPoint(x: entry.midX, y: entry.midY))
        #expect(await machine.menu == nil)
        #expect(await machine.notes.selectedText == "something")
        // Nothing has been copied yet that could be pasted.
        #expect(await !machine.canChoose(.paste))
    }

    // MARK: Windows

    @Test func windowsAreDraggedClosedAndOpened() async throws {
        let machine = await Self.machine()
        #expect(await machine.windows.count == 5)
        let window = try #require(await machine.window(.sketch))
        let grip = CGPoint(x: window.title.midX, y: window.title.midY)
        await machine.pointer(buttons: 1, x: Int(grip.x * 2), y: Int(grip.y * 2))
        await machine.pointer(buttons: 1, x: Int(grip.x * 2) - 60, y: Int(grip.y * 2) - 40)
        await machine.pointer(buttons: 0, x: Int(grip.x * 2) - 60, y: Int(grip.y * 2) - 40)
        let moved = try #require(await machine.windows.last)
        #expect(moved.program == .sketch)
        #expect(moved.frame.minX == window.frame.minX - 30)
        #expect(moved.frame.minY == window.frame.minY - 20)

        await click(machine, CGPoint(x: moved.close.midX, y: moved.close.midY))
        #expect(await machine.window(.sketch) == nil)
        let button = await machine.launcherButton(.sketch)
        await click(machine, CGPoint(x: button.midX, y: button.midY))
        #expect(await machine.windows.last?.program == .sketch)

        await press(Keysym.function(4), holding: Keysym.altLeft, on: machine)
        #expect(await machine.window(.sketch) == nil)
        await press(Keysym.character("d"), holding: Keysym.superLeft, on: machine)
        #expect(await machine.windows.isEmpty)
        await press(Keysym.character("d"), holding: Keysym.superLeft, on: machine)
        #expect(await machine.windows.count == 4)
    }

    /// From a folded phone to a large display, with nothing left outside.
    @Test(arguments: [
        CGSize(width: 320, height: 420), CGSize(width: 402, height: 790), CGSize(width: 740, height: 360),
        CGSize(width: 834, height: 1150), CGSize(width: 1376, height: 1000), CGSize(width: 3000, height: 1600),
    ])
    func everythingFitsADesktopOfAnySize(size: CGSize) async {
        let machine = await Self.machine(size)
        for program in DemoMachine.Program.allCases { await machine.open(program) }
        for size in [size, CGSize(width: size.height, height: size.width)] {
            await machine.resize(to: CGSize(width: size.width * 2, height: size.height * 2), scalePercent: 200)
            let bounds = CGRect(origin: .zero, size: size)
            #expect(await bounds.contains(machine.launcher))
            for window in await machine.windows {
                #expect(bounds.contains(window.frame), "\(window.program) at \(window.frame)")
                #expect(await !window.frame.intersects(machine.launcher))
                #expect(window.buttons.allSatisfy { window.frame.contains($0.frame) })
            }
            let update = await machine.takeUpdate()
            #expect(update.size?.width == Int(size.width * 2) && update.size?.height == Int(size.height * 2))
        }
    }

    // MARK: What is sent

    @Test func onlyWhatChangedIsSent() async throws {
        let machine = await Self.machine()
        let first = await machine.takeUpdate()
        #expect(first.size?.width == 2560 && first.size?.height == 1600)
        #expect(first.pieces.count == 1)
        #expect(first.pieces.first?.1.count == 2560 * 1600 * 4)
        #expect(await machine.takeUpdate().pieces.isEmpty)

        let paper = try #require(await machine.window(.sketch)).paper
        await click(machine, CGPoint(x: paper.midX, y: paper.midY))
        _ = await machine.takeUpdate()
        await machine.pointer(buttons: 1, x: Int(paper.midX * 2), y: Int(paper.midY * 2))
        _ = await machine.takeUpdate()
        await machine.pointer(buttons: 1, x: Int(paper.midX * 2) + 40, y: Int(paper.midY * 2) + 10)
        let stroke = await machine.takeUpdate()
        #expect(stroke.size == nil)
        let piece = try #require(stroke.pieces.first)
        #expect(stroke.pieces.count == 1 && piece.0.width < 80 && piece.0.height < 50)
        #expect(piece.1.count == Int(piece.0.width) * Int(piece.0.height) * 4)
        // Ink on paper: the darkest is as dark as the ink, and it is not all.
        let blues = stride(from: 0, to: piece.1.count, by: 4).map { piece.1[$0] }
        #expect(try #require(blues.min()) < 60 && #require(blues.max()) > 240)
    }

    /// A part that was not drawn again would stay as it was, as the title of
    /// a window does that another one opens in front of.
    @Test func whatIsSentAddsUpToTheWholeDesktop() async throws {
        let machine = await Self.machine(CGSize(width: 402, height: 790))
        let width = 804
        var shown = Data(count: width * 1580 * 4)
        func check(_ step: Comment) async {
            let (update, whole) = await machine.updateAndEverything()
            for (rect, pixels) in update.pieces {
                let length = Int(rect.width) * 4
                for row in 0..<Int(rect.height) {
                    let from = pixels.startIndex + row * length
                    let to = ((Int(rect.y) + row) * width + Int(rect.x)) * 4
                    shown.replaceSubrange(to..<to + length, with: pixels[from..<from + length])
                }
            }
            // The colours of the background run into each other a little
            // differently in each piece. Every 37th byte is enough to see
            // a letter that is not as it should be.
            let isWrong = stride(from: 0, to: shown.count, by: 37).contains { abs(Int(whole[$0]) - Int(shown[$0])) > 2 }
            #expect(!isWrong, step)
        }
        await check("as it opens")
        // With something selected there is no mark that goes on and off.
        await type("some words", on: machine)
        await press(0x61, holding: Keysym.controlLeft, on: machine)
        await check("text is selected")
        for program in DemoMachine.Program.allCases.reversed() {
            let button = await machine.launcherButton(program)
            await click(machine, CGPoint(x: button.midX, y: button.midY))
            await check("\(program) comes to the front")
        }
        let desktop = CGPoint(x: 398, y: 60)
        await click(machine, desktop, buttons: 4)
        await check("a menu opens")
        await click(machine, CGPoint(x: 398, y: 20))
        await check("the menu closes")
        await machine.scroll(AppleScrollEvent(pointDeltaY: -40, flags: .continuous, x: 402, y: 600))
        #expect(await machine.scrolled[.welcome] == 40)
        await check("the text is scrolled")
        for program in DemoMachine.Program.allCases {
            let close = try #require(await machine.window(program)).close
            await click(machine, CGPoint(x: close.midX, y: close.midY))
            await check("\(program) is closed")
        }
    }

    /// What is drawn at the same time gets mixed up, see ``DemoCanvas``.
    @Test func onlyOneDrawsAtATime() async {
        let drawing = Mutex(0)
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    let canvas = DemoCanvas(width: 8, height: 8, scale: 1)
                    var isAlone = false
                    _ = canvas.redraw(canvas.bounds) { _ in
                        isAlone = drawing.withLock { $0 += 1; return $0 == 1 }
                        Thread.sleep(forTimeInterval: 0.01)
                        drawing.withLock { $0 -= 1 }
                    }
                    return isAlone
                }
            }
            for await isAlone in group { #expect(isAlone) }
        }
    }

    @Test func thePointerTellsWhatIsUnderIt() async throws {
        let machine = await Self.machine()
        #expect(await machine.takeUpdate().pointer?.id == DemoPointer.arrow.rawValue << 16 | 200)
        let notes = try #require(await machine.window(.notes)).content
        await machine.pointer(buttons: 0, x: Int(notes.midX * 2), y: Int(notes.midY * 2))
        let pointer = try #require(await machine.takeUpdate().pointer)
        #expect(pointer.id == DemoPointer.text.rawValue << 16 | 200)
        #expect(pointer.shape.width == 44 && pointer.shape.bgra.count == 44 * 48 * 4)
        #expect(await machine.takeUpdate().pointer == nil)
    }

    // MARK: Sound

    /// Notes down what is played, and hears what it is told to.
    private final class Devices: RDPSoundPlayer, RDPMicrophone {
        let played = Mutex<[(format: RDPSoundFormat, time: UInt16, sound: Data)]>([])
        let deliver = Mutex<(@Sendable (Data) -> Void)?>(nil)
        let answer: Bool

        init(mayRecord: Bool = true) { answer = mayRecord }

        func canPlay(_ format: RDPSoundFormat) -> Bool { true }
        func play(_ sound: Data, format: RDPSoundFormat, time: UInt16) -> Duration {
            played.withLock { $0.append((format, time, sound)) }
            return .zero
        }
        func pause() {}
        func canRecord(_ format: RDPSoundFormat) -> Bool { true }
        func start(
            format: RDPSoundFormat, samplesInPiece: Int, deliver: @escaping @Sendable (Data) -> Void
        ) async -> Bool {
            if answer { self.deliver.withLock { $0 = deliver } }
            return answer
        }
        func stop() { deliver.withLock { $0 = nil } }
    }

    @Test func theTuneIsHandedOverAsItIsDue() async {
        let machine = await Self.machine()
        let devices = Devices()
        await machine.use(player: devices, microphone: nil)
        let start = ContinuousClock.now
        await machine.play(.tune, at: start)
        for step in 0...25 { await machine.sound(until: start + .milliseconds(40 * step)) }
        let played = devices.played.withLock { $0 }
        // A second of it, and the next piece or two.
        #expect((26...28).contains(played.count))
        #expect(played.allSatisfy { $0.sound.count == 44_100 / 25 * 4 && $0.format.channels == 2 })
        #expect(zip(played, played.dropFirst()).allSatisfy { (39...41).contains($1.time &- $0.time) })
        // The app was out of sight for a minute, and nothing of it is made up for.
        await machine.sound(until: start + .seconds(61))
        #expect(devices.played.withLock { $0.count } <= played.count + 3)
        await machine.stopPlaying()
    }

    @Test func whatIsSaidIsPlayedBack() async throws {
        let machine = await Self.machine()
        let devices = Devices()
        await machine.use(player: devices, microphone: devices)
        await machine.startRecording()
        while await !machine.isRecording { await Task.yield() }
        let piece = Data((0..<1280).map { UInt8(truncatingIfNeeded: $0 * 7) })
        let deliver = try #require(devices.deliver.withLock { $0 })
        for _ in 0..<10 { deliver(piece) }
        while await machine.recording.count < 12_800 { await Task.yield() }
        #expect(await machine.loudness.count == 10)
        await machine.stopRecording()
        #expect(await machine.recorder == .full)
        #expect(devices.deliver.withLock { $0 == nil })

        let start = ContinuousClock.now
        await machine.play(.recording, at: start)
        for step in 0...20 { await machine.sound(until: start + .milliseconds(40 * step)) }
        #expect(devices.played.withLock { $0.map(\.sound).reduce(Data(), +) } == (0..<10).reduce(Data()) { all, _ in all + piece })
        #expect(await machine.playing == nil)
    }

    @Test func aMicrophoneThatMayNotBeUsedIsSaidToBe() async {
        let machine = await Self.machine()
        await machine.use(player: nil, microphone: Devices(mayRecord: false))
        await machine.startRecording()
        while await machine.recorder == .asking { await Task.yield() }
        #expect(await machine.recorder == .refused)
        // And one that was turned off in the settings is not asked for.
        await machine.use(player: nil, microphone: nil)
        await machine.startRecording()
        #expect(await machine.recorder == .refused)
    }

    /// No click where one round ends and the next begins, and never as loud
    /// as to be cut off.
    @Test func theTuneGoesRoundWithoutASeam() {
        let tune = DemoTune()
        func values(_ from: Int, _ count: Int) -> [Int] {
            let data = tune.samples(from: from, count: count)
            return stride(from: 0, to: data.count, by: 2).map {
                Int(Int16(bitPattern: UInt16(data[$0]) | UInt16(data[$0 + 1]) << 8))
            }
        }
        let seam = values(tune.length - 400, 800)
        let steps = zip(seam, seam.dropFirst(2)).map { abs($0 - $1) }
        #expect(steps.max() ?? 0 < 4_000)
        // Two pieces are the same as one of both.
        #expect(values(tune.length - 400, 400) + values(tune.length, 400) == seam)
        let loudest = stride(from: 0, to: tune.length, by: 44_100).map { values($0, 4_410).map(abs).max() ?? 0 }.max() ?? 0
        #expect((8_000..<32_767).contains(loudest))
        #expect(tune.levels(at: 1_000).contains { $0 > 0.3 })
        #expect(tune.levels(at: 1_000).allSatisfy { (0...1).contains($0) })
    }
}

private extension DemoMachine {
    /// What is sent, and the desktop as it is by then, all of it drawn at
    /// once. The keys that are shown may go away at any moment after.
    func updateAndEverything() -> (Update, Data) {
        (takeUpdate(), canvas.redraw(canvas.aligned(canvas.bounds)) { draw(canvas.bounds, in: $0) }.1)
    }
}
