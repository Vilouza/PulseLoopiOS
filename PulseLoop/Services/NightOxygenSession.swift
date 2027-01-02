import Foundation
import Observation
import UIKit

/// Runs a night of back-to-back unfiltered SpO2 measurements (`ColmiNightOxygen`).
///
/// The session only sequences: it starts a measurement, follows the sample stream second by second,
/// stops the measurement when the stream goes quiet and starts the next one. Each clean run is
/// published as an ordinary SpO2 reading, and every second of the stream is appended to a CSV file in
/// the app's Documents folder so a night can be examined afterwards.
@MainActor
@Observable
final class NightOxygenSession {
    /// What the session needs from the ring, supplied by `RingSyncCoordinator`.
    struct Hooks {
        /// Connected, not syncing, and nothing else measuring.
        var isReady: () -> Bool = { false }
        var startMeasurement: () -> Void = {}
        var stopMeasurement: () -> Void = {}
        var requestBattery: () -> Void = {}
        var battery: () -> Int? = { nil }
        /// Send the ring its clock (`ColmiNightClock.ringDate()`).
        var setClock: () -> Void = {}
    }

    var hooks = Hooks()

    private(set) var isRunning = false
    private(set) var startedAt: Date?
    private(set) var endedAt: Date?
    private(set) var readings: [ColmiNightOxygen.Reading] = []
    /// Runs thrown away because the ring measured its heart rate in the middle, plus the run after.
    private(set) var discardedRuns = 0
    /// Runs that streamed no value at all.
    private(set) var emptyRuns = 0
    private(set) var lastReading: ColmiNightOxygen.Reading?
    private(set) var waitingForRing = false
    private(set) var batteryAtStart: Int?
    private(set) var batteryNow: Int?
    private(set) var fileURL: URL?
    /// Every optical sample of the night (25 a second), for the analysis of pulse and breathing.
    private(set) var rawFileURL: URL?

    var summary: ColmiNightOxygen.Summary { ColmiNightOxygen.summarize(readings) }

    static let batteryInterval: TimeInterval = 10 * 60

    private var task: Task<Void, Never>?
    private var observer: NSObjectProtocol?
    private var run: ColmiNightOxygen.Run?
    private var file: FileHandle?
    private var rawFile: FileHandle?
    private let liveActivity = NightOxygenLiveActivityService()

    /// What the Lock Screen card shows.
    private var activityState: NightOxygenActivityAttributes.ContentState {
        let values = readings.map(\.value)
        return NightOxygenActivityAttributes.ContentState(
            startedAt: startedAt ?? Date(),
            endedAt: endedAt,
            waiting: waitingForRing,
            lastValue: lastReading?.value,
            lastAt: lastReading?.at,
            kept: values.count,
            lowest: values.min(),
            atOrBelow90: values.filter { $0 <= 90 }.count,
            between91And94: values.filter { (91...94).contains($0) }.count,
            battery: batteryNow
        )
    }
    private var lastBatteryRequestAt = Date.distantPast

    func start() {
        guard !isRunning else { return }
        let defaults = UserDefaults.standard
        // The night runs on the unfiltered stream, so raw-oxygen mode goes on with it.
        defaults.set(true, forKey: ColmiRawOxygen.defaultsKey)
        defaults.set(true, forKey: ColmiNightOxygen.activeDefaultsKey)

        isRunning = true
        startedAt = Date()
        endedAt = nil
        readings = []
        discardedRuns = 0
        emptyRuns = 0
        lastReading = nil
        waitingForRing = false
        batteryAtStart = hooks.battery()
        batteryNow = batteryAtStart
        lastBatteryRequestAt = .distantPast
        openFile()
        keepClockSafe()
        // The phone is on its charger for the night; keeping the screen from auto-locking keeps the
        // app in the foreground, where nothing suspends the sequencing. Locking by hand still works.
        UIApplication.shared.isIdleTimerDisabled = true
        liveActivity.start(activityState)

        observer = NotificationCenter.default.addObserver(
            forName: ColmiNightOxygen.secondNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let second = notification.userInfo?["second"] as? ColmiNightOxygen.Second else { return }
            Task { @MainActor [weak self] in self?.ingest(second) }
        }
        task = Task { [weak self] in await self?.sequence() }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        endedAt = Date()
        task?.cancel()
        task = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        UserDefaults.standard.set(false, forKey: ColmiNightOxygen.activeDefaultsKey)
        hooks.stopMeasurement()
        // Back to the real time. A ring out of reach gets it at its next connection.
        if ColmiNightClock.setShift(0) {
            note("ring clock back to real time")
            hooks.setClock()
        }
        run = nil
        waitingForRing = false
        UIApplication.shared.isIdleTimerDisabled = false
        batteryNow = hooks.battery() ?? batteryNow
        let summary = self.summary
        note("stopped readings=\(summary.count) discarded=\(discardedRuns) empty=\(emptyRuns) "
            + "battery=\(batteryNow.map(String.init) ?? "?")")
        liveActivity.end(activityState)
        try? file?.close()
        file = nil
        try? rawFile?.close()
        rawFile = nil
    }

    // MARK: - Sequencing

    private func sequence() async {
        var previousDisturbed = false
        var hasRun = false
        while isRunning, !Task.isCancelled {
            guard hooks.isReady() else {
                if !waitingForRing {
                    note("waiting for the ring")
                    waitingForRing = true
                    liveActivity.update(activityState, now: true)
                }
                // Whatever interrupted a night in progress may have left the sensor unsettled. A wait
                // before the very first run is only the app finishing its connection work.
                if hasRun { previousDisturbed = true }
                await pause(2)
                continue
            }
            if waitingForRing {
                note("ring ready")
                waitingForRing = false
                liveActivity.update(activityState, now: true)
            }
            checkBattery()
            keepClockSafe()

            let started = Date()
            hasRun = true
            run = ColmiNightOxygen.Run(startedAt: started)
            hooks.startMeasurement()
            while isRunning, !Task.isCancelled, hooks.isReady() {
                await pause(0.5)
                if run?.hasEnded(at: Date()) ?? true { break }
            }
            guard isRunning, !Task.isCancelled else { return }
            hooks.stopMeasurement()
            if let finished = run {
                record(finished, afterDisturbedRun: previousDisturbed)
                previousDisturbed = finished.isDisturbed
            }
            run = nil
            await pause(1)
        }
    }

    /// Keeps the ring's clock on the hours where it does not drop the link (`ColmiNightClock`).
    private func keepClockSafe() {
        let now = Date()
        let shift = ColmiNightClock.shiftNeeded(at: now, current: ColmiNightClock.activeShift)
        guard ColmiNightClock.setShift(shift, at: now) else { return }
        note("ring clock ahead by \(Int(shift / 60)) min")
        hooks.setClock()
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func record(_ run: ColmiNightOxygen.Run, afterDisturbedRun: Bool) {
        guard let value = run.reading, let at = run.lastOxygenAt else {
            emptyRuns += 1
            note("run empty")
            return
        }
        // Only a run the ring interrupted is dropped. The run after one was dropped too at first; over
        // a full night those 83 runs read the same as the kept ones, so it is kept and only marked.
        if run.isDisturbed {
            discardedRuns += 1
            note("run discarded value=\(value) disturbed=true afterDisturbed=\(afterDisturbedRun)")
            return
        }
        let reading = ColmiNightOxygen.Reading(at: at, value: value)
        readings.append(reading)
        lastReading = reading
        note(afterDisturbedRun ? "run value=\(value) afterDisturbed=true" : "run value=\(value)")
        liveActivity.update(activityState)
        Task { await PulseEventBus.shared.publish(.spo2Result(value: value, timestamp: at)) }
    }

    private func checkBattery() {
        if let level = hooks.battery(), level != batteryNow {
            batteryNow = level
        }
        guard Date().timeIntervalSince(lastBatteryRequestAt) >= Self.batteryInterval else { return }
        lastBatteryRequestAt = Date()
        note("battery=\(batteryNow.map(String.init) ?? "?")")
        hooks.requestBattery()
    }

    // MARK: - Stream

    private func ingest(_ second: ColmiNightOxygen.Second) {
        guard isRunning else { return }
        run?.add(second)
        write([
            Self.clock.string(from: second.at),
            String(second.oxygenSamples),
            String(second.pulseSamples),
            second.value.map(String.init) ?? "",
            String(second.level1),
            String(second.level2),
            String(second.swing1),
            String(second.swing2),
            String(second.motion),
            "",
        ].joined(separator: ";"))
        writeRaw(second)
    }

    /// One line per sample: the second it arrived in (seconds since 1970), its rank in that second,
    /// then the sample. Samples are evenly spaced at 25 Hz; the radio delivers them in bunches, so the
    /// rank is the only fine timing there is.
    private func writeRaw(_ second: ColmiNightOxygen.Second) {
        guard let rawFile, !second.samples.isEmpty else { return }
        let stamp = Int(second.at.timeIntervalSince1970)
        var text = ""
        for (rank, sample) in second.samples.enumerated() {
            text += "\(stamp);\(rank);\(sample.channel1);\(sample.channel2);\(sample.x);\(sample.y);\(sample.z);\(sample.result)\n"
        }
        if let data = text.data(using: .utf8) { try? rawFile.write(contentsOf: data) }
    }

    // MARK: - File

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private func openFile() {
        let name = DateFormatter()
        name.locale = Locale(identifier: "en_US_POSIX")
        name.dateFormat = "yyyy-MM-dd-HHmm"
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let url = folder.appendingPathComponent("night-oxygen-\(name.string(from: Date())).csv")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        file = try? FileHandle(forWritingTo: url)
        fileURL = url
        let rawURL = folder.appendingPathComponent("night-oxygen-\(name.string(from: Date()))-samples.csv")
        FileManager.default.createFile(atPath: rawURL.path, contents: nil)
        rawFile = try? FileHandle(forWritingTo: rawURL)
        rawFileURL = rawURL
        if let header = "second;rank;channel1;channel2;x;y;z;result\n".data(using: .utf8) { try? rawFile?.write(contentsOf: header) }
        write("time;oxygen_samples;pulse_samples;spo2;level1;level2;swing1;swing2;motion;note")
        note("started battery=\(batteryAtStart.map(String.init) ?? "?")")
    }

    private func note(_ text: String) {
        write("\(Self.clock.string(from: Date()));;;;;;;;;\(text)")
    }

    private func write(_ line: String) {
        guard let file, let data = (line + "\n").data(using: .utf8) else { return }
        try? file.write(contentsOf: data)
    }
}
