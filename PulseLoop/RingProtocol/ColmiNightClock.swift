import Foundation

/// Keeps a Yawell R21 reachable through the night by running its clock on daytime hours.
///
/// Between 20:00 and 08:00 on its own clock, a ring whose sleep algorithm decides the wearer is asleep
/// drops the Bluetooth link at the next full minute and stops advertising; only a movement of the hand
/// reopens it, for five minutes (read in firmware 2.00.15, observed on 2.00.14). No command switches
/// the rule off, but it never applies between 08:00 and 20:00. A night session therefore sets the
/// ring's clock ahead so that its time of day stays inside that window, and the real time is set back
/// when the session stops.
///
/// While the clock is ahead the ring stamps its own history (pulse every five minutes, and so on) with
/// the shifted time. `phoneDate(forRingDate:)` converts those stamps back.
enum ColmiNightClock {
    /// Seconds the ring's clock currently runs ahead of the phone's. 0 when it shows the real time.
    static let shiftDefaultsKey = "colmiNightClockShift"
    /// Past and current shifted periods, each `[start, end, shift]` in seconds since the reference
    /// date (phone time); `end` is 0 while the period is open.
    static let windowsDefaultsKey = "colmiNightClockWindows"

    /// Time of day a shifted clock starts from: half an hour inside the window.
    static let anchorMinute = 8 * 60 + 30
    /// The ring's time of day must stay inside these bounds (minutes), a margin inside 08:00–20:00.
    static let safeMinutes = (8 * 60 + 5)...(19 * 60 + 40)
    /// History stamps sit on five-minute slots; a stamp this close to a period still belongs to it.
    static let slotMargin: TimeInterval = 5 * 60
    static let keptWindows = 10

    struct Window: Equatable {
        var start: Date
        var end: Date?
        var shift: TimeInterval
    }

    static var activeShift: TimeInterval {
        UserDefaults.standard.double(forKey: shiftDefaultsKey)
    }

    /// The date to send to the ring as its clock.
    static func ringDate(_ now: Date = Date()) -> Date {
        now.addingTimeInterval(activeShift)
    }

    /// Minutes since midnight, with the seconds as a fraction.
    static func minuteOfDay(_ date: Date, calendar: Calendar = .current) -> Double {
        let c = calendar.dateComponents([.hour, .minute, .second], from: date)
        return Double((c.hour ?? 0) * 60 + (c.minute ?? 0)) + Double(c.second ?? 0) / 60
    }

    /// Whether a ring showing `ringDate` is inside the hours where it keeps its link.
    static func isSafe(ringDate: Date, calendar: Calendar = .current) -> Bool {
        let minute = minuteOfDay(ringDate, calendar: calendar)
        return minute >= Double(safeMinutes.lowerBound) && minute <= Double(safeMinutes.upperBound)
    }

    /// The shift a session needs at `now`: none while the real time is itself safe, otherwise the one
    /// that puts the ring at `anchorMinute` (always ahead, by up to a day).
    static func shiftNeeded(at now: Date, current: TimeInterval, calendar: Calendar = .current) -> TimeInterval {
        if isSafe(ringDate: now.addingTimeInterval(current), calendar: calendar) { return current }
        if isSafe(ringDate: now, calendar: calendar) { return 0 }
        var minutes = Double(anchorMinute) - minuteOfDay(now, calendar: calendar)
        if minutes <= 0 { minutes += 24 * 60 }
        return (minutes * 60).rounded()
    }

    // MARK: - Periods

    static func windows(_ defaults: UserDefaults = .standard) -> [Window] {
        let raw = defaults.array(forKey: windowsDefaultsKey) as? [[Double]] ?? []
        return raw.compactMap { row in
            guard row.count == 3 else { return nil }
            return Window(
                start: Date(timeIntervalSinceReferenceDate: row[0]),
                end: row[1] == 0 ? nil : Date(timeIntervalSinceReferenceDate: row[1]),
                shift: row[2]
            )
        }
    }

    private static func store(_ windows: [Window], _ defaults: UserDefaults) {
        let rows = windows.suffix(keptWindows).map {
            [$0.start.timeIntervalSinceReferenceDate, $0.end?.timeIntervalSinceReferenceDate ?? 0, $0.shift]
        }
        defaults.set(rows, forKey: windowsDefaultsKey)
    }

    /// Records that the ring's clock runs `shift` seconds ahead from `now` on (0 = real time again).
    /// Returns whether the shift changed, that is whether the ring needs its clock set.
    @discardableResult
    static func setShift(_ shift: TimeInterval, at now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        let previous = defaults.double(forKey: shiftDefaultsKey)
        guard shift != previous else { return false }
        var all = windows(defaults)
        if let last = all.indices.last, all[last].end == nil { all[last].end = now }
        if shift != 0 { all.append(Window(start: now, end: nil, shift: shift)) }
        store(all, defaults)
        defaults.set(shift, forKey: shiftDefaultsKey)
        return true
    }

    // MARK: - History stamps

    /// The real time of a history sample the ring stamped `ringDate`, when that stamp comes from a
    /// shifted period; nil when the stamp is to be taken as it is.
    ///
    /// Only a stamp still in the future is converted. A shifted clock always runs ahead, so a future
    /// stamp can only have been written during a shifted period; once the real time has passed a slot
    /// the ring has normally written that day's own measurement over it.
    static func phoneDate(forRingDate ringDate: Date, now: Date = Date(), windows: [Window]) -> Date? {
        guard ringDate > now.addingTimeInterval(120) else { return nil }
        for window in windows.reversed() where window.shift != 0 {
            let from = window.start.addingTimeInterval(window.shift - slotMargin)
            let to = (window.end ?? now).addingTimeInterval(window.shift + slotMargin)
            if ringDate >= from, ringDate <= to {
                return ringDate.addingTimeInterval(-window.shift)
            }
        }
        return nil
    }

    static func phoneDate(forRingDate ringDate: Date, now: Date = Date()) -> Date? {
        phoneDate(forRingDate: ringDate, now: now, windows: windows())
    }
}
