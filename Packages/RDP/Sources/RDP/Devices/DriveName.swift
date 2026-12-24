import Foundation

/// File names as Windows writes them, and as they are here.
///
/// What this side calls a file is Unix's business: anything but a slash. A
/// name Windows could not hold is given to it with the character in question
/// swapped for one from Unicode's private range, as Macs do on the shares of
/// Windows servers, and is swapped back when it comes home.
enum DriveName {

    /// The characters Windows has no room for, and what stands for them.
    private static let standIns: [(here: Unicode.Scalar, there: Unicode.Scalar)] = [
        ("\"", "\u{F020}"), ("*", "\u{F021}"), (":", "\u{F022}"), ("<", "\u{F023}"), (">", "\u{F024}"),
        ("?", "\u{F025}"), ("\\", "\u{F026}"), ("|", "\u{F027}"),
    ]
    /// Windows drops these two at the end of a name.
    private static let endingSpace: Unicode.Scalar = "\u{F028}"
    private static let endingPeriod: Unicode.Scalar = "\u{F029}"

    /// What Windows is told a file here is called.
    static func there(_ name: String) -> String {
        #if canImport(Darwin)
        // Old Mac file systems keep an é as an e and an accent, which
        // Windows takes for two characters.
        let name = name.precomposedStringWithCanonicalMapping
        #endif
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            if scalar.value < 0x20, let standIn = Unicode.Scalar(0xF000 + scalar.value) {
                scalars.append(standIn)
            } else {
                scalars.append(standIns.first { $0.here == scalar }?.there ?? scalar)
            }
        }
        if name != ".", name != "..", let last = scalars.last, last == " " || last == "." {
            scalars.removeLast()
            scalars.append(last == " " ? endingSpace : endingPeriod)
        }
        return String(scalars)
    }

    /// What a file that Windows names is called here. It fails for what is
    /// no name of one file in one folder.
    static func here(_ name: Substring) throws -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            switch scalar {
            // A colon has a file's hidden streams after it, which are not
            // kept here. The others are wild, or no character of a name.
            case "/", ":", "*", "?", "\"", "<", ">", "|", "\0": throw FileStatus.nameInvalid
            case "\u{F001}"..."\u{F01F}": scalars.append(Unicode.Scalar(scalar.value - 0xF000)!)
            case endingSpace: scalars.append(" ")
            case endingPeriod: scalars.append(".")
            default: scalars.append(standIns.first { $0.there == scalar }?.here ?? scalar)
            }
        }
        // Looked at last: two characters that stand for periods are "..".
        let name = String(scalars)
        guard !name.isEmpty, name != ".", name != "..", !name.utf8.contains(0), !name.utf8.contains(UInt8(ascii: "/"))
        else { throw FileStatus.nameInvalid }
        return name
    }

    /// The names a path is made of, from the shared folder down. Empty for
    /// the folder itself. xrdp writes some paths with the other slash.
    static func components(_ path: String) throws -> [String] {
        let parts = path.split { $0 == "\\" || $0 == "/" }
        if let last = parts.last, isReserved(last) { throw FileStatus.accessDenied }
        return try parts.map(here)
    }

    /// Names Windows keeps for its devices ([MS-RDPEFS] 3.2.5.2.3).
    private static func isReserved(_ name: Substring) -> Bool {
        let name = name.uppercased()
        if ["PRN", "AUX", "NUL", "CON", "CLOCK$"].contains(name) { return true }
        guard name.count == 4, name.hasPrefix("LPT") || name.hasPrefix("COM") else { return false }
        return ("1"..."9").contains(name.last!)
    }

    /// Whether two names are one to Windows, which does not mind capitals.
    static func isSame(_ one: String, _ other: String) -> Bool {
        one == other || one.lowercased() == other.lowercased()
    }

    // MARK: Wild cards

    /// Whether a name matches what a program on the server is looking for.
    ///
    /// Besides `*` and `?` there are the three that Windows writes for them
    /// where a pattern is to mean what it did in DOS: `<` runs up to the last
    /// period, `>` is a character or, before a period and at the end,
    /// nothing, and `"` is a period or the end.
    static func matches(_ name: String, _ pattern: String) -> Bool {
        if pattern == "*" || pattern == "*.*" { return true }
        let name = folded(name), pattern = folded(pattern)
        let period = UInt16(UInt8(ascii: "."))
        let lastPeriod = name.lastIndex(of: period)

        /// Adds a place in the pattern, and those that can be got to from it
        /// before the character at `index`.
        func reach(_ place: Int, before index: Int, _ places: inout Set<Int>) {
            guard places.insert(place).inserted, place < pattern.count else { return }
            switch pattern[place] {
            case UInt16(UInt8(ascii: "*")), UInt16(UInt8(ascii: "<")):
                reach(place + 1, before: index, &places)
            case UInt16(UInt8(ascii: ">")) where index == name.count || name[index] == period:
                reach(place + 1, before: index, &places)
            case UInt16(UInt8(ascii: "\"")) where index == name.count:
                reach(place + 1, before: index, &places)
            default:
                break
            }
        }

        var places: Set<Int> = []
        reach(0, before: 0, &places)
        for (index, character) in name.enumerated() {
            var next: Set<Int> = []
            for place in places where place < pattern.count {
                switch pattern[place] {
                case UInt16(UInt8(ascii: "*")):
                    reach(place, before: index + 1, &next)
                case UInt16(UInt8(ascii: "<")):
                    if lastPeriod == nil || index < lastPeriod! { reach(place, before: index + 1, &next) }
                    if index == lastPeriod { reach(place + 1, before: index + 1, &next) }
                case UInt16(UInt8(ascii: "?")):
                    reach(place + 1, before: index + 1, &next)
                case UInt16(UInt8(ascii: ">")):
                    if character != period { reach(place + 1, before: index + 1, &next) }
                case UInt16(UInt8(ascii: "\"")):
                    if character == period { reach(place + 1, before: index + 1, &next) }
                case character:
                    reach(place + 1, before: index + 1, &next)
                default:
                    break
                }
            }
            if next.isEmpty { return false }
            places = next
        }
        return places.contains(pattern.count)
    }

    static func isWild(_ pattern: String) -> Bool {
        pattern.contains { "*?<>\"".contains($0) }
    }

    private static func folded(_ text: String) -> [UInt16] {
        text.unicodeScalars.flatMap { scalar -> [UInt16] in
            let upper = scalar.properties.uppercaseMapping
            return Array(upper.unicodeScalars.count == 1 ? upper.utf16 : String(scalar).utf16)
        }
    }
}
