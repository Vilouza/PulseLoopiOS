//
//  NightOxygenLiveActivity.swift
//  PulseLoopLiveActivity
//
//  Lock Screen card for a night-oxygen session: the last unfiltered SpO2, how many readings were
//  kept, the lowest one and the ring's battery. Same plain white-on-black layout as the workout card.
//

import ActivityKit
import WidgetKit
import SwiftUI

private extension NightOxygenActivityAttributes.ContentState {
    static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var lastLabel: String { lastValue.map { "\($0) %" } ?? "—" }
    var lowestLabel: String { lowest.map { "\($0) %" } ?? "—" }
    var batteryLabel: String { battery.map { "\($0) %" } ?? "—" }
    var isFinished: Bool { endedAt != nil }

    var statusLabel: String {
        if let endedAt {
            return "\(Self.clock.string(from: startedAt)) – \(Self.clock.string(from: endedAt))"
        }
        if waiting { return "waiting for the ring" }
        if let lastAt { return "at \(Self.clock.string(from: lastAt)) · since \(Self.clock.string(from: startedAt))" }
        return "since \(Self.clock.string(from: startedAt))"
    }
}

struct NightOxygenLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NightOxygenActivityAttributes.self) { context in
            NightOxygenLockScreenView(state: context.state)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("Night O₂", systemImage: "moon.fill")
                        .font(.caption).fontWeight(.semibold)
                        .foregroundStyle(.white)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(verbatim: state.lastLabel)
                        .font(.title3).monospacedDigit()
                        .foregroundStyle(WorkoutLAColors.spo2)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(verbatim: "\(state.kept) readings · lowest \(state.lowestLabel)")
                        .font(.caption).monospacedDigit()
                        .foregroundStyle(.white)
                }
            } compactLeading: {
                Image(systemName: "moon.fill").foregroundStyle(.purple)
            } compactTrailing: {
                Text(verbatim: state.lastLabel).font(.caption2).monospacedDigit().foregroundStyle(.white)
            } minimal: {
                Image(systemName: "moon.fill").foregroundStyle(.purple)
            }
        }
    }
}

struct NightOxygenLockScreenView: View {
    let state: NightOxygenActivityAttributes.ContentState

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: state.isFinished ? "checkmark.circle.fill" : "moon.fill")
                        .foregroundStyle(state.isFinished ? .green : .purple)
                    Text(verbatim: state.isFinished ? "Night oxygen · done" : "Night oxygen")
                        .font(.headline)
                }
                Text(verbatim: state.lastLabel)
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(WorkoutLAColors.spo2)
                Text(verbatim: state.statusLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 5) {
                metric("READINGS", "\(state.kept)", .white)
                metric("LOWEST", state.lowestLabel, .cyan)
                metric("91–94 % / ≤ 90 %", "\(state.between91And94) / \(state.atOrBelow90)", .orange)
                metric("RING", state.batteryLabel, .green)
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(Color.black)
    }

    private func metric(_ title: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: title).font(.caption2).foregroundStyle(.secondary)
            Text(verbatim: value).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(color)
        }
    }
}
