import Foundation

/// Opt-in **raw blood oxygen** for QRing-family rings (Yawell R21, firmware RF22B 2.00.14–2.00.15).
///
/// ## Why
///
/// The SpO2 these rings log and report is filtered by the firmware before it leaves: any reading of
/// 90 % or less is replaced with a random 93–96, and a measurement that produced nothing is logged as
/// a random 93–99 (read from the 2.00.15 image). A drop can therefore never show up in the ring's
/// history, and a value in that band may be invented.
///
/// The unfiltered value is available on a debug sample stream:
///
/// - `c5 01` turns the stream on, `c5 00` off. The ring sends no acknowledgement.
/// - While it is on, every optical measurement the ring takes — its own five-minute heart rate, its
///   hourly SpO2, or one started with `69 03` — streams one `c5` frame per sensor sample (25 Hz):
///   bytes 1–2 and 3–4 are the two light channels (16-bit LE), byte 11 is the algorithm's current
///   result. During an SpO2 measurement both channels are non-zero and byte 11 is the SpO2 **before**
///   the filter; during a heart-rate measurement the second channel is zero and byte 11 is the bpm.
/// - The ring announces each SpO2 it logs with `73 03`, right as the stream ends.
///
/// Verified on an R21 (2.00.14): an on-demand run streamed 731 samples and settled on 98 while the
/// ring reported 99; the ring's own 12:32 measurement streamed 408 samples ending on 97.
///
/// ## What the mode does
///
/// With the setting on the stream is enabled on connect. The app records the unfiltered value each
/// time the ring logs an SpO2 (hourly, no command sent), an on-demand SpO2 runs a real `69 03`
/// measurement and settles on the unfiltered value, and the ring's filtered SpO2 history is no
/// longer imported.
enum ColmiRawOxygen {
    /// `UserDefaults` / `@AppStorage` key of the opt-in switch. Off by default.
    static let defaultsKey = "colmiRawOxygenEnabled"
    /// Set once `c5 01` has been sent, so a later connect with the setting off sends one `c5 00`.
    static let armedDefaultsKey = "colmiRawOxygenStreamArmed"

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }

    static let command: UInt8 = 0xc5
    static let streamOn: UInt8 = 0x01
    static let streamOff: UInt8 = 0x00
    /// `0x69` / `0x6a` reading type of an SpO2 measurement.
    static let readingType: UInt8 = 0x03

    /// How long after the last two-channel sample a `73 03` still belongs to that measurement.
    static let announcementWindow: TimeInterval = 90
    /// An on-demand run keeps streaming values after its first one; nothing more is reported for it
    /// until its `6a 03` stop is acknowledged, or this long has passed.
    static let onDemandQuietPeriod: TimeInterval = 120

    /// Follows the `c5` stream and turns it into at most one SpO2 reading per measurement.
    struct Tracker {
        private var last: Int?
        private var lastAt: Date?
        /// When an on-demand run was last reported (see `onDemandQuietPeriod`).
        private var onDemandReportedAt: Date?

        /// Feed every normal-channel frame. Returns the unfiltered SpO2 when a measurement completes:
        /// on the ring's `73 03` announcement (its own hourly measurement), or on the first value the
        /// ring reports for an on-demand run (`69 03 00 <value>`). In the on-demand case the ring's own
        /// value is the fallback if the stream carried none.
        mutating func observe(_ data: Data, now: Date = Date()) -> Int? {
            guard let packet = ColmiPacket(validating: data) else { return nil }
            let v = packet.bytes
            switch v[0] {
            case ColmiRawOxygen.command:
                // Two light channels = an SpO2 measurement; one = heart rate (byte 11 is then a bpm).
                let secondChannel = ColmiBytes.u16(v[3], v[4])
                let value = Int(v[11])
                if secondChannel != 0, RingEventBridge.spo2Range.contains(value) {
                    last = value
                    lastAt = now
                }
                return nil
            case ColmiCommandID.notification where v[1] == ColmiCommandID.notifNewSpo2:
                // An on-demand run already reported is not reported again if the ring also logs it.
                let pending = take(now: now)
                return onDemandInFlight(now: now) ? nil : pending
            case ColmiCommandID.manualHeartRate where v[1] == ColmiRawOxygen.readingType:
                guard v[2] == 0, v[3] > 0, !onDemandInFlight(now: now) else { return nil }
                onDemandReportedAt = now
                return take(now: now) ?? Int(v[3])
            case ColmiCommandID.realtimeStop where v[1] == ColmiRawOxygen.readingType:
                onDemandReportedAt = nil   // stop acknowledged: the run is over
                return nil
            default:
                return nil
            }
        }

        private func onDemandInFlight(now: Date) -> Bool {
            guard let onDemandReportedAt else { return false }
            return now.timeIntervalSince(onDemandReportedAt) < ColmiRawOxygen.onDemandQuietPeriod
        }

        /// The pending value, once: a second trigger for the same measurement gets nothing.
        private mutating func take(now: Date) -> Int? {
            defer { last = nil; lastAt = nil }
            guard let last, let lastAt, now.timeIntervalSince(lastAt) <= ColmiRawOxygen.announcementWindow else {
                return nil
            }
            return last
        }
    }
}
