import Combine
import Foundation
import LoopKit
import LoopKitUI
import SwiftDate
import SwiftUI

extension PumpConfig {
    final class StateModel: BaseStateModel<Provider> {
        @Published var setupPump = false
        private(set) var setupPumpEntry: PumpCatalogEntry?
        @Published var pumpState: PumpDisplayState?
        private(set) var initialSettings: PumpInitialSettings = .default
        @Injected() var bluetoothManager: BluetoothStateManager!
        @Injected() var logExport: LogExport!
        @Injected() var pumpSessionIntake: PumpSessionIntake!

        /// What kind of link is waiting, if any. Never the link: the URL is
        /// held by the intake, unrendered, until the driver's flow claims it.
        @Published var waitingLink: PumpLinkKind?

        /// The hand-over drawer, when a server-key link raised one.
        @Published var handover: ((AnyView) -> AnyView)?


        override func subscribe() {
            // A pairing or key link that arrived from outside the app. It is
            // for this pump and no other, so it opens that driver's own flow
            // rather than the device picker — which would ask the user to add
            // a pump they already have and to scan for one the link does not
            // need.
            pumpSessionIntake.waitingLink
                .receive(on: DispatchQueue.main)
                .sink { [weak self] kind in
                    self?.waitingLink = kind
                    guard kind != nil else { return }
                    Task { @MainActor in self?.openFlowForWaitingLink() }
                }
                .store(in: &lifetime)

            provider.pumpDisplayState
                .receive(on: DispatchQueue.main)
                .assign(to: \.pumpState, on: self)
                .store(in: &lifetime)
            Task {
                let basalSchedule = BasalRateSchedule(
                    dailyItems: await provider.getBasalProfile().map {
                        RepeatingScheduleValue(
                            startTime: $0.minutes.minutes.timeInterval,
                            value: Double($0.rate).roundedDouble(toPlaces: 3)
                        )
                    }
                )

                let pumpSettings = provider.pumpSettings()

                await MainActor.run {
                    initialSettings = PumpInitialSettings(
                        maxBolusUnits: Double(pumpSettings.maxBolus),
                        maxBasalRateUnitsPerHour: Double(pumpSettings.maxBasal),
                        basalSchedule: basalSchedule!
                    )
                }
            }
        }

        func addPump(_ entry: PumpCatalogEntry) {
            setupPumpEntry = entry
            setupPump = true
        }

        /// Open the YpsoPump flow, which is where a waiting link is spent.
        ///
        /// Two cases, and the difference matters:
        ///
        /// * **A pump is already configured.** The sheet shows that manager's
        ///   own screens (`PumpSettingsView` → `settingsViewController`), so
        ///   the link reaches the manager that holds the keychain namespace
        ///   it belongs to, rather than starting onboarding beside it. If the
        ///   configured pump is some *other* driver, nothing is opened: Trio
        ///   drives one pump, the link is not for this one, and the link is
        ///   left waiting rather than discarded.
        /// * **No pump yet.** The catalogue entry for this driver is set up
        ///   directly — the same route the picker takes once a user has
        ///   chosen, minus the choosing.
        ///
        /// The link is not touched here. The flow claims it from the intake
        /// as it appears, and spends it through the one import path.
        @MainActor func openFlowForWaitingLink() {
            guard let kind = waitingLink, !setupPump else { return }

            // A hand-over is one drawer, not a setup flow inside a sheet: the
            // bundle names the pump, so there is nothing to scan for or choose.
            if kind == .serverKey {
                guard let make = PumpLinkRouting.makeHandover,
                      let url = pumpSessionIntake.claimWaitingLink() else { return }
                handover = make(url, provider.apsManager.pumpManager) { [weak self] pump in
                    // A pump the app had not configured yet is only Trio's
                    // once the pairing succeeded.
                    self?.adopt(pump)
                }
                return
            }

            guard let identifier = PumpLinkRouting.driverIdentifier else { return }

            if let configured = provider.apsManager.pumpManager {
                guard configured.pluginIdentifier == identifier else { return }
                setupPump = true
                return
            }

            guard let entry = DeviceCatalog.pumpEntry(id: identifier) else { return }
            addPump(entry)
        }
    }
}

extension PumpConfig.StateModel {
    /// Hand a freshly paired pump to the app, unless it is already the one
    /// configured. The insulin curve follows the pump, as it does after any
    /// other onboarding.
    @MainActor func adopt(_ pump: PumpManager) {
        guard provider.apsManager.pumpManager !== pump else { return }
        guard let onboarding = pump as? PumpManagerUI else { return }
        pumpManagerOnboarding(didCreatePumpManager: onboarding)
    }
}

extension PumpConfig.StateModel: CompletionDelegate {
    func completionNotifyingDidComplete(_: CompletionNotifying) {
        setupPump = false
    }
}

extension PumpConfig.StateModel: PumpManagerOnboardingDelegate {
    func pumpManagerOnboarding(didCreatePumpManager pumpManager: PumpManagerUI) {
        provider.setPumpManager(pumpManager)
        if let insulinType = pumpManager.status.insulinType {
            settingsManager.updateInsulinCurve(insulinType)
        }
    }

    func pumpManagerOnboarding(didOnboardPumpManager _: PumpManagerUI) {
        // nothing to do
    }

    func pumpManagerOnboarding(didPauseOnboarding _: PumpManagerUI) {
        // TODO:
    }
}
