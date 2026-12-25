import Foundation
#if os(macOS)
import AppKit
import Carbon
#else
import UIKit
#endif

/// What a Remote Desktop session is told about this device: the name
/// Windows lists the session under, and the keyboard layout to start it in,
/// so keys sent by their place type what they type here.
enum RDPClientIdentity {

    /// This device's name, as short as the protocol takes it.
    static var name: String {
        #if os(macOS)
        let name = Host.current().localizedName ?? "Mac"
        #else
        let name = UIDevice.current.name
        #endif
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return String((trimmed.isEmpty ? "OpenScreens" : trimmed).prefix(15))
    }

    /// The Windows keyboard layout (a KLID) nearest the one in use here.
    static var keyboardLayout: UInt32 {
        #if os(macOS)
        if let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() {
            if let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) {
                let identifier = Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
                if let layout = layout(forMacInputSource: identifier) { return layout }
            }
            if let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) {
                let languages = Unmanaged<CFArray>.fromOpaque(pointer).takeUnretainedValue() as? [String]
                if let language = languages?.first, let layout = layout(forLanguage: language) { return layout }
            }
        }
        #endif
        // On iPhone and iPad this is all there is to go by. Which keyboards
        // someone has turned on may be read there to fit the app's own
        // interface to them, and not to be told to another computer.
        return Locale.preferredLanguages.first.flatMap(layout(forLanguage:)) ?? 0x0409
    }

    /// The layouts whose Mac name says more than their language.
    static func layout(forMacInputSource identifier: String) -> UInt32? {
        let name = identifier.split(separator: ".").last.map(String.init) ?? identifier
        switch name {
        case "US", "ABC", "USExtended", "Dvorak-QWERTYCMD": return 0x0409
        case "USInternational-PC", "ABC-QWERTZ": return 0x0002_0409
        case "Dvorak": return 0x0001_0409
        case "British", "British-PC", "Irish": return 0x0809
        case "Turkish-QWERTY-PC", "Turkish-QWERTY", "Turkish": return 0x041F
        case "Turkish-Standard": return 0x0001_041F
        case "SwissGerman", "Swiss German": return 0x0807
        case "SwissFrench", "Swiss French": return 0x100C
        case "Belgian": return 0x080C
        case "Canadian-CSA", "Canadian": return 0x1009
        case "LatinAmerican": return 0x080A
        case "Brazilian", "Brazilian-Pro", "Brazilian-ABNT2": return 0x0416
        default: return nil
        }
    }

    /// The usual Windows layout for a language: `tr`, `de-AT`, `pt-BR`.
    static func layout(forLanguage language: String) -> UInt32? {
        let parts = language.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
        guard let code = parts.first?.lowercased() else { return nil }
        let region = parts.dropFirst().first(where: { $0.count == 2 })?.uppercased()
        switch (code, region) {
        case ("en", "GB"), ("en", "IE"): return 0x0809
        case ("en", _): return 0x0409
        case ("pt", "BR"): return 0x0416
        case ("pt", _): return 0x0816
        case ("es", "ES"), ("es", nil): return 0x040A
        case ("es", _): return 0x080A
        case ("fr", "CA"): return 0x1009
        case ("fr", "CH"): return 0x100C
        case ("fr", "BE"): return 0x080C
        case ("de", "CH"): return 0x0807
        default:
            let byLanguage: [String: UInt32] = [
                "tr": 0x041F, "de": 0x0407, "fr": 0x040C, "it": 0x0410, "nl": 0x0413,
                "da": 0x0406, "nb": 0x0414, "no": 0x0414, "nn": 0x0414, "sv": 0x041D,
                "fi": 0x040B, "pl": 0x0415, "cs": 0x0405, "sk": 0x041B, "hu": 0x040E,
                "el": 0x0408, "ru": 0x0419, "uk": 0x0422, "he": 0x040D, "ar": 0x0401,
                "ja": 0x0411, "ko": 0x0412, "zh": 0x0804, "ro": 0x0418, "hr": 0x041A,
                "sl": 0x0424, "et": 0x0425, "lv": 0x0426, "lt": 0x0427, "bg": 0x0402,
                "sr": 0x081A, "is": 0x040F, "th": 0x041E, "vi": 0x042A, "id": 0x0409,
            ]
            return byLanguage[code]
        }
    }
}
