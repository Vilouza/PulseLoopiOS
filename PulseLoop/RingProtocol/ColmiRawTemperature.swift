import Foundation

/// Opt-in **raw skin temperature** for QRing-family rings (Yawell R21, firmware RF22B 2.00.12–2.00.15).
///
/// ## Why
///
/// The temperature these rings log (`0xbc 0x25` history) and stream on demand (`0x69 0x0b`) is not the
/// sensor reading: the firmware maps the CT1721 value through a body-temperature-looking curve first
/// (28.0–36.0 °C of skin becomes 36.0–37.0 °C, in 0.1 °C steps per 0.8 °C), and on some firmware
/// (2.00.14) the logged value stays frozen for days. The real reading only leaves the ring on the
/// factory "raw sensor" stream:
///
/// - `a1 04` starts it. The ring then sends four frames a second: `a1 01`, `a1 02`, `a1 03`, `a1 05`.
/// - `a1 05 <hi> <lo>` carries the temperature in tenths of a degree Celsius, **big-endian**.
/// - `a1 05` (as a command) stops the sensor session `a1 04` started. `a1 02` only stops the frames:
///   the optical sensor stays on, its LEDs keep flashing and the battery drains until the ring is put
///   on its charger. Always send `a1 05`.
/// - `a1 ff` means the ring refused because it believes it is charging.
///
/// Read from the 2.00.15 firmware image and observed on R21 hardware (2.00.12 and 2.00.14).
///
/// ## What the mode does
///
/// With the setting on, an on-demand temperature measurement uses a short raw burst instead of
/// `0x69 0x0b`, and the ring's converted history is no longer imported — so the temperature series
/// holds real skin readings only.
///
/// A second switch (`autoDefaultsKey`, off by default) also takes one burst after each half-hourly
/// temperature the ring logs (`0x73 0x27`). It is off by default for a reason found on hardware: if
/// the Bluetooth link drops during a burst, the stop never reaches the ring. The ring then keeps its
/// sensor on, LEDs flashing, and **accepts no new connection until it is put on its charger**
/// (reproduced on purpose: 98 s of failed reconnections, success only on the charger). Unattended
/// bursts at night, when the link drops most, are therefore a bad trade. The burst is also kept as
/// short as the sensor allows, to narrow that window.
enum ColmiRawTemperature {
    /// `UserDefaults` / `@AppStorage` key of the opt-in switch. Off by default.
    static let defaultsKey = "colmiRawTemperatureEnabled"

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }

    /// Key of the "also measure automatically" switch. Off by default; only read while `isEnabled`.
    static let autoDefaultsKey = "colmiRawTemperatureAutoEnabled"

    static var isAutoEnabled: Bool { isEnabled && UserDefaults.standard.bool(forKey: autoDefaultsKey) }

    // `0xa1` sub-commands (first parameter byte).
    static let stopFrames: UInt8 = 0x02
    static let start: UInt8 = 0x04
    static let stop: UInt8 = 0x05

    // `0xa1` reply sub-types (byte 1).
    static let temperatureFrame: UInt8 = 0x05
    static let refusedFrame: UInt8 = 0xff

    /// Readings a burst collects before it settles: one a second, so about five seconds. The value is
    /// stable from the second or third reading (ten bursts of ten readings on an R21).
    static let burstSamples = 5
    /// The first readings can be stale (kept from the previous session) or zero.
    static let skippedSamples = 2
    /// How many of the last readings the settled value is the median of.
    static let settledOver = 3
    /// How long the ring gets to answer a battery request before a burst is started. No answer means
    /// the link is already failing, and a burst started on it could never be stopped.
    static let linkCheckTimeout: TimeInterval = 3
    /// A burst is refused until the connection has held this long. Drops come in clusters, and a drop
    /// during a burst leaves the ring unreachable until it is put on its charger.
    static let minimumLinkAge: TimeInterval = 120

    /// Skin, not body: a cold finger reads in the mid-twenties.
    static let plausibleRange: ClosedRange<Double> = 15...45

    /// A burst marked due by `0x73 0x27` is skipped if one ran less than this long ago. Short, so that
    /// bursts lock onto the ring's own half-hour marks even when the first one was taken off-schedule.
    static let minimumAutoInterval: TimeInterval = 10 * 60
    /// With no burst for this long — a missed `0x73 0x27` — a logged heart rate (`0x73 0x01`, every
    /// five minutes) starts one anyway. Longer than a half hour so it never pre-empts the mark.
    static let fallbackAutoInterval: TimeInterval = 40 * 60

    /// Posted (main actor) when the ring reports it has just logged a reading. `object` is the `0x73`
    /// subtype as an `NSNumber`.
    static let ringLoggedReading = Notification.Name("ColmiRawTemperature.ringLoggedReading")

    /// °C from an `a1 05` frame's two value bytes; nil for the "no reading yet" zero.
    static func celsius(hi: UInt8, lo: UInt8) -> Double? {
        let tenths = (Int(hi) << 8) | Int(lo)
        return tenths > 0 ? Double(tenths) / 10 : nil
    }

    /// The settled value of a burst: the median of the last `settledOver` readings once the first
    /// `skippedSamples` are dropped. Nil when nothing usable was collected.
    static func settled(_ readings: [Double]) -> Double? {
        let usable = readings.count > skippedSamples ? Array(readings.dropFirst(skippedSamples)) : readings
        let tail = usable.suffix(settledOver).sorted()
        guard !tail.isEmpty else { return nil }
        return tail[tail.count / 2]
    }
}
