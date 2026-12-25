import CoreGraphics
import Foundation

/// The text of the demo computer's Notes: what is written, what of it is
/// selected, and where the next character goes.
struct DemoNotes {
    private(set) var text = ""
    /// Where a selection was begun, and where it has got to. The two are the
    /// same while nothing is selected.
    private(set) var anchor = 0
    private(set) var caret = 0

    private var before: [(text: String, anchor: Int, caret: Int)] = []

    /// More than this is not written: all of it is laid out again with every
    /// character.
    static let mostCharacters = 20_000

    enum Step { case left, right, up, down, lineStart, lineEnd, start, end }

    var selection: Range<Int> { min(anchor, caret)..<max(anchor, caret) }
    var selectedText: String { string.substring(with: NSRange(selection)) }

    private var string: NSString { text as NSString }

    // MARK: Writing

    /// Writes in place of what is selected.
    mutating func insert(_ new: String) {
        let room = Self.mostCharacters - (string.length - selection.count)
        guard !new.isEmpty, (new as NSString).length <= room else { return }
        replace(selection, with: new)
    }

    /// Takes away what is selected, or the character on one side.
    mutating func delete(forward: Bool = false) {
        var range = selection
        if range.isEmpty {
            range = forward ? caret..<after(caret) : (before(caret)..<caret)
        }
        guard !range.isEmpty else { return }
        replace(range, with: "")
    }

    private mutating func replace(_ range: Range<Int>, with new: String) {
        before.append((text, anchor, caret))
        if before.count > 200 { before.removeFirst() }
        text = string.replacingCharacters(in: NSRange(range), with: new)
        caret = range.lowerBound + (new as NSString).length
        anchor = caret
    }

    mutating func undo() {
        guard let last = before.popLast() else { return }
        (text, anchor, caret) = last
    }

    // MARK: Moving

    /// Moves to a place, and selects what is on the way when `selecting`.
    mutating func move(to index: Int, selecting: Bool = false) {
        caret = whole(index)
        if !selecting { anchor = caret }
    }

    mutating func move(_ step: Step, selecting: Bool = false, in layout: DemoText) {
        let place = layout.caret(at: caret)
        let target = switch step {
        // Without selecting, what is selected is left at the side moved to.
        case .left: selecting || selection.isEmpty ? before(caret) : selection.lowerBound
        case .right: selecting || selection.isEmpty ? after(caret) : selection.upperBound
        case .up: place.minY <= 0 ? 0 : layout.index(at: CGPoint(x: place.minX, y: place.midY - layout.lineHeight))
        case .down: layout.index(at: CGPoint(x: place.minX, y: place.midY + layout.lineHeight))
        case .lineStart: layout.index(at: CGPoint(x: 0, y: place.midY))
        case .lineEnd: layout.index(at: CGPoint(x: CGFloat.greatestFiniteMagnitude, y: place.midY))
        case .start: 0
        case .end: string.length
        }
        move(to: target, selecting: selecting)
    }

    mutating func selectAll() {
        (anchor, caret) = (0, string.length)
    }

    mutating func selectWord(at index: Int) {
        var word = NSRange(location: whole(index), length: 0)
        string.enumerateSubstrings(
            in: string.paragraphRange(for: word), options: .byWords
        ) { _, range, _, stop in
            guard NSLocationInRange(index, range) || index == NSMaxRange(range) else { return }
            word = range
            stop.pointee = true
        }
        (anchor, caret) = (word.location, NSMaxRange(word))
    }

    mutating func selectParagraph(at index: Int) {
        let paragraph = string.paragraphRange(for: NSRange(location: whole(index), length: 0))
        (anchor, caret) = (paragraph.location, NSMaxRange(paragraph))
    }

    // A character may be several of what `NSString` counts.

    private func before(_ index: Int) -> Int {
        index > 0 ? string.rangeOfComposedCharacterSequence(at: index - 1).location : 0
    }

    private func after(_ index: Int) -> Int {
        index < string.length ? NSMaxRange(string.rangeOfComposedCharacterSequence(at: index)) : string.length
    }

    /// The beginning of the character a place is in.
    private func whole(_ index: Int) -> Int {
        guard index > 0, index < string.length else { return min(max(0, index), string.length) }
        return string.rangeOfComposedCharacterSequence(at: index).location
    }
}
