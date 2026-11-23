import Foundation
import PumpHostKit
import YpsoKit

// Why a refusal is shown as the error's own sentence and nothing else.
//
// `SessionImportError` and `ServerKeyImportError` are written so that every
// way of being wrong gives the same answer. A link that was tampered with, a
// password that is wrong by one character and a KDF this build will not run
// all come back as "this transfer could not be read; ask for a new link".
// That uniformity is the security property: a screen that said *which* of
// those happened would be an oracle, and what it is an oracle for is command
// of an insulin pump.
//
// So this is the whole of the presentation layer for a failed import. No
// recovery suggestions, no "try these three things", no underlying error, no
// error code. If a message is not good enough, the fix is in PumpHostKit's
// `description` — where it can be reasoned about once — not here.

/// The sentence a refusal is allowed to show.
///
/// Only the host's own error types speak for themselves, and they are named
/// here one by one. Everything else — a keychain `OSStatus`, a file-system
/// error, anything thrown from outside this stack — is flattened to one fixed
/// sentence, because a string this code did not write may carry anything,
/// including a file path or a byte of what it was handling.
///
/// Note that `error as? any CustomStringConvertible` is *not* the test: every
/// `Error` satisfies it, and the description it then gives is Swift's
/// reflection of the value, fields and all. Whitelisting is the only way to
/// know what is about to be shown.
public func refusalText(for error: any Error) -> String {
    switch error {
    case let error as SessionImportError:
        return error.description
    case let error as ServerKeyImportError:
        return error.description
    case let error as SessionTransferError:
        return error.description
    case let error as YpsoDriverError:
        return error.description
    default:
        return String(
            localized: "This could not be read.",
            bundle: .module,
            comment: "Shown in place of an error that this app did not write and may not quote"
        )
    }
}
