# YpsoKitUI

The screens for the YpsoPump driver: scan and select, bonding, session import,
settings, and the Pendora hand-over drawer. Views and view models only — no
`PumpManagerUI`, no LoopKit dependency, no pump.

Local to this checkout. See [Wiring it up](#wiring-it-up).

```
Sources/YpsoKitUI
  Seam/            YpsoPumpUIDriver — the protocol the adapter satisfies
                   PreviewYpsoPump  — the conformer previews and tests drive
  Views/Pendora    the hand-over drawer: HeroSheetFrame, the pump photo and
                   identity, the pairing steps, PendoraConfirmView
  Views/Onboarding scan, bonding, session import
  Views/Settings   status and removal
  ViewModels/…     one per screen, split the same way
  Support/         refusal text, formatting
  Resources/       Assets.xcassets — the YpsoPumpPhoto image
  Localization/    Localizable.xcstrings
```

## Where the design came from

The hand-over drawer — one sheet with two phases, the landscape pump photo
overhanging the card's top edge, the pairing steps and the identity row — is a
port of Rockit's own (`Sources/PumpYpso/Views/Wizard/PendoraConfirmView.swift`,
`PairingComponents.swift` and `Sources/App/DeviceSheet.swift`), the way `pump-ypso`'s
`NOTICE.md` records its own derivation. It is recorded so the next reader
knows where the design was settled and where to look when it changes.

The UI is all that came across. Everything behind it is this repository's: the
seam (`YpsoPumpUIDriver`), the view models, the adapter's `TrioPumpManager`
and the host's own session and key handling. Nothing copied here knows what a
YpsoPump protocol is.

## The shape, and where it came from

`MedtrumKit/MedtrumKitUI` and `DanaKit/DanaKitUI` agree on more than they
differ on, and this package follows the agreement:

| Convention | Where it is here |
|---|---|
| `Views/Onboarding/` and `Views/Settings/`, with `ViewModels/` split the same way | same, file for file |
| One `ObservableObject` view model per screen, `@Published` state, built with the pump and a `nextStep` closure | same, with the closure named for what it reports (`onSelected`, `onBonded`, `onImported`) |
| A screen enum (`MedtrumUIScreen`, Dana's `DanaUIScreen`) driving a coordinator that sequences onboarding and then hands over to the settings screen | `YpsoUIScreen` + `YpsoSetupCoordinator`, in `Views/YpsoSetupFlow.swift` |
| Scanning is a list of what the radio found, one tap to choose (`DanaKitScanView`) | `YpsoScanView`, with the matching done by the driver rather than the view |
| Settings is status rows, then a destructive removal behind a confirmation (`MedtrumKitSettings` + `removePumpManagerActionSheet`) | `YpsoSettingsView`, `.confirmationDialog` instead of the deprecated `ActionSheet` |
| `Text("…", comment:)` / `String(localized:… comment:)` against a kit-level `Localizable.xcstrings` (`MedtrumKit/Localization`) | same catalog, at `Sources/YpsoKitUI/Localization`, every call carrying `bundle: .module` |

Three places this departs, each for a reason:

1. **The coordinator is a `NavigationStack`, not a `UINavigationController`.**
   Medtrum's and Dana's coordinators subclass `UINavigationController` and
   conform to `PumpManagerOnboarding` / `CompletionNotifying`, because that is
   what `PumpManagerUI.setupViewController` must hand back — see
   `Trio/Sources/Modules/PumpConfig/View/PumpSetupView.swift`, which is the
   `UIViewControllerRepresentable` on the other side of it. Those protocols
   are LoopKitUI's, the `PumpManagerUI` conformance is the adapter's job, and
   this package has no LoopKit dependency on purpose. The sequence and its
   enum are identical; the adapter wraps `YpsoSetupFlowView` in one
   `UIHostingController` inside its own coordinator and keeps the delegates
   there.

2. **No `HUDProvider` and no reservoir artwork.** Both kits ship a HUD and a
   drawn reservoir. The HUD is a `PumpManagerUI` member, so it belongs with
   the conformance. The one image here is the pump photo the drawer shows.

3. **The settings screen offers less than the other two.** No suspend, resume,
   manual temp basal, insulin type or time sync. Those all go through the
   LoopKit `PumpManager`, which is being written separately in
   `TrioPumpAdapter`. A button that cannot yet reach the pump would be worse
   than its absence. Everything answerable from the host alone — status and
   removal — is here.

## The seam

`Seam/YpsoPumpUIDriver.swift`. One protocol, written as *what a screen needs*;
the return types are `PumpHostKit`'s own, so nothing is re-modelled on the way
through and nothing can be embellished.

What the adapter has to provide:

| Member | What it must do |
|---|---|
| `driverInfo` | `YpsoDriver.info`. Nil means this build has no driver linked, and the scan screen says so instead of showing an empty list. |
| `discoveredPumps()` | Advertisements **the driver claimed** — `BluetoothScanner.advertisements()` filtered through `matchAdvertisement`, paired with the `DriverMatch` it returned. The UI does no matching; an advertisement that is not claimed must not arrive here. |
| `stopDiscovery()` | `CoreBluetoothTransport.stopScan()`. |
| `select(_:)` | Remember the chosen pump (address → serial, peripheral identifier). Throws to refuse; the thrown error's `description` is what the user sees. |
| `bondingState`, `bondingStates()` | `CoreBluetoothTransport.bondingState` and its `bondingStates` stream, passed through unchanged. Do not synthesise a `.bonded` the transport did not report. |
| `beginBonding()` | Touch an attribute the pump protects, so iOS starts pairing. Returns as soon as the attempt is under way; the outcome arrives on the stream. |
| `importSession(from:)` | `SessionLinkIntake.accept` for `.link`, `SessionFileIntake.accept` for `.file`. Throw `SessionImportError` unchanged — do not wrap it, do not add a reason. |
| `inspectServerKeyLink(_:)` | `PendoraLinkIntake.inspect(link:)`. Reads the link, reports the pump the bundle names, files nothing and burns nothing — it is what the drawer shows before the person confirms. |
| `importServerKey(from:)` | `PendoraLinkIntake.import(link:)` over the same `OneShotLinks`: the bundle names its own pump, so no serial is asked for. Throw `ServerKeyImportError` unchanged, for the same reason. |
| `keyProtection` | What `CryptoKeyStore` reported. Attestation, not a request. |
| `pairingReadiness()` | The four facts the drawer checks before it offers a button: a chosen pump, a stored pairing record, a server key on file for the serial, and the bond. It must send nothing **and create nothing** — in particular it must not ask for a key's public half, which files a fresh random key on first use. An environment that cannot look answers `.cannotTell`, which blocks pairing. |
| `pairPump()` | `Command.pair(address:serverKey:)`, through the same command gate as everything else. Check `pairingReadiness()` first and answer `.notAttempted` without sending anything. Never retry, and never turn `.unresolved` into a second attempt. |
| `snapshot()`, `snapshotUpdates()` | `engineState`, the last `PumpStatus`, when the pump last answered, and the paired serial. Nothing else; the screen renders only these. |
| `unpair()` | Erase `Slot.session` and come back `.unpaired`. |

`PreviewYpsoPump` conforms to all of it from values handed in at
construction, which is what every preview and every test drives.

The conformer that ships is `TrioPumpAdapter`'s: `TrioPumpManager` itself,
with the non-engine half — scanning, bonding, the two imports — behind its
`PumpSetupEnvironment`. See that package's README; `UIDriverTests` there is
the other end of this table, member for member.

### One `OneShotLinks`, whoever presents these screens

`YpsoSessionImportView` and the hand-over drawer are the driver-side copy of
the import step. The Trio app also has its own, in
`Trio/Sources/Modules/PumpSessionImport` + `Services/PumpSession`, and that is
the one `TrioApp.handleURL` routes to today — so these two screens compile into
the app and are not presented.

Whoever presents them must pass the app's own `OneShotLinks` into
`LiveYpsoSetupEnvironment(once:)`. There has to be exactly one behind both
paths: a link is burned on *recognition*, not on success, and a link burned on
one path that still looked fresh on the other would be a replayable transfer
of command of an insulin pump.

## What could not be built here

- **Anything that commands the pump.** Bolus, temp basal, suspend, resume,
  prime and time sync are `PumpManager` members; the adapter owns them, and
  the settings screen will grow those rows when they exist.
- **The HUD and the pump artwork**, for the reasons above.
- **The system pairing dialog.** iOS draws it. There is no API that hands an
  app the passkey, none that announces the sheet, and none that says whether a
  bond exists. `YpsoBondingView` is instructions and state, and says as much.

## The Pendora hand-over

A `pendora://session` link raises one drawer with two phases: a compact,
dismissable sheet proposing to add or replace the pump the link names, and —
on confirm — the same drawer risen to about two thirds and locked while the
offline key exchange runs. There is no wizard, and no screen asks for a
serial: `inspectServerKeyLink` reads it out of the bundle.

Three things about it are not negotiable.

1. **Nothing is spent before the person confirms.** `inspect` files nothing
   and burns nothing; `importServerKey` burns the link and files the key, once.
2. **A key that cannot be found is a blocker, not a maybe.** The host keystore
   mints an agreement key on first use, so a `KeyRef` that names nothing would
   not fail — it would succeed against a fresh random key and leave the pump
   holding a secret nobody has. `ServerKeyPresence.cannotTell` therefore
   refuses, and `PumpSetupEnvironment`'s default answer is `.cannotTell`.
3. **`.unresolved` is never retried.** An `Outcome.unknown` out of a pairing
   means the write may have landed and the pump may already have re-keyed. The
   drawer offers no retry button and the view model will not start a second
   attempt. A retry after an ordinary failure re-runs the pairing only: the
   link is already spent and is not opened twice.

## Three rules the screens keep

1. **A refusal shows the error's own sentence and nothing else.**
   `SessionImportError` and `ServerKeyImportError` are deliberately uniform —
   a wrong password, a flipped bit and a KDF this build will not run all give
   one message — and that uniformity is a security property, not a gap. See
   `Support/RefusalText.swift`, which whitelists the host's own error types by
   name: anything else — a keychain `OSStatus`, a file-system error — is
   flattened to one fixed sentence rather than echoed. (`as? any
   CustomStringConvertible` is not the test; every `Error` satisfies it, and
   what it then gives is Swift's reflection of the value, fields and all.)
2. **Nothing secret is rendered.** No blob, no link, no password, no key
   bytes — not in a label, not in a debug string, not in a preview fixture.
   `NothingSecretIsRenderedTests` feeds the view models links whose parameters
   are a known fixture and then searches everything they expose, including
   `String(describing:)` of the whole stage.
3. **A reported fact is never upgraded.** `HostKeyProtection.description` and
   `SessionExposure.description` are shown verbatim. "Sealed under a key held
   in this device's Secure Enclave…" is not shortened to "in the Secure
   Enclave": the private key is X25519 and no Secure Enclave can hold one.

## Localisation

`Sources/YpsoKitUI/Localization/Localizable.xcstrings`, the same string
catalog the other kits use, with `defaultLocalization: "en"`. Every
user-facing string goes through `Text(…, bundle: .module, comment:)` or
`String(localized:bundle:.module, comment:)` — the `bundle:` is needed because
this is a SwiftPM target and `Bundle.main` is the app's. The catalog ships
with the source language only; Xcode fills it on build, and translations
arrive the way they do for `MedtrumKit/Localization`.

Three sets of strings are **not** localised here, on purpose: the error
descriptions from `PumpHostKit`, `HostKeyProtection.description` and
`SessionExposure.description`. They are shown verbatim, and whoever localises
them has to do it where they are written.

## Running it

```sh
swift build
swift test      # 49 tests, no hardware

# Note: the repo's SwiftFormat phase once rewrote `@MainActor () -> Void` here
# to `@MainActor() -> Void`, which does not parse. `scripts/swiftformat.sh`
# now excludes this package; if a build ever fails with "expected type" on a
# view model's `onSomething` closure, that is what happened.
xcodebuild -scheme YpsoKitUI -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
```

`swift build` needs `PumpHostKit`'s bindings to have been built already — see
that package's README; the xcframework is not in git.

## Wiring it up

`YpsoKitUI` is a local SwiftPM package reference in `Trio.xcodeproj`, so its
resources (the string catalogue and `Assets.xcassets`) reach the app through
the generated `YpsoKitUI_YpsoKitUI.bundle` and `Bundle.module` resolves in the
app build. What remains:

1. Have `TrioPumpAdapter` conform its pump manager — or a small object it owns
   — to `YpsoPumpUIDriver`, per the table above, and build its
   `PumpManagerUI.setupViewController` around a `UIHostingController` of
   `YpsoSetupFlowView`, with `settingsViewController` showing
   `YpsoSettingsView`.
2. Add a `PumpCatalogEntry` for it in
   `Trio/Sources/APS/Devices/DeviceCatalog.swift` — manufacturer, name,
   `basalCapability` from the manager's `onboardingSupportedBasalRates`,
   `reportsRewindEvents: true`. That file is the whole of registration; there
   is no plugin `Info.plist` to add.
3. Nothing, for the common case: `YpsoSetupFlowView` registers `.onOpenURL`
   itself and routes to `accept(url:)`, separating `trio://` from `pendora://`
   by scheme, while the flow is on screen. `accept(url:)` stays public for a
   link that arrives with the flow *not* showing — the app routes the user to
   the pump screen and the link has to be opened again. `pendora` still has to
   be declared in `CFBundleURLTypes`; `Trio` already is.
4. Declare the `.trio-session` document type in `Info.plist`
   (`SessionFileType.typeIdentifier`, conforming to `public.data`), or the
   file picker on the import screen has nothing to offer.

Steps 3 and 4 overlap with `Trio/Sources/Modules/PumpSessionImport`, which
takes the same two links from inside the app. Whichever wins, there must be
exactly one `OneShotLinks` behind both, or a link burned on one path will
still look fresh on the other.
