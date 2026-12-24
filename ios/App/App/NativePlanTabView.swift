import SwiftUI

/// Start Plan is a creation destination, not a second My Plans list.
/// The wizard opens at Idea immediately; existing plans stay in Profile.
struct NativePlanTabView: View {
    @ObservedObject var sessionStore: BytspotSessionStore
    var openDiscoverFilter: (String) -> Void = { _ in }
    var openMap: () -> Void = {}
    var onCancel: () -> Void = {}
    var onSavingChanged: (Bool) -> Void = { _ in }
    var onSignIn: () -> Void = {}
    /// A Plan card on Home starts a fresh draft on its rail.
    var handoff: NativePlanHandoff? = nil
    var consumeHandoff: () -> Void = {}
    @State private var createdPlan: CreatedPlan?
    @State private var draft = DraftSession()
    @State private var appliedHandoff: NativePlanHandoff?

    struct DraftSession {
        private(set) var id = UUID()
        private var signingInFromGuestDraft = false

        mutating func beginSignIn(from userID: String?) { signingInFromGuestDraft = userID == nil }
        mutating func cancelSignIn() { signingInFromGuestDraft = false }
        mutating func accountChanged(to userID: String?) {
            if !signingInFromGuestDraft || userID == nil { id = UUID() }
            signingInFromGuestDraft = false
        }
    }

    private struct CreatedPlan: Identifiable { let id: String }

    var body: some View {
        NativePlanCreateSheet(
            sessionStore: sessionStore,
            template: appliedHandoff?.template,
            railTile: appliedHandoff?.tile,
            trip: appliedHandoff?.trip,
            isEmbedded: true,
            currentDraftID: { [id = draft.id] in draft.id == id ? id : nil },
            onCancel: {
                // The tab stays alive behind others, so cancelling starts the next Plan fresh.
                appliedHandoff = nil
                draft = DraftSession()
                onCancel()
            },
            onSavingChanged: onSavingChanged,
            onSignIn: {
                draft.beginSignIn(from: sessionStore.authenticatedUserID)
                onSignIn()
            },
            onCreated: { createdPlan = CreatedPlan(id: $0) }
        )
        .id(draft.id)
        .onChange(of: draft.id) { _ in onSavingChanged(false) }
        .onChange(of: sessionStore.authenticatedUserID) { userID in
            let previousID = draft.id
            draft.accountChanged(to: userID)
            if draft.id != previousID { appliedHandoff = nil; createdPlan = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nativeAuthenticationCancelled)) { _ in draft.cancelSignIn() }
        .onAppear(perform: applyHandoff)
        .onChange(of: handoff) { _ in applyHandoff() }
        .accessibilityIdentifier("native-start-plan-tab")
        .sheet(item: $createdPlan, onDismiss: {
            // A completed draft must never be submitted again. Dismissing its
            // detail returns to a fresh Idea, not the saved-plan list.
            appliedHandoff = nil
            draft = DraftSession()
        }) { plan in
            NativePlanDetailSheet(
                planID: plan.id,
                sessionStore: sessionStore,
                onChanged: {},
                onOpenNeed: routeToNeed
            )
        }
    }

    private func applyHandoff() {
        guard let handoff else { return }
        appliedHandoff = handoff
        draft = DraftSession()
        consumeHandoff()
    }

    // A still-open need routes to the surface that can actually fill it:
    // browsable supply goes to Discover, parking is map-native. "stay" has no
    // destination today, so needDestination returns nil and the row is not a
    // button.
    private func routeToNeed(_ need: String) {
        switch NativePlanDisplay.needDestination(need) {
        case .discover(let filter)?: openDiscoverFilter(filter)
        case .map?: openMap()
        case nil: break
        }
    }
}
