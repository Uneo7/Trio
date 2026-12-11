import Foundation
import LoopKit
import SwiftUI

/// Where a driver leaves what Trio needs to send it a link that arrived from
/// outside the app. Trio names no driver; a driver fills this in at launch.
@MainActor
enum PumpLinkRouting {
    /// The plugin identifier of the driver that answers these links.
    static var driverIdentifier: String?

    /// Builds the hand-over screen that spends `link`, as a wrapper the caller
    /// puts around its own view. `onAdopt` carries the pump once it is paired.
    static var makeHandover: ((
        _ link: URL,
        _ configured: PumpManager?,
        _ onAdopt: @escaping @MainActor (PumpManager) -> Void
    ) -> ((AnyView) -> AnyView)?)?
}

/// Puts the driver's hand-over screen around this one, when a link raised it.
struct PumpLinkHandoverModifier: ViewModifier {
    let wrap: ((AnyView) -> AnyView)?

    func body(content: Content) -> some View {
        if let wrap { wrap(AnyView(content)) } else { AnyView(content) }
    }
}
