import SwiftUI

extension View {
    /// Puts the name of a text field before it on iPhone and iPad. A form
    /// there shows only the example in it, such as “Optional”, which says
    /// nothing of what is optional. On a Mac the form writes the name itself.
    @ViewBuilder
    func named(_ name: LocalizedStringKey) -> some View {
        #if os(iOS)
        LabeledContent(name) {
            multilineTextAlignment(.trailing)
                .foregroundStyle(Color.primary)
        }
        #else
        self
        #endif
    }
}
