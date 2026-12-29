import Foundation
import HealthKit
import Swinject

final class ServiceAssembly: Assembly {
    func assemble(container: Container) {
        container.register(NotificationCenter.self) { _ in Foundation.NotificationCenter.default }
        container.register(Broadcaster.self) { _ in BaseBroadcaster() }
        container.register(CalendarManager.self) { r in BaseCalendarManager(resolver: r) }
        container.register(HKHealthStore.self) { _ in HKHealthStore() }
        container.register(HealthKitManager.self) { r in BaseHealthKitManager(resolver: r) }
        container.register(TrioAlertManager.self) { r in BaseTrioAlertManager(resolver: r) }
            .inObjectScope(.container)
        container.register(GlucoseAlertCoordinator.self) { r in GlucoseAlertCoordinator(resolver: r) }
            .inObjectScope(.container)
        container.register(NotLoopingMonitor.self) { r in NotLoopingMonitor(resolver: r) }
            .inObjectScope(.container)
        container.register(UserNotificationsManager.self) { r in BaseUserNotificationsManager(resolver: r) }
        container.register(WatchManager.self) { r in BaseWatchManager(resolver: r) }
        container.register(BolusCalculationManager.self) { r in BaseBolusCalculationManager(resolver: r) }
        container.register(GarminManager.self) { r in BaseGarminManager(resolver: r) }
        container.register(ContactImageManager.self) { r in BaseContactImageManager(resolver: r) }
        container.register(AlertPermissionsChecker.self) { r in AlertPermissionsChecker(resolver: r) }
        if #available(iOS 16.2, *) {
            container.register(LiveActivityManager.self) { r in
                LiveActivityManager(resolver: r)
            }
        }
        container.register(IOBService.self) { r in BaseIOBService(resolver: r) }
        container.register(MealTimeReminderService.self) { r in BaseMealTimeReminderService(resolver: r) }
            .inObjectScope(.container)
        container.register(BolusSafetyValidator.self) { r in BaseBolusSafetyValidator(resolver: r) }
        container.register(CarbEntryMutationService.self) { r in BaseCarbEntryMutationService(resolver: r) }
            .inObjectScope(.container)
        container.register(AdjustmentManager.self) { r in BaseAdjustmentManager(resolver: r) }
            .inObjectScope(.container)
        container.register(TherapyProfileManager.self) { r in BaseTherapyProfileManager(resolver: r) }
            .inObjectScope(.container)
        container.register(TrioRemoteControl.self) { r in TrioRemoteControl(resolver: r) }
            .inObjectScope(.container)
        container.register(TelemetryClient.self) { r in TelemetryClient(resolver: r) }
            .inObjectScope(.container)
        container.register(TelemetryAttestor.self) { r in TelemetryAttestor(resolver: r) }
            .inObjectScope(.container)
        container.register(LogExport.self) { r in LogExport(resolver: r) }

        // The TesseraKit device path. It shares Core Data with the LoopKit path, and nothing else.
        container.register(TesseraPumpEventStore.self) { r in
            let settings = r.resolve(SettingsManager.self)
            return TesseraPumpEventStore(
                insulinSnapshot: { [weak settings] in
                    guard let settings else { return TesseraInsulinSnapshot() }
                    let preferences = settings.preferences
                    return TesseraInsulinSnapshot(
                        insulinType: TesseraSettingsHost.storedInsulinType(),
                        curve: preferences.curve,
                        actionDuration: settings.pumpSettings.insulinActionCurve,
                        peakTime: IobCalculation.lookupPeak(
                            curve: preferences.curve,
                            useCustomPeakTime: preferences.useCustomPeakTime,
                            insulinPeakTime: preferences.insulinPeakTime
                        ).map { Decimal($0) }
                    )
                },
                onStatus: { report in
                    r.resolve(DeviceDataManager.self)?.receive(report)
                }
            )
        }.inObjectScope(.container)
        container.register(TesseraGlucoseStore.self) { _ in TesseraGlucoseStore() }
            .inObjectScope(.container)
        container.register(TesseraDeviceStateStore.self) { _ in TesseraDeviceStateStore() }
            .inObjectScope(.container)
        container.register(TesseraPumpService.self) { r in
            // Before the registry is made: a driver reads the interval as it is built.
            TesseraDeviceRegistry.installSettingsHost()
            // This container builds the device manager. If the code resolves it here, it makes a cycle.
            return TesseraPumpService(
                eventStore: r.resolve(TesseraPumpEventStore.self)!,
                deviceState: r.resolve(TesseraDeviceStateStore.self)!,
                // A pump write does not ask for a loop. The heartbeat reads the
                // pump before each loop, which is what the LoopKit drivers give.
                loop: TesseraLoopTrigger(
                    onGlucose: { _ in
                        r.resolve(DeviceDataManager.self)?.recommendsLoop.send()
                    }
                ),
                alerts: TesseraAlertPresenter(alerts: { r.resolve(TrioAlertManager.self) }),
                limits: {
                    guard let settings = r.resolve(SettingsManager.self)?.pumpSettings else { return nil }
                    return (maxBolus: settings.maxBolus, maxBasal: settings.maxBasal)
                },
                onAttach: { name, artwork in
                    r.resolve(DeviceDataManager.self)?.nameDevice(name, artwork: artwork)
                },
                readInterval: { await TesseraDeviceRegistry.readIntervalSeconds() },
                onNotice: { highlight in
                    (r.resolve(DeviceDataManager.self) as? BaseDeviceDataManager)?
                        .publishHighlight(highlight)
                }
            )
        }.inObjectScope(.container)
        container.register(TesseraGlucoseSensing.self) { r in
            TesseraGlucoseSensing(service: { r.resolve(TesseraSensorService.self) })
        }.inObjectScope(.container)
        container.register(TesseraSensorService.self) { r in
            TesseraDeviceRegistry.installSettingsHost()
            let sensing = { r.resolve(TesseraGlucoseSensing.self) }
            return TesseraSensorService(
                deviceState: r.resolve(TesseraDeviceStateStore.self)!,
                store: TesseraReadingRelay(
                    subject: { sensing()?.subject },
                    latest: { r.resolve(GlucoseStorage.self)?.syncDate() }
                ),
                // The app stores the readings through the seam, and the loop
                // runs on what it stored.
                loop: TesseraLoopTrigger(
                    onGlucose: { _ in
                        r.resolve(DeviceDataManager.self)?.recommendsLoop.send()
                    }
                ),
                alerts: TesseraAlertPresenter(alerts: { r.resolve(TrioAlertManager.self) }),
                onAttachmentChange: { attachment in
                    sensing()?.setAttachment(attachment)
                    r.resolve(FetchGlucoseManager.self)?.rebindGlucoseDevice()
                },
                // The sensor speaks about itself far more often than it is
                // attached, and the home screen reads this on its own
                // clock. Nothing is rebound here.
                onSensorChange: { info in
                    sensing()?.setSensorInfo(info)
                }
            )
        }.inObjectScope(.container)
    }

    static func wirePumpRead(_ r: Resolver) {
        guard let manager = r.resolve(DeviceDataManager.self) as? BaseDeviceDataManager else { return }
        manager.readExternalPumpData = { await r.resolve(APSManager.self)?.readPumpData() ?? false }
        manager.readExternalBolusStep = { r.resolve(APSManager.self)?.smallestBolus }
        manager.setExternalHeartbeat = { last, interval in
            await r.resolve(APSManager.self)?.setPumpHeartbeat(lastReading: last, interval: interval)
        }
    }
}
