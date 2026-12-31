import ActivityKit
import Foundation

/// Owns the Lock Screen card of a night-oxygen session. Every ActivityKit call is guarded: with Live
/// Activities switched off, or a failed request, the night runs exactly the same without the card.
@MainActor
final class NightOxygenLiveActivityService {
    private var activity: Activity<NightOxygenActivityAttributes>?
    private var lastUpdate = Date.distantPast

    /// A reading arrives every 35 s; the system budgets Live Activity updates, so the card is
    /// refreshed at most this often unless something changes that the user should see at once.
    static let minimumInterval: TimeInterval = 55

    func start(_ state: NightOxygenActivityAttributes.ContentState) {
        // A card left over from a session the app did not get to close.
        for stale in Activity<NightOxygenActivityAttributes>.activities {
            Task { await stale.end(nil, dismissalPolicy: .immediate) }
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        activity = try? Activity<NightOxygenActivityAttributes>.request(
            attributes: NightOxygenActivityAttributes(startedAt: state.startedAt),
            content: ActivityContent(state: state, staleDate: nil)
        )
        lastUpdate = Date()
    }

    func update(_ state: NightOxygenActivityAttributes.ContentState, now force: Bool = false) {
        guard let activity else { return }
        guard force || Date().timeIntervalSince(lastUpdate) >= Self.minimumInterval else { return }
        lastUpdate = Date()
        Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }

    /// Ends the card on the night's final figures; the system keeps it on the Lock Screen for a while.
    func end(_ state: NightOxygenActivityAttributes.ContentState) {
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .default) }
    }
}
