import Foundation
import TesseraUI

/// The app's one door for a link a device's setup takes from outside the app.
///
/// The inbox keeps the URL in memory only. It never renders, logs or stores
/// it. One listener gets the link once: a link that two paths can spend is a
/// link that can be spent twice.
@MainActor final class TesseraLinkInbox {
    static let shared = TesseraLinkInbox()

    private var pending: URL?
    private var listener: ((URL) -> Void)?
    private let schemes: @MainActor() -> [String]

    /// The setup screen states them, because only the attached device knows
    /// which schemes it answers.
    @MainActor static var declaredSchemes: [String] = []

    init(schemes: @escaping @MainActor() -> [String] = { TesseraLinkInbox.declaredSchemes }) {
        self.schemes = schemes
    }

    var hasPending: Bool { pending != nil }

    /// Hands the waiting link over, once. A link two paths can spend is a
    /// link that can be spent twice.
    func takePending() -> URL? {
        defer { pending = nil }
        return pending
    }

    /// Returns whether the link is one a device answers. A link nobody
    /// answers is left for the rest of the app to route.
    @discardableResult func offer(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), schemes().contains(scheme) else {
            debug(.pump, "tessera link: no device reads \(url.scheme ?? "a link with no scheme")")
            return false
        }
        guard let listener else {
            debug(.pump, "tessera link: holding a \(scheme) link until a screen reads it")
            pending = url
            return true
        }
        debug(.pump, "tessera link: handing a \(scheme) link to the open screen")
        listener(url)
        return true
    }

    /// The flow that will spend a link listens while it is on screen, and
    /// takes one that arrived before it existed.
    func listen(_ listener: @escaping (URL) -> Void) {
        self.listener = listener
        guard let url = pending else { return }
        pending = nil
        listener(url)
    }

    func stopListening() {
        listener = nil
    }

    func declare(_ schemes: [String]) {
        Self.declaredSchemes = schemes
    }

    func discard() {
        pending = nil
    }
}

extension TesseraLinkInbox: DeviceLinkInbox {}
