import CoreLocation
import Foundation
import Combine
import SwiftUI

/// Device-local saved markers, isolated by signed-in account. This is not a
/// cloud-synced favorites promise or a booking/visit confirmation.
enum NativeVenueSavedState {
    static func contains(venueID: String, userID: String?, defaults: UserDefaults = .standard) -> Bool {
        guard let userID, !userID.isEmpty else { return false }
        return (defaults.stringArray(forKey: key(userID)) ?? []).contains(venueID)
    }

    @discardableResult
    static func toggle(venueID: String, userID: String, defaults: UserDefaults = .standard) -> Bool {
        guard !venueID.isEmpty, !userID.isEmpty else { return false }
        var ids = Set(defaults.stringArray(forKey: key(userID)) ?? [])
        if ids.contains(venueID) { ids.remove(venueID) } else { ids.insert(venueID) }
        defaults.set(Array(ids).sorted(), forKey: key(userID))
        return ids.contains(venueID)
    }

    /// Saves or unsaves a place and keeps what Profile needs to list it.
    @discardableResult
    static func toggle(_ venue: NativeVenueSummary, userID: String, defaults: UserDefaults = .standard) -> Bool {
        let saved = toggle(venueID: venue.id, userID: userID, defaults: defaults)
        var places = NativeSavedPlace.all(userID: userID, defaults: defaults).filter { $0.id != venue.id }
        if saved { places.insert(NativeSavedPlace(venue), at: 0) }
        NativeSavedPlace.store(places, userID: userID, defaults: defaults)
        return saved
    }

    static func ids(userID: String, defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: key(userID)) ?? []
    }

    private static func key(_ userID: String) -> String { "bytspot.native.place-saves.\(userID)" }
}

/// A place the member saved, as Profile lists it. Kept on the iPhone per
/// account; a listed Bytspot venue is also saved to the account.
struct NativeSavedPlace: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let address: String
    let category: String
    let latitude: Double
    let longitude: Double
    let savedAt: Date

    init(id: String, name: String, address: String, category: String, latitude: Double, longitude: Double, savedAt: Date = Date()) {
        self.id = id; self.name = name; self.address = address; self.category = category
        self.latitude = latitude; self.longitude = longitude; self.savedAt = savedAt
    }

    init(_ venue: NativeVenueSummary, savedAt: Date = Date()) {
        self.init(id: venue.id, name: venue.name, address: venue.address, category: venue.sourceCategory ?? venue.category,
                  latitude: venue.latitude, longitude: venue.longitude, savedAt: savedAt)
    }

    /// Bytspot venue ids are cuids; Google and Apple places are not, and have no account row to save to.
    var isBytspotVenue: Bool { id.range(of: #"^c[a-z0-9]{20,32}$"#, options: .regularExpression) != nil }

    /// Saved places for this account, newest first. A save made before details were kept is left out until it is saved again.
    static func all(userID: String, defaults: UserDefaults = .standard) -> [NativeSavedPlace] {
        guard !userID.isEmpty, let data = defaults.data(forKey: key(userID)),
              let places = try? JSONDecoder().decode([NativeSavedPlace].self, from: data) else { return [] }
        let saved = Set(NativeVenueSavedState.ids(userID: userID, defaults: defaults))
        return places.filter { saved.contains($0.id) }
    }

    static func store(_ places: [NativeSavedPlace], userID: String, defaults: UserDefaults = .standard) {
        guard !userID.isEmpty, let data = try? JSONEncoder().encode(Array(places.prefix(500))) else { return }
        defaults.set(data, forKey: key(userID))
    }

    /// Adds account saves this iPhone does not know yet (another device, a reinstall) and marks them saved here.
    @discardableResult
    static func merge(_ remote: [NativeSavedPlace], userID: String, defaults: UserDefaults = .standard) -> [NativeSavedPlace] {
        var places = all(userID: userID, defaults: defaults)
        for place in remote where !places.contains(where: { $0.id == place.id }) {
            if !NativeVenueSavedState.contains(venueID: place.id, userID: userID, defaults: defaults) {
                NativeVenueSavedState.toggle(venueID: place.id, userID: userID, defaults: defaults)
            }
            places.append(place)
        }
        places.sort { $0.savedAt > $1.savedAt }
        store(places, userID: userID, defaults: defaults)
        return places
    }

    /// Removes a place from this iPhone's saved list.
    static func remove(id: String, userID: String, defaults: UserDefaults = .standard) {
        if NativeVenueSavedState.contains(venueID: id, userID: userID, defaults: defaults) {
            NativeVenueSavedState.toggle(venueID: id, userID: userID, defaults: defaults)
        }
        store(all(userID: userID, defaults: defaults).filter { $0.id != id }, userID: userID, defaults: defaults)
    }

    private static func key(_ userID: String) -> String { "bytspot.native.place-save-details.\(userID)" }
}

/// The account copy of saved places (user.savedSpots). Only listed Bytspot venues have one.
struct NativeSavedPlacesAPI {
    let client: BytspotAPIClient

    func list() async throws -> [NativeSavedPlace] {
        let payload = try await client.json(path: "/trpc/user.savedSpots.list")
        let rows = BytspotAPIClient.unwrapTRPCData(payload) as? [[String: Any]] ?? []
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return rows.compactMap { row in
            guard let venue = row["venue"] as? [String: Any], let id = venue["id"] as? String, let name = venue["name"] as? String,
                  let lat = venue["lat"] as? Double, let lng = venue["lng"] as? Double else { return nil }
            let savedAt = (row["savedAt"] as? String).flatMap { formatter.date(from: $0) } ?? Date()
            return NativeSavedPlace(id: id, name: name, address: venue["address"] as? String ?? "", category: venue["category"] as? String ?? "",
                                    latitude: lat, longitude: lng, savedAt: savedAt)
        }
    }

    func setSaved(_ saved: Bool, venueID: String) async throws {
        _ = try await client.trpcPayload(path: saved ? "/trpc/user.savedSpots.save" : "/trpc/user.savedSpots.remove",
                                         method: "POST", input: ["venueId": venueID])
    }
}


/// A photograph is an endorsement. Only media Bytspot owns, or media a host
/// uploaded to their own Party, may fill a detail hero; anything borrowed from
/// a listing provider stays routing data and never enters the frame. A
/// provenance that cannot be read is borrowed, so the hero fails closed.
enum NativeVenuePhotoProvenance: String, Equatable {
    case bytspotOwned = "bytspot_owned"
    case partyMedia = "party_media"
    case borrowed

    static func parse(_ value: Any?) -> NativeVenuePhotoProvenance {
        guard let raw = value as? String,
              let parsed = NativeVenuePhotoProvenance(
                rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        else { return .borrowed }
        return parsed
    }

    var earnsHero: Bool { self == .bytspotOwned || self == .partyMedia }
}

/// Every slot on a place detail is permanent. A slot with nothing behind it
/// states what was not supplied instead of disappearing, so supply fills the
/// same element later without the screen changing shape.
enum NativeVenueSlotCopy {
    /// One number for every unsupplied slot, because the slots only read as a
    /// single language if they dim identically.
    ///
    /// Sampled from a render at 3x against the material's real composited
    /// fill rather than a nominal colour: the old 0.45 put an empty label at
    /// 3.74:1, under WCAG AA's 4.5:1, and at this size and weight it cannot
    /// claim the large-text allowance, so opacity is the only lever. AA is
    /// not crossed until about 0.525 — 0.52 still measures 4.44:1 — and the
    /// first round value clearing both this and the tighter utility tile is
    /// 0.53, by hundredths. 0.55 is the smallest value with real margin:
    /// 4.77:1 here and 4.73:1 on utility, against 11.6:1 supplied, so the
    /// secondary tier still reads at a glance. Do not trim it toward the line.
    static let unsuppliedOpacity = 0.55
    static let heroEmptyTitle = "No Bytspot photo yet"
    static let heroEmptyDetail = "Listing photos are shown for browsing only. A photo appears here once this place or a host adds its own."
    static let vibeEmptyTitle = "No vibe recorded"
    static let vibeEmptyDetail = "A recorded walkthrough appears here when this place supplies one."
    static let descriptionEmpty = "No description provided by this place."
    static let priceEmpty = "Pricing not provided"

    static func utilityEmpty(_ title: String) -> String { "\(title) not provided" }
}

/// A Bytspot-controlled venue was approved by the Bytspot team and shows only
/// Bytspot-curated media and details. Anything else is listed. A value that
/// cannot be read is listed, so the Bytspot display fails closed.
enum NativeVenueControl: String, Equatable {
    case bytspot
    case listed

    static func parse(_ value: Any?) -> NativeVenueControl {
        guard let raw = value as? String,
              let parsed = NativeVenueControl(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        else { return .listed }
        return parsed
    }
}

/// Borrowed listing imagery never reaches the hero, so a place that has not
/// supplied media keeps the empty frame until it does.
enum NativeVenueHeroMedia {
    static func heroURLs(venueImage: URL?, provenance: NativeVenuePhotoProvenance,
                         details: NativeVenueRichDetails?) -> [URL] {
        var urls: [URL] = []
        if provenance.earnsHero, let venueImage { urls.append(venueImage) }
        if let details, details.photoProvenance.earnsHero {
            for url in details.photoURLs ?? [] where !urls.contains(url) { urls.append(url) }
        }
        return urls
    }
}

struct NativeVenueDetailAction: Identifiable, Equatable {
    let id: String
    let title: String
    let systemImage: String
    let kind: NativeVenueActionKind
}

enum NativeVenueActionKind: Equatable {
    case device
    case local
    case capability(BytspotTrustCapability)
    case authedWrite(endpoint: String, idempotent: Bool)
    case handoff
}

/// Stable service-intent vocabulary. A category, vendor name, badge, or curated
/// placement never promotes one of these rows into an executable capability.
enum NativeVendorCapabilityIntent: String, CaseIterable, Equatable, Identifiable {
    case booking
    case ordering
    case requesting

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    /// Intent semantics, not permissions: exact supply and the existing action
    /// policy still decide whether anything can execute, independently of pills.
    var requirement: String {
        switch self {
        case .booking: return "Bookable: time and capacity"
        case .ordering: return "Orderable: purchase and fulfillment"
        case .requesting: return "Requestable: provider-mediated request"
        }
    }
}

/// The currently mounted continuation for a capability row. Keeping this apart
/// from intent and transaction state prevents a visual treatment from becoming
/// fulfillment authority.
enum NativeVendorExecutableRoute: Equatable {
    case requestCoffee
    case unavailable
}

struct NativeVendorCapabilityRow: Identifiable, Equatable {
    var id: String { intent.rawValue }
    let intent: NativeVendorCapabilityIntent
    let detail: String
    let route: NativeVendorExecutableRoute

    var isExecutable: Bool { route != .unavailable }
    var availabilityTitle: String { isExecutable ? "Available" : "Not available" }
    var accessibilityTitle: String { "\(intent.title): \(availabilityTitle)" }
    var actionTitle: String? {
        switch route {
        case .requestCoffee: return "Continue to request"
        case .unavailable: return nil
        }
    }
}

enum NativeVendorCapabilityTable {
    static let stableTokens = NativeVendorCapabilityIntent.allCases.map(\.rawValue)
    static let reviewDisclaimer = "Opening this review does not book, order or send a request."

    static func rows(for presentation: NativeDiscoverBookablePresentation) -> [NativeVendorCapabilityRow] {
        NativeVendorCapabilityIntent.allCases.map { intent in
            switch intent {
            case .booking:
                // A generic external link supplies no booking intent or inventory.
                // Keep the named provider handoff in the existing primary action.
                return .init(intent: intent,
                    detail: "Reservations aren't available in Bytspot for this place yet.", route: .unavailable)
            case .ordering:
                return .init(intent: intent,
                    detail: "You can browse a supplied menu, but orders aren't available in Bytspot here yet.", route: .unavailable)
            case .requesting:
                if presentation.capability == .request {
                    return .init(intent: intent,
                        detail: "Choose your Plan, arrival time and party size. Your table request needs the provider's acceptance.",
                        route: .requestCoffee)
                }
                return .init(intent: intent,
                    detail: "Requests aren't available in Bytspot for this place yet.", route: .unavailable)
            }
        }
    }
}

/// Shared material for the four surfaces; solid fallback preserves contrast.
struct NativeVendorSurface: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        Group {
            if reduceTransparency { Color(red: 25.0 / 255, green: 29.0 / 255, blue: 54.0 / 255) }
            else { Rectangle().fill(.ultraThinMaterial) }
        }
    }
}

enum NativeVenueDetailContract {
    static let surfaceCapability: BytspotTrustCapability = .viewVenue
    static let checkinEndpoint = "venues.checkin"
    static let checkinIdempotent = true

    /// The coordinate is what turns a tap into evidence: the server fences it
    /// against the venue and pays points only inside. A fallback coordinate is
    /// never passed here — it would claim a member is somewhere they are not.
    static func checkinInput(venueID: String, idempotencyKey: String, coordinate: NativeLocationCoordinate?) -> [String: Any] {
        var input: [String: Any] = ["venueId": venueID, "idempotencyKey": idempotencyKey]
        if let coordinate, !coordinate.isFallback {
            input["lat"] = coordinate.latitude
            input["lng"] = coordinate.longitude
        }
        return input
    }
    static let actions: [NativeVenueDetailAction] = [
        NativeVenueDetailAction(id: "navigate", title: "Navigate", systemImage: "arrow.triangle.turn.up.right.circle.fill", kind: .device),
        NativeVenueDetailAction(id: "call", title: "Call", systemImage: "phone.fill", kind: .device),
        NativeVenueDetailAction(id: "share", title: "Share", systemImage: "square.and.arrow.up.fill", kind: .device),
        NativeVenueDetailAction(id: "save", title: "Save", systemImage: "heart.fill", kind: .local),
        NativeVenueDetailAction(id: "getTickets", title: "Get Tickets", systemImage: "ticket.fill", kind: .capability(.saveToWallet)),
        NativeVenueDetailAction(id: "checkIn", title: "Check In", systemImage: "checkmark.seal.fill", kind: .authedWrite(endpoint: checkinEndpoint, idempotent: checkinIdempotent)),
        NativeVenueDetailAction(id: "concierge", title: "Concierge", systemImage: "sparkles", kind: .handoff),
        NativeVenueDetailAction(id: "bookRide", title: "Plan Arrival", systemImage: "car.fill", kind: .device)
    ]
    static var actionIDs: [String] { actions.map(\.id) }
}

enum NativeVendorExperience {
    /// IDs minted by category filler are presentation clones, not offerings.
    /// This filter never grants identity or fulfillment to surviving references.
    ///
    /// `party-` rows must never become listed places. Authoritative nearby
    /// invitations use their own identity and invitation-detail path, whether
    /// or not plans.bookables returned the same party. Keep this routing guard;
    /// a prefix alone is neither invitation provenance nor bookable authority.
    static func isDiscoveryReference(id: String) -> Bool {
        !["coverage-", "starter-", "companion-", "party-"].contains { id.hasPrefix($0) }
    }

    /// Mirrors the server fence so the copy can be honest before the round
    /// trip. The server decides — this only governs what we promise.
    static let fenceMetres: Double = 250

    static func isAtVenue(_ coordinate: NativeLocationCoordinate?, venue: NativeVenueSummary) -> Bool {
        guard let coordinate, !coordinate.isFallback else { return false }
        let device = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return device.distance(from: CLLocation(latitude: venue.latitude, longitude: venue.longitude)) <= fenceMetres
    }

    static func supportsManualCheckIn(_ venue: NativeVenueSummary) -> Bool {
        if venue.id.hasPrefix("suggestion-") { return false }
        if isBoutiqueApartmentVenue(venue) || isMobilityVenue(venue) || isServiceVenue(venue) { return false }
        if isEventOrPassVenue(venue) || venue.discoverType == "parking" { return false }
        return true
    }

    static func actionTitle(for action: NativeVenueDetailAction, venue: NativeVenueSummary) -> String {
        // Place metadata never grants fulfillment, even for a legacy controlled badge.
        switch action.id {
        case "getTickets": return "Details"
        case "navigate", "bookRide": return "Route"
        case "call": return "Contact"
        default: return action.title
        }
    }

    static func actionSystemImage(for action: NativeVenueDetailAction, venue: NativeVenueSummary) -> String {
        guard action.id == "getTickets" else { return action.systemImage }
        if isCoffeeVenue(venue) { return "figure.walk.circle.fill" }
        if isBoutiqueApartmentVenue(venue) { return "house.fill" }
        if isDiningVenue(venue) { return NativeDiscoverCardControl.isControlled(venue: venue) ? "menucard.fill" : "fork.knife" }
        if isServiceVenue(venue) { return "checkmark.seal.fill" }
        if venue.discoverType == "parking" { return "parkingsign.circle.fill" }
        return action.systemImage
    }

    static func headerBadgeTitle(for venue: NativeVenueSummary) -> String? {
        guard let patchId = venue.verifiedPatchId?.trimmingCharacters(in: .whitespacesAndNewlines), !patchId.isEmpty else { return nil }
        if patchId == "DISCOVER-VERIFIED" {
            if isEventOrPassVenue(venue) { return "EVENT PASS" }
            if isBoutiqueApartmentVenue(venue) { return "BOUTIQUE STAY" }
            if isCoffeeVenue(venue) { return "COFFEE" }
            if isDiningVenue(venue) { return "DINING" }
            if isMobilityVenue(venue) { return "MOBILITY" }
            if isServiceVenue(venue) { return "SERVICE" }
            return "VERIFIED"
        }
        return "VERIFIED PATCH"
    }

    static func detailSection(for venue: NativeVenueSummary) -> NativeVenueDetailSection? {
        // An address/category is a discovery reference, not inventory or amenities.
        NativeVenueDetailSection(title: "Place details",
            subtitle: NativeDiscoverBookablePresentation().availabilityLine,
            systemImage: "mappin", highlights: ["Route", "Add to Plan"])
    }

    static func isDiningVenue(_ venue: NativeVenueSummary) -> Bool {
        let text = searchableText(for: venue)
        if text.contains("pass") || text.contains("ticket") || text.contains("event") || text.contains("matchday") || text.contains("fifa") { return false }
        if isCoffeeVenue(venue) { return false }
        return venue.discoverType == "dining" || text.contains("food") || text.contains("dining") || text.contains("cooking") || text.contains("pickup") || text.contains("delivery") || text.contains("taste")
    }

    static func isCoffeeVenue(_ venue: NativeVenueSummary) -> Bool {
        let text = searchableText(for: venue)
        return venue.discoverType == "coffee" || text.contains("coffee") || text.contains("café") || text.contains("cafe") || text.contains("brunch")
    }

    static func isBoutiqueApartmentVenue(_ venue: NativeVenueSummary) -> Bool {
        let text = searchableText(for: venue)
        return venue.discoverType == "boutique_apartment" || text.contains("boutique apartment") || text.contains("short-stay") || text.contains("short stay") || text.contains("furnished stay")
    }

    static func isEventOrPassVenue(_ venue: NativeVenueSummary) -> Bool {
        if isMobilityVenue(venue) { return false }
        let text = searchableText(for: venue)
        return venue.discoverType == "entertainment" || text.contains("pass") || text.contains("ticket") || text.contains("event") || text.contains("matchday") || text.contains("fifa")
    }

    static func isMobilityVenue(_ venue: NativeVenueSummary) -> Bool {
        venue.discoverType == "mobility" || searchableText(for: venue).contains("ride") || searchableText(for: venue).contains("shuttle")
    }

    static func isServiceVenue(_ venue: NativeVenueSummary) -> Bool {
        venue.discoverType == "service" && !isDiningVenue(venue) && !isEventOrPassVenue(venue)
    }

    private static func searchableText(for venue: NativeVenueSummary) -> String {
        "\(venue.name) \(venue.category) \(venue.address) \(venue.crowd?.label ?? "")".lowercased()
    }
}

// Source compatibility for callers outside the native shell while the renamed
// file/type rolls out. New code should use NativeVendorExperience.
@available(*, deprecated, renamed: "NativeVendorExperience")
typealias NativeVenueDetailPresentation = NativeVendorExperience

struct NativeVenueDetailSection: Equatable {
    let title: String
    let subtitle: String
    let systemImage: String
    let highlights: [String]
}

/// Shared card/detail routing contract. There is deliberately no checkout route:
/// no controlled-inventory booking backend is registered. Do not substitute payments.
/// Which unmounted path a card named, so the refusal says the right word.
enum NativeM5UnavailableIntent: String, Equatable {
    case book, order

    var unavailableTitle: String {
        switch self {
        case .book: return "Booking unavailable"
        case .order: return "Ordering unavailable"
        }
    }
}

enum NativeM5PrimaryAction: Equatable {
    case route
    case requestCoffee
    case external(URL)
    case unavailable(NativeM5UnavailableIntent)

    var isUnavailable: Bool {
        if case .unavailable = self { return true }
        return false
    }
}

/// Takeout is a handoff: the guest orders and pays with the restaurant, and
/// Bytspot never learns whether an order was placed.
enum NativeTakeoutPolicy {
    static let note = "You order and pay with the restaurant, not Bytspot."

    /// An admin-checked ordering page is enough anywhere. A phone number alone
    /// means takeout only at a place that serves food or coffee.
    static func isOffered(discoverType: String, hasOrderingPage: Bool, hasPhone: Bool) -> Bool {
        hasOrderingPage || (hasPhone && ["dining", "coffee"].contains(discoverType))
    }

    static func orderTitle(provider: String?) -> String {
        provider.map { "Order on \($0) ↗" } ?? "Order online ↗"
    }

    /// What the restaurant asks on the phone. Nothing without a known drive time.
    static func awayLine(driveMinutes: Int?, canCall: Bool) -> String? {
        guard let driveMinutes, driveMinutes > 0 else { return nil }
        let hours = driveMinutes / 60, minutes = driveMinutes % 60
        let parts = [hours > 0 ? "\(hours) hour\(hours == 1 ? "" : "s")" : nil,
                     minutes > 0 ? "\(minutes) minute\(minutes == 1 ? "" : "s")" : nil].compactMap { $0 }
        return "You're about \(parts.joined(separator: " ")) away by car." + (canCall ? " Tell them when they ask." : "")
    }
}

enum NativeM5DetailPolicy {
    static let hoursUnknown = "Hours unknown · not provided by this place"
    static let activityUnknown = "Activity unknown · no live update provided"
    static let addToPlanTitle = "Add to Plan"
    static let planDisclaimer = "Adding to a Plan does not book or request anything."
    static let googleSourceNote = "Place details and photos from Google. Contact the place to confirm details."

    /// Only a venue the Bytspot team approved, or Bytspot's own catalog supply,
    /// gets the Bytspot display. Every other place is listed.
    static func usesBytspotDisplay(_ venue: NativeVenueSummary, isCatalogSource: Bool) -> Bool {
        isCatalogSource || venue.control == .bytspot
    }

    static func googlePhotoCredit(_ photo: NativeGooglePhoto) -> String {
        photo.attribution.map { "Photo: \($0) · Google" } ?? "Photo from Google"
    }

    static func canValidateVisit(_ venue: NativeVenueSummary) -> Bool {
        guard let id = venue.checkInVenueID, !id.isEmpty,
              id == venue.id else { return false }
        return NativeVendorExperience.supportsManualCheckIn(venue)
    }

    static func distance(to venue: NativeVenueSummary, location: CLLocation?, authorized: Bool, now: Date = Date()) -> String? {
        guard venue.hasKnownCoordinates,
              let origin = NativeVenueVisitLocation.freshCoordinate(location: location, authorized: authorized, now: now),
              let value = origin.distanceLabel(toLatitude: venue.latitude, longitude: venue.longitude) else { return nil }
        return "\(value) · straight-line distance"
    }

    static func distance(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value == "Here" { return value }
        guard value.range(of: #"^\d+(\.\d+)?\s?(mi|km|m)$"#, options: .regularExpression) != nil else { return nil }
        return value
    }

    static func primaryAction(for presentation: NativeDiscoverBookablePresentation) -> NativeM5PrimaryAction {
        switch presentation.capability {
        case .details: return .route
        case .request: return .requestCoffee
        case .redirect: return presentation.externalURL.map(NativeM5PrimaryAction.external) ?? .route
        // Neither generic booking nor ordering is mounted. The card still
        // states which one it would be, and the detail refuses to run it.
        case .book: return .unavailable(.book)
        case .order: return .unavailable(.order)
        }
    }

    static func primaryTitle(for presentation: NativeDiscoverBookablePresentation) -> String {
        switch primaryAction(for: presentation) {
        case .route: return "Route"
        case .requestCoffee: return "Request"
        case .external: return presentation.primaryActionTitle ?? "Route"
        case .unavailable(let intent): return intent.unavailableTitle
        }
    }

    static func compactActions(for venue: NativeVenueSummary, offering: NativePlanBookableOffering? = nil,
                               isCatalogSource: Bool = false) -> [NativeVenueDetailAction] {
        // A catalog source key is not a venues.checkin venue ID, even after
        // an account change invalidates the exact offering's action authority.
        let canCheckIn = !isCatalogSource && offering == nil && NativeVendorExperience.supportsManualCheckIn(venue)
        let ids = canCheckIn ? ["save", "share", "checkIn"] : ["save", "share"]
        return ids.compactMap { id in NativeVenueDetailContract.actions.first { $0.id == id } }
    }

    static func address(for venue: NativeVenueSummary) -> String {
        let value = venue.address.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || value == "—" ? "Address not provided" : value
    }

    static func activity(for venue: NativeVenueSummary) -> String {
        guard let crowd = venue.crowd, crowd.isLiveOccupancy else { return activityUnknown }
        let wait = crowd.waitMins.map { " · \($0)m wait" } ?? ""
        return "\(crowd.label)\(wait)"
    }
}

struct NativeVenueOpenStatus: Equatable {
    let label: String
    let isOpen: Bool
    let detail: String
}

/// The mounted venues.checkin response, not the speculative checkins.create DTO.
struct NativeVenueVisitResponse: Decodable, Equatable {
    enum Proof: String, Decodable {
        case nearby, verified
        case selfReported = "self_reported"
    }

    enum PointsReason: String, Decodable {
        case paid, unproven
        case sameVisit = "same_visit"
        case dailyCeiling = "daily_ceiling"

        var detail: String {
            switch self {
            case .paid: return "Points awarded by the server."
            case .unproven: return "Location did not prove this visit. No points earned."
            case .sameVisit: return "0 points · This visit has already earned points."
            case .dailyCeiling: return "0 points · Daily check-in points limit reached."
            }
        }
    }

    let success: Bool
    let proof: Proof
    let pointsEarned: Int
    let pointsReason: PointsReason

    private enum CodingKeys: String, CodingKey {
        case success, proof, pointsEarned, pointsReason
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        success = try values.decode(Bool.self, forKey: .success)
        proof = try values.decode(Proof.self, forKey: .proof)
        pointsEarned = try values.decode(Int.self, forKey: .pointsEarned)
        pointsReason = try values.decode(PointsReason.self, forKey: .pointsReason)
        guard pointsEarned >= 0,
              (pointsReason == .paid ? pointsEarned > 0 : pointsEarned == 0),
              (proof == .selfReported ? pointsReason == .unproven : pointsReason != .unproven) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Inconsistent venue check-in proof or award."))
        }
    }

    var isConfirmed: Bool { success && (proof == .nearby || proof == .verified) }
}

struct NativeVenueVisitAPI {
    let client: BytspotAPIClient

    func checkIn(input: [String: Any]) async throws -> NativeVenueVisitResponse {
        try await client.trpcDecode(NativeVenueVisitResponse.self,
            path: "/trpc/\(NativeVenueDetailContract.checkinEndpoint)", method: "POST", input: input)
    }
}

enum NativeVenueVisitLocation {
    static let requiredDetail = "Allow location and get a fresh location fix at the venue before checking in."

    /// Call at tap time with the calling view's current CLLocation, never a map
    /// center or discovery fallback. NativeLocationCoordinate alone has no age.
    static func freshCoordinate(location: CLLocation?, authorized: Bool, now: Date = Date()) -> NativeLocationCoordinate? {
        guard authorized, let location,
              (0...60).contains(now.timeIntervalSince(location.timestamp)),
              (0...250).contains(location.horizontalAccuracy),
              NativeVenueSummary.hasValidMapCoordinate(latitude: location.coordinate.latitude,
                                                       longitude: location.coordinate.longitude) else { return nil }
        return NativeLocationCoordinate(latitude: location.coordinate.latitude,
                                        longitude: location.coordinate.longitude, isFallback: false)
    }

    static func isUsable(_ coordinate: NativeLocationCoordinate?) -> Bool {
        guard let coordinate, !coordinate.isFallback else { return false }
        return NativeVenueSummary.hasValidMapCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}

/// Shared by automatic foreground refreshes, not explicit user requests.
struct NativeVenueLocationRefreshSchedule {
    private var lastRequest: Date?

    mutating func shouldRequest(now: Date) -> Bool {
        if let lastRequest, (0..<15).contains(now.timeIntervalSince(lastRequest)) { return false }
        lastRequest = now
        return true
    }
}

/// Navigation is not visit evidence. The button always reads Check In; away from
/// the place it opens the route. Only a fresh, nearby fix submits a check-in, and
/// confirmation and points always come from the existing server response.
enum NativeVenueArrivalAction: Equatable {
    case directions, locate, checkIn, retry, verifying, confirmed, unavailable

    static func resolve(venue: NativeVenueSummary, coordinate: NativeLocationCoordinate?, state: NativeVenueVisitState) -> Self {
        if state.isLoading { return .verifying }
        if state.isConfirmed { return .confirmed }
        guard NativeM5DetailPolicy.canValidateVisit(venue), venue.hasKnownCoordinates else { return .unavailable }
        guard NativeVenueVisitLocation.isUsable(coordinate) else { return .locate }
        // A lost response may already have earned points. Reuse the store's
        // idempotency key to reconcile it, even if the person has since left.
        if state == .failed { return .retry }
        return NativeVendorExperience.isAtVenue(coordinate, venue: venue) ? .checkIn : .directions
    }

    var label: String {
        switch self {
        case .directions: return "Check In"
        case .locate: return "Check In"
        case .checkIn: return "Check In"
        case .retry: return "Retry Check In"
        case .verifying: return "Verifying arrival…"
        case .confirmed: return "Checked In"
        case .unavailable: return "Location unavailable"
        }
    }

    static let notThereYetMessage = "You're not there yet, so here's the route. Tap Check In again when you arrive to earn points."

    var detail: String {
        switch self {
        case .directions: return "Not there yet? Tap Check In for the route, then check in when you arrive to earn points."
        case .locate: return "Tap Check In to find your location. Points need a verified visit."
        case .checkIn: return "You're nearby — check in to verify your visit."
        case .retry: return "Retry to find out whether your last check-in was confirmed."
        case .verifying: return "Verifying your arrival. Points are not confirmed yet."
        case .confirmed: return "Visit confirmed."
        case .unavailable: return "This place does not have a check-in location."
        }
    }
}

enum NativeVenueVisitState: Equatable {
    case idle
    case inProgress
    case confirmed(NativeVenueVisitResponse)
    case rejected(String)
    case failed

    var label: String {
        switch self {
        case .idle: return "Check In"
        case .inProgress: return "Checking In…"
        case .confirmed: return "Checked In"
        case .rejected: return "Check In"
        case .failed: return "Retry Check In"
        }
    }

    var detail: String? {
        switch self {
        case .idle: return nil
        case .inProgress: return "Waiting for server confirmation."
        case .confirmed(let response):
            return response.pointsEarned > 0 ? "+\(response.pointsEarned) points · Visit confirmed by the server." : response.pointsReason.detail
        case .rejected(let reason): return reason
        case .failed: return "Check-in could not be confirmed. No points confirmed. Retry to resolve this attempt."
        }
    }

    var isLoading: Bool { self == .inProgress }
    var isConfirmed: Bool {
        if case .confirmed = self { return true }
        return false
    }
    var canRetry: Bool {
        switch self {
        case .rejected, .failed: return true
        default: return false
        }
    }
    var pointsEarned: Int {
        if case .confirmed(let response) = self { return response.pointsEarned }
        return 0
    }
}

/// In-memory, shared M5/M2 visit state. Does not write local history or balances.
@MainActor
final class NativeVenueVisitStore: ObservableObject {
    static let shared = NativeVenueVisitStore()
    typealias Mutation = @MainActor ([String: Any]) async throws -> NativeVenueVisitResponse

    struct Context: Equatable {
        let userID: String
        fileprivate let generation: UUID
    }

    struct Identity: Hashable {
        let userID: String
        let venueID: String
    }

    @Published private(set) var states: [Identity: NativeVenueVisitState] = [:]
    private var activeContext: Context?
    private var idempotencyKeys: [Identity: String] = [:]

    /// Call synchronously from the auth owner on sign-in/out, not from a view's
    /// cancelled task/defer. A->B->A creates a new generation even for the same ID.
    /// forceReset also invalidates an explicitly replaced session for the same user.
    @discardableResult
    func synchronize(userID: String?, forceReset: Bool = false) -> Context? {
        let userID = userID.flatMap { Self.isExactID($0) ? $0 : nil }
        guard forceReset || activeContext?.userID != userID else { return activeContext }
        activeContext = userID.map { Context(userID: $0, generation: UUID()) }
        idempotencyKeys.removeAll()
        states = [:]
        return activeContext
    }

    func context(for userID: String?) -> Context? {
        guard let userID, activeContext?.userID == userID else { return nil }
        return activeContext
    }

    /// Lookup never changes authentication context or clears another view's work.
    func state(userID: String?, venueID: String?) -> NativeVenueVisitState {
        guard let userID, let venueID, context(for: userID) != nil else { return .idle }
        return states[Identity(userID: userID, venueID: venueID)] ?? .idle
    }

    func submit(context: Context, venueID: String, coordinate: NativeLocationCoordinate?, api: NativeVenueVisitAPI) async {
        await submit(context: context, venueID: venueID, coordinate: coordinate) { input in
            try await api.checkIn(input: input)
        }
        guard activeContext == context, state(userID: context.userID, venueID: venueID).isConfirmed else { return }
        await NativePushService.shared.offerReminderPrompt(signedIn: true, moment: .checkIn)
    }

    /// venueID must be venue.checkInVenueID, never a title, Places ID, or catalog
    /// key. Pass a fresh coordinate from the calling view on EVERY attempt.
    /// The closure is injectable so tests do not need networking or credentials.
    func submit(context: Context, venueID: String, coordinate: NativeLocationCoordinate?, mutation: Mutation) async {
        guard !Task.isCancelled, activeContext == context, Self.isExactID(venueID) else { return }
        let identity = Identity(userID: context.userID, venueID: venueID)
        let current = states[identity] ?? .idle
        guard !current.isLoading, !current.isConfirmed else { return }
        guard NativeVenueVisitLocation.isUsable(coordinate) else {
            states[identity] = .rejected(NativeVenueVisitLocation.requiredDetail)
            return
        }
        let key = idempotencyKeys[identity] ?? UUID().uuidString
        idempotencyKeys[identity] = key
        states[identity] = .inProgress
        let input = NativeVenueDetailContract.checkinInput(venueID: venueID, idempotencyKey: key, coordinate: coordinate)
        do {
            let response = try await mutation(input)
            guard activeContext == context else { return }
            if response.isConfirmed {
                states[identity] = .confirmed(response)
                NativePointsStore.shared.checkInConfirmed()
            } else {
                // A definitive rejection permits a new attempt with new evidence.
                idempotencyKeys.removeValue(forKey: identity)
                states[identity] = .rejected(response.success ? response.pointsReason.detail : "The server did not confirm this visit. No points confirmed.")
            }
        } catch {
            guard activeContext == context else { return }
            // Timeout, cancellation, malformed response and transport errors can
            // all follow a committed write. Keep the key; never infer an award.
            states[identity] = .failed
        }
    }

    private static func isExactID(_ value: String) -> Bool {
        !value.isEmpty && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}