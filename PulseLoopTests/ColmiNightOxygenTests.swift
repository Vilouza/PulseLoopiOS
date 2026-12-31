import XCTest
@testable import PulseLoop

/// Night-oxygen mode (`ColmiNightOxygen`): the per-second aggregation of the `c5` sample stream, the
/// rules that end and discard a run, and the night's summary.
final class ColmiNightOxygenTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func sample(channel1: Int, channel2: Int, result: UInt8, x: Int16 = 0) -> Data {
        var content = [UInt8](repeating: 0, count: 12)
        content[0] = 0xc5
        content[1] = UInt8(channel1 & 0xff); content[2] = UInt8(channel1 >> 8)
        content[3] = UInt8(channel2 & 0xff); content[4] = UInt8(channel2 >> 8)
        let raw = UInt16(bitPattern: x)
        content[5] = UInt8(raw & 0xff); content[6] = UInt8(raw >> 8)
        content[11] = result
        return ColmiPacket.frame(content)
    }

    func testAggregatorGroupsSamplesBySecond() {
        var aggregator = ColmiNightOxygen.Aggregator()
        XCTAssertNil(aggregator.observe(sample(channel1: 40_000, channel2: 48_000, result: 0), now: t0))
        XCTAssertNil(aggregator.observe(sample(channel1: 40_200, channel2: 48_100, result: 97, x: 5),
                                        now: t0.addingTimeInterval(0.4)))
        XCTAssertNil(aggregator.observe(sample(channel1: 40_100, channel2: 48_300, result: 98, x: -5),
                                        now: t0.addingTimeInterval(0.8)))
        // A frame from the next second closes the first one.
        let second = aggregator.observe(sample(channel1: 9_000, channel2: 0, result: 61),
                                        now: t0.addingTimeInterval(1.2))
        XCTAssertEqual(second?.at, t0)
        XCTAssertEqual(second?.oxygenSamples, 3)
        XCTAssertEqual(second?.pulseSamples, 0)
        XCTAssertEqual(second?.value, 98)
        XCTAssertEqual(second?.level1, 40_100)
        XCTAssertEqual(second?.swing1, 200)
        XCTAssertEqual(second?.swing2, 300)
        XCTAssertEqual(second?.motion, 15)   // 0 → 5 → -5
        XCTAssertEqual(second?.samples.count, 3)
        XCTAssertEqual(second?.samples.last,
                       ColmiNightOxygen.Sample(channel1: 40_100, channel2: 48_300, x: -5, y: 0, z: 0, result: 98))

        // The single-channel sample is a heart-rate measurement: counted, never read as SpO2.
        let next = aggregator.flush()
        XCTAssertEqual(next?.pulseSamples, 1)
        XCTAssertEqual(next?.oxygenSamples, 0)
        XCTAssertNil(next?.value)
        XCTAssertNil(aggregator.flush())
    }

    func testAggregatorIgnoresOtherFrames() {
        var aggregator = ColmiNightOxygen.Aggregator()
        XCTAssertNil(aggregator.observe(ColmiPacket.frame([0x69, 0x03, 0x00, 0x63]), now: t0))
        XCTAssertNil(aggregator.flush())
    }

    private func second(_ offset: TimeInterval, oxygen: Int = 25, pulse: Int = 0, value: Int? = nil)
        -> ColmiNightOxygen.Second {
        var second = ColmiNightOxygen.Second(at: t0.addingTimeInterval(offset))
        second.oxygenSamples = oxygen
        second.pulseSamples = pulse
        second.value = value
        return second
    }

    /// A clean run: warm-up without a value, then values, then silence ends it.
    func testRunReadsTheLastValueAndEndsOnSilence() {
        var run = ColmiNightOxygen.Run(startedAt: t0)
        XCTAssertFalse(run.hasEnded(at: t0.addingTimeInterval(10)))
        for offset in stride(from: 1.0, through: 14, by: 1) { run.add(second(offset)) }
        run.add(second(15, value: 97))
        run.add(second(18, value: 99))
        run.add(second(30, value: 98))
        XCTAssertEqual(run.reading, 98)
        XCTAssertFalse(run.isDisturbed)
        XCTAssertFalse(run.hasEnded(at: t0.addingTimeInterval(33)))
        XCTAssertTrue(run.hasEnded(at: t0.addingTimeInterval(35)))
    }

    func testRunWithNoSamplesIsGivenUp() {
        let run = ColmiNightOxygen.Run(startedAt: t0)
        XCTAssertFalse(run.hasEnded(at: t0.addingTimeInterval(19)))
        XCTAssertTrue(run.hasEnded(at: t0.addingTimeInterval(21)))
        XCTAssertNil(run.reading)
    }

    /// The ring's own heart-rate measurement cutting into a run, or a run that drags on, is disturbed.
    func testRunDisturbedByAPulseMeasurementOrByItsLength() {
        var cut = ColmiNightOxygen.Run(startedAt: t0)
        cut.add(second(2, oxygen: 0, pulse: 25))          // before the first SpO2 sample: not ours
        XCTAssertFalse(cut.isDisturbed)
        cut.add(second(5, value: 97))
        cut.add(second(9, oxygen: 0, pulse: 25))
        XCTAssertTrue(cut.isDisturbed)

        var long = ColmiNightOxygen.Run(startedAt: t0)
        long.add(second(43, value: 92))
        XCTAssertTrue(long.isDisturbed)
    }

    /// The last second of the previous run arrives once the next one has started; it is not counted.
    func testRunIgnoresTheTailOfThePreviousRun() {
        var run = ColmiNightOxygen.Run(startedAt: t0)
        run.add(second(-3, value: 91))
        XCTAssertNil(run.reading)
        XCTAssertNil(run.lastOxygenAt)
    }

    func testSummaryCountsADropOncePerEvent() {
        // One reading every 35 s: steady 97, then two low readings in a row, then steady again.
        let values = [97, 97, 98, 97, 97, 93, 92, 97, 97, 90, 97]
        let readings = values.enumerated().map {
            ColmiNightOxygen.Reading(at: t0.addingTimeInterval(Double($0.offset) * 35), value: $0.element)
        }
        let summary = ColmiNightOxygen.summarize(readings)
        XCTAssertEqual(summary.count, 11)
        XCTAssertEqual(summary.minimum, 90)
        XCTAssertEqual(summary.median, 97)
        XCTAssertEqual(summary.lowReadings, 1)
        XCTAssertEqual(summary.dips, 2)            // 93–92 is one event, 90 another
        XCTAssertEqual(summary.hoursCovered, 350.0 / 3600, accuracy: 0.0001)
        XCTAssertNil(summary.dipsPerHour)          // under a quarter of an hour: no rate yet
    }

    func testSummaryDoesNotCountTimeAcrossAGap() {
        let readings = [0.0, 35, 70, 2_000, 2_035].map {
            ColmiNightOxygen.Reading(at: t0.addingTimeInterval($0), value: 97)
        }
        let summary = ColmiNightOxygen.summarize(readings)
        XCTAssertEqual(summary.hoursCovered, 105.0 / 3600, accuracy: 0.0001)
        XCTAssertEqual(summary.dips, 0)
        XCTAssertEqual(ColmiNightOxygen.summarize([]), ColmiNightOxygen.Summary())
    }

    /// The automatic raw-temperature burst is opt-in on top of the raw mode itself.
    func testAutomaticRawTemperatureIsOffByDefault() {
        let defaults = UserDefaults.standard
        let savedRaw = defaults.object(forKey: ColmiRawTemperature.defaultsKey)
        let savedAuto = defaults.object(forKey: ColmiRawTemperature.autoDefaultsKey)
        defer {
            defaults.set(savedRaw, forKey: ColmiRawTemperature.defaultsKey)
            defaults.set(savedAuto, forKey: ColmiRawTemperature.autoDefaultsKey)
        }
        defaults.removeObject(forKey: ColmiRawTemperature.autoDefaultsKey)
        defaults.set(true, forKey: ColmiRawTemperature.defaultsKey)
        XCTAssertTrue(ColmiRawTemperature.isEnabled)
        XCTAssertFalse(ColmiRawTemperature.isAutoEnabled)
        defaults.set(true, forKey: ColmiRawTemperature.autoDefaultsKey)
        XCTAssertTrue(ColmiRawTemperature.isAutoEnabled)
        defaults.set(false, forKey: ColmiRawTemperature.defaultsKey)
        XCTAssertFalse(ColmiRawTemperature.isAutoEnabled, "the automatic switch means nothing without the raw mode")
    }

    func testRawTemperatureBurstIsShort() {
        XCTAssertEqual(ColmiRawTemperature.burstSamples, 5)
        // Stale first readings dropped, median of the last three.
        XCTAssertEqual(ColmiRawTemperature.settled([27.6, 30.1, 33.0, 33.2, 33.1]), 33.1)
    }
}
