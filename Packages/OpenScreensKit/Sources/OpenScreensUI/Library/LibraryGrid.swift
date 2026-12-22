import OpenScreensCore
import SwiftUI

/// The columns that cards are laid out in, those of the library and those of
/// the computers found nearby.
enum LibraryGrid {
    /// Two columns on a phone, as many as fit comfortably everywhere else.
    ///
    /// A card with tags is taller than one without. The cards of a row start
    /// at the same height all the same: a grid left to itself puts the
    /// shorter ones half way down.
    static func columns(_ cardSize: LibraryCardSize, isNarrow: Bool) -> [GridItem] {
        let (minimum, maximum, spacing): (CGFloat, CGFloat, CGFloat) = switch (cardSize, isNarrow) {
        case (.regular, true): (150, 260, 10)
        case (.regular, false): (210, 340, 12)
        case (.compact, true): (125, 185, 8)
        case (.compact, false): (150, 220, 8)
        }
        return [GridItem(.adaptive(minimum: minimum, maximum: maximum), spacing: spacing, alignment: .top)]
    }
}
