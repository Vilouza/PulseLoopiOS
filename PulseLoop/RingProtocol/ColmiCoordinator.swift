import Foundation
@preconcurrency import CoreBluetooth

/// Coordinator for the Colmi R02 (and the wider Yawell ring family that shares this protocol).
/// Declares the rich capability set and recognizes the ring by its advertised name / service UUIDs.
@MainActor
final class ColmiCoordinator: WearableCoordinator {
    nonisolated deinit {}   // skip the main-actor isolated-deinit hop (crashes on older sim runtimes)

    static let deviceType: RingDeviceType = .colmiR02

    /// The whole Colmi/Yawell ring family advertises under many names but shares one protocol, so
    /// they all route through `ColmiDriver`. Patterns mirror GadgetBridge's `yawell/ring` coordinators.
    private static let serviceV1 = CBUUID(string: ColmiUUIDs.serviceV1)
    private static let serviceV2 = CBUUID(string: ColmiUUIDs.serviceV2)

    static func matches(name: String?, advertisement: AdvertisementInfo) -> Bool {
        if WearableModel.model(advertisedName: name)?.family == .colmiR02 {
            return true
        }
        if advertisement.serviceUUIDs.contains(serviceV1) || advertisement.serviceUUIDs.contains(serviceV2) {
            return true
        }
        return false
    }

    /// The raw-sensor modes each add an on-demand measurement the stock protocol lacks, so their
    /// "Measure" buttons in Vitals appear only while the matching setting is on. Read when the driver
    /// is installed, hence the "reconnect the ring" note next to the toggles.
    var capabilities: Set<WearableCapability> {
        var caps: Set<WearableCapability> = [
            .heartRate, .spo2, .steps, .sleep, .battery,
            .remSleep, .stress, .hrv, .temperature,
            .manualHeartRate, .realtimeHeartRate, .realtimeSteps,
            .findDevice, .powerOff, .factoryReset,
            .measurementInterval, .spo2History,
        ]
        if ColmiRawTemperature.isEnabled { caps.insert(.manualTemperature) }
        if ColmiRawOxygen.isEnabled { caps.insert(.manualSpo2) }
        return caps
    }

    let iconSystemName = "circle.circle.fill"

    func makeDriver(writer: RingCommandWriter) -> WearableDriver {
        ColmiDriver(writer: writer)
    }
}
