import Foundation
import SwiftUI

enum NativeContextualDestination: Identifiable, Equatable {
    case profile
    case accessWallet
    case party(NativePartyPassRoute)
    case plan(planId: String, token: String?)
    case patch(BytspotPatchRoute)
    case booking(status: String, url: URL, ride: NativeMobilityRideRecord? = nil)
    case legal(title: String, url: URL)
    case sale(saleID: String)
    case vendorPatch(code: String)
    case venue(slug: String)
    case promo(id: String)

    var id: String {
        switch self {
        case .profile: return "profile"
        case .accessWallet: return "access-wallet"
        case .party(let route): return "party-\(route.partyID)"
        case .plan(let planId, _): return "plan-\(planId)"
        case .patch(let route): return "patch-\(route.patchId)"
        case .booking(let status, let url, let ride): return "booking-\(status)-\(ride?.id ?? url.absoluteString)"
        case .legal(let title, let url): return "legal-\(title)-\(url.absoluteString)"
        case .sale(let saleID): return "sale-\(saleID)"
        case .vendorPatch(let code): return "vendor-patch-\(code)"
        case .venue(let slug): return "venue-\(slug)"
        case .promo(let promoID): return "promo-\(promoID)"
        }
    }

    var title: String {
        switch self {
        case .profile: return "Profile"
        case .accessWallet: return "Access Wallet"
        case .party: return "Party Pass"
        case .plan: return "Plan"
        case .patch(let route): return NativeBandTapScreen(route: route).title
        case .booking(let status, _, _): return status == "success" ? "Booking Confirmed" : "Booking Update"
        case .legal(let title, _): return title
        case .sale: return "Private Sale"
        case .vendorPatch: return NativeVendorPatchRoute.title
        case .venue: return "Spot"
        case .promo: return "Tonight"
        }
    }

    var subtitle: String {
        switch self {
        case .profile: return "Account, payments, preferences, and saved access."
        case .accessWallet: return "Tickets, reservations, patch access, and App Clip handoffs live here."
        case .party: return "Secure Party Pass continuation"
        case .plan: return "Join this plan and say if you’re in."
        case .patch(let route): return NativeBandTapScreen(route: route).subtitle
        case .booking(let status, _, _): return status == "success" ? "Your booking flow returned successfully." : "Review or retry this booking."
        case .legal(_, let url): return url.absoluteString
        case .sale: return "Ask the seller for the meet point."
        case .vendorPatch: return NativeVendorPatchRoute.subtitle
        case .venue: return "A place that fits a saved vibe."
        case .promo: return "What's on at this place."
        }
    }

    var fallbackRoute: BytspotHybridRoute {
        switch self {
        case .profile: return .profile
        case .accessWallet, .party, .patch, .booking: return .access
        case .plan, .legal, .sale, .promo: return .home
        case .vendorPatch, .venue: return .discover
        }
    }

    var eyebrow: String {
        switch self {
        case .profile: return "ACCOUNT"
        case .accessWallet: return "WALLET"
        case .party: return "PARTY PASS"
        case .plan: return "PLAN"
        case .patch: return NativeBandTapScreen.eyebrow
        case .booking(let status, _, _): return status == "success" ? "CONFIRMED" : "BOOKING"
        case .legal: return "LEGAL"
        case .sale: return "PRIVATE SALE"
        case .vendorPatch: return NativeVendorPatchRoute.eyebrow
        case .venue: return "DISCOVER"
        case .promo: return "TONIGHT"
        }
    }
}

/// What a tapped band, card or tag shows. Built only from the tapped link, so
/// no venue, price, hold or checkout. A tap at a stay opens `NativeTagWelcome`.
struct NativeBandTapScreen: Equatable {
    static let eyebrow = "BYTSPOT BAND"
    static let bodyText = "This band is checked at the door. Show it to staff when you arrive."
    static let businessNote = "For businesses: secure this band"
    static let secureActionTitle = "Secure this band"
    static let accessActionTitle = "Open My Access"
    /// `NativeVendorSignInStore` keeps the business session in memory only, so
    /// a signed-out business can't be told apart from a guest after relaunch.
    static let vendorSessionPersists = false

    let serial: String
    let tier: BytspotTier?

    init(route: BytspotPatchRoute) {
        serial = Self.serial(from: route.patchId)
        tier = BytspotTier.detectIfCoded(url: route.url, patchId: route.patchId)
    }

    var title: String { "Bytspot band \(serial)" }

    var tierLine: String? { tier.map { "\($0.displayName) tier" } }

    var subtitle: String { tierLine ?? Self.bodyText }

    static func showsSecureAction(vendorSignedIn: Bool, vendorSessionPersists: Bool = NativeBandTapScreen.vendorSessionPersists) -> Bool {
        vendorSignedIn || !vendorSessionPersists
    }

    static func showsBusinessNote(vendorSignedIn: Bool, vendorSessionPersists: Bool = NativeBandTapScreen.vendorSessionPersists) -> Bool {
        showsSecureAction(vendorSignedIn: vendorSignedIn, vendorSessionPersists: vendorSessionPersists) && !vendorSignedIn
    }

    /// Drops a trailing `-B` / `-P` / `-G` tier suffix: `BYT424-0017-B` → `BYT424-0017`.
    static func serial(from patchId: String) -> String {
        let trimmed = patchId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let dash = trimmed.lastIndex(of: "-"), dash != trimmed.startIndex else { return trimmed }
        let suffix = trimmed[trimmed.index(after: dash)...].uppercased()
        guard ["B", "P", "G"].contains(suffix) else { return trimmed }
        return String(trimmed[..<dash])
    }
}

/// Canonical native Party Pass URL. The App accepts only Bytspot's custom
/// scheme or production universal-link host; legacy `/group` is never a Party.
struct NativePartyPassRoute: Equatable {
    let partyID: String
    /// Set by the App Clip when it hands the guest to the installed app.
    private(set) var isHandoff = false
    /// Only ever present when the Clip already held a public, routable point.
    private(set) var latitude: Double?
    private(set) var longitude: Double?
    private(set) var intent: String?
    /// Set on the link Stripe Checkout returns to.
    private(set) var checkoutOutcome: NativePartyCheckoutOutcome?

    /// A handoff coordinate is worth centring the map on only when it is a real,
    /// in-range point. Anything else routes to the Party Pass without a camera move.
    var handoffCoordinate: NativeLocationCoordinate? {
        guard isHandoff, let latitude, let longitude,
              latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude),
              !(latitude == 0 && longitude == 0) else { return nil }
        // `isFallback: true` on purpose. This is a venue point the Clip carried
        // over, not a device fix, so it must never become check-in evidence that
        // the member is standing here. NativeVenueDetailContract.checkinInput
        // drops fallback coordinates, which keeps that guarantee automatic.
        return NativeLocationCoordinate(latitude: latitude, longitude: longitude, isFallback: true)
    }
    let url: URL
    /// `arrival` rides on the 30-minute party reminder push.
    static let intents = ["save_to_wallet", "arrival"]

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let scheme = url.scheme?.lowercased()
        let isCustomScheme = scheme == "bytspot"
        let host = components.host?.lowercased() ?? ""
        let isUniversalLink = scheme == "https" && host == "bytspot.app"
        // A default App Clip link opens the full app whenever it is installed,
        // so the app has to read the same `partyId` the Clip reads. Without
        // this the party is dropped and the invocation falls to the patch route.
        let isDefaultAppClipLink = scheme == "https" && (host == "appclip.apple.com" || host.hasSuffix(".appclip.apple.com"))
        guard isCustomScheme || isUniversalLink || isDefaultAppClipLink else { return nil }

        let queryPartyID = (components.queryItems ?? []).lazy.compactMap { item -> String? in
            guard ["partyid", "party"].contains(item.name.lowercased()),
                  let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return value
        }.first

        let pathComponents: [Substring]
        if isCustomScheme, let host = components.host, !host.isEmpty {
            pathComponents = ([Substring(host)] + components.path.split(separator: "/"))
        } else {
            pathComponents = components.path.split(separator: "/")
        }
        // A malformed explicit Party path must not fall back to a query ID.
        if pathComponents.first?.lowercased() == "party", pathComponents.count != 2 { return nil }
        let pathPartyID: String? = (pathComponents.count == 2 && pathComponents[0].lowercased() == "party")
            ? String(pathComponents[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        guard let partyID = pathPartyID ?? (isDefaultAppClipLink ? queryPartyID : nil) else { return nil }
        guard !partyID.isEmpty, partyID.count <= 200, !partyID.contains("/") else { return nil }
        self.partyID = partyID
        self.url = url
        let queryItems = components.queryItems ?? []
        func value(_ name: String) -> String? {
            queryItems.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        self.isHandoff = value("handoff") == "1"
        self.intent = Self.intents.first { $0 == value("intent") }
        self.latitude = value("lat").flatMap(Double.init)
        self.longitude = value("lng").flatMap(Double.init)
        self.checkoutOutcome = value("checkout").flatMap(NativePartyCheckoutOutcome.init(queryValue:))
    }
}

enum NativePartyCheckoutOutcome: Equatable {
    case paid, cancelled

    init?(queryValue: String) {
        switch queryValue.lowercased() {
        case "success": self = .paid
        case "cancelled": self = .cancelled
        default: return nil
        }
    }
}

/// Stripe Checkout returns that the Party's admission controls have not shown yet.
@MainActor
final class NativePartyCheckoutReturns: ObservableObject {
    static let shared = NativePartyCheckoutReturns()
    @Published private(set) var outcomes: [String: NativePartyCheckoutOutcome] = [:]
    /// What the guest was last told about that return, shared by every copy of the controls.
    @Published private(set) var notices: [String: String] = [:]

    func record(_ outcome: NativePartyCheckoutOutcome, partyID: String) { outcomes[partyID] = outcome }
    func outcome(for partyID: String) -> NativePartyCheckoutOutcome? { outcomes[partyID] }
    func finish(partyID: String) { outcomes[partyID] = nil }
    func notice(for partyID: String) -> String { notices[partyID] ?? "" }
    func setNotice(_ notice: String?, partyID: String) { notices[partyID] = notice }
}

/// Canonical native Plan invite URL: `/plan/<id>` on the production host or the
/// custom scheme, with the bearer join token carried in `t`. The id previews a
/// Plan; the token is what seats the holder, so it is optional here and only
/// consumed when present — a token-less link still opens the Plan for someone
/// who already has a seat.
struct NativePlanRoute: Equatable {
    let planID: String
    let token: String?
    let url: URL

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let scheme = url.scheme?.lowercased()
        let isCustomScheme = scheme == "bytspot"
        let host = components.host?.lowercased() ?? ""
        let isUniversalLink = scheme == "https" && host == "bytspot.app"
        guard isCustomScheme || isUniversalLink else { return nil }

        let pathComponents: [Substring]
        if isCustomScheme, let host = components.host, !host.isEmpty {
            pathComponents = ([Substring(host)] + components.path.split(separator: "/"))
        } else {
            pathComponents = components.path.split(separator: "/")
        }
        guard pathComponents.count == 2, pathComponents[0].lowercased() == "plan" else { return nil }
        let planID = String(pathComponents[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !planID.isEmpty, planID.count <= 200, !planID.contains("/") else { return nil }
        self.planID = planID
        let rawToken = (components.queryItems ?? []).first {
            $0.name.caseInsensitiveCompare("t") == .orderedSame
        }?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.token = (rawToken?.isEmpty == false && (rawToken?.count ?? 0) <= 200) ? rawToken : nil
        self.url = url
    }
}

/// A Private Sale share link: `/sale/<id>` on the production host or the custom
/// scheme. The id only previews the sale; the meet point needs the seller's approval.
struct NativePrivateSaleRoute: Equatable {
    let saleID: String

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let scheme = url.scheme?.lowercased()
        let isCustomScheme = scheme == "bytspot"
        let isUniversalLink = scheme == "https" && components.host?.lowercased() == "bytspot.app"
        guard isCustomScheme || isUniversalLink else { return nil }

        let pathComponents: [Substring]
        if isCustomScheme, let host = components.host, !host.isEmpty {
            pathComponents = ([Substring(host)] + components.path.split(separator: "/"))
        } else {
            pathComponents = components.path.split(separator: "/")
        }
        guard pathComponents.count == 2, pathComponents[0].lowercased() == "sale" else { return nil }
        let saleID = String(pathComponents[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        // The server accepts ids up to 64 characters.
        guard !saleID.isEmpty, saleID.count <= 64, !saleID.contains("/") else { return nil }
        self.saleID = saleID
    }
}

/// A business's QR code or NFC sticker, `bytspot.app/at/<code>`. The server
/// prints this link for every patch; `inventory.openPatch` says what it opens.
struct NativeVendorPatchRoute: Equatable {
    static let eyebrow = "SCANNED CODE"
    static let title = "Ask this business"
    static let subtitle = "Send a request from the code you scanned."

    let code: String

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let scheme = url.scheme?.lowercased()
        let isCustomScheme = scheme == "bytspot"
        let isUniversalLink = scheme == "https" && components.host?.lowercased() == "bytspot.app"
        guard isCustomScheme || isUniversalLink else { return nil }
        var parts = components.path.split(separator: "/").map(String.init)
        if isCustomScheme, let host = components.host, !host.isEmpty { parts.insert(host, at: 0) }
        guard parts.count == 2, parts[0].lowercased() == "at",
              parts[1].range(of: "^[A-Za-z0-9-]{4,20}$", options: .regularExpression) != nil else { return nil }
        code = parts[1].uppercased()
    }
}

/// `/venue/<slug>` on the production host or the custom scheme. The slug is the
/// id a vibe-match push carries for a place. A missing or blank slug is not a
/// venue link.
struct NativeVenueLinkRoute: Equatable {
    let slug: String

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let scheme = url.scheme?.lowercased()
        let host = components.host?.lowercased() ?? ""
        let isCustomScheme = scheme == "bytspot"
        let isUniversalLink = scheme == "https" && host == "bytspot.app"
        guard isCustomScheme || isUniversalLink else { return nil }
        var parts = components.path.split(separator: "/").map(String.init)
        if isCustomScheme, !host.isEmpty { parts.insert(host, at: 0) }
        guard parts.count == 2, parts[0].lowercased() == "venue" else { return nil }
        let decoded = parts[1].removingPercentEncoding ?? parts[1]
        guard let slug = NativeBestTimeToGo.slug(decoded) else { return nil }
        self.slug = slug
    }

    static func url(slug: String) -> URL? {
        guard let slug = NativeBestTimeToGo.slug(slug),
              let encoded = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://bytspot.app/venue/\(encoded)"),
              NativeVenueLinkRoute(url: url) != nil,
              NativePushURLPolicy.allowedURL(url.absoluteString) != nil else { return nil }
        return url
    }
}

/// Identifies which surface produced a patch URL so the native coordinator can
/// route through one funnel regardless of the entry path. Locked by
/// `NativePatchRouteSelfTests.assertScanSourceContract`.
enum NativePatchScanSource: String, CaseIterable, Equatable {
    case nfc
    case qr
    case virtual
    case universalLink
    case deepLink
}

@MainActor
final class NativeNavigationCoordinator: ObservableObject {
    @Published var requestedTab: BytspotNativeTab?
    @Published var requestedDestination: NativeContextualDestination?
    /// Consumed once by the Map surface to centre its camera after a Clip handoff.
    @Published var requestedMapCenter: NativeLocationCoordinate?
    /// Set by an offer push or a `/requests` link; the shell opens My Requests.
    @Published var requestsRequested = false
    /// Set by a friend push or a `/profile/network` link; the shell opens Network.
    @Published var networkRequested = false
    /// Set by a feedback push or a `/feedback` link; the shell opens the feedback sheet.
    @Published var requestedFeedback: NativeFeedbackTarget?
    /// Set by `bytspot://payouts/host`, where Stripe onboarding sends a host back.
    @Published var requestedProfilePanel: NativeProfilePanel?
    @Published private(set) var lastURL: URL?
    @Published private(set) var lastScanSource: NativePatchScanSource?

    /// Single public entry point for scanner-driven patch ingestion (NFC, QR,
    /// virtual sheet). Parses the URL, tags the source, and routes through the
    /// same `.patch(route)` destination as universal links so the downstream
    /// `NativePatchPairingStore.markPaired(route:)` wiring fires uniformly.
    @discardableResult
    func notifyPatchScanned(url: URL, source: NativePatchScanSource) -> Bool {
        guard BytspotPatchRoute(url: url) != nil else { return false }
        lastScanSource = source
        return handle(url: url)
    }

    @discardableResult
    func handle(url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        lastURL = url
        let path = normalizedPath(url: url, components: components)

        if path.isEmpty || path == "home", BytspotPatchRoute(url: url) == nil, NativePendingInviteCode.capture(from: url) { requestedTab = .home; return true }
        if path == "home" { requestedTab = .home; return true }
        if path == "map" || path.hasPrefix("map/") { requestedTab = .map; return true }
        if let venue = NativeVenueLinkRoute(url: url) {
            requestedTab = .discover
            requestedDestination = .venue(slug: venue.slug)
            return true
        }
        if let promo = NativePromoRoute(url: url) {
            requestedTab = .home
            requestedDestination = .promo(id: promo.promoID)
            return true
        }
        if path == "discover" || path.hasPrefix("venue/") || path.hasPrefix("v/") || path.hasPrefix("discover/") { requestedTab = .discover; return true }
        if path == "concierge" || path.hasPrefix("concierge/") { requestedTab = .concierge; return true }
        if path == "profile/notifications" { requestedTab = .home; requestedProfilePanel = .notifications; return true }
        if path == "profile/network" { networkRequested = true; return true }
        if path == "profile/payment" { requestedTab = .home; requestedProfilePanel = .paymentMethods; return true }
        if path == "profile" || path.hasPrefix("profile/") { requestedTab = .home; requestedDestination = .profile; return true }
        if path == "access" { requestedTab = .home; requestedDestination = .accessWallet; return true }
        if path == "payouts/host" { requestedProfilePanel = .getPaid; return true }
        if path == "payouts/business" { requestedProfilePanel = .business; return true }
        // `plans` is where offer pushes pointed before My Requests existed; it lists the same asks.
        if path == "requests" || path == "plans" { requestedTab = .home; requestsRequested = true; return true }
        if let feedbackRoute = NativeFeedbackRoute(url: url) {
            requestedTab = .home
            requestedFeedback = feedbackRoute.target
            return true
        }
        if let partyRoute = NativePartyPassRoute(url: url) {
            if let outcome = partyRoute.checkoutOutcome {
                NativePartyCheckoutReturns.shared.record(outcome, partyID: partyRoute.partyID)
            }
            // A Clip handoff that carried a public point opens the map on it, so the
            // guest lands on where they are going rather than on a card about it.
            if let coordinate = partyRoute.handoffCoordinate {
                requestedMapCenter = coordinate
                requestedTab = .map
            } else {
                requestedTab = .home
            }
            requestedDestination = .party(partyRoute)
            return true
        }
        if let planRoute = NativePlanRoute(url: url) {
            // The join sheet opens the Plan detail itself once the holder is seated.
            requestedTab = .plan
            requestedDestination = .plan(planId: planRoute.planID, token: planRoute.token)
            return true
        }
        if let saleRoute = NativePrivateSaleRoute(url: url) {
            // No tab change: the sale opens over whatever is showing, including a meet on the Map.
            requestedDestination = .sale(saleID: saleRoute.saleID)
            return true
        }
        if path.hasPrefix("booking/") {
            requestedTab = .home
            let status = path.split(separator: "/").dropFirst().first.map(String.init) ?? "update"
            requestedDestination = .booking(status: status, url: url)
            return true
        }
        if ["privacy", "terms", "disclaimer"].contains(path) {
            requestedTab = .home
            requestedDestination = .legal(title: path.capitalized, url: url)
            return true
        }
        if let vendorPatch = NativeVendorPatchRoute(url: url) {
            requestedTab = .discover
            requestedDestination = .vendorPatch(code: vendorPatch.code)
            return true
        }
        if let patchRoute = BytspotPatchRoute(url: url) {
            requestedTab = .map
            requestedDestination = .patch(patchRoute)
            return true
        }
        if path == "patch" || path == "clip" { requestedTab = .home; requestedDestination = .accessWallet; return true }
        return false
    }

    func drainPendingURLs() {
        for (url, source) in NativeIncomingURLCenter.drain() {
            _ = notifyPatchScanned(url: url, source: source)
            if BytspotPatchRoute(url: url) == nil { _ = handle(url: url) }
        }
    }

    /// Routes a native-created reservation through the same booking destination
    /// used by verified booking links while preserving the decoded ride record.
    func presentBooking(ride: NativeMobilityRideRecord) {
        let rideID = ride.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rideID.isEmpty else { return }
        let status = ride.normalizedStatus
        var components = URLComponents()
        components.scheme = "bytspot"
        components.host = "booking"
        components.path = "/\(status)"
        components.queryItems = [URLQueryItem(name: "rideId", value: rideID)]
        guard let url = components.url else { return }
        requestedTab = .home
        requestedDestination = .booking(status: status, url: url, ride: ride)
    }

    private func normalizedPath(url: URL, components: URLComponents) -> String {
        let rawPath: String
        if url.scheme?.lowercased() == "bytspot", let host = components.host, !host.isEmpty {
            rawPath = "\(host)\(components.path)"
        } else {
            rawPath = components.path
        }
        return rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
    }
}

enum NativeIncomingURLCenter {
    static let notification = Notification.Name("BytspotNativeIncomingURL")
    static let scanSourceUserInfoKey = "scanSource"
    private static var pending: [(URL, NativePatchScanSource)] = []

    static func publish(_ url: URL, scanSource: NativePatchScanSource = .universalLink) {
        pending.append((url, scanSource))
        NotificationCenter.default.post(
            name: notification,
            object: url,
            userInfo: [scanSourceUserInfoKey: scanSource.rawValue]
        )
    }

    static func drain() -> [(URL, NativePatchScanSource)] {
        let buffered = pending
        pending.removeAll()
        return buffered
    }
}
