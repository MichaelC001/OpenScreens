import Foundation

/// PC/AT scan codes: what an RDP server takes a key as.
public struct Scancode: Equatable, Hashable, Sendable {
    public var code: UInt8
    public var extended: Bool

    public init(_ code: UInt8, extended: Bool = false) {
        self.code = code
        self.extended = extended
    }

    /// The scan code of a key by the X11 keysym it is named with, for keys
    /// that do not type a character, and for the characters of a US keyboard.
    public static func forKeysym(_ keysym: UInt32) -> Scancode? {
        if let special = special[keysym] { return special }
        if keysym < 0x80, let scalar = Unicode.Scalar(keysym) {
            return usCharacters[Character(scalar).lowercased().first ?? Character(scalar)]
        }
        return nil
    }

    /// The scan code of the key at the place of a Mac key code.
    public static func forMacKeyCode(_ keyCode: UInt16) -> Scancode? {
        macKeyCodes[keyCode]
    }

    public static let pause = Scancode(0x45)

    static let special: [UInt32: Scancode] = [
        0xFF08: Scancode(0x0E),               // BackSpace
        0xFF09: Scancode(0x0F),               // Tab
        0xFE20: Scancode(0x0F),               // ISO_Left_Tab
        0xFF0D: Scancode(0x1C),               // Return
        0xFF1B: Scancode(0x01),               // Escape
        0xFF14: Scancode(0x46),               // Scroll_Lock
        0xFF61: Scancode(0x37, extended: true),   // Print
        0xFF63: Scancode(0x52, extended: true),   // Insert
        0xFFFF: Scancode(0x53, extended: true),   // Delete
        0xFF50: Scancode(0x47, extended: true),   // Home
        0xFF57: Scancode(0x4F, extended: true),   // End
        0xFF55: Scancode(0x49, extended: true),   // Page_Up
        0xFF56: Scancode(0x51, extended: true),   // Page_Down
        0xFF51: Scancode(0x4B, extended: true),   // Left
        0xFF52: Scancode(0x48, extended: true),   // Up
        0xFF53: Scancode(0x4D, extended: true),   // Right
        0xFF54: Scancode(0x50, extended: true),   // Down
        0xFF67: Scancode(0x5D, extended: true),   // Menu
        0xFF7F: Scancode(0x45),               // Num_Lock
        0xFFE5: Scancode(0x3A),               // Caps_Lock
        0xFFE1: Scancode(0x2A),               // Shift_L
        0xFFE2: Scancode(0x36),               // Shift_R
        0xFFE3: Scancode(0x1D),               // Control_L
        0xFFE4: Scancode(0x1D, extended: true),   // Control_R
        0xFFE7: Scancode(0x38),               // Meta_L, as Alt
        0xFFE8: Scancode(0x38, extended: true),   // Meta_R
        0xFFE9: Scancode(0x38),               // Alt_L
        0xFFEA: Scancode(0x38, extended: true),   // Alt_R
        0xFE03: Scancode(0x38, extended: true),   // ISO_Level3_Shift (AltGr)
        0xFFEB: Scancode(0x5B, extended: true),   // Super_L
        0xFFEC: Scancode(0x5C, extended: true),   // Super_R
        0x0020: Scancode(0x39),               // space
        // Keypad
        0xFF8D: Scancode(0x1C, extended: true),   // KP_Enter
        0xFFAF: Scancode(0x35, extended: true),   // KP_Divide
        0xFFAA: Scancode(0x37),               // KP_Multiply
        0xFFAD: Scancode(0x4A),               // KP_Subtract
        0xFFAB: Scancode(0x4E),               // KP_Add
        0xFFAE: Scancode(0x53),               // KP_Decimal
        0xFFBD: Scancode(0x59),               // KP_Equal
        0xFFB0: Scancode(0x52), 0xFFB1: Scancode(0x4F), 0xFFB2: Scancode(0x50),
        0xFFB3: Scancode(0x51), 0xFFB4: Scancode(0x4B), 0xFFB5: Scancode(0x4C),
        0xFFB6: Scancode(0x4D), 0xFFB7: Scancode(0x47), 0xFFB8: Scancode(0x48),
        0xFFB9: Scancode(0x49),
        // Function keys
        0xFFBE: Scancode(0x3B), 0xFFBF: Scancode(0x3C), 0xFFC0: Scancode(0x3D),
        0xFFC1: Scancode(0x3E), 0xFFC2: Scancode(0x3F), 0xFFC3: Scancode(0x40),
        0xFFC4: Scancode(0x41), 0xFFC5: Scancode(0x42), 0xFFC6: Scancode(0x43),
        0xFFC7: Scancode(0x44), 0xFFC8: Scancode(0x57), 0xFFC9: Scancode(0x58),
        0xFFCA: Scancode(0x64), 0xFFCB: Scancode(0x65), 0xFFCC: Scancode(0x66),
        0xFFCD: Scancode(0x67), 0xFFCE: Scancode(0x68), 0xFFCF: Scancode(0x69),
        0xFFD0: Scancode(0x6A), 0xFFD1: Scancode(0x6B), 0xFFD2: Scancode(0x6C),
        0xFFD3: Scancode(0x6D), 0xFFD4: Scancode(0x6E), 0xFFD5: Scancode(0x76),
        // Media keys
        0x1008FF11: Scancode(0x2E, extended: true),  // AudioLowerVolume
        0x1008FF12: Scancode(0x20, extended: true),  // AudioMute
        0x1008FF13: Scancode(0x30, extended: true),  // AudioRaiseVolume
        0x1008FF14: Scancode(0x22, extended: true),  // AudioPlay
        0x1008FF16: Scancode(0x10, extended: true),  // AudioPrev
        0x1008FF17: Scancode(0x19, extended: true),  // AudioNext
    ]

    static let usCharacters: [Character: Scancode] = {
        let rows: [(String, String, UInt8)] = [
            ("`", "~", 0x29), ("1", "!", 0x02), ("2", "@", 0x03), ("3", "#", 0x04),
            ("4", "$", 0x05), ("5", "%", 0x06), ("6", "^", 0x07), ("7", "&", 0x08),
            ("8", "*", 0x09), ("9", "(", 0x0A), ("0", ")", 0x0B), ("-", "_", 0x0C),
            ("=", "+", 0x0D), ("q", "Q", 0x10), ("w", "W", 0x11), ("e", "E", 0x12),
            ("r", "R", 0x13), ("t", "T", 0x14), ("y", "Y", 0x15), ("u", "U", 0x16),
            ("i", "I", 0x17), ("o", "O", 0x18), ("p", "P", 0x19), ("[", "{", 0x1A),
            ("]", "}", 0x1B), ("\\", "|", 0x2B), ("a", "A", 0x1E), ("s", "S", 0x1F),
            ("d", "D", 0x20), ("f", "F", 0x21), ("g", "G", 0x22), ("h", "H", 0x23),
            ("j", "J", 0x24), ("k", "K", 0x25), ("l", "L", 0x26), (";", ":", 0x27),
            ("'", "\"", 0x28), ("z", "Z", 0x2C), ("x", "X", 0x2D), ("c", "C", 0x2E),
            ("v", "V", 0x2F), ("b", "B", 0x30), ("n", "N", 0x31), ("m", "M", 0x32),
            (",", "<", 0x33), (".", ">", 0x34), ("/", "?", 0x35),
        ]
        var map: [Character: Scancode] = [" ": Scancode(0x39)]
        for (plain, shifted, code) in rows {
            map[Character(plain)] = Scancode(code)
            map[Character(shifted)] = Scancode(code)
        }
        return map
    }()

    /// macOS virtual key codes (`kVK_*`) to the PC key in the same place.
    static let macKeyCodes: [UInt16: Scancode] = [
        0x00: Scancode(0x1E), 0x01: Scancode(0x1F), 0x02: Scancode(0x20), 0x03: Scancode(0x21),
        0x04: Scancode(0x23), 0x05: Scancode(0x22), 0x06: Scancode(0x2C), 0x07: Scancode(0x2D),
        0x08: Scancode(0x2E), 0x09: Scancode(0x2F), 0x0A: Scancode(0x56), 0x0B: Scancode(0x30),
        0x0C: Scancode(0x10), 0x0D: Scancode(0x11), 0x0E: Scancode(0x12), 0x0F: Scancode(0x13),
        0x10: Scancode(0x15), 0x11: Scancode(0x14), 0x12: Scancode(0x02), 0x13: Scancode(0x03),
        0x14: Scancode(0x04), 0x15: Scancode(0x05), 0x16: Scancode(0x07), 0x17: Scancode(0x06),
        0x18: Scancode(0x0D), 0x19: Scancode(0x0A), 0x1A: Scancode(0x08), 0x1B: Scancode(0x0C),
        0x1C: Scancode(0x09), 0x1D: Scancode(0x0B), 0x1E: Scancode(0x1B), 0x1F: Scancode(0x18),
        0x20: Scancode(0x16), 0x21: Scancode(0x1A), 0x22: Scancode(0x17), 0x23: Scancode(0x19),
        0x24: Scancode(0x1C), 0x25: Scancode(0x26), 0x26: Scancode(0x24), 0x27: Scancode(0x28),
        0x28: Scancode(0x25), 0x29: Scancode(0x27), 0x2A: Scancode(0x2B), 0x2B: Scancode(0x33),
        0x2C: Scancode(0x35), 0x2D: Scancode(0x31), 0x2E: Scancode(0x32), 0x2F: Scancode(0x34),
        0x30: Scancode(0x0F), 0x31: Scancode(0x39), 0x32: Scancode(0x29), 0x33: Scancode(0x0E),
        0x35: Scancode(0x01),
        0x36: Scancode(0x5C, extended: true),   // right Command: right Windows
        0x37: Scancode(0x5B, extended: true),   // Command: Windows
        0x38: Scancode(0x2A), 0x39: Scancode(0x3A),
        0x3A: Scancode(0x38),                   // Option: Alt
        0x3B: Scancode(0x1D),
        0x3C: Scancode(0x36),
        0x3D: Scancode(0x38, extended: true),   // right Option: AltGr
        0x3E: Scancode(0x1D, extended: true),
        0x40: Scancode(0x68), 0x41: Scancode(0x53), 0x43: Scancode(0x37), 0x45: Scancode(0x4E),
        0x47: Scancode(0x45),
        0x48: Scancode(0x30, extended: true), 0x49: Scancode(0x2E, extended: true),
        0x4A: Scancode(0x20, extended: true),
        0x4B: Scancode(0x35, extended: true), 0x4C: Scancode(0x1C, extended: true),
        0x4E: Scancode(0x4A), 0x4F: Scancode(0x69), 0x50: Scancode(0x6A), 0x51: Scancode(0x59),
        0x52: Scancode(0x52), 0x53: Scancode(0x4F), 0x54: Scancode(0x50), 0x55: Scancode(0x51),
        0x56: Scancode(0x4B), 0x57: Scancode(0x4C), 0x58: Scancode(0x4D), 0x59: Scancode(0x47),
        0x5A: Scancode(0x6B), 0x5B: Scancode(0x48), 0x5C: Scancode(0x49),
        0x5D: Scancode(0x7D), 0x5E: Scancode(0x73), 0x5F: Scancode(0x7E),
        0x60: Scancode(0x3F), 0x61: Scancode(0x40), 0x62: Scancode(0x41), 0x63: Scancode(0x3D),
        0x64: Scancode(0x42), 0x65: Scancode(0x43), 0x67: Scancode(0x57), 0x69: Scancode(0x64),
        0x6A: Scancode(0x67), 0x6B: Scancode(0x65), 0x6D: Scancode(0x44),
        0x6E: Scancode(0x5D, extended: true), 0x6F: Scancode(0x58), 0x71: Scancode(0x66),
        0x72: Scancode(0x52, extended: true),   // Help: Insert
        0x73: Scancode(0x47, extended: true), 0x74: Scancode(0x49, extended: true),
        0x75: Scancode(0x53, extended: true), 0x76: Scancode(0x3E),
        0x77: Scancode(0x4F, extended: true), 0x78: Scancode(0x3C),
        0x79: Scancode(0x51, extended: true), 0x7A: Scancode(0x3B),
        0x7B: Scancode(0x4B, extended: true), 0x7C: Scancode(0x4D, extended: true),
        0x7D: Scancode(0x50, extended: true), 0x7E: Scancode(0x48, extended: true),
    ]
}

/// Turns key events named the RFB way — X11 keysyms, with modifiers held as
/// keys — into what an RDP server takes.
///
/// Characters go as Unicode, so they arrive as typed whatever the two
/// keyboard layouts are; with Control, Alt or Windows held they go as the
/// key instead, by its place when that is known, because a shortcut is a key
/// and not a character. Everything else — modifiers, arrows, function keys —
/// is a scan code.
///
/// With `byPosition`, every key with a place goes as the key in that place,
/// and the server's keyboard layout decides what it types.
public struct RDPKeyboard: Sendable {

    public var byPosition: Bool
    /// The server takes Unicode keyboard events.
    public var takesUnicode = true

    /// What went to the server for each key that is down, so its release
    /// matches.
    private var down: [UInt32: [RDPInputEvent]] = [:]
    private var heldModifiers: Set<UInt32> = []
    /// Shift and AltGr keys that are down here but have not been sent.
    private var heldBack: [UInt32] = []

    public init(byPosition: Bool = false) {
        self.byPosition = byPosition
    }

    static let modifierKeysyms: Set<UInt32> = [
        0xFFE1, 0xFFE2, 0xFFE3, 0xFFE4, 0xFFE7, 0xFFE8, 0xFFE9, 0xFFEA, 0xFFEB, 0xFFEC, 0xFE03,
    ]
    /// Held, these make a character key a shortcut.
    static let shortcutModifiers: Set<UInt32> = [
        0xFFE3, 0xFFE4, 0xFFE7, 0xFFE8, 0xFFE9, 0xFFEA, 0xFFEB, 0xFFEC,
    ]

    private var shortcutHeld: Bool { !heldModifiers.isDisjoint(with: Self.shortcutModifiers) }

    /// Shift and AltGr only change which character a key types, and a
    /// character goes as Unicode, which needs neither. They are held back
    /// until something that goes by its scan code needs them: an arrow that
    /// selects, a shortcut, a click. Sent before every capital, five of them
    /// with nothing but characters between made Windows offer Sticky Keys,
    /// and its dialog took the keys typed after it.
    static let characterModifiers: Set<UInt32> = [0xFFE1, 0xFFE2, 0xFE03]

    private var holdsBackCharacterModifiers: Bool { !byPosition && takesUnicode }

    public static let numLock: UInt32 = 0x02
    public static let capsLock: UInt32 = 0x04
    private var capsLockIsOn = false

    /// The lock keys' state as the server is told it: Num Lock on, so the
    /// keypad types numbers as a Mac's does, and Caps Lock as it is here.
    var locks: UInt32 { Self.numLock | (capsLockIsOn ? Self.capsLock : 0) }

    /// The modifier keys that are down, pressed again, for a server that has
    /// forgotten them. Any other key would do again what it did.
    var pressedModifiers: [RDPInputEvent] {
        down.keys.sorted().filter(Self.modifierKeysyms.contains).flatMap { down[$0] ?? [] }
    }

    /// The events for one key going down or up.
    ///
    /// Caps Lock is reported the way a Mac reports it, down for as long as
    /// it is on. It goes to the server as the state it puts the locks in,
    /// which a scan code would toggle instead.
    public mutating func key(_ keysym: UInt32, down isDown: Bool, macKeyCode: UInt16? = nil) -> [RDPInputEvent] {
        if keysym == 0xFFE5 {
            capsLockIsOn = isDown
            return [.synchronize(toggles: locks)]
        }
        guard isDown else {
            if Self.modifierKeysyms.contains(keysym) { heldModifiers.remove(keysym) }
            heldBack.removeAll { $0 == keysym }
            guard let pressed = down.removeValue(forKey: keysym) else { return [] }
            return pressed.compactMap(Self.released)
        }

        if holdsBackCharacterModifiers, Self.characterModifiers.contains(keysym) {
            heldModifiers.insert(keysym)
            if down[keysym] == nil, !heldBack.contains(keysym) { heldBack.append(keysym) }
            return []
        }
        let events = pressEvents(keysym, macKeyCode: macKeyCode)
        if Self.modifierKeysyms.contains(keysym) { heldModifiers.insert(keysym) }
        guard !events.isEmpty else { return [] }
        let goesByScanCode = events.contains { if case .unicode = $0 { false } else { true } }
        let modifiers = goesByScanCode ? sendHeldBackModifiers() : []
        if let previous = down[keysym], previous != events {
            // Down again as something else: let go of what it was.
            down[keysym] = events
            return modifiers + previous.compactMap(Self.released) + events
        }
        down[keysym] = events
        return modifiers + events
    }

    /// The Shift and AltGr keys held back, pressed now, for a key or a
    /// click that needs them.
    public mutating func sendHeldBackModifiers() -> [RDPInputEvent] {
        let events: [RDPInputEvent] = heldBack.compactMap { keysym in
            guard let code = Scancode.special[keysym] else { return nil }
            let press = RDPInputEvent.scancode(code.code, extended: code.extended, released: false)
            down[keysym] = [press]
            return press
        }
        heldBack.removeAll()
        return events
    }

    private func pressEvents(_ keysym: UInt32, macKeyCode: UInt16?) -> [RDPInputEvent] {
        if keysym == 0xFF13 {  // Pause: E1 1D, then 45
            return [.scancodeExtended1(0x1D, released: false), .scancode(0x45, extended: false, released: false)]
        }
        let isCharacter = keysym >= 0x20 && keysym < 0xFF00 && keysym != 0x20 || keysym >= 0x0100_0000
        let byPlace = macKeyCode.flatMap(Scancode.forMacKeyCode)

        if !isCharacter || keysym == 0x20 {
            if let code = Scancode.special[keysym] ?? byPlace {
                return [.scancode(code.code, extended: code.extended, released: false)]
            }
        }
        if byPosition || shortcutHeld || !takesUnicode {
            if let code = byPlace ?? Scancode.forKeysym(keysym) {
                return [.scancode(code.code, extended: code.extended, released: false)]
            }
        }
        guard let scalar = Self.scalar(forKeysym: keysym) else { return [] }
        return String(scalar).utf16.map { .unicode($0, released: false) }
    }

    /// Lets go of everything that is down.
    public mutating func releaseAll() -> [RDPInputEvent] {
        let events = down.keys.sorted().flatMap { (down[$0] ?? []).compactMap(Self.released) }
        down.removeAll()
        heldModifiers.removeAll()
        heldBack.removeAll()
        return events
    }

    static func released(_ event: RDPInputEvent) -> RDPInputEvent? {
        switch event {
        case let .scancode(code, extended, _): .scancode(code, extended: extended, released: true)
        case let .scancodeExtended1(code, _): .scancodeExtended1(code, released: true)
        case let .unicode(unit, _): .unicode(unit, released: true)
        default: nil
        }
    }

    /// The character a keysym stands for: Latin-1 keysyms are their own
    /// code points, and Unicode ones carry theirs plus 0x01000000.
    static func scalar(forKeysym keysym: UInt32) -> Unicode.Scalar? {
        if keysym >= 0x0100_0000 { return Unicode.Scalar(keysym & 0x00FF_FFFF) }
        if keysym >= 0x20 && keysym <= 0xFF { return Unicode.Scalar(keysym) }
        return legacyKeysyms[keysym].flatMap(Unicode.Scalar.init)
    }

    /// Keysyms outside Latin-1 that are not Unicode keysyms but still turn up.
    static let legacyKeysyms: [UInt32: UInt32] = [
        0x20AC: 0x20AC,   // EuroSign
    ]
}

/// Turns RFB pointer button masks into RDP mouse events.
public struct RDPMouse: Sendable {
    private var buttons: UInt8 = 0

    public init() {}

    /// The buttons that are down, as an RFB mask.
    public var buttonMask: UInt8 { buttons }

    /// Buttons: 1 left, 2 middle, 4 right, 128 back, 256 forward is not in a
    /// byte, so bit 7 is back alone. Wheel bits are left to ``wheel(_:at:)``.
    public mutating func pointer(buttonMask: UInt8, x: Int, y: Int) -> [RDPInputEvent] {
        let mask = buttonMask & 0x87
        let changed = mask ^ buttons
        buttons = mask
        guard changed != 0 else {
            return [.mouse(flags: PointerFlags.move, x: x, y: y)]
        }
        var events: [RDPInputEvent] = []
        let map: [(UInt8, UInt16)] = [(0x01, PointerFlags.button1), (0x04, PointerFlags.button2), (0x02, PointerFlags.button3)]
        for (bit, flag) in map where changed & bit != 0 {
            events.append(.mouse(flags: flag | (mask & bit != 0 ? PointerFlags.down : 0), x: x, y: y))
        }
        if changed & 0x80 != 0 {
            events.append(.extendedMouse(
                flags: PointerFlags.xButton1 | (mask & 0x80 != 0 ? PointerFlags.xDown : 0), x: x, y: y))
        }
        return events
    }

    /// Wheel turns, in 1/120ths of a notch: positive is away from the user,
    /// which scrolls up, and for the horizontal wheel, right.
    public func wheel(vertical: Int, horizontal: Int, x: Int, y: Int) -> [RDPInputEvent] {
        var events: [RDPInputEvent] = []
        func steps(_ total: Int) -> [Int] {
            var rest = total
            var out: [Int] = []
            while rest != 0 {
                let step = max(-255, min(255, rest))
                out.append(step)
                rest -= step
            }
            return out
        }
        for step in steps(vertical) {
            let flags = PointerFlags.wheel | (step < 0 ? PointerFlags.wheelNegative : 0) | UInt16(step & 0xFF)
            events.append(.mouse(flags: flags, x: x, y: y))
        }
        for step in steps(horizontal) {
            let flags = PointerFlags.horizontalWheel | (step < 0 ? PointerFlags.wheelNegative : 0) | UInt16(step & 0xFF)
            events.append(.mouse(flags: flags, x: x, y: y))
        }
        return events
    }

    public mutating func releaseAll(x: Int, y: Int) -> [RDPInputEvent] {
        pointer(buttonMask: 0, x: x, y: y)
    }
}
