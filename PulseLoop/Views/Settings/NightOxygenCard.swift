import SwiftUI

/// Start/stop and live summary of a night-oxygen session (`ColmiNightOxygen`), shown on the
/// Measurement screen of QRing-family rings.
struct NightOxygenCard: View {
    let session: NightOxygenSession
    let connected: Bool

    var body: some View {
        SettingsGroup(
            header: String(localized: "Night oxygen"),
            footer: String(localized: """
                Measures unfiltered blood oxygen back to back, about every 35 seconds, until you stop \
                it. Start it at bedtime with the phone on its charger and this app left open; the \
                screen stays on while it runs, so turn the brightness down. Readings taken while the \
                ring measured something else are discarded. A loose or turned ring reads low (91–95 \
                instead of 98): wear it snug, sensor on the palm side, and do not read much into \
                isolated low values. \
                This is a screening aid, not a diagnosis — show the result to a doctor.
                """)
        ) {
            FormField {
                VStack(alignment: .leading, spacing: 10) {
                    if session.isRunning {
                        running
                    } else if session.startedAt != nil {
                        row(String(localized: "Last session"), value: sessionSpan)
                        results
                    } else {
                        Text(connected ? "Ready." : "Connect the ring first.")
                            .font(PulseFont.subheadline).foregroundStyle(PulseColors.textMuted)
                    }
                    if let url = session.fileURL, !session.isRunning {
                        ShareLink(item: url) {
                            Label("Export the night's data (CSV)", systemImage: "square.and.arrow.up")
                                .font(PulseFont.subheadline.weight(.semibold))
                        }
                        .tint(PulseColors.accent)
                    }
                    if let url = session.rawFileURL, !session.isRunning {
                        ShareLink(item: url) {
                            Label("Export every sample (large CSV)", systemImage: "waveform.path.ecg")
                                .font(PulseFont.subheadline.weight(.semibold))
                        }
                        .tint(PulseColors.accent)
                    }
                }
            }
        }

        if session.isRunning {
            PrimaryButton(title: String(localized: "Stop night oxygen"), systemImage: "stop.fill") {
                session.stop()
            }
        } else if connected {
            PrimaryButton(title: String(localized: "Start night oxygen"), systemImage: "moon.fill") {
                session.start()
            }
        }
    }

    @ViewBuilder
    private var running: some View {
        row(String(localized: "Status"),
            value: session.waitingForRing ? String(localized: "Waiting for the ring…") : String(localized: "Measuring"))
        row(String(localized: "Started"), value: sessionSpan)
        if let last = session.lastReading {
            row(String(localized: "Last reading"),
                value: "\(last.value) % · \(last.at.formatted(date: .omitted, time: .standard))")
        }
        results
    }

    @ViewBuilder
    private var results: some View {
        let summary = session.summary
        row(String(localized: "Readings kept"), value: "\(summary.count)")
        if let minimum = summary.minimum, let median = summary.median {
            row(String(localized: "Lowest / typical"), value: "\(minimum) % / \(median) %")
        }
        // A plain count per band rather than a "drops" figure: a turned or loose ring reads 91–95 on a
        // finger that is at 98 (observed), and nothing in the signal tells those readings apart yet.
        let values = session.readings.map(\.value)
        row(String(localized: "95 % and above"), value: "\(values.filter { $0 >= 95 }.count)")
        row(String(localized: "91 to 94 %"), value: "\(values.filter { (91...94).contains($0) }.count)")
        row(String(localized: "90 % or less"), value: "\(summary.lowReadings)")
        row(String(localized: "Time covered"), value: String(format: "%.1f h", summary.hoursCovered))
        row(String(localized: "Discarded / empty runs"), value: "\(session.discardedRuns) / \(session.emptyRuns)")
        if let start = session.batteryAtStart, let now = session.batteryNow {
            row(String(localized: "Ring battery"), value: "\(start) % → \(now) %")
        }
    }

    private var sessionSpan: String {
        guard let start = session.startedAt else { return "—" }
        let from = start.formatted(date: .omitted, time: .shortened)
        guard let end = session.endedAt else { return from }
        return "\(from) – \(end.formatted(date: .omitted, time: .shortened))"
    }

    private func row(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(PulseFont.subheadline).foregroundStyle(PulseColors.textPrimary)
            Spacer()
            Text(value).font(PulseFont.subheadline.weight(.semibold)).monospacedDigit()
                .foregroundStyle(PulseColors.accent)
        }
    }
}
