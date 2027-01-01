import XCTest
@testable import PulseLoop

final class ColmiNightClockTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Paris")!
        return c
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute))!
    }

    func testNoShiftInTheDaytime() {
        XCTAssertEqual(ColmiNightClock.shiftNeeded(at: date(1, 14, 0), current: 0, calendar: calendar), 0)
    }

    func testEveningStartPutsTheRingAtHalfPastEightNextMorning() {
        let start = date(1, 23, 0)
        let shift = ColmiNightClock.shiftNeeded(at: start, current: 0, calendar: calendar)
        XCTAssertEqual(shift, 9.5 * 3600)
        XCTAssertEqual(start.addingTimeInterval(shift), date(2, 8, 30))
    }

    func testAfterMidnightStartStaysOnTheSameDay() {
        let start = date(2, 1, 30)
        let shift = ColmiNightClock.shiftNeeded(at: start, current: 0, calendar: calendar)
        XCTAssertEqual(start.addingTimeInterval(shift), date(2, 8, 30))
    }

    func testShiftIsKeptWhileTheRingStaysInsideItsDay() {
        let shift = 9.5 * 3600
        // 07:00 real is 16:30 on the ring: still safe, nothing to change.
        XCTAssertEqual(ColmiNightClock.shiftNeeded(at: date(2, 7, 0), current: shift, calendar: calendar), shift)
    }

    func testShiftIsDroppedOnceTheRingWouldReachEveningAndTheRealTimeIsSafe() {
        let shift = 9.5 * 3600
        // 10:30 real is 20:00 on the ring; the real time is safe by itself.
        XCTAssertEqual(ColmiNightClock.shiftNeeded(at: date(2, 10, 30), current: shift, calendar: calendar), 0)
    }

    func testWholeNightNeverLeavesTheSafeHours() {
        var shift: TimeInterval = 0
        var now = date(1, 19, 0)
        let end = date(2, 12, 0)
        while now < end {
            shift = ColmiNightClock.shiftNeeded(at: now, current: shift, calendar: calendar)
            XCTAssertTrue(ColmiNightClock.isSafe(ringDate: now.addingTimeInterval(shift), calendar: calendar),
                          "unsafe at \(now)")
            XCTAssertGreaterThanOrEqual(shift, 0)
            now.addTimeInterval(37)
        }
    }

    func testFutureStampFromAShiftedPeriodIsConvertedBack() {
        let shift = 9.5 * 3600
        let window = ColmiNightClock.Window(start: date(1, 23, 0), end: date(2, 7, 0), shift: shift)
        // The ring stamped 12:30 on the 2nd; it was 03:00.
        let converted = ColmiNightClock.phoneDate(forRingDate: date(2, 12, 30), now: date(2, 7, 5), windows: [window])
        XCTAssertEqual(converted, date(2, 3, 0))
    }

    func testStampAlreadyInThePastIsLeftAlone() {
        let window = ColmiNightClock.Window(start: date(1, 23, 0), end: date(2, 7, 0), shift: 9.5 * 3600)
        XCTAssertNil(ColmiNightClock.phoneDate(forRingDate: date(2, 9, 0), now: date(2, 11, 0), windows: [window]))
    }

    func testFutureStampOutsideAnyPeriodIsLeftAlone() {
        let window = ColmiNightClock.Window(start: date(1, 23, 0), end: date(2, 7, 0), shift: 9.5 * 3600)
        XCTAssertNil(ColmiNightClock.phoneDate(forRingDate: date(2, 19, 0), now: date(2, 7, 5), windows: [window]))
    }

    func testSetShiftRecordsAndClosesPeriods() {
        let defaults = UserDefaults(suiteName: "ColmiNightClockTests")!
        defaults.removePersistentDomain(forName: "ColmiNightClockTests")
        XCTAssertTrue(ColmiNightClock.setShift(3600, at: date(1, 23, 0), defaults: defaults))
        XCTAssertFalse(ColmiNightClock.setShift(3600, at: date(1, 23, 5), defaults: defaults))
        XCTAssertTrue(ColmiNightClock.setShift(0, at: date(2, 7, 0), defaults: defaults))
        XCTAssertEqual(ColmiNightClock.windows(defaults),
                       [ColmiNightClock.Window(start: date(1, 23, 0), end: date(2, 7, 0), shift: 3600)])
        XCTAssertEqual(defaults.double(forKey: ColmiNightClock.shiftDefaultsKey), 0)
    }
}
