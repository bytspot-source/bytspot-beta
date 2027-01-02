import SwiftUI

/// A guest's own account of a takeout order. Bytspot cannot see the order, so
/// every step is something the guest said.
struct NativeTakeoutOrder: Codable, Equatable {
    enum Stage: String, Codable { case asking, ordered, sent }

    /// Long enough to order now and leave later; an old order is not asked about.
    static let lifetime: TimeInterval = 3 * 60 * 60

    var stage: Stage
    var orderName: String
    let userID: String?
    let startedAt: Date

    func isCurrent(userID: String?, now: Date) -> Bool {
        let age = now.timeIntervalSince(startedAt)
        return age >= 0 && age < Self.lifetime && (self.userID == nil || self.userID == userID)
    }
}

/// Kept on this phone so the question survives leaving for the ordering page
/// or the Phone app. Cleared on sign-out.
enum NativeTakeoutStore {
    static let key = "bytspot_takeout_orders"

    static func order(for place: String, userID: String?, now: Date = Date(), defaults: UserDefaults = .standard) -> NativeTakeoutOrder? {
        all(defaults)[place].flatMap { $0.isCurrent(userID: userID, now: now) ? $0 : nil }
    }

    static func save(_ order: NativeTakeoutOrder?, for place: String, now: Date = Date(), defaults: UserDefaults = .standard) {
        var orders = all(defaults).filter { now.timeIntervalSince($0.value.startedAt) < NativeTakeoutOrder.lifetime }
        orders[place] = order
        defaults.set(try? JSONEncoder().encode(orders), forKey: key)
    }

    private static func all(_ defaults: UserDefaults) -> [String: NativeTakeoutOrder] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: NativeTakeoutOrder].self, from: $0) } ?? [:]
    }
}

struct NativeTakeoutPlace: Equatable {
    let venueID: String?
    let googlePlaceID: String?

    init?(venue: NativeVenueSummary) {
        venueID = venue.checkInVenueID
        googlePlaceID = NativeVenueDetailsDTO.exactGooglePlaceID(venue.googlePlaceID)
        if venueID == nil && googlePlaceID == nil { return nil }
    }

    var key: String { venueID ?? googlePlaceID ?? "" }
    var input: [String: Any] { venueID.map { ["venueId": $0] } ?? ["placeId": googlePlaceID ?? ""] }
}

struct NativeTakeoutAPI {
    let client: BytspotAPIClient

    func isReachable(_ place: NativeTakeoutPlace) async throws -> Bool {
        let payload = try await client.trpcQueryPayload(path: "/trpc/takeout.recipient", input: place.input)
        return (payload as? [String: Any])?["reachable"] as? Bool == true
    }

    /// True only when the server says the restaurant was told.
    func headingOut(_ place: NativeTakeoutPlace, orderName: String, driveMinutes: Int) async throws -> Bool {
        let input = place.input.merging(["orderName": orderName, "driveMinutes": driveMinutes]) { $1 }
        let payload = try await client.trpcPayload(path: "/trpc/takeout.headingOut", method: "POST", input: input)
        return (payload as? [String: Any])?["notified"] as? Bool == true
    }
}

/// What "I'm heading out" does, decided before the tap so the guest is told first.
enum NativeTakeoutHeadingOut: Equatable {
    enum Reach: Equatable { case checking, reachable, unreachable }

    case checking
    case tellRestaurant(driveMinutes: Int)
    case needsSignIn
    case needsDriveTime
    case directionsOnly

    static let nameLimit = 40

    static func plan(reach: Reach, signedIn: Bool, driveMinutes: Int?) -> NativeTakeoutHeadingOut {
        switch reach {
        case .checking: return .checking
        case .unreachable: return .directionsOnly
        case .reachable:
            guard signedIn else { return .needsSignIn }
            guard let driveMinutes, driveMinutes <= 180 else { return .needsDriveTime }
            return .tellRestaurant(driveMinutes: max(1, driveMinutes))
        }
    }

    func note(restaurant: String) -> String? {
        switch self {
        case .checking: return nil
        case .tellRestaurant: return "Bytspot sends \(restaurant) this name and your arrival time, once. Never your location."
        case .needsSignIn: return "Sign in and Bytspot can tell \(restaurant) when you'll arrive."
        case .needsDriveTime: return "Bytspot doesn't know your drive time yet, so it can't tell \(restaurant). Check that location is on, or call them."
        case .directionsOnly: return "\(restaurant) doesn't get arrival messages from Bytspot. Call if they need to know when you'll be there."
        }
    }

    static func cleanName(_ raw: String) -> String {
        let scalars = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return String(String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(nameLimit))
    }
}

/// "Did you order?", then "I'm heading out". Shown under the Takeout buttons
/// once the guest has opened the ordering page or called.
struct NativeTakeoutFollowUp: View {
    let place: NativeTakeoutPlace
    let restaurant: String
    let driveMinutes: Int?
    @Binding var order: NativeTakeoutOrder?
    @ObservedObject var sessionStore: BytspotSessionStore
    let signIn: () -> Void
    let openRoute: () -> Void
    /// The guest is back from ordering, or from waiting: redo the drive time.
    let refreshDriveTime: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var reach = NativeTakeoutHeadingOut.Reach.checking
    @State private var sending = false
    @State private var message: String?

    private var plan: NativeTakeoutHeadingOut {
        .plan(reach: reach, signedIn: sessionStore.canAttachBearerToken, driveMinutes: driveMinutes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider().overlay(Color.white.opacity(0.16))
            switch order?.stage {
            case .asking: asking
            case .ordered: ordered
            case .sent: sent
            case nil: EmptyView()
            }
            if let message { Text(message).font(.subheadline).fixedSize(horizontal: false, vertical: true) }
        }
        .task(id: order?.stage) { await checkReach() }
        .onChange(of: scenePhase) { phase in if phase == .active { refreshDriveTime() } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-takeout-follow-up")
    }

    @ViewBuilder private var asking: some View {
        Text("Did you order?").font(.headline).accessibilityAddTraits(.isHeader)
        HStack(spacing: 8) {
            button("Yes, I ordered", primary: true) { message = nil; order?.stage = .ordered }
                .accessibilityIdentifier("native-takeout-ordered")
            button("Not yet") { message = nil; order = nil }
                .accessibilityIdentifier("native-takeout-not-ordered")
        }
    }

    @ViewBuilder private var ordered: some View {
        Text("Tap when you leave").font(.headline).accessibilityAddTraits(.isHeader)
        if case .tellRestaurant = plan {
            TextField("Name on the order", text: Binding(get: { order?.orderName ?? "" }, set: { order?.orderName = String($0.prefix(NativeTakeoutHeadingOut.nameLimit)) }))
                .textContentType(.givenName).submitLabel(.done)
                .padding(.horizontal, 14).frame(minHeight: 48)
                .background(Color.white.opacity(0.10)).clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("Name on the order")
                .accessibilityIdentifier("native-takeout-name")
        }
        if let note = plan.note(restaurant: restaurant) {
            Text(note).font(.footnote).foregroundColor(.white.opacity(0.80)).fixedSize(horizontal: false, vertical: true)
        }
        if plan == .needsSignIn { button("Sign in", action: signIn).accessibilityIdentifier("native-takeout-sign-in") }
        button(sending ? "Telling them…" : "I'm heading out", primary: true) { headOut() }
            .disabled(sending || plan == .checking || needsName)
            .opacity(sending || plan == .checking || needsName ? 0.5 : 1)
            .accessibilityIdentifier("native-takeout-heading-out")
        button("I didn't order") { message = nil; order = nil }
            .disabled(sending)
            .accessibilityIdentifier("native-takeout-cancel")
    }

    @ViewBuilder private var sent: some View {
        Label("\(restaurant) knows you're on the way.", systemImage: "checkmark.circle.fill").font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("native-takeout-sent")
        button("Get directions", primary: true, action: openRoute)
    }

    private var needsName: Bool {
        guard case .tellRestaurant = plan else { return false }
        return NativeTakeoutHeadingOut.cleanName(order?.orderName ?? "").isEmpty
    }

    private func button(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).multilineTextAlignment(.center)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundColor(primary ? .black : .white)
                .background(primary ? NativeTheme.cyan : Color.white.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private func client() -> BytspotAPIClient {
        let credential = sessionStore.canAttachBearerToken ? sessionStore.token : nil
        return BytspotAPIClient(tokenProvider: { credential })
    }

    /// An unanswered check reads as unreachable: never promise a message.
    @MainActor private func checkReach() async {
        guard order?.stage == .ordered else { return }
        let reachable = (try? await NativeTakeoutAPI(client: client()).isReachable(place)) ?? false
        guard !Task.isCancelled else { return }
        reach = reachable ? .reachable : .unreachable
    }

    private func headOut() {
        message = nil
        guard case .tellRestaurant(let minutes) = plan else { openRoute(); return }
        let name = NativeTakeoutHeadingOut.cleanName(order?.orderName ?? "")
        sending = true
        Task { @MainActor in
            let told = (try? await NativeTakeoutAPI(client: client()).headingOut(place, orderName: name, driveMinutes: minutes)) ?? false
            sending = false
            if told { order?.stage = .sent }
            else { message = "Bytspot couldn't confirm that \(restaurant) was told. Try again, or call them." }
        }
    }
}
