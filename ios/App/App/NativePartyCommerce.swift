import SwiftUI
import UIKit
import PassKit
import CoreImage.CIFilterBuiltins
import CryptoKit

// These DTOs deliberately mirror the wire contract, not the invitation's
// editorial model. In particular a receipt, a session claim and admission
// are three independent facts.
struct NativePartyAdmission: Decodable, Equatable {
    struct Guest: Decodable, Equatable { let status: String; let accessGranted: Bool }
    let partyId: String
    let action: String
    let guest: Guest

    var confirmed: Bool { action == "view-pass" && guest.accessGranted && guest.status != "host" }
    var canChooseTicket: Bool { action == "ticket" && !guest.accessGranted }
    var canChooseSession: Bool { confirmed || canChooseTicket }
    var canRSVP: Bool { ["rsvp", "request-approval"].contains(action) && !guest.accessGranted }
    var statusLabel: String {
        switch guest.status {
        case "pending": return "Awaiting host approval — not admitted"
        case "declined": return "The host declined this request"
        case "refund-required": return "Refund required — contact the host"
        case "membership-required": return "Your membership does not meet the entry requirement"
        case "checkout-pending": return "Payment pending — admission is not confirmed"
        case "host": return "You host this party"
        default: return confirmed ? "Admission confirmed" : "Admission not confirmed"
        }
    }
}

struct NativePartyCommerceOffer: Decodable {
    struct Ticket: Decodable, Identifiable {
        let name: String
        let priceCents: Int
        let quantity: Int
        let requiredMembershipTier: String?
        var id: String { name }
    }
    struct Session: Decodable, Identifiable {
        let id: String
        let name: String
        let startsAt: String
        let endsAt: String
        let priceCents: Int
        let bottleCount: Int
        let bottleTerms: String
        let remaining: Int
        let state: String
        let requiredMembershipTier: String?
        func available(now: Date = Date()) -> Bool {
            state == "open" && remaining > 0 && priceCents > 0 && bottleCount >= 0
                && ["included", "minimum"].contains(bottleTerms)
                && (NativeAccountDeletionFormat.date(fromISO: startsAt).map { $0 > now } ?? false)
        }
        var terms: String {
            bottleTerms == "minimum" ? "\(bottleCount)-bottle minimum; bottles charged separately" : "\(bottleCount) bottles included"
        }
    }
    let id: String
    let accessMode: String
    let ticketTiers: [Ticket]
    let sessions: [Session]
}

struct NativePartyCommerceParty: Decodable {
    var thumbnailURL: String? = nil
    let id: String
    let title: String
    let startsAt: String
    let endsAt: String?
    let isPast: Bool
    let closed: Bool
}
struct NativePartyCommerceSession: Decodable {
    let id: String
    let name: String
    let startsAt: String
    let endsAt: String
    let bottleCount: Int
    let bottleTerms: String
    let withdrawn: Bool
}
struct NativePartyCommercePass: Decodable, Identifiable {
    let id: String
    let status: String
    let accessGranted: Bool
    let ticketTierName: String?
    let checkedInAt: String?
    let party: NativePartyCommerceParty
}
struct NativePartyCommercePurchase: Decodable, Identifiable {
    let id: String
    let status: String
    let retryKey: String
    let ticketTierName: String?
    let amountCents: Int
    let sessionAmountCents: Int
    let currency: String
    let reservationExpiresAt: String
    let reservationElapsed: Bool
    let completedAt: String?
    let party: NativePartyCommerceParty
    let session: NativePartyCommerceSession?
    /// Cancel for a full refund until this instant. Nil when the guest cannot; older servers omit it.
    let refundableUntil: String?
    var selection: NativePartyCommerceSelection {
        .init(ticketTierName: ticketTierName, sessionID: session?.id)
    }
    func canResume(admission: NativePartyAdmission, now: Date = Date()) -> Bool {
        guard party.id == admission.partyId, !party.closed, !party.isPast,
              ["creating", "pending"].contains(status), !reservationElapsed,
              UUID(uuidString: retryKey) != nil,
              let expiry = NativeAccountDeletionFormat.date(fromISO: reservationExpiresAt), expiry > now,
              selection.canRetry(admission: admission) else { return false }
        if let session {
            guard !session.withdrawn,
                  let starts = NativeAccountDeletionFormat.date(fromISO: session.startsAt), starts > now else { return false }
        }
        return true
    }
    /// Cancel & refund shows only while the server says it will work.
    func canCancel(now: Date = Date()) -> Bool {
        guard status == "completed", let raw = refundableUntil,
              let until = NativeAccountDeletionFormat.date(fromISO: raw) else { return false }
        return until > now
    }
    /// "Free cancellation until Thu, Dec 3, 9:00 PM", or who to contact once refunds have closed.
    func refundLine(now: Date = Date()) -> String? {
        guard status == "completed", !party.isPast else { return nil }
        guard canCancel(now: now), let raw = refundableUntil else {
            return "Refunds closed 24 hours before the party. Contact the host."
        }
        return "Free cancellation until \(NativePartyCommerceFormat.date(raw)). You get the full price back."
    }
    var statusLabel: String {
        switch status {
        case "completed": return "Payment confirmed"
        case "creating", "pending": return reservationElapsed ? "Reservation elapsed — payment not confirmed" : "Payment pending"
        case "expired": return "Checkout expired"
        case "refund-required": return "Refund required — contact the host"
        case "refunded": return "Refunded"
        default: return "Payment status unavailable"
        }
    }
}
struct NativePartyCommerceClaim: Decodable, Identifiable {
    let id: String
    let state: String
    let party: NativePartyCommerceParty
    let session: NativePartyCommerceSession
    var statusLabel: String {
        switch state {
        case "held": return "Session held"
        case "released": return "Session released"
        default: return "Session status unavailable"
        }
    }
}
struct NativePartyCommercePage: Decodable {
    let kind: String
    let passes: [NativePartyCommercePass]?
    let purchases: [NativePartyCommercePurchase]?
    let claims: [NativePartyCommerceClaim]?
    let nextCursor: String?
}

struct NativePartyCommerceSelection: Equatable, Codable {
    var ticketTierName: String?
    var sessionID: String?
    var isEmpty: Bool { ticketTierName == nil && sessionID == nil }
    func input(partyID: String, key: UUID) -> [String: Any] {
        var input: [String: Any] = ["partyId": partyID, "idempotencyKey": key.uuidString.lowercased()]
        if let ticketTierName { input["ticketTierName"] = ticketTierName }
        if let sessionID { input["sessionId"] = sessionID }
        return input
    }
    // Retrying an exact UUID/selection is not a new inventory selection. The
    // authenticated checkout endpoint rechecks expiry, withdrawal and payment.
    func canRetry(admission: NativePartyAdmission) -> Bool {
        guard !isEmpty, !["host", "declined", "refund-required", "membership-required"].contains(admission.guest.status) else { return false }
        if ticketTierName != nil { return admission.canChooseTicket }
        return sessionID != nil && admission.confirmed
    }
    func isAllowed(admission: NativePartyAdmission, offer: NativePartyCommerceOffer) -> Bool {
        guard !isEmpty, admission.partyId == offer.id else { return false }
        if let ticketTierName {
            guard admission.canChooseTicket, offer.ticketTiers.contains(where: { $0.name == ticketTierName && $0.priceCents > 0 && $0.quantity > 0 }) else { return false }
        }
        if let sessionID {
            guard admission.canChooseSession, offer.sessions.contains(where: { $0.id == sessionID && $0.available() }) else { return false }
            // Never sell bottles to an unadmitted guest while silently omitting
            // the paid door. Confirmed guests explicitly buy only the session.
            guard admission.confirmed || ticketTierName != nil else { return false }
        }
        return true
    }
}

enum NativePartyCommerceFormat {
    static func money(_ cents: Int, currency: String = "usd") -> String {
        (Double(cents) / 100).formatted(.currency(code: currency.uppercased()))
    }
    static func date(_ raw: String) -> String {
        NativeAccountDeletionFormat.date(fromISO: raw)?.formatted(date: .abbreviated, time: .shortened) ?? "Date unavailable"
    }
    /// The server's refusal names the next step (contact the host, try again), so it is shown as written.
    static func cancelFailure(_ error: Error) -> String {
        guard case let BytspotAPIClient.APIError.server(_, body) = error else { return "Couldn't reach Bytspot. Try again." }
        let said = NativePlanDemandFailure.serverMessage(in: body)
        return said.isEmpty ? "Couldn't cancel right now. Try again." : said
    }
    /// Exact Stripe checkout origin only: no suffix matching, user-info,
    /// alternate ports, protocol-relative URLs or backslash normalization.
    static func checkoutURL(_ raw: String) -> URL? {
        guard !raw.contains("\\"), !raw.contains(where: { $0.isWhitespace }),
              let parts = URLComponents(string: raw), parts.scheme?.lowercased() == "https",
              parts.host?.lowercased() == "checkout.stripe.com",
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              parts.path.hasPrefix("/c/pay/") || parts.path.hasPrefix("/pay/") else { return nil }
        return parts.url
    }
}

/// In-memory only. Even a legacy response without expiry has a bounded display
/// lifetime; malformed or elapsed server expiry must never fall back to it.
struct NativePartyCommerceCredential {
    let value: String
    let expiresAt: Date
    static let maximumDisplayLifetime: TimeInterval = 60
    static func displayDeadline(_ raw: Any?, requestedAt: Date, now: Date) -> Date? {
        let bound = requestedAt.addingTimeInterval(maximumDisplayLifetime)
        guard let raw else { return bound > now ? bound : nil }
        guard let text = raw as? String,
              let expiry = NativeAccountDeletionFormat.date(fromISO: text) else { return nil }
        let deadline = min(expiry, bound)
        return deadline > now ? deadline : nil
    }
    func isValid(now: Date = Date()) -> Bool { now < expiresAt }
}

struct NativePartyCommerceAPI {
    let client: BytspotAPIClient
    static func decode<T: Decodable>(_ type: T.Type, _ payload: Any) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: payload))
    }
    func admission(_ partyID: String) async throws -> NativePartyAdmission {
        let value = try await client.trpcQueryPayload(path: "/trpc/events.pass.resolve", input: ["partyId": partyID])
        let result = try Self.decode(NativePartyAdmission.self, value)
        guard result.partyId == partyID else { throw BytspotAPIClient.APIError.invalidResponse }
        return result
    }
    func offer(_ partyID: String) async throws -> NativePartyCommerceOffer {
        let value = try await client.trpcQueryPayload(path: "/trpc/events.invite", input: ["partyId": partyID])
        let result = try Self.decode(NativePartyCommerceOffer.self, value)
        guard result.id == partyID else { throw BytspotAPIClient.APIError.invalidResponse }
        return result
    }
    func rsvp(_ partyID: String, key: UUID) async throws {
        // The returned mutation is not a pass. Resolve again after it settles.
        _ = try await client.trpcPayload(path: "/trpc/events.rsvp.create", method: "POST", input: ["partyId": partyID, "idempotencyKey": key.uuidString.lowercased()])
    }
    func checkout(_ partyID: String, selection: NativePartyCommerceSelection, key: UUID) async throws -> URL {
        guard !selection.isEmpty else { throw BytspotAPIClient.APIError.invalidResponse }
        let payload = try await client.trpcPayload(path: "/trpc/events.tickets.createCheckout", method: "POST", input: selection.input(partyID: partyID, key: key))
        guard let raw = (payload as? [String: Any])?["url"] as? String,
              let url = NativePartyCommerceFormat.checkoutURL(raw) else { throw BytspotAPIClient.APIError.invalidURL }
        return url
    }
    func mine(_ kind: String, cursor: String? = nil, partyID: String? = nil) async throws -> NativePartyCommercePage {
        var input: [String: Any] = ["kind": kind, "limit": 25]
        if let cursor { input["cursor"] = cursor }
        if let partyID { input["partyId"] = partyID }
        let page = try Self.decode(NativePartyCommercePage.self, await client.trpcQueryPayload(path: "/trpc/events.commerce.mine", input: input))
        guard page.kind == kind,
              (kind != "passes" || page.passes != nil),
              (kind != "purchases" || page.purchases != nil),
              (kind != "claims" || page.claims != nil) else { throw BytspotAPIClient.APIError.invalidResponse }
        return page
    }
    /// Cancel a paid purchase for a full refund. The server enforces the 24-hour cutoff.
    func cancelPurchase(_ checkoutID: String) async throws {
        _ = try await client.trpcPayload(path: "/trpc/events.commerce.cancelPurchase", method: "POST", input: ["checkoutId": checkoutID])
    }
    func credential(_ partyID: String) async throws -> NativePartyCommerceCredential {
        let requestedAt = Date()
        let payload = try await client.trpcPayload(path: "/trpc/events.pass.attendeeCredential", method: "POST", input: ["partyId": partyID])
        guard let row = payload as? [String: Any], row["partyId"] as? String == partyID,
              let value = row["attendeeCredential"] as? String, value != partyID,
              (43...2048).contains(value.utf8.count),
              let range = value.range(of: "^(?:[A-Za-z0-9_-]{43}|[A-Za-z0-9_-]+(?:\\.[A-Za-z0-9_-]+)+)$", options: .regularExpression),
              range == value.startIndex..<value.endIndex,
              let expiry = NativePartyCommerceCredential.displayDeadline(row["expiresAt"], requestedAt: requestedAt, now: Date()) else { throw BytspotAPIClient.APIError.invalidResponse }
        return NativePartyCommerceCredential(value: value, expiresAt: expiry)
    }
    /// The signed Apple Wallet pass. It carries the same credential as the door QR.
    func walletPass(_ partyID: String) async throws -> PKPass {
        let payload = try await client.trpcPayload(path: "/trpc/events.pass.walletPass", method: "POST", input: ["partyId": partyID])
        guard let row = payload as? [String: Any], row["partyId"] as? String == partyID,
              let encoded = row["pkpass"] as? String, let data = Data(base64Encoded: encoded) else { throw BytspotAPIClient.APIError.invalidResponse }
        let pass = try PKPass(data: data)
        guard NativeAppleWallet.matches(passTypeIdentifier: pass.passTypeIdentifier, userInfo: pass.userInfo, partyID: partyID) else { throw BytspotAPIClient.APIError.invalidResponse }
        return pass
    }
}

/// Party passes in Apple Wallet. The app sees its own passes only when it is
/// entitled to the pass type; without that, `libraryPass` is nil and the
/// in-app pass is used instead.
enum NativeAppleWallet {
    static let passTypeIdentifier = "pass.com.bytspot.app"
    static func matches(passTypeIdentifier: String, userInfo: [AnyHashable: Any]?, partyID: String) -> Bool {
        passTypeIdentifier == Self.passTypeIdentifier && (userInfo?["partyId"] as? String) == partyID
    }
    static func libraryPass(partyID: String) -> PKPass? {
        guard PKPassLibrary.isPassLibraryAvailable() else { return nil }
        return PKPassLibrary().passes().first { matches(passTypeIdentifier: $0.passTypeIdentifier, userInfo: $0.userInfo, partyID: partyID) }
    }
    static func open(_ pass: PKPass) {
        guard let url = pass.passURL else { return }
        UIApplication.shared.open(url)
    }
}

/// Apple's own Add to Apple Wallet button, which Wallet's guidelines require.
struct NativeAddToWalletButton: UIViewRepresentable {
    let action: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(action: action) }
    func makeUIView(context: Context) -> PKAddPassButton {
        let button = PKAddPassButton(addPassButtonStyle: .black)
        button.addTarget(context.coordinator, action: #selector(Coordinator.tap), for: .touchUpInside)
        return button
    }
    func updateUIView(_ uiView: PKAddPassButton, context: Context) { context.coordinator.action = action }
    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func tap() { action() }
    }
}

struct NativeAddPassSheet: UIViewControllerRepresentable {
    let pass: PKPass
    let onFinish: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }
    func makeUIViewController(context: Context) -> UIViewController {
        guard let controller = PKAddPassesViewController(pass: pass) else { return UIViewController() }
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
    final class Coordinator: NSObject, PKAddPassesViewControllerDelegate {
        let onFinish: () -> Void
        init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
        func addPassesViewControllerDidFinish(_ controller: PKAddPassesViewController) { onFinish() }
    }
}

/// Add to Apple Wallet, or Open in Apple Wallet once the pass is there.
struct NativeAppleWalletControl: View {
    let partyID: String
    @EnvironmentObject private var sessionStore: BytspotSessionStore
    @State private var inWallet: PKPass?
    @State private var pending: PKPass?
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        VStack(spacing: 8) {
            if let inWallet {
                Button { NativeAppleWallet.open(inWallet) } label: { Label("Open in Apple Wallet", systemImage: "wallet.pass") }
                    .buttonStyle(.borderedProminent).frame(minHeight: 44)
                    .accessibilityIdentifier("native-party-open-wallet")
            } else if PKAddPassesViewController.canAddPasses() {
                NativeAddToWalletButton { add() }
                    .frame(width: 260, height: 48)
                    .allowsHitTesting(!busy)
                    .accessibilityLabel("Add to Apple Wallet")
                    .accessibilityIdentifier("native-party-add-wallet")
                if busy { ProgressView() }
            }
            if !message.isEmpty { Text(message).font(.footnote) }
        }
        .onAppear { inWallet = NativeAppleWallet.libraryPass(partyID: partyID) }
        .sheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            if let pending {
                NativeAddPassSheet(pass: pending) {
                    self.pending = nil
                    inWallet = NativeAppleWallet.libraryPass(partyID: partyID)
                }
            }
        }
    }

    private func add() {
        guard !busy else { return }
        let client = NativePartyCommerceScope(sessionStore).client
        busy = true; message = ""
        Task { @MainActor in
            defer { busy = false }
            do { pending = try await NativePartyCommerceAPI(client: client).walletPass(partyID) }
            catch { message = "Your pass could not be added to Apple Wallet. Try again." }
        }
    }
}

/// Only UUID retry keys are persisted, never auth, URLs, pass credentials or
/// purchase history. A network error or cancelled browser never rotates a key.
@MainActor
struct NativePartyCommerceRetries {
    var defaults: UserDefaults = .standard
    private func storageKey(userID: String, partyID: String, selection: NativePartyCommerceSelection) -> String {
        let parts = [userID, partyID, selection.ticketTierName ?? "", selection.sessionID ?? ""]
        let data = (try? JSONEncoder().encode(parts)) ?? Data()
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "native.party.commerce.retry.\(hash)"
    }
    func existingKey(userID: String, partyID: String, selection: NativePartyCommerceSelection) -> UUID? {
        defaults.string(forKey: storageKey(userID: userID, partyID: partyID, selection: selection)).flatMap(UUID.init(uuidString:))
    }
    // Server-authenticated pending rows recover across devices. An existing local
    // UUID also recovers a lost response, even if the ledger is unavailable or
    // paginated. Never mint a UUID in this lookup or silently turn retry into new.
    func recoveryKey(userID: String, partyID: String, selection: NativePartyCommerceSelection,
                     admission: NativePartyAdmission, purchases: [NativePartyCommercePurchase], now: Date = Date()) -> UUID? {
        guard admission.partyId == partyID, selection.canRetry(admission: admission) else { return nil }
        let matching = purchases.filter { $0.party.id == partyID && $0.selection == selection }
        if let pending = matching.first(where: { $0.canResume(admission: admission, now: now) }),
           let key = UUID(uuidString: pending.retryKey) { return key }
        guard let local = existingKey(userID: userID, partyID: partyID, selection: selection) else { return nil }
        // A known terminal/elapsed row is not a lost response.
        guard !matching.contains(where: { UUID(uuidString: $0.retryKey) == local }) else { return nil }
        return local
    }
    func remember(_ key: UUID, userID: String, partyID: String, selection: NativePartyCommerceSelection) {
        defaults.set(key.uuidString, forKey: storageKey(userID: userID, partyID: partyID, selection: selection))
    }
    func key(userID: String, partyID: String, selection: NativePartyCommerceSelection) -> UUID {
        let storage = storageKey(userID: userID, partyID: partyID, selection: selection)
        if let raw = defaults.string(forKey: storage), let existing = UUID(uuidString: raw) { return existing }
        let key = UUID()
        defaults.set(key.uuidString, forKey: storage)
        return key
    }
    func reconcile(userID: String, purchases: [NativePartyCommercePurchase]) {
        for purchase in purchases where ["completed", "expired", "refunded"].contains(purchase.status) {
            let selection = NativePartyCommerceSelection(ticketTierName: purchase.ticketTierName, sessionID: purchase.session?.id)
            let storage = storageKey(userID: userID, partyID: purchase.party.id, selection: selection)
            // A late receipt must never erase a newer purchase's retry key.
            if defaults.string(forKey: storage)?.lowercased() == purchase.retryKey.lowercased() {
                defaults.removeObject(forKey: storage)
            }
        }
    }
}

/// Captured per request, never read lazily by a client after an account switch.
struct NativePartyCommerceScope: Equatable {
    let userID: String?
    let authorization: String?
    @MainActor init(_ store: BytspotSessionStore) {
        userID = store.authenticatedUserID
        authorization = store.canAttachBearerToken ? store.token : nil
    }
    init(userID: String?, authorization: String?) { self.userID = userID; self.authorization = authorization }
    var signedIn: Bool { userID != nil && authorization?.isEmpty == false }
    var client: BytspotAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return BytspotAPIClient(tokenProvider: { authorization }, urlSession: URLSession(configuration: configuration))
    }
}
struct NativePartyCommerceLoadKey: Equatable {
    let scope: NativePartyCommerceScope
    let revision: UUID
    var partyID: String? = nil
}
struct NativePartyCommerceGeneration {
    private(set) var id = UUID()
    mutating func invalidate() { id = UUID() }
    func accepts(_ candidate: UUID, captured: NativePartyCommerceScope, current: NativePartyCommerceScope) -> Bool {
        id == candidate && captured == current
    }
}

/// What the server says about a purchase the guest just returned from Stripe with.
enum NativePartyCheckoutConfirmation: Equatable {
    case waiting, confirmed, refundRequired

    static let pollAttempts = 20
    static let pollInterval: UInt64 = 3_000_000_000
    /// A purchase completed this recently is the one the guest just paid for.
    static let recentWindow: TimeInterval = 15 * 60

    static func state(of purchases: [NativePartyCommercePurchase], partyID: String, now: Date = Date()) -> Self {
        let party = purchases.filter { $0.party.id == partyID }
        if party.contains(where: { ["creating", "pending"].contains($0.status) && !$0.reservationElapsed }) { return .waiting }
        let recent = party.compactMap { purchase -> (Date, String)? in
            guard let completed = purchase.completedAt.flatMap(NativeAccountDeletionFormat.date(fromISO:)),
                  now.timeIntervalSince(completed) <= recentWindow else { return nil }
            return (completed, purchase.status)
        }.max { $0.0 < $1.0 }
        if recent?.1 == "completed" { return .confirmed }
        if recent?.1 == "refund-required" { return .refundRequired }
        return .waiting
    }

    var notice: String {
        switch self {
        case .waiting: return "Payment received — confirming your purchase with the server…"
        case .confirmed: return "Payment confirmed. Your pass is in Profile → Bookings / Wallet."
        case .refundRequired: return "Payment received, but admission could not be granted. Refund required — contact the host."
        }
    }
    static let stillWaitingNotice = "Stripe has not confirmed the payment yet. This can take a minute — tap Refresh."
    static let cancelledNotice = "Checkout cancelled. No payment was taken."
}

/// Admission and checkout controls embedded in the invitation. No QR here.
@MainActor
struct NativePartyCommerceControls: View {
    let partyID: String
    var openAuth: (() -> Void)? = nil
    @EnvironmentObject private var sessionStore: BytspotSessionStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var admission: NativePartyAdmission?
    @State private var offer: NativePartyCommerceOffer?
    @State private var selection = NativePartyCommerceSelection()
    @State private var purchases: [NativePartyCommercePurchase] = []
    @State private var loadedScope: NativePartyCommerceScope?
    @State private var generation = NativePartyCommerceGeneration()
    @State private var revision = UUID()
    @State private var busy = false
    @State private var message = ""
    @State private var operation: Task<Void, Never>?
    @ObservedObject private var pushService = NativePushService.shared
    @ObservedObject private var checkoutReturns = NativePartyCheckoutReturns.shared
    @State private var showPass = false
    @State private var walletPass: PKPass?
    private var scope: NativePartyCommerceScope { NativePartyCommerceScope(sessionStore) }
    private var current: Bool { loadedScope == scope }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Admission & purchases").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if !checkoutReturns.notice(for: partyID).isEmpty {
                Text(checkoutReturns.notice(for: partyID)).font(.subheadline.weight(.semibold)).accessibilityIdentifier("native-party-checkout-notice")
            }
            // This sheet covers the shell's copy of the card.
            if pushService.reminderPromptVisible { NativeReminderPermissionCard(pushService: pushService) }
            if !scope.signedIn {
                Text("Sign in to RSVP or buy admission and tables. Your personal pass will be in Profile → Bookings / Wallet.").font(.subheadline)
                if let openAuth { Button("Sign in", action: openAuth).frame(minHeight: 44) }
            } else if current, let admission, let offer {
                Text(admission.statusLabel).font(.headline)
                if admission.confirmed {
                    Button(action: openPass) {
                        Label(walletPass == nil ? "Your pass · show QR" : "Open in Apple Wallet", systemImage: walletPass == nil ? "qrcode" : "wallet.pass")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(Capsule().fill(Color.green.opacity(0.18)))
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("native-party-pass-chip")
                }
                if admission.canRSVP {
                    Button(admission.action == "request-approval" ? "Request host approval" : "Confirm free RSVP") { startRSVP() }
                        .buttonStyle(.borderedProminent).frame(minHeight: 44).disabled(busy)
                    Text("Confirm admission first. Tables are an optional, separate purchase.").font(.footnote)
                }
                if admission.canChooseTicket {
                    Text("1. Choose admission").font(.headline)
                    ForEach(offer.ticketTiers.filter { $0.priceCents > 0 && $0.quantity > 0 }) { tier in
                        choice("\(tier.name) · \(NativePartyCommerceFormat.money(tier.priceCents))", selected: selection.ticketTierName == tier.name) {
                            selection.ticketTierName = selection.ticketTierName == tier.name ? nil : tier.name
                        }
                        if let required = tier.requiredMembershipTier { Text("\(required.capitalized) membership required").font(.caption) }
                    }
                }
                if admission.canChooseSession && !offer.sessions.isEmpty {
                    Text(admission.confirmed ? "Choose a table or session" : "2. Optional table or session").font(.headline)
                    Text("A table is not admission. No table is selected automatically.").font(.footnote)
                    choice("No table or session", selected: selection.sessionID == nil) { selection.sessionID = nil }
                    ForEach(offer.sessions) { session in
                        VStack(alignment: .leading, spacing: 4) {
                            choice("\(session.name) · \(NativePartyCommerceFormat.money(session.priceCents))", selected: selection.sessionID == session.id) {
                                selection.sessionID = session.id
                            }.disabled(!session.available() && recoveryKey(for: .init(ticketTierName: selection.ticketTierName, sessionID: session.id)) == nil)
                            Text(session.terms).font(.subheadline)
                            Text("\(NativePartyCommerceFormat.date(session.startsAt)) – \(NativePartyCommerceFormat.date(session.endsAt))").font(.footnote)
                            Text(session.available() ? "\(session.remaining) available" : "Unavailable for a new purchase; existing checkout retries are checked by the server.").font(.footnote)
                            if let required = session.requiredMembershipTier { Text("\(required.capitalized) membership required").font(.caption) }
                        }
                    }
                }
                ForEach(purchases.filter { $0.canResume(admission: admission) }) { purchase in
                    VStack(alignment: .leading, spacing: 4) {
                        Text([purchase.ticketTierName, purchase.session?.name].compactMap { $0 }.joined(separator: " + "))
                        Text("Pending · \(NativePartyCommerceFormat.money(purchase.amountCents, currency: purchase.currency))").font(.footnote)
                        Button("Resume pending checkout") { startCheckout(resuming: purchase) }
                            .frame(minHeight: 48).disabled(busy)
                    }
                }
                if !selection.isEmpty {
                    Text(summary(offer)).font(.headline)
                    Button(hasPreviousAttempt ? "Retry previous checkout" : "Continue to secure checkout") { startCheckout() }
                        .buttonStyle(.borderedProminent).frame(minHeight: 48)
                        .disabled(busy || (recoveryKey(for: selection) == nil && (hasPreviousAttempt || !selection.isAllowed(admission: admission, offer: offer))))
                    Text("Stripe will show the final charge. Returning here does not confirm payment; we check the server.").font(.footnote)
                }
                Text("Personal door passes and purchase records are in Profile → Bookings / Wallet.").font(.footnote)
                Button("Refresh admission & availability") { refresh() }.frame(minHeight: 44).disabled(busy)
            } else if message.isEmpty {
                ProgressView("Checking admission…")
            }
            if busy { ProgressView("Please wait…") }
            if !message.isEmpty {
                Text(message).font(.subheadline).accessibilityIdentifier("native-party-commerce-message")
                if !busy { Button("Refresh", action: refresh).frame(minHeight: 44) }
            }
        }
        .disabled(busy)
        .sheet(isPresented: $showPass, onDismiss: { walletPass = NativeAppleWallet.libraryPass(partyID: partyID) }) {
            NavigationView { NativePartyPersonalPassView(partyID: partyID) }.environmentObject(sessionStore)
        }
        .onAppear { walletPass = NativeAppleWallet.libraryPass(partyID: partyID) }
        .task(id: NativePartyCommerceLoadKey(scope: scope, revision: revision, partyID: partyID)) { await load() }
        .onChange(of: scenePhase) { phase in if phase == .active { refresh() } }
        .task(id: checkoutReturns.outcome(for: partyID)) { await followCheckoutReturn() }
        .onDisappear { operation?.cancel(); generation.invalidate(); admission = nil; offer = nil; loadedScope = nil; busy = false }
        .accessibilityIdentifier("native-party-commerce-controls")
    }

    /// Polls the server after a Stripe return; payment is never inferred from the link itself.
    @MainActor private func followCheckoutReturn() async {
        guard let outcome = checkoutReturns.outcome(for: partyID) else { return }
        guard outcome == .paid else {
            checkoutReturns.setNotice(NativePartyCheckoutConfirmation.cancelledNotice, partyID: partyID)
            checkoutReturns.finish(partyID: partyID)
            return
        }
        checkoutReturns.setNotice(NativePartyCheckoutConfirmation.waiting.notice, partyID: partyID)
        var state = NativePartyCheckoutConfirmation.waiting
        for attempt in 0..<NativePartyCheckoutConfirmation.pollAttempts {
            if attempt > 0 { try? await Task.sleep(nanoseconds: NativePartyCheckoutConfirmation.pollInterval) }
            guard !Task.isCancelled else { return }
            let captured = scope
            guard captured.signedIn else { break }
            if let page = try? await NativePartyCommerceAPI(client: captured.client).mine("purchases", partyID: partyID) {
                state = NativePartyCheckoutConfirmation.state(of: page.purchases ?? [], partyID: partyID)
            }
            guard !Task.isCancelled else { return }
            if state != .waiting { break }
        }
        checkoutReturns.setNotice(state == .waiting ? NativePartyCheckoutConfirmation.stillWaitingNotice : state.notice, partyID: partyID)
        if state != .waiting { refresh() }
        checkoutReturns.finish(partyID: partyID)
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                Text(title).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private func summary(_ offer: NativePartyCommerceOffer) -> String {
        let ticket = offer.ticketTiers.first { $0.name == selection.ticketTierName }
        let session = offer.sessions.first { $0.id == selection.sessionID }
        let amount = (ticket?.priceCents ?? 0) + (session?.priceCents ?? 0)
        let contents = ticket == nil ? "Session only — no admission charge" : (session == nil ? "Admission only" : "Admission + session")
        return "\(contents) · \(NativePartyCommerceFormat.money(amount))\(session?.bottleTerms == "minimum" ? " + bottles" : "")"
    }
    private var hasPreviousAttempt: Bool {
        guard let userID = scope.userID else { return false }
        return recoveryKey(for: selection) != nil || NativePartyCommerceRetries().existingKey(userID: userID, partyID: partyID, selection: selection) != nil
    }
    private func recoveryKey(for chosen: NativePartyCommerceSelection) -> UUID? {
        guard current, let admission, let userID = scope.userID else { return nil }
        return NativePartyCommerceRetries().recoveryKey(userID: userID, partyID: partyID, selection: chosen, admission: admission, purchases: purchases)
    }
    private func refresh() {
        operation?.cancel(); generation.invalidate(); admission = nil; offer = nil; busy = false
        revision = UUID()
    }
    @MainActor private func load() async {
        let captured = scope
        generation.invalidate()
        let request = generation.id
        if loadedScope != captured { selection = NativePartyCommerceSelection() }
        loadedScope = captured; admission = nil; offer = nil; purchases = []; message = ""; busy = false
        guard captured.signedIn else { return }
        do {
            let api = NativePartyCommerceAPI(client: captured.client)
            async let state = api.admission(partyID)
            async let inventory = api.offer(partyID)
            async let receipts = try? api.mine("purchases", partyID: partyID)
            let (stateValue, offerValue, page) = try await (state, inventory, receipts)
            guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
            admission = stateValue; offer = offerValue
            // Never turn a combined retry into a new session-only purchase when
            // admission changes. The original tuple is indivisible.
            if !selection.canRetry(admission: stateValue) { selection = NativePartyCommerceSelection() }
            // Receipt reconciliation is best-effort; it never creates admission.
            purchases = (page?.purchases ?? []).filter { $0.party.id == partyID }
            if checkoutReturns.notice(for: partyID) == NativePartyCheckoutConfirmation.stillWaitingNotice {
                let state = NativePartyCheckoutConfirmation.state(of: purchases, partyID: partyID)
                if state != .waiting { checkoutReturns.setNotice(state.notice, partyID: partyID) }
            }
            if let userID = captured.userID {
                NativePartyCommerceRetries().reconcile(userID: userID, purchases: purchases)
            }
        } catch {
            guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
            message = "Admission and availability could not be checked. Refresh before purchasing."
        }
    }
    private func openPass() {
        if let pass = NativeAppleWallet.libraryPass(partyID: partyID) { NativeAppleWallet.open(pass) }
        else { showPass = true }
    }
    private func startRSVP() {
        guard !busy, current, admission?.canRSVP == true, let userID = scope.userID else { return }
        let captured = scope, request = generation.id
        let key = NativePartyCommerceRetries().key(userID: userID, partyID: partyID, selection: NativePartyCommerceSelection())
        busy = true; message = ""
        operation = Task { @MainActor in
            do {
                try await NativePartyCommerceAPI(client: captured.client).rsvp(partyID, key: key)
                guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
                await load()
                // A request awaiting host approval is not admission, so only a confirmed RSVP shows the pass.
                if admission?.confirmed == true { showPass = true }
                await NativePushService.shared.offerReminderPrompt(signedIn: captured.signedIn)
            } catch {
                guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
                busy = false; message = "Your RSVP could not be verified. Refresh or retry; a request is not admission."
            }
        }
    }
    private func startCheckout(resuming purchase: NativePartyCommercePurchase? = nil) {
        guard !busy, current, let admission, let offer, let userID = scope.userID else { return }
        let captured = scope, request = generation.id, chosen = purchase?.selection ?? selection
        let retries = NativePartyCommerceRetries()
        let recovered: UUID?
        if let purchase {
            guard purchase.party.id == partyID, purchase.canResume(admission: admission) else { return }
            recovered = UUID(uuidString: purchase.retryKey)
        } else { recovered = recoveryKey(for: chosen) }
        guard recovered != nil || (retries.existingKey(userID: userID, partyID: partyID, selection: chosen) == nil && chosen.isAllowed(admission: admission, offer: offer)) else { return }
        let key = recovered ?? retries.key(userID: userID, partyID: partyID, selection: chosen)
        retries.remember(key, userID: userID, partyID: partyID, selection: chosen)
        busy = true; message = ""
        checkoutReturns.setNotice(nil, partyID: partyID)
        operation = Task { @MainActor in
            do {
                let api = NativePartyCommerceAPI(client: captured.client)
                // Resolve again at intent time, not from an old card or redirect.
                let state = try await api.admission(partyID)
                guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
                let allowed = recovered != nil
                    ? (chosen.canRetry(admission: state) && (purchase?.canResume(admission: state) ?? true))
                    : chosen.isAllowed(admission: state, offer: offer)
                guard allowed else {
                    busy = false; message = "Admission changed. Refresh before continuing."; return
                }
                let url = try await api.checkout(partyID, selection: chosen, key: key)
                guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
                message = "Checkout opened. Payment is not confirmed yet. Check Profile for the server's purchase status."
                let opened = await UIApplication.shared.open(url)
                guard generation.accepts(request, captured: captured, current: scope) else { return }
                busy = false
                if !opened { message = "Checkout could not open. Retry safely with the same purchase selection." }
                else { await NativePushService.shared.offerReminderPrompt(signedIn: captured.signedIn) }
            } catch {
                guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
                busy = false
                message = "Checkout could not be verified. No admission or table is confirmed here. Check Profile purchases before retrying the same selection."
            }
        }
    }
}

/// Public insertion point for both Profile Bookings and Wallet. It supplies
/// its own modal navigation, so it also works outside a navigation container.
@MainActor
public struct NativePartyWalletSection: View {
    @EnvironmentObject private var sessionStore: BytspotSessionStore
    @State private var presented = false
    public init() {}
    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Party passes & purchases").font(.headline)
            Text("Admission, tables and payment status — kept separately.").font(.subheadline)
            Button("View my parties") { presented = true }.frame(minHeight: 44)
                .disabled(!sessionStore.canAttachBearerToken)
        }
        .sheet(isPresented: $presented) {
            NavigationView {
                NativePartyWalletView()
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { presented = false } } }
            }.navigationViewStyle(.stack).environmentObject(sessionStore)
        }
        .accessibilityIdentifier("native-party-wallet-section")
    }
}

// MARK: - Business passes

/// A business's pass: a paid ticket or an accepted booking. Staff scan the QR or type the code.
struct NativeBusinessPass: Identifiable, Equatable {
    enum Kind: String, Equatable { case ticket, booking }
    /// The scanner ignores any QR without it, as on the web.
    static let qrPrefix = "BYTSPOT-PASS:"

    let id: String
    let kind: Kind
    let title: String
    let subtitle: String
    let startsAt: Date
    let endsAt: Date
    let timeZone: TimeZone?
    let code: String
    let checkedIn: Bool
    /// A paid ticket's order, which can be cancelled until `refundableUntil`. Never a booking.
    let orderID: String?
    let refundableUntil: Date?
    let priceCents: Int?

    var qrValue: String { Self.qrPrefix + code }
    var codeLabel: String {
        var groups: [String] = []
        var rest = Substring(code)
        while !rest.isEmpty { groups.append(String(rest.prefix(4))); rest = rest.dropFirst(4) }
        return groups.joined(separator: "-")
    }

    func canCancel(now: Date = Date()) -> Bool {
        kind == .ticket && orderID != nil && !checkedIn && (refundableUntil.map { $0 > now } ?? false)
    }

    func whenLabel(now: Date = Date()) -> String {
        let zone = timeZone ?? .current
        let time = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone)
        if startsAt <= now && endsAt > now { return "Now · until \(endsAt.formatted(time))" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        if calendar.isDate(startsAt, inSameDayAs: now) { return "Today · \(startsAt.formatted(time))" }
        return startsAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone))
    }

    /// Server codes are 12 characters; codes issued before that are 8.
    static func validCode(_ raw: Any?) -> String? {
        guard let code = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              [8, 12].contains(code.count), code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return code
    }

    private static func text(_ raw: Any?) -> String? {
        guard let value = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func date(_ raw: Any?) -> Date? {
        text(raw).flatMap { ISO8601DateFormatter.partyControlDate(from: $0) }
    }

    private static func joined(_ parts: [String?]) -> String {
        var seen = Set<String>()
        return parts.compactMap { $0 }.filter { seen.insert($0.lowercased()).inserted }.joined(separator: " · ")
    }

    /// `tickets.mine`. Only a paid ticket carries a pass.
    static func tickets(_ payload: Any) -> [NativeBusinessPass] {
        guard let rows = NativeTRPCList.rows(payload) as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard row["payment"] as? String == "paid", let code = validCode(row["pass"]), let orderID = text(row["orderId"]),
                  let title = text(row["title"]), let startsAt = date(row["startsAt"]), let endsAt = date(row["endsAt"]),
                  endsAt > startsAt else { return nil }
            return NativeBusinessPass(id: "ticket:\(orderID)", kind: .ticket, title: title,
                                      subtitle: joined([text(row["sellerName"]), text(row["place"])]),
                                      startsAt: startsAt, endsAt: endsAt, timeZone: text(row["timezone"]).flatMap(TimeZone.init(identifier:)),
                                      code: code, checkedIn: row["checkedIn"] as? Bool == true, orderID: orderID,
                                      refundableUntil: date(row["refundableUntil"]), priceCents: row["priceCents"] as? Int)
        }
    }

    /// `demand.mine`. Only the accepted offer of a booked request carries a pass.
    static func bookings(_ payload: Any) -> [NativeBusinessPass] {
        guard let rows = NativeTRPCList.rows(payload) as? [[String: Any]] else { return [] }
        return rows.flatMap { row -> [NativeBusinessPass] in
            let seller = (row["askedOf"] as? [String: Any]).flatMap { text($0["sellerName"]) }
            let size = (row["partySize"] as? Int).flatMap { $0 > 0 ? "Booking for \($0)" : nil } ?? "Booking"
            return (row["offers"] as? [[String: Any]] ?? []).compactMap { offer in
                guard offer["accepted"] as? Bool == true, let code = validCode(offer["pass"]), let id = text(offer["id"]),
                      let place = text(offer["where"]), let startsAt = date(offer["startsAt"]),
                      let minutes = offer["durationMins"] as? Int, minutes > 0 else { return nil }
                return NativeBusinessPass(id: "booking:\(id)", kind: .booking, title: place, subtitle: joined([seller, size]),
                                          startsAt: startsAt, endsAt: startsAt.addingTimeInterval(Double(minutes) * 60), timeZone: nil,
                                          code: code, checkedIn: offer["checkedIn"] as? Bool == true, orderID: nil,
                                          refundableUntil: nil, priceCents: nil)
            }
        }
    }

    /// Passes still worth showing at a door, soonest first.
    static func current(_ passes: [NativeBusinessPass], now: Date = Date()) -> [NativeBusinessPass] {
        var seen = Set<String>()
        return passes.filter { $0.endsAt > now && seen.insert($0.id).inserted }
            .sorted { ($0.startsAt, $0.id) < ($1.startsAt, $1.id) }
    }
}

struct NativeBusinessPassAPI {
    struct Loaded: Equatable {
        let passes: [NativeBusinessPass]
        /// One of the two lists couldn't be read; the passes shown may not be all of them.
        let incomplete: Bool
    }

    let client: BytspotAPIClient

    func load(now: Date = Date()) async throws -> Loaded {
        async let tickets = client.trpcQueryPayload(path: "/trpc/tickets.mine", input: [:])
        async let bookings = client.trpcQueryPayload(path: "/trpc/demand.mine", input: [:])
        let ticketPayload = try? await tickets
        let bookingPayload = try? await bookings
        guard ticketPayload != nil || bookingPayload != nil else { throw BytspotAPIClient.APIError.invalidResponse }
        let passes = (ticketPayload.map(NativeBusinessPass.tickets) ?? []) + (bookingPayload.map(NativeBusinessPass.bookings) ?? [])
        return Loaded(passes: NativeBusinessPass.current(passes, now: now), incomplete: ticketPayload == nil || bookingPayload == nil)
    }

    /// A full refund. The server enforces the 24-hour cutoff and says why when it refuses.
    func cancel(orderID: String) async throws {
        _ = try await client.trpcPayload(path: "/trpc/tickets.cancel", method: "POST", input: ["orderId": orderID])
    }
}

/// Wallet's tickets and bookings with Bytspot businesses, soonest first.
@MainActor
struct NativeBusinessPassesSection: View {
    static let limit = 6
    private struct LoadKey: Equatable { let scope: NativePartyCommerceScope; let revision: UUID }
    private enum LoadState { case idle, loading, loaded, failed }
    @EnvironmentObject private var sessionStore: BytspotSessionStore
    @State private var passes: [NativeBusinessPass] = []
    @State private var incomplete = false
    @State private var state = LoadState.idle
    @State private var loadedScope: NativePartyCommerceScope?
    @State private var revision = UUID()
    @State private var shown: NativeBusinessPass?
    private var scope: NativePartyCommerceScope { NativePartyCommerceScope(sessionStore) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Business passes").font(.headline)
            Text("Tickets and bookings with Bytspot businesses. Staff scan the QR or type the code.").font(.subheadline)
            if !scope.signedIn {
                Text("Sign in to see your business passes.").font(.footnote)
            } else if state == .failed {
                Text("Couldn't load your business passes.").font(.footnote)
                Button("Try again") { revision = UUID() }.frame(minHeight: 44)
            } else if passes.isEmpty {
                if state == .loaded { Text("No upcoming business passes.").font(.footnote) } else { ProgressView() }
            } else {
                ForEach(passes.prefix(Self.limit)) { pass in
                    Button { shown = pass } label: { NativeBusinessPassRow(pass: pass) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("native-business-pass-\(pass.id)")
                }
                if incomplete { Text("Some passes couldn't be loaded. Try again later.").font(.footnote) }
            }
        }
        .task(id: LoadKey(scope: scope, revision: revision)) { await load() }
        .sheet(item: $shown) { pass in
            NavigationView {
                NativeBusinessPassView(pass: pass) { revision = UUID() }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { shown = nil } } }
            }.navigationViewStyle(.stack).environmentObject(sessionStore)
        }
        .accessibilityIdentifier("native-business-passes-section")
    }

    private func load() async {
        let captured = scope
        if loadedScope != captured { passes = []; incomplete = false; shown = nil }
        loadedScope = captured
        guard captured.signedIn else { state = .idle; return }
        if passes.isEmpty { state = .loading }
        do {
            let loaded = try await NativeBusinessPassAPI(client: captured.client).load()
            guard !Task.isCancelled, captured == scope else { return }
            passes = loaded.passes; incomplete = loaded.incomplete; state = .loaded
        } catch {
            guard !Task.isCancelled, captured == scope else { return }
            state = .failed
        }
    }
}

private struct NativeBusinessPassRow: View {
    let pass: NativeBusinessPass

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: pass.kind == .ticket ? "ticket.fill" : "calendar").foregroundColor(NativeTheme.cyan)
                .frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(pass.title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Text(pass.whenLabel()).font(.footnote)
                if !pass.subtitle.isEmpty {
                    Text(pass.subtitle).font(.footnote).foregroundColor(NativeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Text(pass.checkedIn ? "Checked in" : "Show pass").font(.footnote.weight(.semibold)).foregroundColor(NativeTheme.cyan)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundColor(NativeTheme.textSecondary).accessibilityHidden(true)
        }
        .frame(minHeight: 48).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the QR code to show at the door.")
    }
}

/// The pass itself: a QR the door scans and the code staff can type instead.
@MainActor
struct NativeBusinessPassView: View {
    let pass: NativeBusinessPass
    var onChanged: () -> Void = {}
    @EnvironmentObject private var sessionStore: BytspotSessionStore
    @State private var qr: UIImage?
    @State private var confirmingCancel = false
    @State private var cancelling = false
    @State private var cancelled = false
    @State private var message = ""

    private var price: String? { pass.priceCents.map { NativePartyCommerceFormat.money($0) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(pass.title).font(.title.bold()).accessibilityAddTraits(.isHeader).fixedSize(horizontal: false, vertical: true)
                Text(pass.whenLabel()).font(.headline)
                if !pass.subtitle.isEmpty { Text(pass.subtitle).font(.subheadline).foregroundColor(NativeTheme.textSecondary) }
                if cancelled {
                    Label("Cancelled. This pass no longer works.", systemImage: "xmark.circle").font(.headline)
                } else {
                    if pass.checkedIn {
                        Label("Checked in", systemImage: "checkmark.seal.fill").font(.headline).foregroundColor(NativeTheme.emerald)
                    }
                    if let qr {
                        Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                            .frame(maxWidth: 260).padding(16).background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("Your pass QR code. Show this at the door.")
                    }
                    Text(pass.codeLabel).font(.system(.title2, design: .monospaced).weight(.bold))
                        .frame(maxWidth: .infinity).textSelection(.enabled)
                        .accessibilityLabel("Pass code \(pass.code.map { String($0) }.joined(separator: " "))")
                    Text("Show this at the door. Staff can scan the QR or type the code.").font(.footnote)
                    if pass.canCancel() {
                        Button(cancelling ? "Cancelling…" : price.map { "Cancel & refund \($0)" } ?? "Cancel & refund", role: .destructive) {
                            confirmingCancel = true
                        }
                        .frame(minHeight: 44).disabled(cancelling)
                    }
                }
                if !message.isEmpty { Text(message).font(.footnote).accessibilityIdentifier("native-business-pass-message") }
            }
            .padding(20)
        }
        .navigationTitle("Your pass").navigationBarTitleDisplayMode(.inline)
        .onAppear { if qr == nil { qr = Self.qrImage(pass.qrValue) } }
        .confirmationDialog("Cancel this ticket?", isPresented: $confirmingCancel, titleVisibility: .visible) {
            Button(price.map { "Cancel & refund \($0)" } ?? "Cancel & refund", role: .destructive) { cancel() }
            Button("Keep it", role: .cancel) {}
        } message: {
            Text("You get the full price back to your card in 5–10 days. Your pass stops working.")
        }
        .accessibilityIdentifier("native-business-pass")
    }

    static func qrImage(_ value: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let image = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: image)
    }

    private func cancel() {
        guard let orderID = pass.orderID, !cancelling else { return }
        let captured = NativePartyCommerceScope(sessionStore)
        guard captured.signedIn else { message = "Sign in to cancel this ticket."; return }
        cancelling = true
        message = ""
        Task { @MainActor in
            do {
                try await NativeBusinessPassAPI(client: captured.client).cancel(orderID: orderID)
                guard captured == NativePartyCommerceScope(sessionStore) else { return }
                cancelling = false
                cancelled = true
                qr = nil
                message = price.map { "Cancelled. You'll get \($0) back to your card in 5–10 days." } ?? "Cancelled. Your refund is on its way."
                onChanged()
            } catch {
                guard captured == NativePartyCommerceScope(sessionStore) else { return }
                cancelling = false
                message = NativePartyCommerceFormat.cancelFailure(error)
            }
        }
    }
}

@MainActor
struct NativePartyWalletView: View {
    var partyID: String? = nil
    @EnvironmentObject private var sessionStore: BytspotSessionStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var passes: [NativePartyCommercePass] = []
    @State private var purchases: [NativePartyCommercePurchase] = []
    @State private var claims: [NativePartyCommerceClaim] = []
    @State private var cursors: [String: String] = [:]
    @State private var loadedScope: NativePartyCommerceScope?
    @State private var generation = NativePartyCommerceGeneration()
    @State private var revision = UUID()
    @State private var loading = false
    @State private var message = ""
    @State private var pageTask: Task<Void, Never>?
    @State private var cancelling: NativePartyCommercePurchase?
    @State private var cancellingID: String?
    private var scope: NativePartyCommerceScope { NativePartyCommerceScope(sessionStore) }

    var body: some View {
        List {
            if !scope.signedIn { Text("Sign in to retrieve your personal passes and purchases.") }
            else if loadedScope == scope {
                passSection("Upcoming passes", past: false)
                passSection("Past passes", past: true)
                Section("Purchases — not door passes") {
                    if purchases.isEmpty && !loading { Text("No purchases on this page.") }
                    ForEach(purchases) { purchase in
                        VStack(alignment: .leading, spacing: 6) {
                            partyHeading(purchase.party)
                            Text("\(purchase.party.isPast ? "Past party" : "Upcoming / current party") · \(NativePartyCommerceFormat.date(purchase.party.startsAt))").font(.footnote)
                            Text(purchase.session?.name ?? purchase.ticketTierName ?? "Purchase")
                            Text(purchase.statusLabel).font(.subheadline.weight(.semibold))
                            Text(NativePartyCommerceFormat.money(purchase.amountCents, currency: purchase.currency))
                            if purchase.ticketTierName != nil && purchase.session != nil {
                                Text("Admission: \(NativePartyCommerceFormat.money(purchase.amountCents - purchase.sessionAmountCents, currency: purchase.currency)) · Session: \(NativePartyCommerceFormat.money(purchase.sessionAmountCents, currency: purchase.currency))").font(.footnote)
                            }
                            if let session = purchase.session { sessionDetails(session) }
                            if let line = purchase.refundLine() {
                                Text(line).font(.footnote).foregroundColor(.secondary)
                            }
                            if purchase.canCancel() {
                                Button(cancellingID == purchase.id ? "Cancelling…" : "Cancel & refund", role: .destructive) { cancelling = purchase }
                                    .frame(minHeight: 44).disabled(cancellingID != nil)
                                    .accessibilityIdentifier("native-party-cancel-purchase-\(purchase.id)")
                            }
                            NavigationLink("Check personal admission") { NativePartyPersonalPassView(partyID: purchase.party.id) }
                        }.padding(.vertical, 4)
                    }
                    more("purchases")
                }
                Section("Session claims — separate from admission") {
                    if claims.isEmpty && !loading { Text("No session claims on this page.") }
                    ForEach(claims) { claim in
                        VStack(alignment: .leading, spacing: 6) {
                            partyHeading(claim.party)
                            Text(claim.party.isPast ? "Past party" : "Upcoming / current party").font(.footnote)
                            Text(claim.session.name)
                            Text(claim.statusLabel).font(.subheadline.weight(.semibold))
                            sessionDetails(claim.session)
                        }.padding(.vertical, 4)
                    }
                    more("claims")
                }
                if passes.isEmpty && !loading { Text("No confirmed passes on this page. Pending purchases do not grant admission.") }
                more("passes")
            }
            if loading { ProgressView("Retrieving your records…") }
            if !message.isEmpty { Text(message) }
            Button("Refresh records") { revision = UUID() }.disabled(loading)
        }
        .navigationTitle("My parties")
        .confirmationDialog(
            cancelling.map { "Cancel \($0.session?.name ?? $0.ticketTierName ?? "this purchase")?" } ?? "",
            isPresented: Binding(get: { cancelling != nil }, set: { if !$0 { cancelling = nil } }),
            titleVisibility: .visible,
            presenting: cancelling
        ) { purchase in
            Button("Cancel & refund \(NativePartyCommerceFormat.money(purchase.amountCents, currency: purchase.currency))", role: .destructive) {
                Task { await cancel(purchase) }
            }
            Button("Keep it", role: .cancel) {}
        } message: { _ in
            Text("You get the full price back to your card in 5–10 days. Your pass and any table stop working.")
        }
        .task(id: NativePartyCommerceLoadKey(scope: scope, revision: revision, partyID: partyID)) { await load() }
        .refreshable { await load() }
        .onChange(of: scenePhase) { if $0 == .active { revision = UUID() } }
        // Keep navigation-link rows while a personal pass is pushed. Removing
        // their source rows on disappear can pop NavigationView's destination.
        // Account changes still hide them immediately through loadedScope.
        .onDisappear { pageTask?.cancel(); generation.invalidate(); loading = false }
    }
    @MainActor private func cancel(_ purchase: NativePartyCommercePurchase) async {
        let captured = scope
        guard captured.signedIn, cancellingID == nil else { return }
        cancellingID = purchase.id
        defer { cancellingID = nil }
        do {
            try await NativePartyCommerceAPI(client: captured.client).cancelPurchase(purchase.id)
            await load()
            message = "Cancelled. \(NativePartyCommerceFormat.money(purchase.amountCents, currency: purchase.currency)) is on its way back to your card."
        } catch {
            message = NativePartyCommerceFormat.cancelFailure(error)
        }
    }
    private func partyHeading(_ party: NativePartyCommerceParty) -> some View {
        HStack {
            if let url = NativeVenueDetailsDTO.safeHTTPSURL(party.thumbnailURL) {
                NativeStopThumbnail(url: url, category: "party")
            }
            Text(party.title).font(.headline)
        }
    }

    private func passSection(_ title: String, past: Bool) -> some View {
        Section(title) {
            ForEach(passes.filter { $0.party.isPast == past }) { pass in
                NavigationLink {
                    NativePartyPersonalPassView(partyID: pass.party.id)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        partyHeading(pass.party)
                        Text(NativePartyCommerceFormat.date(pass.party.startsAt)).font(.subheadline)
                        Text(pass.checkedInAt == nil ? "Admission record — open to verify pass" : "Checked in").font(.footnote)
                        if pass.party.closed { Text("Room closed").font(.footnote) }
                    }
                }
            }
        }
    }
    private func sessionDetails(_ session: NativePartyCommerceSession) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(NativePartyCommerceFormat.date(session.startsAt)) – \(NativePartyCommerceFormat.date(session.endsAt))")
            Text(session.bottleTerms == "minimum" ? "\(session.bottleCount)-bottle minimum; bottles charged separately" : (session.bottleTerms == "included" ? "\(session.bottleCount) bottles included" : "Bottle terms unavailable"))
            if session.withdrawn { Text("Session withdrawn — check purchase status or contact the host") }
        }.font(.footnote)
    }
    @ViewBuilder private func more(_ kind: String) -> some View {
        if let cursor = cursors[kind] {
            Button("Load more \(kind)") { pageTask = Task { await nextPage(kind, cursor: cursor) } }.disabled(loading)
        }
    }
    @MainActor private func load() async {
        pageTask?.cancel(); generation.invalidate()
        let request = generation.id, captured = scope
        loadedScope = captured; passes = []; purchases = []; claims = []; cursors = [:]; message = ""
        guard captured.signedIn else { loading = false; return }
        loading = true
        do {
            let api = NativePartyCommerceAPI(client: captured.client)
            async let passPage = api.mine("passes", partyID: partyID)
            async let purchasePage = api.mine("purchases", partyID: partyID)
            async let claimPage = api.mine("claims", partyID: partyID)
            let pages = try await [passPage, purchasePage, claimPage]
            guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
            for page in pages { append(page, userID: captured.userID) }
            loading = false
        } catch {
            guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
            loading = false; message = "Your records could not be retrieved. Refresh to try again; nothing is confirmed from a checkout return."
        }
    }
    @MainActor private func nextPage(_ kind: String, cursor: String) async {
        guard !loading, loadedScope == scope else { return }
        let captured = scope, request = generation.id
        loading = true; message = ""
        do {
            let page = try await NativePartyCommerceAPI(client: captured.client).mine(kind, cursor: cursor, partyID: partyID)
            guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
            append(page, userID: captured.userID); loading = false
        } catch {
            guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
            loading = false; message = "More records could not be loaded. Please retry."
        }
    }
    private func append(_ page: NativePartyCommercePage, userID: String?) {
        passes += (page.passes ?? []).filter { row in !passes.contains { $0.id == row.id } }
        purchases += (page.purchases ?? []).filter { row in !purchases.contains { $0.id == row.id } }
        claims += (page.claims ?? []).filter { row in !claims.contains { $0.id == row.id } }
        cursors[page.kind] = page.nextCursor
        if let userID { NativePartyCommerceRetries().reconcile(userID: userID, purchases: page.purchases ?? []) }
    }
}

/// Only this Profile destination renders a QR, and only from the authorized
/// attendeeCredential endpoint. The party id and invitation URL are never QR data.
@MainActor
struct NativePartyPersonalPassView: View {
    let partyID: String
    @EnvironmentObject private var sessionStore: BytspotSessionStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var admission: NativePartyAdmission?
    @State private var qr: UIImage?
    @State private var qrExpiresAt: Date?
    @State private var expiryTask: Task<Void, Never>?
    @State private var purchasePage: NativePartyCommercePage?
    @State private var claimPage: NativePartyCommercePage?
    @State private var ledgerReady = false
    @State private var loadedScope: NativePartyCommerceScope?
    @State private var generation = NativePartyCommerceGeneration()
    @State private var revision = UUID()
    @State private var message = ""
    private var scope: NativePartyCommerceScope { NativePartyCommerceScope(sessionStore) }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text("Personal door pass").font(.title.bold())
                NativePartyLineup(partyID: partyID)
                if !scope.signedIn { Text("Sign in to retrieve your pass.") }
                else if loadedScope == scope, let admission {
                    Text(admission.statusLabel).font(.headline)
                    if admission.confirmed, scenePhase == .active, let deadline = qrExpiresAt, deadline > Date(), let qr {
                        Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                            .frame(maxWidth: 280).padding(20).background(Color.white)
                            .accessibilityLabel("Your personal admission QR. Show this to the host at the door.")
                        Text("For your admission only. Keep this pass private. Table purchases and claims are listed separately in My parties.").font(.subheadline)
                    }
                    if admission.confirmed { NativeAppleWalletControl(partyID: partyID) }
                } else if message.isEmpty { ProgressView("Verifying your pass…") }
                if !message.isEmpty { Text(message) }
                if loadedScope == scope, scope.signedIn, ledgerReady {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Purchases & sessions").font(.title2.bold())
                        if let purchasePage {
                            ForEach(purchasePage.purchases ?? []) { purchase in
                                Text("\(purchase.session?.name ?? purchase.ticketTierName ?? "Purchase"): \(purchase.statusLabel)")
                            }
                            if purchasePage.purchases?.isEmpty == true { Text("No purchases on this page.") }
                        } else { Text("Purchase status could not be retrieved.") }
                        if let claimPage {
                            ForEach(claimPage.claims ?? []) { claim in
                                Text("\(claim.session.name): \(claim.statusLabel)")
                            }
                        } else { Text("Session claims could not be retrieved.") }
                        Text("Session claims do not grant admission. Open records below for dates, bottle terms and more pages.").font(.footnote)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                NavigationLink("View this party’s purchase & session status") {
                    NativePartyWalletView(partyID: partyID)
                }.frame(minHeight: 44)
                Button("Refresh personal pass") { revision = UUID() }.frame(minHeight: 44)
            }.padding(24)
        }
        .navigationTitle("Your pass").navigationBarTitleDisplayMode(.inline)
        .task(id: NativePartyCommerceLoadKey(scope: scope, revision: revision, partyID: partyID)) { await load() }
        .onChange(of: scenePhase) { phase in
            clearQR(); admission = nil; generation.invalidate()
            if phase == .active { revision = UUID() }
        }
        .onDisappear { clearQR(); admission = nil; purchasePage = nil; claimPage = nil; loadedScope = nil; generation.invalidate() }
        .privacySensitive()
    }
    private func clearQR() {
        expiryTask?.cancel(); expiryTask = nil; qr = nil; qrExpiresAt = nil
    }
    @MainActor private func load() async {
        generation.invalidate()
        let request = generation.id, captured = scope
        clearQR(); admission = nil; message = ""; loadedScope = captured
        purchasePage = nil; claimPage = nil; ledgerReady = false
        guard captured.signedIn else { return }
        let api = NativePartyCommerceAPI(client: captured.client)
        // Ledger remains useful after a share link expires, even when a guest
        // never earned admission. Do not let resolve failure hide their money.
        async let purchases = try? api.mine("purchases", partyID: partyID)
        async let claims = try? api.mine("claims", partyID: partyID)
        async let resolved = try? api.admission(partyID)
        let (purchasesValue, claimsValue, stateValue) = await (purchases, claims, resolved)
        guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
        purchasePage = purchasesValue; claimPage = claimsValue; ledgerReady = true
        if let userID = captured.userID {
            NativePartyCommerceRetries().reconcile(userID: userID, purchases: purchasesValue?.purchases ?? [])
        }
        guard let state = stateValue else { message = "Admission could not be verified. Your purchase records are separate."; return }
        admission = state
        guard state.confirmed else { return }
        do {
            let credential = try await api.credential(partyID)
            guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(credential.value.utf8)
            filter.correctionLevel = "M"
            guard let output = filter.outputImage,
                  let image = CIContext().createCGImage(output.transformed(by: CGAffineTransform(scaleX: 8, y: 8)), from: output.extent.applying(CGAffineTransform(scaleX: 8, y: 8))) else { throw BytspotAPIClient.APIError.invalidResponse }
            guard credential.isValid(), scenePhase == .active else { return }
            let deadline = credential.expiresAt
            qrExpiresAt = deadline
            qr = UIImage(cgImage: image)
            // Capture only the deadline, never the credential or image. The
            // relative sleep is capped too, so clock rollback cannot extend TTL.
            let delay = min(deadline.timeIntervalSinceNow, NativePartyCommerceCredential.maximumDisplayLifetime)
            expiryTask = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000)) }
                catch { return }
                guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
                qr = nil; qrExpiresAt = nil
                message = "Your personal QR has expired. Refresh your pass before showing it at the door."
            }
        } catch {
            guard !Task.isCancelled, generation.accepts(request, captured: captured, current: scope) else { return }
            clearQR(); message = "Your personal pass could not be verified. Try again before showing a QR at the door."
        }
    }
}

// MARK: - Host payouts

/// A host's payout account, as Stripe last reported it to the API.
struct NativeHostPayoutStatus: Decodable, Equatable {
    enum State: String, Decodable { case none, pending, active, restricted }
    let status: State
    let last4: String?
    let detail: String?
    /// False while Bytspot is not sending party payouts yet.
    let payoutsLive: Bool
}

/// Where one party's ticket money is for its host. Amounts are the host's
/// own share only, never money owed to a business that sold a table.
struct NativePartyPayoutStatus: Codable, Equatable {
    enum State: String, Codable { case setup, coming, held, sent }
    let state: State
    let amountCents: Int
    let currency: String
    let dueAt: String?
    let sentAt: String?

    /// One line, and never a promise the server did not make.
    static func line(_ status: NativePartyPayoutStatus, now: Date = Date()) -> String {
        let money = NativePartyCommerceFormat.money(status.amountCents, currency: status.currency)
        switch status.state {
        case .setup:
            return "Stripe setup needed before \(money) can be sent."
        case .coming:
            guard let due = ISO8601DateFormatter.partyControlDate(from: status.dueAt ?? "") else {
                return "\(money) is coming to you after your party ends."
            }
            let when = due.formatted(date: .abbreviated, time: .omitted)
            return due > now ? "\(money) is coming to you on \(when)." : "\(money) is coming to you. It is due now."
        case .held:
            return status.amountCents > 0
                ? "\(money) is on hold while a refund or dispute is reviewed."
                : "A payout is on hold while a refund or dispute is reviewed."
        case .sent:
            guard status.amountCents > 0 else { return "No ticket money is owed for this party." }
            guard let sent = ISO8601DateFormatter.partyControlDate(from: status.sentAt ?? "") else {
                return "\(money) was sent to your Stripe account."
            }
            return "\(money) was sent to your Stripe account on \(sent.formatted(date: .abbreviated, time: .omitted))."
        }
    }
}

struct NativeTicketFeeQuote: Decodable, Equatable {
    let feePercent: Double
    let hostSharePercent: Double
    let payoutsEnabled: Bool
    let payoutDelayHours: Int
}

private struct NativeHostPayoutLink: Decodable { let url: String }

enum NativeHostPayoutsContract {
    static let statusRoute = "/trpc/payouts.host.status"
    static let onboardingLinkRoute = "/trpc/payouts.host.onboardingLink"
    static let dashboardLinkRoute = "/trpc/payouts.host.dashboardLink"
    static let feeQuoteRoute = "/trpc/events.control.ticketFeeQuote"
    /// The API's publish refusal, matched exactly so only this error offers setup.
    static let setupRequiredMessage = "Set up payouts before publishing a party with paid tickets. Free parties do not need payouts."

    /// Only Stripe's own pages are opened.
    static func stripeURL(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), host == "stripe.com" || host.hasSuffix(".stripe.com") else { return nil }
        return url
    }

    static func needsSetup(_ error: Error) -> Bool {
        guard case let BytspotAPIClient.APIError.server(status, body) = error else { return false }
        guard status == 412 || body.contains("\"code\":\"PRECONDITION_FAILED\"") else { return false }
        return NativeAuthDataAPI.serverMessage(in: body) == setupRequiredMessage
    }

    static func percentLabel(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        return "\(formatter.string(from: NSNumber(value: value)) ?? String(value))%"
    }

    static func feeLine(_ quote: NativeTicketFeeQuote) -> String {
        "You keep \(percentLabel(quote.hostSharePercent)) of each ticket. Bytspot keeps \(percentLabel(quote.feePercent))."
    }

    static func delayLine(_ quote: NativeTicketFeeQuote) -> String {
        "Your share is sent \(quote.payoutDelayHours) hours after your party ends."
    }

    static func headline(_ status: NativeHostPayoutStatus) -> (title: String, body: String) {
        switch status.status {
        case .none:
            return ("Get paid for ticket sales", "Parties with paid tickets need a payout account. Setup takes a few minutes on Stripe.")
        case .pending:
            return ("Stripe is checking your details", status.detail ?? "Finish setup on Stripe if anything is still missing.")
        case .restricted:
            return ("Stripe needs more information", status.detail ?? "Payouts are paused until you update your details on Stripe.")
        case .active:
            return ("Payouts are on", status.last4.map { "Paid to the account ending in \($0)." } ?? "Your payout account is ready.")
        }
    }

    static func actionTitle(_ state: NativeHostPayoutStatus.State) -> String {
        switch state {
        case .none: return "Set up payouts"
        case .pending: return "Continue setup"
        case .restricted: return "Update details"
        case .active: return "Change bank account"
        }
    }
}

struct NativeHostPayoutsAPI {
    let client: BytspotAPIClient

    func status() async throws -> NativeHostPayoutStatus {
        try await client.trpcDecode(NativeHostPayoutStatus.self, path: NativeHostPayoutsContract.statusRoute)
    }

    func feeQuote() async throws -> NativeTicketFeeQuote {
        try await client.trpcDecode(NativeTicketFeeQuote.self, path: NativeHostPayoutsContract.feeQuoteRoute)
    }

    /// Stripe's onboarding while setup is unfinished; its dashboard once active.
    func stripeLink(for state: NativeHostPayoutStatus.State) async throws -> URL {
        let route = state == .active ? NativeHostPayoutsContract.dashboardLinkRoute : NativeHostPayoutsContract.onboardingLinkRoute
        let link = try await client.trpcDecode(NativeHostPayoutLink.self, path: route, method: "POST", input: [:])
        guard let url = NativeHostPayoutsContract.stripeURL(link.url) else { throw BytspotAPIClient.APIError.invalidResponse }
        return url
    }
}

/// Where a host sets up and checks payouts. Every form is Stripe's: this only
/// opens it and reads back what Stripe decided, again whenever the app returns.
struct NativeHostPayoutsPanel: View {
    @EnvironmentObject private var sessionStore: BytspotSessionStore
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var status: NativeHostPayoutStatus?
    @State private var quote: NativeTicketFeeQuote?
    @State private var loading = false
    @State private var opening = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !sessionStore.canAttachBearerToken {
                note("Sign in to set up payouts for paid party tickets.")
            } else if let status {
                content(status)
            } else if loading {
                ProgressView().tint(NativeTheme.cyan).frame(maxWidth: .infinity, minHeight: 48)
            }
            if !message.isEmpty {
                Text(message).font(.system(size: 12.5, weight: .bold)).foregroundColor(NativeTheme.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("native-host-payouts-message")
            }
        }
        .task(id: sessionStore.token ?? "") { await load() }
        .onChange(of: scenePhase) { phase in if phase == .active { Task { await load() } } }
        .accessibilityIdentifier("native-host-payouts")
    }

    private func content(_ status: NativeHostPayoutStatus) -> some View {
        let headline = NativeHostPayoutsContract.headline(status)
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(headline.title).font(.system(size: 17, weight: .black)).foregroundColor(NativeTheme.textPrimary)
                    .accessibilityIdentifier("native-host-payouts-title")
                note(headline.body)
            }
            if let quote {
                VStack(alignment: .leading, spacing: 4) {
                    note(NativeHostPayoutsContract.feeLine(quote))
                    note(NativeHostPayoutsContract.delayLine(quote))
                }
            }
            if !status.payoutsLive {
                note("Bytspot hasn't started sending party payouts yet. Set up now so you're ready when it does.")
            }
            Button { Task { await openStripe(status.status) } } label: {
                ZStack {
                    Text(NativeHostPayoutsContract.actionTitle(status.status)).opacity(opening ? 0 : 1)
                    if opening { ProgressView().tint(.black) }
                }
                .font(.system(size: 15, weight: .black)).foregroundColor(.black)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(NativeTheme.cyan)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(opening)
            .accessibilityIdentifier("native-host-payouts-action")
            note("You enter your bank or Cash App details on Stripe. Bytspot never sees them.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var api: NativeHostPayoutsAPI? {
        guard sessionStore.canAttachBearerToken, let token = sessionStore.token else { return nil }
        return NativeHostPayoutsAPI(client: BytspotAPIClient(tokenProvider: { token }))
    }

    @MainActor private func load() async {
        guard let api, !loading else { return }
        loading = true
        defer { loading = false }
        async let quoteResult = try? api.feeQuote()
        do {
            status = try await api.status()
            message = ""
        } catch {
            if status == nil { message = "Payout details didn't load. Try again in a moment." }
        }
        if let loaded = await quoteResult { quote = loaded }
    }

    @MainActor private func openStripe(_ state: NativeHostPayoutStatus.State) async {
        guard let api, !opening else { return }
        opening = true
        defer { opening = false }
        do {
            openURL(try await api.stripeLink(for: state))
            message = ""
        } catch {
            message = "Stripe couldn't be opened. Try again in a moment."
        }
    }
}

/// The payouts panel on its own, for flows outside Profile.
struct NativeHostPayoutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Get paid").font(.title2.weight(.bold)).foregroundColor(NativeTheme.textPrimary).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 24, weight: .bold)).foregroundColor(NativeTheme.textSecondary)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("native-host-payouts-close")
                }
                NativeHostPayoutsPanel()
            }
            .padding(20)
        }
        .background(NativeDeepSpaceGround())
    }
}
