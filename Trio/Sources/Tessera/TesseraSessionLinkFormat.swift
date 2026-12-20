import Foundation
import PumpHostKit

/// `trio://pump-session?v=1&d=<base64url(blob)>`, as a `SessionTransferFormat`.
///
/// PumpHostKit ships no conformer on purpose: the wire format is still
/// settled with the tool that makes pairings, so the package states the seam
/// and the app gives one implementation. This is that implementation, and it
/// is as strict as the package asks for:
///
/// - exactly the two parameters this version defines. A third one, or a
///   repeat of one of the two, is refused and not ignored, because the
///   version parameter is how this format grows;
/// - its own unpadded base64url decoder, because `Data(base64Encoded:)`
///   accepts two different link texts for one blob;
/// - a size limit on the link, and on the encoded payload, before anything
///   is decoded.
///
/// Nothing here writes the payload to a log and nothing returns it. No error
/// it throws carries a byte of it. What it makes is a *candidate*:
/// `SessionImport` is the only thing that says yes.
struct TesseraSessionLinkFormat: SessionTransferFormat {
    /// The host on a link that carries a pairing.
    static let host = "pump-session"
    /// The only format version this build reads.
    static let version = "1"

    /// The whole link, before anything is decoded. A thousand times more
    /// than a real one.
    static let maxLinkBytes = 64 * 1024
    /// The blob, decoded.
    static let maxBlobBytes = 16 * 1024

    let name = "trio-session-link-v1"

    /// The scheme this build answers to. A fork that renames its scheme
    /// keeps its own links.
    let scheme: String

    init(scheme: String) {
        self.scheme = scheme
    }

    /// Whether this is one of ours. It decodes nothing.
    func looksLikeOne(_ url: URL) -> Bool {
        url.host?.lowercased() == Self.host && url.scheme?.lowercased() == scheme.lowercased()
    }

    /// The app's own scheme, from `APP_URL_SCHEME` in the bundle. The app
    /// also declares the scheme of the tool that makes pairings, and that
    /// one is not ours.
    static func appScheme(
        excluding others: [String],
        urlTypes: [[String: Any]]? = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
    ) -> String {
        guard let types = urlTypes else { return "trio" }
        let taken = Set(others.map { $0.lowercased() })
        for type in types {
            guard let schemes = type["CFBundleURLSchemes"] as? [String] else { continue }
            for scheme in schemes where !taken.contains(scheme.lowercased()) {
                return scheme
            }
        }
        return "trio"
    }

    func blob(from url: URL) throws -> SecretBytes {
        guard looksLikeOne(url) else { throw SessionTransferError.notASessionLink }

        let text = url.absoluteString
        guard text.utf8.count <= Self.maxLinkBytes else {
            throw SessionTransferError.tooLarge(bytes: text.utf8.count)
        }

        guard
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let items = components.queryItems
        else { throw SessionTransferError.missingPayload }

        var declaredVersion: String?
        var encodedBlob: String?
        for item in items {
            switch item.name {
            case "v":
                guard declaredVersion == nil else {
                    throw SessionTransferError.unexpectedParameter(item.name)
                }
                declaredVersion = item.value
            case "d":
                guard encodedBlob == nil else {
                    throw SessionTransferError.unexpectedParameter(item.name)
                }
                encodedBlob = item.value
            default:
                throw SessionTransferError.unexpectedParameter(item.name)
            }
        }

        guard let declaredVersion else { throw SessionTransferError.unsupportedFormat("(none)") }
        guard declaredVersion == Self.version else {
            throw SessionTransferError.unsupportedFormat(declaredVersion)
        }
        guard let encodedBlob, !encodedBlob.isEmpty else { throw SessionTransferError.missingPayload }

        guard encodedBlob.utf8.count <= Self.encodedCeiling(for: Self.maxBlobBytes) else {
            throw SessionTransferError.tooLarge(bytes: encodedBlob.utf8.count)
        }
        guard let blob = Self.base64URLDecode(encodedBlob) else {
            throw SessionTransferError.malformedPayload
        }
        guard !blob.isEmpty else { throw SessionTransferError.missingPayload }
        guard blob.count <= Self.maxBlobBytes else {
            throw SessionTransferError.tooLarge(bytes: blob.count)
        }
        return blob
    }

    /// A `.trio-session` file is the blob itself: opaque bytes, no envelope
    /// and no encoding.
    func blob(fromFileContents contents: Data) throws -> SecretBytes {
        guard !contents.isEmpty else { throw SessionTransferError.missingPayload }
        guard contents.count <= Self.maxBlobBytes else {
            throw SessionTransferError.tooLarge(bytes: contents.count)
        }
        return contents
    }

    /// The maximum count of base64 characters for `count` bytes, with the
    /// padding.
    static func encodedCeiling(for count: Int) -> Int { ((count + 2) / 3) * 4 + 4 }

    /// Strict base64url: the base64url alphabet, optional trailing padding,
    /// and nothing else. One other character is a refusal.
    static func base64URLDecode(_ text: String) -> Data? {
        guard !text.contains("+"), !text.contains("/") else { return nil }
        var standard = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        guard !standard.contains("=") || standard.hasSuffix("=") else { return nil }
        while standard.count % 4 != 0 { standard += "=" }
        return Data(base64Encoded: standard)
    }
}
