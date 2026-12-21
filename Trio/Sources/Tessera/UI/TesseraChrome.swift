import SwiftUI
import TesseraUI

/// Trio clears the table background for every screen, so a device page that
/// draws its own rows gets the same gradient and card colour as the rest of
/// the settings. Without it a card has no edge in the light theme.
struct TesseraChrome: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        content
            .deviceChrome(card: Color.chart, page: appState.trioBackgroundColor(for: colorScheme))
            .scrollContentBackground(.hidden)
            .background(appState.trioBackgroundColor(for: colorScheme))
    }
}

extension View {
    func tesseraChrome() -> some View { modifier(TesseraChrome()) }
}
