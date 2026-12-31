import Foundation

/// **Night oxygen**: back-to-back unfiltered SpO2 measurements for a whole night, on QRing-family
/// rings (Yawell R21, firmware RF22B 2.00.14).
///
/// The ring measures SpO2 once an hour on its own, which says nothing about what happens between two
/// marks. This mode chains on-demand measurements (`69 03`, about 31 s each) with the debug sample
/// stream on (`c5 01`, see `ColmiRawOxygen`), so the unfiltered value is read roughly every 35 s.
///
/// Observed on an R21 over 20 minutes: 33 measurements, 25 729 samples, sensor active 83 % of the
/// time, no disconnection. Two things were also observed and are handled here:
///
/// - The ring's own five-minute heart-rate measurement lands in the middle of a run now and then. That
///   run lasts longer (43 s instead of ~31 s) and the next one can report a false low value (92–93 on
///   a finger otherwise reading 97–99). Both are discarded.
/// - A loose ring reads low. Each second of the stream is kept with the light levels and their swing,
///   so a low value can be checked against the signal that produced it.
///
/// This is a screening aid, not a medical device: one value every 35 s misses short events, and the
/// ring's algorithm has never been compared with a reference oximeter.
enum ColmiNightOxygen {
    /// Set while a night session runs. The driver then feeds `Aggregator` instead of
    /// `ColmiRawOxygen.Tracker`, and the scheduled raw-temperature burst stands down.
    static let activeDefaultsKey = "colmiNightOxygenActive"

    static var isActive: Bool { UserDefaults.standard.bool(forKey: activeDefaultsKey) }

    /// Posted for each finished second of the sample stream. `userInfo["second"]` is a `Second`.
    static let secondNotification = Notification.Name("ColmiNightOxygen.second")

    /// A run with no two-channel sample for this long has ended (the radio delivers frames in bunches,
    /// with gaps of up to three seconds).
    static let runQuietInterval: TimeInterval = 4
    /// A run that streamed nothing at all after this long is given up (ring busy, or not worn).
    static let runStartTimeout: TimeInterval = 20
    /// Hard limit on one run.
    static let runTimeout: TimeInterval = 75
    /// A clean run streams for about 31 s; longer means the ring measured something else in the middle.
    static let disturbedRunLength: TimeInterval = 40

    /// One optical sample: the two light channels as sent (16 bits, wrapping), the accelerometer and
    /// the algorithm's result byte. Kept raw because the pulse wave is readable in it: on a still hand
    /// the beats, and through them the breathing rhythm, can be recovered afterwards (observed on an
    /// R21: paced breathing at 12 per minute read back as 11.9, and the oscillation flattened during a
    /// breath hold).
    struct Sample: Equatable, Sendable {
        var channel1: Int
        var channel2: Int
        var x: Int
        var y: Int
        var z: Int
        var result: Int
    }

    /// One second of the `c5` sample stream.
    struct Second: Equatable, Sendable {
        /// Start of the second.
        var at: Date
        /// Samples with both light channels (an SpO2 measurement).
        var oxygenSamples = 0
        /// Samples with one light channel (the ring's own heart-rate measurement).
        var pulseSamples = 0
        /// The algorithm's last unfiltered SpO2 in this second, if it had one.
        var value: Int?
        /// Mean level and swing (max − min) of each light channel over the two-channel samples.
        var level1 = 0
        var level2 = 0
        var swing1 = 0
        var swing2 = 0
        /// Sum of the accelerometer changes between consecutive samples: 0 for a still hand.
        var motion = 0
        /// Every sample of the second, in arrival order.
        var samples: [Sample] = []
    }

    /// Turns the 25 Hz `c5` frames into one `Second` per second.
    struct Aggregator {
        private var current: Second?
        private var sum1 = 0
        private var sum2 = 0
        private var min1 = Int.max
        private var max1 = Int.min
        private var min2 = Int.max
        private var max2 = Int.min
        private var lastAxes: [Int]?

        /// Feed every normal-channel frame. Returns the previous second once a frame from a later
        /// second arrives; frames that are not samples are ignored.
        mutating func observe(_ data: Data, now: Date = Date()) -> Second? {
            guard let packet = ColmiPacket(validating: data) else { return nil }
            let v = packet.bytes
            guard v[0] == ColmiRawOxygen.command else { return nil }

            let stamp = Date(timeIntervalSinceReferenceDate: now.timeIntervalSinceReferenceDate.rounded(.down))
            var finished: Second?
            if let open = current, open.at != stamp {
                finished = close()
            }
            if current == nil { current = Second(at: stamp) }

            let channel1 = ColmiBytes.u16(v[1], v[2])
            let channel2 = ColmiBytes.u16(v[3], v[4])
            let axes = [Self.signed(v[5], v[6]), Self.signed(v[7], v[8]), Self.signed(v[9], v[10])]
            if let lastAxes {
                current?.motion += zip(axes, lastAxes).reduce(0) { $0 + abs($1.0 - $1.1) }
            }
            lastAxes = axes
            current?.samples.append(Sample(channel1: channel1, channel2: channel2,
                                           x: axes[0], y: axes[1], z: axes[2], result: Int(v[11])))

            if channel2 != 0 {
                current?.oxygenSamples += 1
                sum1 += channel1
                sum2 += channel2
                min1 = min(min1, channel1); max1 = max(max1, channel1)
                min2 = min(min2, channel2); max2 = max(max2, channel2)
                let value = Int(v[11])
                if RingEventBridge.spo2Range.contains(value) { current?.value = value }
            } else if channel1 != 0 {
                current?.pulseSamples += 1
            }
            return finished
        }

        /// The second in progress, if any — call when the stream has gone quiet.
        mutating func flush() -> Second? {
            current == nil ? nil : close()
        }

        private mutating func close() -> Second? {
            guard var second = current else { return nil }
            if second.oxygenSamples > 0 {
                second.level1 = sum1 / second.oxygenSamples
                second.level2 = sum2 / second.oxygenSamples
                second.swing1 = max1 - min1
                second.swing2 = max2 - min2
            }
            current = nil
            sum1 = 0; sum2 = 0
            min1 = .max; max1 = .min; min2 = .max; max2 = .min
            return second
        }

        private static func signed(_ lo: UInt8, _ hi: UInt8) -> Int {
            Int(Int16(bitPattern: UInt16(lo) | (UInt16(hi) << 8)))
        }
    }

    /// One chained measurement, as the session follows it.
    struct Run: Equatable {
        var startedAt: Date
        /// The algorithm's value in each second that carried one, in order.
        var values: [Int] = []
        var lastOxygenAt: Date?
        var sawPulseMeasurement = false

        init(startedAt: Date) { self.startedAt = startedAt }

        mutating func add(_ second: Second) {
            guard second.at >= startedAt.addingTimeInterval(-1) else { return }   // tail of the previous run
            if second.oxygenSamples > 0 {
                lastOxygenAt = second.at
                if let value = second.value { values.append(value) }
            }
            // A heart-rate measurement before the first SpO2 sample is the ring finishing its own
            // business; one after it cut into this run.
            if second.pulseSamples > 0, lastOxygenAt != nil { sawPulseMeasurement = true }
        }

        /// The run's reading: the last value the algorithm streamed.
        var reading: Int? { values.last }

        var isDisturbed: Bool {
            if sawPulseMeasurement { return true }
            guard let lastOxygenAt else { return false }
            return lastOxygenAt.timeIntervalSince(startedAt) > ColmiNightOxygen.disturbedRunLength
        }

        /// Whether the run is over at `now`.
        func hasEnded(at now: Date) -> Bool {
            if now.timeIntervalSince(startedAt) > ColmiNightOxygen.runTimeout { return true }
            if let lastOxygenAt {
                return now.timeIntervalSince(lastOxygenAt) > ColmiNightOxygen.runQuietInterval
            }
            return now.timeIntervalSince(startedAt) > ColmiNightOxygen.runStartTimeout
        }
    }

    struct Reading: Equatable, Sendable {
        var at: Date
        var value: Int
    }

    /// What a night's readings add up to.
    struct Summary: Equatable {
        var count = 0
        var minimum: Int?
        var median: Int?
        /// Readings of 90 % or less.
        var lowReadings = 0
        /// Drops of `dipDepth` points or more below the preceding five minutes; a run of consecutive
        /// low readings counts once.
        var dips = 0
        /// Time actually covered by readings, in hours (gaps longer than `coverageGap` are not counted).
        var hoursCovered = 0.0

        var dipsPerHour: Double? { hoursCovered >= 0.25 ? Double(dips) / hoursCovered : nil }
    }

    static let dipDepth = 3
    static let baselineWindow: TimeInterval = 5 * 60
    static let baselineMinimumReadings = 3
    static let coverageGap: TimeInterval = 90

    static func summarize(_ readings: [Reading]) -> Summary {
        var summary = Summary()
        guard !readings.isEmpty else { return summary }
        let values = readings.map(\.value).sorted()
        summary.count = values.count
        summary.minimum = values.first
        summary.median = values[values.count / 2]
        summary.lowReadings = values.filter { $0 <= 90 }.count

        var inDip = false
        var covered: TimeInterval = 0
        for (index, reading) in readings.enumerated() {
            if index > 0 {
                let gap = reading.at.timeIntervalSince(readings[index - 1].at)
                if gap > 0, gap <= coverageGap { covered += gap }
            }
            // Baseline: the median of the readings in the five minutes before this one. A median, so
            // a few low readings in that window do not drag the reference down with them.
            let earlier = readings[..<index].filter {
                reading.at.timeIntervalSince($0.at) <= baselineWindow
            }.map(\.value).sorted()
            guard earlier.count >= baselineMinimumReadings else { inDip = false; continue }
            let baseline = earlier[earlier.count / 2]
            if baseline - reading.value >= dipDepth {
                if !inDip { summary.dips += 1 }
                inDip = true
            } else {
                inDip = false
            }
        }
        summary.hoursCovered = covered / 3600
        return summary
    }
}
