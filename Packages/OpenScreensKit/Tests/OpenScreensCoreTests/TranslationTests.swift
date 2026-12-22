import Foundation
import Testing

/// The catalogs the apps are translated with: the apps' own and the
/// engine's, whose strings show in the apps too.
private let catalogs = [
    "Apps/Shared/Localizable.xcstrings",
    "Apps/Shared/AppShortcuts.xcstrings",
    "Apps/iOS/InfoPlist.xcstrings",
    "Apps/macOS/InfoPlist.xcstrings",
    "Vendor/rootshell-vnc/Sources/rootshellVNC/Resources/Localizable.xcstrings",
]

/// The Simplified Chinese the apps ship with, read from the catalogs in the
/// repository, which are what ships.
@Suite struct TranslationTests {
    static let language = "zh-Hans"

    static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }()

    @Test(arguments: catalogs)
    func everyStringIsTranslated(_ path: String) throws {
        let catalog = try Catalog(path)
        #expect(!catalog.strings.isEmpty)
        for (key, entry) in catalog.strings where entry.shouldTranslate != false {
            let units = entry.localizations?[Self.language]?.units ?? []
            #expect(!units.isEmpty, "“\(key)” has no translation")
            for unit in units {
                #expect(unit.state == "translated", "“\(key)” is \(unit.state)")
                #expect(
                    unit.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                    "“\(key)” is translated as nothing")
            }
        }
    }

    /// A translation that drops an argument, or takes one of another type,
    /// shows the wrong thing in that place or nothing at all.
    @Test(arguments: catalogs)
    func aTranslationTakesWhatItsSourceTakes(_ path: String) throws {
        let catalog = try Catalog(path)
        for (key, entry) in catalog.strings {
            guard let translation = entry.localizations?[Self.language] else { continue }
            let source = entry.localizations?[catalog.sourceLanguage]?.stringUnit?.value ?? key
            for unit in translation.units {
                for value in unit.values {
                    if unit.isSet {
                        // Each phrase of a set names what the key names.
                        #expect(
                            Set(Placeholders(value).parameters) == Set(Placeholders(key).parameters),
                            "“\(key)” is “\(value)”")
                    } else {
                        #expect(Placeholders(value) == Placeholders(source), "“\(key)” is “\(value)”")
                    }
                }
            }
        }
    }

    /// A number put into a text is written the way amounts are, which makes
    /// 5,900 of the port 5900. A port goes into a text as a string.
    @Test(arguments: catalogs)
    func aPortIsNotWrittenAsAnAmount(_ path: String) throws {
        for key in try Catalog(path).strings.keys {
            #expect(!key.contains(/:%(?:\d+\$)?(?:lld|llu|ld|lu|d|u)/), "“\(key)”")
        }
    }

    /// A string the code no longer has is marked stale when the catalog is
    /// brought up to date, and is then taken out rather than kept.
    @Test(arguments: catalogs)
    func nothingIsLeftOfStringsTheCodeNoLongerHas(_ path: String) throws {
        let catalog = try Catalog(path)
        for (key, entry) in catalog.strings {
            #expect(!key.isEmpty)
            #expect(entry.extractionState != "stale", "“\(key)” is stale")
        }
    }

    /// A catalog for an Info.plist keeps the English its translations were
    /// made from. When the Info.plist says something else, they say what it
    /// no longer does.
    @Test(arguments: ["iOS", "macOS"])
    func theInfoPlistIsTranslatedAsItStands(_ platform: String) throws {
        let catalog = try Catalog("Apps/\(platform)/InfoPlist.xcstrings")
        let data = try Data(contentsOf: Self.root.appending(path: "Apps/\(platform)/Info.plist"))
        let object = try PropertyListSerialization.propertyList(from: data, format: nil)
        let plist = try #require(object as? [String: Any])
        for (key, entry) in catalog.strings {
            let english = entry.localizations?[catalog.sourceLanguage]?.stringUnit?.value
            #expect(english != nil && english == plist[key] as? String, "\(key)")
        }
        // What the system says when it asks for a permission is translated.
        for key in plist.keys where key.hasSuffix("UsageDescription") {
            #expect(catalog.strings[key] != nil, "\(key) is not translated")
        }
    }
}

/// A String Catalog, as far as these tests read it.
private struct Catalog: Decodable {
    struct Entry: Decodable {
        var extractionState: String?
        var shouldTranslate: Bool?
        var localizations: [String: Localization]?
    }

    struct Localization: Decodable {
        struct StringUnit: Decodable {
            var state: String
            var value: String
        }

        struct StringSet: Decodable {
            var state: String
            var values: [String]
        }

        struct Unit {
            var state: String
            var values: [String]
            /// Phrases for App Shortcuts, any number of them.
            var isSet: Bool
        }

        var stringUnit: StringUnit?
        var stringSet: StringSet?
        /// By plural or device, then by case.
        var variations: [String: [String: Localization]]?

        /// Every translation in it, variations included.
        var units: [Unit] {
            var units: [Unit] = []
            if let stringUnit {
                units.append(Unit(state: stringUnit.state, values: [stringUnit.value], isSet: false))
            }
            if let stringSet {
                units.append(Unit(state: stringSet.state, values: stringSet.values, isSet: true))
            }
            for cases in (variations ?? [:]).values {
                for variation in cases.values {
                    units += variation.units
                }
            }
            return units
        }
    }

    var sourceLanguage: String
    var strings: [String: Entry]
}

extension Catalog {
    init(_ path: String) throws {
        let data = try Data(contentsOf: TranslationTests.root.appending(path: path))
        self = try JSONDecoder().decode(Catalog.self, from: data)
    }
}

/// What a string takes: its format arguments by position, as `%@` and
/// `%2$lld` take them, and the App Intents parameters it names, as
/// `${computer}`.
private struct Placeholders: Equatable {
    var arguments: [Int: String] = [:]
    var parameters: [String] = []

    init(_ text: String) {
        var next = 1
        let specifier = /%(?:(\d+)\$)?[-+ 0#']*\d*(?:\.\d+)?(hh|h|ll|l|q|L|z|t|j)?([@dDiuUxXoOfFeEgGcCsSpaA%])/
        for match in text.matches(of: specifier) {
            let conversion = String(match.output.3)
            // A percent sign written out takes nothing.
            guard conversion != "%" else { continue }
            let position: Int
            if let explicit = match.output.1.flatMap({ Int($0) }) {
                position = explicit
            } else {
                position = next
                next += 1
            }
            arguments[position] = String(match.output.2 ?? "") + conversion
        }
        parameters = text.matches(of: /\$\{([A-Za-z]+)\}/).map { String($0.output.1) }.sorted()
    }
}
