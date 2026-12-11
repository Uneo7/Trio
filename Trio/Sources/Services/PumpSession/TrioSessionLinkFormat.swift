import AdapterTrio
import Foundation
import YpsoKit

/// `trio://pump-session?v=1&d=<base64url(blob)>`, as a `SessionTransferFormat`.
///
/// PumpHostKit deliberately ships no conformer: the wire format is still being
/// settled with the tool that produces pairings, so the package exposes the
/// seam and the app supplies one implementation. This is that implementation,
/// and it is as strict as the package's notes ask for:
///
/// - exactly the two parameters this version defines, and a third — or a
///   repeat of one of the two — is refused rather than ignored, because the
///   version parameter is how this format grows;
/// - its own unpadded base64url decoder, because `Data(base64Encoded:)` is
///   lenient in ways that let two different link texts mean one blob;
/// - a size cap applied to the link, and to the encoded payload, *before*
///   anything is decoded.
///
/// Nothing here logs, echoes or re-serialises the payload, and no error it
/// throws carries a byte of it. What it produces is a *candidate*:
/// `SessionImport` is the only thing that says yes.
struct TrioSessionLinkFormat: SessionTransferFormat {
    /// The host on a `trio://` link that carries a pairing.
    static let host = "pump-session"
    /// The only format version this build reads.
    static let version = "1"

    /// The whole link, before anything is decoded. Three orders of magnitude
    /// more than a real one.
    static let maxLinkBytes = 64 * 1024
    /// The blob, decoded.
    static let maxBlobBytes = 16 * 1024

    let name = "trio-session-link-v1"

    /// Whether this is one of ours, decoding nothing.
    static func looksLikeOne(_ url: URL) -> Bool {
        url.host?.lowercased() == host && url.scheme?.lowercased() == appScheme.lowercased()
    }

    /// The scheme the build registered, from `APP_URL_SCHEME`. Read from the
    /// bundle rather than written out here, so a fork that renames its scheme
    /// does not quietly stop recognising its own links.
    static var appScheme: String {
        guard
            let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        else { return "trio" }
        for type in types {
            guard let schemes = type["CFBundleURLSchemes"] as? [String] else { continue }
            for scheme in schemes where scheme.lowercased() != TrioPumpManager.kitLinks?.serverKeyScheme {
                return scheme
            }
        }
        return "trio"
    }

    func blob(from url: URL) throws -> SecretBytes {
        guard Self.looksLikeOne(url) else { throw SessionTransferError.notASessionLink }

        // Bounds first, on the link as it arrived.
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
                // Refused, not ignored: a parameter this version does not
                // define means a link this version must not read.
                throw SessionTransferError.unexpectedParameter(item.name)
            }
        }

        guard let declaredVersion else { throw SessionTransferError.unsupportedFormat("(none)") }
        guard declaredVersion == Self.version else {
            throw SessionTransferError.unsupportedFormat(declaredVersion)
        }
        guard let encodedBlob, !encodedBlob.isEmpty else { throw SessionTransferError.missingPayload }

        // Bound the encoded length too, so an oversize payload is refused
        // before it is expanded into memory.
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
    /// and no encoding, which is what `SessionFileType` conforming to
    /// `public.data` and nothing else says it is.
    func blob(fromFileContents contents: Data) throws -> SecretBytes {
        guard !contents.isEmpty else { throw SessionTransferError.missingPayload }
        guard contents.count <= Self.maxBlobBytes else {
            throw SessionTransferError.tooLarge(bytes: contents.count)
        }
        return contents
    }

    /// The most base64 characters `count` bytes can be written in, padding
    /// included.
    static func encodedCeiling(for count: Int) -> Int { ((count + 2) / 3) * 4 + 4 }

    /// Strict base64url: the base64url alphabet, optional trailing padding,
    /// and nothing else. A stray character is a refusal, not something to
    /// skip over.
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
