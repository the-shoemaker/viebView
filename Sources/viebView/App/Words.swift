import SwiftUI

/// A text in the language of the system: English or German, from Resources/<language>.lproj. `Text("…")` and Apple's own controls look theirs up
/// by themselves, and so do the app's own parts, which take a `LocalizedStringResource`. This is for everything kept as plain text.
func L(_ text: String.LocalizationValue) -> String { String(localized: text) }

/// Two texts, for one and for several. Each has a place for the number.
func L(_ count: Int, _ one: String.LocalizationValue, _ several: String.LocalizationValue) -> String { String(localized: count == 1 ? one : several) }

/// The texts of the app's own rows and buttons can be looked up by the compiler too, so none is forgotten.
extension LocalizedStringResource {
    /// What it's called in the source, the same in every language. The search in the settings knows rows by it.
    var name: String { key }
}
