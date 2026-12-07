import CoreLocation
import SwiftUI

extension Notification.Name {
    /// Posted when a link holder is seated on a Plan via joinByToken, so any
    /// live Plan list reloads to show the newly joined Plan.
    static let nativePlanDidJoin = Notification.Name("bytspot.nativePlanDidJoin")
    /// A Discover selection changed a Plan (or a write needs reconciliation).
    static let nativePlanDidChange = Notification.Name("bytspot.nativePlanDidChange")
}

/// One Plan as the API returns it. Every field the client needs to render lives
/// on the row; `state` and `readiness` are already derived by the server so a
/// row can never show `Confirmed` alone or contradict what a booking actually
/// did. `capability` on an item is snapshotted from the room at attach time.
struct NativePlan: Codable, Identifiable, Equatable {
    struct Participant: Codable, Equatable { let userId: String; let role: String; let status: String }
    /// A supply summary the server attaches to an item that points at a
    /// coffee reservation. Absent on room-backed and reference items, so a
    /// hold countdown can only render where a hold actually exists.
    struct Reservation: Codable, Equatable {
        let holdExpiresAt: String?
        let status: String?
    }
    struct Item: Codable, Identifiable, Equatable {
        let id: String
        let needKind: String
        let title: String
        let partyId: String?
        let coffeeReservationId: String?
        var coffeeSpotId: String? = nil
        var selectionKey: String? = nil
        var booked: Bool? = nil
        let capability: String
        let status: String
        let reservation: Reservation?
        /// Where the item is, when the API may share it. Missing on older APIs
        /// and on rooms that hide their place, so "Get there" does not render.
        var destination: Destination? = nil
        /// A hand-checked OpenTable or Resy link for a reference item.
        var tableBooking: TableBooking? = nil
        /// The Google place a reference item points at, if any.
        var placeId: String? = nil
        /// The guest's own record that they booked it there. Never `booked`:
        /// Bytspot cannot see that booking.
        var guestBooking: GuestBooking? = nil
        /// The accepted Bytspot offer behind a booked item, for Cancel booking.
        var offerId: String? = nil
        /// A venue slug, when the Plan item names one. Absent on today's rows.
        var venueSlug: String? = nil
    }
    struct TableBooking: Codable, Equatable {
        let provider: String
        let label: String
        let url: String
    }
    struct GuestBooking: Codable, Equatable {
        let reportedAt: String
        let bookedFor: String?
    }
    struct Destination: Codable, Equatable {
        let name: String
        let address: String?
        let lat: Double
        let lng: Double
    }
    struct Readiness: Codable, Equatable {
        let going: Int
        let maybe: Int
        let pending: Int
        let declined: Int
        let total: Int
    }

    let id: String
    let title: String
    let intent: String
    let creatorUserId: String
    let startsAt: String?
    let endsAt: String?
    let areaLabel: String?
    let partySize: Int?
    let needs: [String]
    let lifecycle: String
    let state: String
    let readiness: Readiness
    let openNeeds: [String]
    let participants: [Participant]
    let items: [Item]
    /// Missing on older APIs: fail closed until the server checks live supply.
    var canDelete: Bool? = nil
    /// The bearer join link secret. The server returns it to the creator alone,
    /// so it is absent - nil - on a guest's copy of the same Plan.
    let joinToken: String?
    /// Where the Plan is happening. Venue asks and nearby suggestions need both.
    var latitude: Double? = nil
    var longitude: Double? = nil
    /// When the Plan and its invite link stop working. Nil when nothing ends it.
    var expiresAt: String? = nil
    /// The IANA zone the Plan's area keeps. Nil without a location or on older servers: the device clock is used.
    var timeZone: String? = nil

    var place: NativePlanPlace? {
        guard let latitude, let longitude else { return nil }
        return NativePlanPlace(label: areaLabel ?? "", latitude: latitude, longitude: longitude)
    }
}

/// A resolved place for a Plan: what the guest calls it, and where it is.
struct NativePlanPlace: Equatable {
    static let labelLimit = 80
    static let fallbackLabel = "Near me"
    let label: String
    let latitude: Double
    let longitude: Double

    /// Nil for anything that is not a real point: off-Earth values and Null Island.
    init?(label: String, latitude: Double, longitude: Double) {
        guard latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude),
              !(latitude == 0 && longitude == 0) else { return nil }
        let trimmed = NativePlanDisplay.clamped(label.trimmingCharacters(in: .whitespacesAndNewlines), utf16Limit: Self.labelLimit)
        self.label = trimmed.isEmpty ? Self.fallbackLabel : trimmed
        self.latitude = latitude
        self.longitude = longitude
    }

    init?(result: NativePlaceSearchResult) {
        guard let latitude = result.latitude, let longitude = result.longitude else { return nil }
        self.init(label: result.name, latitude: latitude, longitude: longitude)
    }

    /// A device fix good enough to say where a group is meeting: recent, and
    /// accurate to a neighbourhood rather than a city.
    init?(fix: CLLocation?, label: String?, now: Date = Date()) {
        guard let fix, fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= 1_000 else { return nil }
        let age = now.timeIntervalSince(fix.timestamp)
        guard age >= -5, age <= 300 else { return nil }
        self.init(label: label ?? "", latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude)
    }
}

struct NativePlansList: Codable { let plans: [NativePlan] }

/// Catalog identity is a source reference, never a persisted BYT Bookable ID.
struct NativePlanBookableSelection: Codable, Equatable, Hashable, Identifiable {
    enum SourceKind: String, Codable { case coffeeSpot, party }
    let sourceKind: SourceKind
    let sourceId: String
    var id: String { "\(sourceKind.rawValue):\(sourceId)" }
}

struct NativePlanBookableOffering: Codable, Equatable, Identifiable {
    let id: String
    let sourceKind: NativePlanBookableSelection.SourceKind
    let sourceId: String
    let category: String
    let title: String
    let subtitle: String?
    let capability: String
    /// Supplied only by supply that is actually placed in time and space. A
    /// room that does not know where or when it is says nothing rather than
    /// having a plausible value invented for it, and older API builds that
    /// omit these decode to nil instead of failing.
    let startsAt: String?
    let endsAt: String?
    let capacity: Int?
    let spacesRemaining: Int?
    let requiredMembershipTier: String?
    let venueName: String?
    let latitude: Double?
    let longitude: Double?
    /// The party's own cover, the same one its details show.
    let coverURL: URL?

    init(id: String, sourceKind: NativePlanBookableSelection.SourceKind, sourceId: String,
         category: String, title: String, subtitle: String?, capability: String,
         startsAt: String? = nil, endsAt: String? = nil, capacity: Int? = nil,
         spacesRemaining: Int? = nil, requiredMembershipTier: String? = nil,
         venueName: String? = nil, latitude: Double? = nil, longitude: Double? = nil, coverURL: URL? = nil) {
        self.id = id
        self.sourceKind = sourceKind
        self.sourceId = sourceId
        self.category = category
        self.title = title
        self.subtitle = subtitle
        self.capability = capability
        self.startsAt = startsAt
        self.endsAt = endsAt
        self.capacity = capacity
        self.spacesRemaining = spacesRemaining
        self.requiredMembershipTier = requiredMembershipTier
        self.venueName = venueName
        self.latitude = latitude
        self.longitude = longitude
        self.coverURL = coverURL
    }
    var selection: NativePlanBookableSelection { .init(sourceKind: sourceKind, sourceId: sourceId) }
}

struct NativePlanBookables: Codable { let offerings: [NativePlanBookableOffering] }

/// Presentation identity only; never sent as a supply ID or an idempotency key.
/// Pass an offering only when Discover has its actual canonical association.
/// Details and redirects without that association remain plain References.
struct NativeDiscoverPlanSelection: Identifiable, Equatable {
    let id: UUID
    let title: String
    let needKind: String
    let offering: NativePlanBookableOffering?
    /// The exact Google place behind a Reference, so a listed OpenTable or
    /// Resy link can follow it onto the Plan. Never sent with an offering.
    let placeID: String?

    init(id: UUID = UUID(), title: String, needKind: String, offering: NativePlanBookableOffering? = nil, placeID: String? = nil) {
        self.id = id
        self.title = title
        self.needKind = needKind
        self.offering = offering
        self.placeID = placeID.flatMap { NativeVenueDetailsDTO.exactGooglePlaceID($0) }
    }

    var referenceTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    var normalizedNeed: String { needKind.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isValid: Bool {
        guard !referenceTitle.isEmpty, !normalizedNeed.isEmpty, normalizedNeed.utf16.count <= 40 else { return false }
        if let offering { return !offering.sourceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return referenceTitle.utf16.count <= 120
    }

    func addRequest(planID: String) -> NativePlanWriteRequest {
        if let offering { return NativePlanContract.addRequest(planID: planID, selections: [offering.selection]) }
        // Actual plans.attach signature: no supplyRef, URL, capability, or metadata.
        var input: [String: Any] = ["planId": planID, "title": referenceTitle, "needKind": normalizedNeed]
        if let placeID { input["placeId"] = placeID }
        return NativePlanWriteRequest(path: "/trpc/plans.attach", input: input)
    }

    func createRequest(idempotencyKey: String) -> NativePlanWriteRequest {
        let request = NativePlanContract.createRequest(
            idempotencyKey: idempotencyKey,
            title: NativePlanDisplay.clamped(referenceTitle, utf16Limit: 80),
            intent: "Explore \(NativePlanDisplay.clamped(referenceTitle, utf16Limit: 120)).",
            startsAt: nil, partySize: nil, needs: [], bookableSelections: offering.map { [$0.selection] } ?? [])
        // The router accepts all Discover need strings, not just the legacy
        // create form's six checklist options. Do not silently drop e.g. events.
        var input = request.input
        input["needs"] = [normalizedNeed]
        return NativePlanWriteRequest(path: request.path, input: input)
    }
}

/// In-memory only. Opening or cancelling a picker never issues a write.
struct NativePlanBookableDraft: Equatable {
    static let limit = 12
    private(set) var offerings: [NativePlanBookableOffering] = []
    var selections: [NativePlanBookableSelection] { offerings.map(\.selection) }
    func contains(_ offering: NativePlanBookableOffering) -> Bool {
        selections.contains(offering.selection)
    }
    mutating func toggle(_ offering: NativePlanBookableOffering) {
        if contains(offering) { remove(offering.selection.id) }
        else if offerings.count < Self.limit { offerings.append(offering) }
    }
    mutating func remove(_ id: String) { offerings.removeAll { $0.selection.id == id } }
}

struct NativePlanWriteRequest {
    let path: String
    let input: [String: Any]
}

/// The first attempt freezes BOTH route and payload. A timeout never enables
/// editing or generates a new key; Retry sends exactly the original request.
struct NativePlanWriteDraft {
    private(set) var request: NativePlanWriteRequest?
    private(set) var isSaving = false
    var allowsEdits: Bool { request == nil }
    mutating func begin(_ proposed: NativePlanWriteRequest) -> NativePlanWriteRequest? {
        guard !isSaving else { return nil }
        if request == nil { request = proposed }
        isSaving = true
        return request
    }
    mutating func finish() { isSaving = false }
    /// A refusal that resending can never fix unfreezes the draft for editing.
    mutating func release() { request = nil }
}

/// Category metadata only. Templates are never projected into offerings.
/// Domain IDs travel over the wire; Discover supplies their familiar labels.
enum NativePlanBookableCategories {
    struct Category: Identifiable { let id: String; let title: String; let icon: String }
    static var bookables: [Category] {
        let domains = [BookableDomainID.coffee] + BookableDomainID.allCases.filter { $0 != .coffee }
        return domains.map { domain in
            let discover = BookableTemplateCatalog.shared?.discoverCategories(forDomain: domain).first
            return Category(id: domain.rawValue, title: domain == .coffee ? "Coffee" : discover?.label ?? domain.rawValue.capitalized,
                            icon: discover?.icon ?? "square.grid.2x2")
        }
    }
}

/// Generation, not just category equality: Coffee → Party → Coffee must not
/// accept the first Coffee response after the last request starts.
struct NativePlanBookableLoadState {
    private(set) var generation = UUID()
    private(set) var offerings: [NativePlanBookableOffering] = []
    private(set) var isLoading = false
    private(set) var failed = false
    mutating func begin() -> UUID {
        generation = UUID(); offerings = []; failed = false; isLoading = true
        return generation
    }
    mutating func finish(_ rows: [NativePlanBookableOffering]?, generation: UUID) {
        guard generation == self.generation else { return }
        isLoading = false; failed = rows == nil
        var seen = Set<String>()
        offerings = (rows ?? []).filter { seen.insert($0.selection.id).inserted }
    }
}

extension NativeFindResult {
    /// Synthesise a venue summary from a Find result so it can stage on the
    /// Map (pin + peek card) and open native detail. Unhydrated fields use
    /// explicit "unknown" markers rather than suppressed modules — the user
    /// sees "Parking unknown" and "Hours pending" instead of nothing.
    func toVenueSummary() -> NativeVenueSummary? {
        guard let lat = latitude, let lng = longitude,
              NativeVenueSummary.hasValidMapCoordinate(latitude: lat, longitude: lng) else { return nil }
        var venue = NativeVenueSummary(
            id: id,
            name: name,
            category: category ?? "venue",
            address: address,
            distance: "",
            rating: nil,
            latitude: lat,
            longitude: lng,
            crowd: nil,
            parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "—", isKnown: false),
            verifiedPatchId: nil,
            imageUrl: imageURL
        )
        venue.googlePlaceID = googlePlaceId.flatMap(NativeVenueDetailsDTO.exactGooglePlaceID)
        return venue
    }
}

// MARK: - Prime Path response models

struct NativePrimePathCandidate: Codable, Identifiable, Equatable {
    let id: String
    let label: String
    let capability: String
    let ownInventory: Bool
    let seats: Int
    let discovered: Bool?
    let minParty: Int
    let confirmableNow: Bool
    let travelMinutes: Int?
    let reliability: Double
    let continuationValue: Double
    let startLabel: String?
}

struct NativePrimePathNeed: Codable, Equatable {
    let needKind: String
    let prime: NativePrimePathCandidate?
    let alternates: [NativePrimePathCandidate]
    let reason: String?
}

struct NativePrimePathResponse: Codable, Equatable {
    let needs: [NativePrimePathNeed]
}

/// Injectable seam for the Discover sheet's read/write state-machine tests.
protocol NativeDiscoverPlanAdding {
    func list() async throws -> [NativePlan]
    func get(_ planID: String) async throws -> NativePlan
    func create(_ request: NativePlanWriteRequest) async throws -> String
    func addBookables(_ request: NativePlanWriteRequest) async throws -> [String]
    func attachReference(_ request: NativePlanWriteRequest) async throws
}

struct NativePlanAPI: NativeDiscoverPlanAdding {
    let client: BytspotAPIClient

    func list() async throws -> [NativePlan] {
        let payload = try await client.trpcQueryPayload(path: "/trpc/plans.list", input: [:])
        return try JSONDecoder().decode(NativePlansList.self, from: JSONSerialization.data(withJSONObject: payload)).plans
    }

    func get(_ planID: String) async throws -> NativePlan {
        let payload = try await client.trpcQueryPayload(path: "/trpc/plans.get", input: ["planId": planID])
        return try JSONDecoder().decode(NativePlan.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    /// Seat the holder of an invite link. The token is the credential; the
    /// server decides whether it still opens onto a live Plan.
    func joinByToken(_ token: String) async throws -> NativePlan {
        let payload = try await client.trpcPayload(path: "/trpc/plans.joinByToken", method: "POST", input: ["token": token])
        return try JSONDecoder().decode(NativePlan.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    func respond(_ planID: String, response: String) async throws {
        _ = try await client.trpcPayload(path: "/trpc/plans.respond", method: "POST", input: ["planId": planID, "response": response])
    }

    func confirm(_ planID: String) async throws {
        _ = try await client.trpcPayload(path: "/trpc/plans.confirm", method: "POST", input: ["planId": planID])
    }

    func cancel(_ planID: String) async throws {
        _ = try await client.trpcPayload(path: "/trpc/plans.cancel", method: "POST", input: ["planId": planID])
    }

    func delete(_ planID: String) async throws {
        _ = try await client.trpcPayload(path: "/trpc/plans.delete", method: "POST", input: ["planId": planID])
    }

    func invite(_ planID: String, userId: String) async throws {
        _ = try await client.trpcPayload(path: "/trpc/plans.invite", method: "POST", input: ["planId": planID, "userId": userId])
    }

    func remove(_ planID: String, userId: String) async throws {
        _ = try await client.trpcPayload(path: "/trpc/plans.remove", method: "POST", input: ["planId": planID, "userId": userId])
    }

    func update(_ input: [String: Any]) async throws {
        _ = try await client.trpcPayload(path: "/trpc/plans.update", method: "POST", input: input)
    }

    func create(
        idempotencyKey: String,
        title: String,
        intent: String,
        startsAt: Date?,
        partySize: Int?,
        needs: Set<String>,
        bookableSelections: [NativePlanBookableSelection] = []
    ) async throws -> String {
        try await create(NativePlanContract.createRequest(
            idempotencyKey: idempotencyKey, title: title, intent: intent,
            startsAt: startsAt, partySize: partySize, needs: needs,
            bookableSelections: bookableSelections
        ))
    }

    func create(_ request: NativePlanWriteRequest) async throws -> String {
        let payload = try await client.trpcPayload(path: request.path, method: "POST", input: request.input)
        guard let object = payload as? [String: Any], let id = object["id"] as? String else {
            throw BytspotAPIClient.APIError.invalidResponse
        }
        return id
    }

    func bookables(category: String) async throws -> [NativePlanBookableOffering] {
        let payload = try await client.trpcQueryPayload(path: "/trpc/plans.bookables", input: ["category": category])
        return try JSONDecoder().decode(NativePlanBookables.self, from: JSONSerialization.data(withJSONObject: payload)).offerings
    }

    /// The server must deduplicate by (planId, sourceKind, sourceId), including
    /// repeated requests after an ambiguous failure: add has no idempotency key.
    func addBookables(_ request: NativePlanWriteRequest) async throws -> [String] {
        let payload = try await client.trpcPayload(path: request.path, method: "POST", input: request.input)
        guard let object = payload as? [String: Any], let ids = object["ids"] as? [String] else {
            throw BytspotAPIClient.APIError.invalidResponse
        }
        return ids
    }

    /// NOT idempotent for References. The caller must never automatically
    /// repeat this operation after a lost or malformed response.
    func attachReference(_ request: NativePlanWriteRequest) async throws {
        let payload = try await client.trpcPayload(path: request.path, method: "POST", input: request.input)
        guard let object = payload as? [String: Any], let id = object["id"] as? String, !id.isEmpty else {
            throw BytspotAPIClient.APIError.invalidResponse
        }
    }

    /// The caller never states the capability - the server derives it from the
    /// supply - so the input carries only the reservation the item points at.
    func attachCoffeeReservation(planID: String, reservationID: String) async throws {
        _ = try await client.trpcPayload(
            path: "/trpc/plans.attach",
            method: "POST",
            input: ["planId": planID, "needKind": "coffee", "supplyRef": ["coffeeReservationId": reservationID]]
        )
    }

    /// "I booked it": the guest's note that they booked a listed place with
    /// the provider. `booked: false` clears it. It never books anything.
    func reportTableBooking(planID: String, itemID: String, booked: Bool, bookedFor: Date?) async throws {
        var input: [String: Any] = ["planId": planID, "itemId": itemID, "booked": booked]
        if booked, let bookedFor { input["bookedFor"] = ISO8601DateFormatter().string(from: bookedFor) }
        _ = try await client.trpcPayload(path: "/trpc/plans.reportTableBooking", method: "POST", input: input)
    }

    /// Takes an item off the Plan. The server refuses a booked item; cancel the booking first.
    func detach(planID: String, itemID: String) async throws {
        _ = try await client.trpcPayload(path: "/trpc/plans.detach", method: "POST", input: ["planId": planID, "itemId": itemID])
    }

    func primePath(_ planID: String) async throws -> NativePrimePathResponse {
        let payload = try await client.trpcQueryPayload(path: "/trpc/plans.primePath", input: ["planId": planID])
        return try JSONDecoder().decode(NativePrimePathResponse.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    func feasibility(_ planID: String) async throws -> NativePlanFeasibility {
        let payload = try await client.trpcQueryPayload(path: "/trpc/plans.feasibility", input: ["planId": planID])
        return try JSONDecoder().decode(NativePlanFeasibility.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    func itinerary(_ planID: String) async throws -> NativePlanItinerary {
        let payload = try await client.trpcQueryPayload(path: "/trpc/plans.itinerary", input: ["planId": planID])
        return try JSONDecoder().decode(NativePlanItinerary.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    func stopDetails(_ planID: String) async throws -> NativePlanStopDetails {
        let payload = try await client.trpcQueryPayload(path: "/trpc/plans.stopDetails", input: ["planId": planID])
        return try JSONDecoder().decode(NativePlanStopDetails.self, from: JSONSerialization.data(withJSONObject: payload))
    }
}

/// What a group sees about each place on a Plan: photo, rating, price,
/// whether it is open at the stop's time, and how to book it outside Bytspot.
struct NativePlanStopDetails: Decodable, Equatable {
    struct OpenAtStop: Decodable, Equatable {
        let at: String
        /// Nil when Google lists no hours for the place.
        let open: Bool?
    }
    struct Booking: Decodable, Equatable {
        let kind: String
        let label: String
        let url: String
        var provider: String? = nil
    }
    struct Stop: Decodable, Equatable {
        let itemId: String
        let placeId: String
        let photoUrl: String?
        let rating: Double?
        let price: String?
        let openAtStop: OpenAtStop?
        let booking: Booking?
    }
    let stops: [Stop]
    var timeZone: String? = nil

    var byItem: [String: Stop] { Dictionary(stops.map { ($0.itemId, $0) }, uniquingKeysWith: { first, _ in first }) }
}

/// A flight one member takes around a Plan, kept current from FlightAware.
/// A friend's flight shows only while its owner shares it, and never its gate.
struct NativePlanFlight: Decodable, Equatable, Identifiable {
    struct Airport: Decodable, Equatable { let iata: String; let name: String?; let timeZone: String? }
    struct Reach: Decodable, Equatable { let reachAt: String }
    struct Leave: Decodable, Equatable { let leaveBy: String }
    let id: String
    let mine: Bool
    let ownerName: String?
    let ident: String
    let airline: String?
    let origin: Airport
    let destination: Airport
    let departsAt: String
    let arrivesAt: String
    let departureDelayMins: Int
    let arrivalDelayMins: Int
    let status: String?
    let cancelled: Bool
    let landed: Bool
    let gate: String?
    let terminal: String?
    let leaveBy: String?
    let sharedWithPlan: Bool
    let checkedAt: String?
    let landsAfterPlanStarts: Reach?
    let leavesBeforePlanEnds: Leave?
}

struct NativePlanFlights: Decodable, Equatable {
    let tracking: Bool
    let flights: [NativePlanFlight]
}

struct NativePlanFlightsAPI {
    let client: BytspotAPIClient

    func list(_ planID: String) async throws -> NativePlanFlights {
        let payload = try await client.trpcQueryPayload(path: "/trpc/planFlights.list", input: ["planId": planID])
        return try JSONDecoder().decode(NativePlanFlights.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    func add(planID: String, flight: String, date: String, share: Bool) async throws -> NativePlanFlight {
        let payload = try await client.trpcPayload(path: "/trpc/planFlights.add", method: "POST",
                                                   input: ["planId": planID, "flight": flight, "date": date, "share": share])
        return try JSONDecoder().decode(NativePlanFlight.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    func setSharing(_ flightID: String, shared: Bool) async throws {
        _ = try await client.trpcPayload(path: "/trpc/planFlights.setSharing", method: "POST", input: ["flightId": flightID, "shared": shared])
    }

    func remove(_ flightID: String) async throws {
        _ = try await client.trpcPayload(path: "/trpc/planFlights.remove", method: "POST", input: ["flightId": flightID])
    }
}

enum NativePlanFlightDisplay {
    static let trackingOffNote = "Flight tracking isn't switched on yet. Check back soon."

    /// A flight is added only from the Flight need the Plan chose.
    static func offersFlight(forNeed need: String) -> Bool {
        need == "flight"
    }

    /// "DL 1234" for "DL1234".
    static func spokenIdent(_ ident: String) -> String {
        guard let range = ident.range(of: "^([A-Z]{3}|[A-Z0-9]{2})(?=[0-9])", options: .regularExpression) else { return ident }
        return String(ident[range]) + " " + String(ident[range.upperBound...])
    }

    /// "4:10 PM" at the airport's own clock, so a time zone hop never shifts what the ticket says.
    static func clock(_ iso: String, timeZone: String?) -> String? {
        guard let date = ISO8601DateFormatter.partyControlDate(from: iso) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE h:mm a"
        if let zone = timeZone.flatMap(TimeZone.init(identifier:)) { formatter.timeZone = zone }
        return formatter.string(from: date)
    }

    static func title(_ flight: NativePlanFlight) -> String {
        let name = spokenIdent(flight.ident)
        return flight.mine ? "\(name) · \(flight.origin.iata) → \(flight.destination.iata)"
            : "\(flight.ownerName ?? "A friend")'s flight · \(name) · \(flight.origin.iata) → \(flight.destination.iata)"
    }

    /// "Leaves Sat 4:10 PM · Lands Sat 6:40 PM", the landing first once in the air.
    static func times(_ flight: NativePlanFlight) -> String {
        let out = clock(flight.departsAt, timeZone: flight.origin.timeZone).map { "Leaves \($0)" }
        let inbound = clock(flight.arrivesAt, timeZone: flight.destination.timeZone).map { (flight.landed ? "Landed " : "Lands ") + $0 }
        return [out, inbound].compactMap { $0 }.joined(separator: " · ")
    }

    /// Cancelled, landed, the delay, or on time. Delays under five minutes read as on time.
    static func status(_ flight: NativePlanFlight) -> String {
        if flight.cancelled { return "Cancelled" }
        if flight.landed { return "Landed" }
        let delay = flight.departureDelayMins
        if delay >= 5 { return "Delayed \(delay) min" }
        if delay <= -5 { return "Early" }
        return flight.checkedAt == nil ? "Scheduled" : "On time"
    }

    /// Only the owner's own flight carries these.
    static func ownerLines(_ flight: NativePlanFlight) -> [String] {
        guard flight.mine else { return [] }
        var lines: [String] = []
        if let leave = flight.leaveBy, let time = clock(leave, timeZone: flight.origin.timeZone) { lines.append("Leave for \(flight.origin.iata) by \(time)") }
        if let gate = flight.gate { lines.append(["Gate \(gate)", flight.terminal.map { "Terminal \($0)" }].compactMap { $0 }.joined(separator: " · ")) }
        return lines
    }

    /// What the flight does to the Plan, said once, for everyone who can see it.
    static func warning(_ flight: NativePlanFlight) -> String? {
        if let reach = flight.landsAfterPlanStarts, let time = clock(reach.reachAt, timeZone: flight.destination.timeZone) {
            return flight.mine ? "You'd reach the Plan around \(time), after it starts. You may want to move the table."
                : "\(flight.ownerName ?? "They") would reach the Plan around \(time), after it starts."
        }
        if let leave = flight.leavesBeforePlanEnds, let time = clock(leave.leaveBy, timeZone: flight.origin.timeZone) {
            return flight.mine ? "You'd need to leave by \(time), before the Plan ends."
                : "\(flight.ownerName ?? "They") will need to leave by \(time), before the Plan ends."
        }
        return nil
    }

    /// YYYY-MM-DD as the member picked it on their own calendar.
    static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// The wire shape of a Plan write, kept in its own namespace so a test can pin
/// it without a client, matching `NativeCoffeeContract` next door.
enum NativePlanContract {
    static func selectionInput(_ selections: [NativePlanBookableSelection]) -> [[String: String]] {
        var seen = Set<String>()
        return selections.filter { seen.insert($0.id).inserted }.prefix(NativePlanBookableDraft.limit)
            .map { ["sourceKind": $0.sourceKind.rawValue, "sourceId": $0.sourceId] }
    }

    static func createRequest(
        idempotencyKey: String, title: String, intent: String, startsAt: Date?,
        partySize: Int?, needs: Set<String>, bookableSelections: [NativePlanBookableSelection],
        place: NativePlanPlace? = nil
    ) -> NativePlanWriteRequest {
        var input = createInput(idempotencyKey: idempotencyKey, title: title, intent: intent,
                                startsAt: startsAt, partySize: partySize, needs: needs, place: place)
        let selections = selectionInput(bookableSelections)
        // Preserve the existing no-selection create contract. Selected creation
        // is ONE atomic write, never create followed by a series of attaches.
        if !selections.isEmpty { input["bookableSelections"] = selections }
        return NativePlanWriteRequest(path: selections.isEmpty ? "/trpc/plans.create" : "/trpc/plans.createWithBookables", input: input)
    }

    static func addRequest(planID: String, selections: [NativePlanBookableSelection]) -> NativePlanWriteRequest {
        NativePlanWriteRequest(path: "/trpc/plans.addBookables",
                              input: ["planId": planID, "bookableSelections": selectionInput(selections)])
    }

    /// Everything optional is omitted rather than sent null. A Plan with no
    /// start is a real state the surface prints as "When TBD", and the router
    /// derives a proposed Plan's expiry from `startsAt`, so a fabricated date
    /// would quietly move when the Plan stops waiting.
    static func createInput(
        idempotencyKey: String,
        title: String,
        intent: String,
        startsAt: Date?,
        partySize: Int?,
        needs: Set<String>,
        place: NativePlanPlace? = nil
    ) -> [String: Any] {
        var input: [String: Any] = [
            "idempotencyKey": idempotencyKey,
            "title": title.trimmingCharacters(in: .whitespacesAndNewlines),
            "intent": intent.trimmingCharacters(in: .whitespacesAndNewlines),
            "needs": NativePlanDisplay.normalizedNeeds(needs),
        ]
        if let startsAt { input["startsAt"] = ISO8601DateFormatter.partyControlInstant.string(from: startsAt) }
        if let partySize { input["partySize"] = partySize }
        if let place {
            input["areaLabel"] = place.label
            input["latitude"] = place.latitude
            input["longitude"] = place.longitude
        }
        return input
    }

    /// Only what changed is sent. A field the guest cleared is sent as null,
    /// which the router reads as clear; an omitted one is left as it was.
    static func updateInput(planID: String, original: NativePlan, startsAt: Date?, partySize: Int?, place: NativePlanPlace?) -> [String: Any] {
        var input: [String: Any] = ["planId": planID]
        let originalStart = original.startsAt.flatMap { ISO8601DateFormatter.partyControlDate(from: $0) }
        if originalStart.map({ Int($0.timeIntervalSince1970 / 60) }) != startsAt.map({ Int($0.timeIntervalSince1970 / 60) }) {
            input["startsAt"] = startsAt.map { ISO8601DateFormatter.partyControlInstant.string(from: $0) as Any } ?? NSNull()
        }
        if original.partySize != partySize { input["partySize"] = partySize.map { $0 as Any } ?? NSNull() }
        if original.place != place {
            if let place {
                input["areaLabel"] = place.label
                input["latitude"] = place.latitude
                input["longitude"] = place.longitude
            } else {
                input["areaLabel"] = NSNull()
                input["latitude"] = NSNull()
                input["longitude"] = NSNull()
            }
        }
        return input
    }
}

/// Words on the row. Kept out of the view so a unit test can pin them without
/// standing up SwiftUI, and so the copy is a single source of truth for the
/// list and the detail - a row that reads "Confirmed" one screen and
/// "Confirmed · 2 going" the next would betray the whole rule Plan is under.
/// A Bytspot connection the caller can invite to a Plan. `id` is the other
/// person's userId; `name` is their display name from the social graph.
struct NativePlanConnection: Identifiable, Equatable { let id: String; let name: String }

/// A failed or unfinished social request is not an empty connection list.
/// Generation/account scoping keeps a retry or account switch from restoring
/// someone else's invite targets after an older request finishes.
struct NativePlanConnectionsState {
    enum Phase: Equatable { case loading, loaded, failed, signedOut }
    private(set) var phase: Phase = .loading
    private(set) var connections: [NativePlanConnection] = []
    private(set) var userID: String?
    private var generation = UUID()

    mutating func begin(userID: String?) -> UUID {
        generation = UUID()
        self.userID = userID
        connections = []
        phase = userID == nil ? .signedOut : .loading
        return generation
    }

    mutating func finish(_ invitations: [NativeSocialInvitation]?, generation: UUID) {
        guard self.generation == generation, let userID else { return }
        guard let invitations else { phase = .failed; return }
        var seen = Set<String>()
        connections = invitations.compactMap { invitation in
            guard invitation.status == "accepted", !invitation.personID.isEmpty,
                  invitation.personID != userID, seen.insert(invitation.personID).inserted else { return nil }
            return NativePlanConnection(id: invitation.personID, name: invitation.personName)
        }
        phase = .loaded
    }

    func rows(for userID: String?) -> [NativePlanConnection] {
        guard let userID, self.userID == userID, phase == .loaded else { return [] }
        return connections
    }

    func emptyMessage(participants: [NativePlan.Participant]) -> String? {
        guard phase == .loaded else { return nil }
        if connections.isEmpty { return "No connections yet. Connect with people in Network, or share this Plan's invite link." }
        if NativePlanDisplay.invitableConnections(connections, participants: participants).isEmpty {
            return "All your connections are already invited or in this Plan."
        }
        return nil
    }
}

/// Ride-app links from one Plan stop to the next. The first stop leaves from
/// wherever the guest is; each later one leaves from the stop before it, so the
/// links follow the evening in the order the Plan shows. Booking and payment
/// stay with Uber or Lyft.
enum NativePlanRideLink {
    enum Provider: String, CaseIterable { case uber, lyft
        var title: String { self == .uber ? "Uber" : "Lyft" }
    }

    /// The stop before `item` that has a place, if any.
    static func origin(for item: NativePlan.Item, in items: [NativePlan.Item]) -> NativePlan.Destination? {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return nil }
        return items[..<index].reversed().compactMap(\.destination).first
    }

    static func url(_ provider: Provider, to stop: NativePlan.Destination, from origin: NativePlan.Destination?) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        var items: [URLQueryItem]
        switch provider {
        case .uber:
            components.host = "m.uber.com"; components.path = "/ul/"
            items = [URLQueryItem(name: "action", value: "setPickup")]
            if let origin {
                items += [
                    URLQueryItem(name: "pickup[latitude]", value: coordinate(origin.lat)),
                    URLQueryItem(name: "pickup[longitude]", value: coordinate(origin.lng)),
                    URLQueryItem(name: "pickup[nickname]", value: origin.name),
                ]
            } else {
                items.append(URLQueryItem(name: "pickup", value: "my_location"))
            }
            items += [
                URLQueryItem(name: "dropoff[latitude]", value: coordinate(stop.lat)),
                URLQueryItem(name: "dropoff[longitude]", value: coordinate(stop.lng)),
                URLQueryItem(name: "dropoff[nickname]", value: stop.name),
            ]
            if let address = stop.address, !address.isEmpty { items.append(URLQueryItem(name: "dropoff[formatted_address]", value: address)) }
        case .lyft:
            components.host = "www.lyft.com"; components.path = "/ride"
            items = [URLQueryItem(name: "id", value: "lyft")]
            if let origin {
                items += [
                    URLQueryItem(name: "pickup[latitude]", value: coordinate(origin.lat)),
                    URLQueryItem(name: "pickup[longitude]", value: coordinate(origin.lng)),
                ]
            }
            items += [
                URLQueryItem(name: "destination[latitude]", value: coordinate(stop.lat)),
                URLQueryItem(name: "destination[longitude]", value: coordinate(stop.lng)),
            ]
        }
        components.queryItems = items
        return components.url
    }

    private static func coordinate(_ value: Double) -> String { String(format: "%.6f", value) }
}

/// Start Plan's photo tiles, one per Discover rail pill, in the same order.
/// A tile prefills the Idea step; its needs are all `selectableNeeds`.
/// Photos are under the Unsplash licence (unsplash.com/license), by
/// images.unsplash.com id: explore 1496568816309-51d7c20e3b21,
/// eat_drink 1517248135467-4c7edcad34c4, shop_style 1441986300917-64674bd600d8,
/// experience 1501854140801-50d01698950b, social 1519671482749-fd09be7ccebf,
/// events 1514525253161-7a46d19cd819, wellness 1544367567-0f2fcb009e0b,
/// create_learn 1505168125389-77678147a9d1, nightlife 1514933651103-005eec06c04b,
/// stay 1611892440504-42a792e24d32, move 1568605117036-5fe5e7bab0b7,
/// celebrate 1513151233558-d860c5398176, services 1562259949-e8e7689d7828.
enum NativePlanRailTile: String, CaseIterable, Identifiable {
    case explore, eatDrink = "eat_drink", shopStyle = "shop_style", experience, social, events
    case wellness, createLearn = "create_learn", nightlife, stay, move, celebrate, services

    var id: String { rawValue }
    var imageName: String { "PlanRails/\(rawValue)" }

    var label: String {
        switch self {
        case .explore: return "Explore"
        case .eatDrink: return "Eat & Drink"
        case .shopStyle: return "Shop & Style"
        case .experience: return "Experience"
        case .social: return "Social"
        case .events: return "Events"
        case .wellness: return "Wellness"
        case .createLearn: return "Create & Learn"
        case .nightlife: return "Nightlife"
        case .stay: return "Stay"
        case .move: return "Move"
        case .celebrate: return "Celebrate"
        case .services: return "Services"
        }
    }

    var template: NativePlanDisplay.PlanTemplate {
        switch self {
        case .explore: return .init(id: rawValue, title: "Explore the city", intent: "Explore somewhere new nearby.", needs: [])
        case .eatDrink: return NativePlanDisplay.planTemplate(id: "dinner") ?? .init(id: rawValue, title: "Dinner out", intent: "Dinner out with the crew.", needs: ["dining"])
        case .shopStyle: return .init(id: rawValue, title: "Shopping trip", intent: "Shop and browse around town.", needs: ["parking"])
        case .experience: return .init(id: rawValue, title: "Try something new", intent: "A show, a tour or a view worth seeing.", needs: [])
        case .social: return .init(id: rawValue, title: "Get together", intent: "Get the group together.", needs: [])
        case .events: return .init(id: rawValue, title: "Go to an event", intent: "Catch an event together.", needs: ["mobility"])
        case .wellness: return .init(id: rawValue, title: "Wellness day", intent: "A class, a spa or a reset.", needs: [])
        case .createLearn: return .init(id: rawValue, title: "Learn something", intent: "Take a class or a workshop together.", needs: [])
        case .nightlife: return NativePlanDisplay.planTemplate(id: "night") ?? .init(id: rawValue, title: "Night out", intent: "Dinner and drinks - make a night of it.", needs: ["dining", "nightlife"])
        case .stay: return .init(id: rawValue, title: "A night away", intent: "Somewhere to stay for the trip.", needs: ["stay"])
        case .move: return .init(id: rawValue, title: "Getting there", intent: "Sort the ride and the parking.", needs: ["mobility", "parking"])
        case .celebrate: return .init(id: rawValue, title: "Celebration", intent: "Celebrate together.", needs: ["dining"])
        case .services: return .init(id: rawValue, title: "Get it sorted", intent: "Book a local service.", needs: [])
        }
    }
}

/// A Plan card on Home opening Start Plan on a rail, with an optional idea in place of the rail's own.
struct NativePlanHandoff: Equatable {
    let tile: NativePlanRailTile
    var templateID: String?
    let id = UUID()

    var template: NativePlanDisplay.PlanTemplate {
        templateID.flatMap(NativePlanDisplay.planTemplate(id:)) ?? tile.template
    }
}

enum NativePlanDisplay {
    static let unbookedLabel = "Not booked"
    static let bookablesFootnote = "Optional selections only. Nothing is requested, reserved or paid for."

    static func itemStatusLabel(_ status: String) -> String {
        status == "available" ? unbookedLabel : status.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func canAddBookables(_ plan: NativePlan, userID: String?) -> Bool {
        guard let userID, plan.creatorUserId == userID else { return false }
        let terminal = ["cancelled", "expired", "completed"]
        return !terminal.contains(plan.lifecycle) && !terminal.contains(plan.state)
    }

    static func canDelete(_ plan: NativePlan, userID: String?) -> Bool {
        guard let userID, plan.creatorUserId == userID else { return false }
        return plan.canDelete == true
    }

    static func itemStatusLabel(_ item: NativePlan.Item) -> String {
        if item.booked == true { return "Booked" }
        // The guest's word, labelled as theirs so it never reads as Bytspot's.
        if item.guestBooking != nil && item.status != "cancelled" { return "Booked (by you)" }
        return itemStatusLabel(item.status)
    }

    /// The OpenTable or Resy link on a live item, re-checked before it can
    /// become a button.
    static func tableBooking(_ item: NativePlan.Item) -> (url: URL, label: String)? {
        guard item.status != "cancelled", let booking = item.tableBooking else { return nil }
        return NativeVenueDetailsDTO.tableBooking(["provider": booking.provider, "url": booking.url])
    }

    /// A way to book a stop outside Bytspot, re-checked before it becomes a
    /// button: a provider link only on that provider's own host, a website only
    /// over https, a phone only as digits.
    struct StopBookingAction: Equatable {
        let url: URL
        let title: String
        /// A booking provider page, which the creator can then mark booked.
        let isProvider: Bool
    }

    static func stopBooking(_ item: NativePlan.Item, details: NativePlanStopDetails.Stop?) -> StopBookingAction? {
        guard item.status != "cancelled" else { return nil }
        if let booking = details?.booking {
            switch booking.kind {
            case "provider":
                if let provider = booking.provider, let checked = NativeVenueDetailsDTO.tableBooking(["provider": provider, "url": booking.url]) {
                    return StopBookingAction(url: checked.url, title: "Book on \(checked.label)", isProvider: true)
                }
            case "website":
                if let url = NativeVenueDetailsDTO.safeHTTPSURL(booking.url) {
                    return StopBookingAction(url: url, title: "Visit website", isProvider: false)
                }
            case "phone":
                let digits = booking.url.replacingOccurrences(of: "tel:", with: "")
                if digits.range(of: "^\\+?[0-9]{7,15}$", options: .regularExpression) != nil, let url = URL(string: "tel:\(digits)") {
                    return StopBookingAction(url: url, title: "Call", isProvider: false)
                }
            default: break
            }
        }
        if let listed = tableBooking(item) { return StopBookingAction(url: listed.url, title: "Book on \(listed.label)", isProvider: true) }
        return nil
    }

    /// "★ 4.6 · $$ · Open at 8:00 PM", each part only when known. Times read in the Plan's zone.
    static func stopFacts(_ details: NativePlanStopDetails.Stop?, timeZone: String?) -> String? {
        guard let details else { return nil }
        var parts: [String] = []
        if let rating = details.rating { parts.append("★ " + String(format: "%.1f", rating)) }
        if let price = details.price { parts.append(price) }
        if let stop = details.openAtStop, let open = stop.open, let date = ISO8601DateFormatter.partyControlDate(from: stop.at) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "h:mm a"
            if let zone = timeZone.flatMap(TimeZone.init(identifier:)) { formatter.timeZone = zone }
            parts.append("\(open ? "Open" : "Closed") at \(formatter.string(from: date))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func guestBookingTimeLabel(_ item: NativePlan.Item) -> String? {
        guard item.booked != true, let raw = item.guestBooking?.bookedFor,
              let date = ISO8601DateFormatter.partyControlDate(from: raw) else { return nil }
        return "For " + date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Where each item is, for Apple Maps times between timeline stops.
    static func timelinePoints(_ items: [NativePlan.Item]) -> [String: CLLocationCoordinate2D] {
        Dictionary(items.compactMap { item in
            item.destination.map { (item.id, CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng)) }
        }, uniquingKeysWith: { first, _ in first })
    }

    static func selectedSourceIDs(in items: [NativePlan.Item]) -> Set<String> {
        Set(items.flatMap { item -> [String] in
            var ids: [String] = []
            if let key = item.selectionKey { ids.append(key) }
            if let id = item.partyId { ids.append(NativePlanBookableSelection(sourceKind: .party, sourceId: id).id) }
            if let id = item.coffeeSpotId { ids.append(NativePlanBookableSelection(sourceKind: .coffeeSpot, sourceId: id).id) }
            return ids
        })
    }

    static func coffeeRequestSpotID(_ item: NativePlan.Item) -> String? {
        guard item.status == "available", item.capability == "request", item.coffeeReservationId == nil,
              let id = item.coffeeSpotId, !id.isEmpty else { return nil }
        return id
    }

    /// A state chip never renders alone; it is always paired with readiness,
    /// because the creator's confirmation is not what makes anyone show up.
    /// Do not call `stateLabel` directly from a view - always go through
    /// `rowSubtitle(state:readiness:)`, or the honesty rule this file is
    /// under quietly breaks the first time a caller inlines the chip.
    static func stateLabel(_ state: String) -> String {
        switch state {
        case "proposed": return "Proposed"
        case "confirmed": return "Confirmed"
        case "booked": return "Booked"
        case "active": return "Happening now"
        case "completed": return "Wrapped"
        case "cancelled": return "Cancelled"
        case "expired": return "Expired"
        default: return state.capitalized
        }
    }

    /// Readiness in one line: going wins, maybe follows, pending is the ask
    /// still open. Declined and removed do not surface here - a Plan is
    /// coordination, not a scoreboard.
    static func readinessLabel(_ readiness: NativePlan.Readiness) -> String {
        var parts: [String] = ["\(readiness.going) going"]
        if readiness.maybe > 0 { parts.append("\(readiness.maybe) maybe") }
        if readiness.pending > 0 { parts.append("\(readiness.pending) pending") }
        return parts.joined(separator: " · ")
    }

    /// Status and readiness together, so "Confirmed" is never shown alone.
    static func rowSubtitle(state: String, readiness: NativePlan.Readiness) -> String {
        "\(stateLabel(state)) · \(readinessLabel(readiness))"
    }

    /// What tapping an item's chip offers the Plan's creator.
    enum ItemOption: Hashable {
        case book(String)
        case markBooked
        case cancelBooking
        case remove
    }

    /// A Bytspot booking can be cancelled; an outside place can be booked there,
    /// marked booked, or removed. Anything booked stays until its booking is cancelled.
    static func itemOptions(_ item: NativePlan.Item, isCreator: Bool, canEdit: Bool, details: NativePlanStopDetails.Stop? = nil) -> [ItemOption] {
        guard isCreator, item.status != "cancelled" else { return [] }
        if item.offerId != nil, item.status == "booked" || item.booked == true { return [.cancelBooking] }
        var options: [ItemOption] = []
        if let booking = stopBooking(item, details: details), booking.isProvider, item.guestBooking == nil {
            options += [.book(booking.title), .markBooked]
        }
        if canEdit, item.booked != true, item.status != "booked" { options.append(.remove) }
        return options
    }

    /// What a caller reads on a capability chip, in the one vocabulary every
    /// surface shares, so a plan row cannot call a place something the card and
    /// the detail do not. `details` reads as "Listed": unambiguously not a
    /// booking Bytspot can make. An unknown server value is coerced to the same
    /// label rather than printed verbatim, so a future capability like
    /// "reserve" or "book_now" cannot render as a settlement chip until this
    /// client learns to honour it.
    static func capabilityLabel(_ capability: String) -> String {
        switch capability {
        case "book": return NativeDiscoverBookableCapability.book.statusLabel
        case "order": return NativeDiscoverBookableCapability.order.statusLabel
        case "request": return NativeDiscoverBookableCapability.request.statusLabel
        case "details": return NativeDiscoverBookableCapability.details.statusLabel
        default: return NativeDiscoverBookableCapability.details.statusLabel
        }
    }

    /// The needs a caller can declare when starting a Plan. A need is the
    /// caller's own checklist line, not a promise Bytspot will fill it -
    /// `needsFootnote` says that out loud, because coffee is the only one with
    /// an attach path today.
    static let selectableNeeds = ["coffee", "dining", "nightlife", "parking", "mobility", "stay", "flight"]

    /// Says plainly which needs Bytspot can act on. Without this the chips
    /// would read as six things the app is about to arrange.
    static let needsFootnote = "Bytspot can ask local businesses for Coffee, Dinner, Nightlife and Somewhere to stay. Parking and Ride stay your own checklist. Pick Flight to add your flight and be told when to leave."
    static let businessesFootnote = "Free to ask. When you accept an offer, it's added to this Plan. Pay at the venue."
    static let businessesAfterSaveNote = "Once the Plan is saved, local businesses you can ask show here too."
    static let businessesNeedPlaceNote = "Add a place to this Plan to see local businesses you can ask."

    static func needLabel(_ need: String) -> String {
        switch need {
        case "coffee": return "Coffee"
        case "dining": return "Dinner"
        case "nightlife": return "Nightlife"
        case "parking": return "Parking"
        case "mobility": return "Ride"
        case "stay": return "Somewhere to stay"
        case "flight": return "Flight"
        default: return need.capitalized
        }
    }

    /// The stock photo on a need's chip. It stands for the kind of thing, never a particular place.
    /// NeedChips photos are under the Unsplash licence (unsplash.com/license), by images.unsplash.com id:
    /// parking 1637970067784-927e66e07e36, flight 1721934175045-54856f1087cf.
    static func needImage(_ need: String) -> String? {
        switch need {
        case "coffee": return "HomeServices/morning-coffee"
        case "dining": return "HomeServices/dinner"
        case "nightlife": return "PlanRails/nightlife"
        case "parking": return "NeedChips/parking"
        case "mobility": return "PlanRails/move"
        case "stay": return "PlanRails/stay"
        case "flight": return "NeedChips/flight"
        default: return nil
        }
    }

    /// Where a still-open need can be acted on today. `nil` means Bytspot has
    /// no destination for it yet ("stay"), so it stays a plain checklist line
    /// rather than a button that goes nowhere - the same honesty the
    /// needs footnote carries.
    enum NeedDestination: Equatable { case discover(String); case map }
    static func needDestination(_ need: String) -> NeedDestination? {
        switch need {
        case "coffee", "dining", "nightlife", "mobility": return .discover(need)
        case "parking": return .map
        default: return nil
        }
    }
    /// The short, honest label for where a routable need goes. It names the
    /// surface, so the row reads as a shortcut to find supply, not a promise
    /// Bytspot arranged it.
    static func needDestinationHint(_ need: String) -> String? {
        switch needDestination(need) {
        case .discover?: return "Find in Discover"
        case .map?: return "See on Map"
        case nil: return nil
        }
    }

    /// A quick-start idea. It only prefills the create sheet - title, one line
    /// of intent, and a few needs the caller then edits. It is not a Plan and
    /// nothing is arranged; the create sheet still requires an explicit submit.
    struct PlanTemplate: Identifiable, Equatable {
        let id: String
        let title: String
        let intent: String
        let needs: [String]
        var needsSummary: String { needs.map(NativePlanDisplay.needLabel).joined(separator: " · ") }
    }
    /// Deliberately versatile - day and night, small and large - so the tab
    /// never reads as a nightlife-only surface. Every need here is a member of
    /// `selectableNeeds`, enforced by test, so an idea can never prefill a
    /// token the create sheet cannot show.
    static let planTemplates: [PlanTemplate] = [
        PlanTemplate(id: "coffee", title: "Coffee catch-up", intent: "Grab coffee and catch up.", needs: ["coffee"]),
        PlanTemplate(id: "lunch", title: "Lunch nearby", intent: "Find somewhere for lunch.", needs: ["dining"]),
        PlanTemplate(id: "dinner", title: "Dinner out", intent: "Dinner out with the crew.", needs: ["dining"]),
        PlanTemplate(id: "night", title: "Night out", intent: "Dinner and drinks - make a night of it.", needs: ["dining", "nightlife"]),
        PlanTemplate(id: "dayout", title: "Day out", intent: "A day out - sort parking and food.", needs: ["parking", "dining"]),
    ]

    static func planTemplate(id: String) -> PlanTemplate? {
        planTemplates.first { $0.id == id }
    }

    /// The seats worth showing: a removed participant is gone, not a member
    /// wearing a "Removed" label, so it drops out of the People list.
    static func visibleParticipants(_ participants: [NativePlan.Participant]) -> [NativePlan.Participant] {
        participants.filter { $0.status != "removed" }
    }
    /// Who the creator can still invite: a connection who is not already a
    /// live participant. Pure, so the invite list is tested, not eyeballed.
    static func invitableConnections(_ connections: [NativePlanConnection], participants: [NativePlan.Participant]) -> [NativePlanConnection] {
        let taken = Set(visibleParticipants(participants).map(\.userId))
        return connections.filter { !taken.contains($0.id) }
    }
    /// The plain word for a seat's answer.
    static func seatStatusLabel(_ status: String) -> String {
        switch status {
        case "accepted": return "Going"
        case "invited": return "Invited"
        case "maybe": return "Maybe"
        case "declined": return "Can't go"
        default: return status.capitalized
        }
    }

    /// "3 invited · 1 going" counts the friends asked, not the host.
    static func peopleSummary(_ participants: [NativePlan.Participant]) -> String {
        let guests = visibleParticipants(participants).filter { $0.role != "creator" }
        guard !guests.isEmpty else { return "Just you so far" }
        let going = guests.filter { $0.status == "accepted" }.count
        return going > 0 ? "\(guests.count) invited · \(going) going" : "\(guests.count) invited"
    }

    static func initial(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "?"
    }

    /// A Plan for two reads as who it is with, not as a head count. Nil
    /// unless the viewer is one of exactly two people on it.
    static func companionSummary(_ participants: [NativePlan.Participant], selfUserId: String?, connections: [NativePlanConnection]) -> String? {
        let seats = visibleParticipants(participants)
        guard seats.count == 2, let selfUserId, seats.contains(where: { $0.userId == selfUserId }),
              let other = seats.first(where: { $0.userId != selfUserId }) else { return nil }
        let name = participantDisplayName(other, selfUserId: selfUserId, connections: connections)
        return "With \(name) · \(seatStatusLabel(other.status))"
    }

    /// What a stop is and where its booking stands, in the words used below.
    static func stopDetail(_ item: NativePlan.Item) -> String {
        "\(needLabel(item.needKind)) · \(itemStatusLabel(item))"
    }

    static func emptyStopsLabel(isCreator: Bool) -> String {
        isCreator ? "What would you like to do?" : "The host hasn’t added anything yet."
    }

    /// A participant's name for the People list. The caller is "You"; a known
    /// connection shows their name; anyone else is a plain "Bytspot member"
    /// - a raw opaque userId is never printed at someone else.
    static func participantDisplayName(_ seat: NativePlan.Participant, selfUserId: String?, connections: [NativePlanConnection]) -> String {
        if let selfUserId, seat.userId == selfUserId { return "You" }
        if let match = connections.first(where: { $0.id == seat.userId }) { return match.name }
        return "Bytspot member"
    }
    /// The line the creator sends when inviting someone not on Bytspot. It is
    /// an invite, not a confirmation - "say if you're in" maps to the same
    /// Going/Maybe/Decline the invitee answers with. Kept pure so the copy is
    /// tested, not eyeballed.
    static func inviteMessage(title: String) -> String {
        "Join my plan on Bytspot - \u{201C}\(title)\u{201D}. Tap to see it and say if you're in:"
    }
    /// The link the message carries. `/plan/<id>` is a Universal Link: on a
    /// device with the app it opens the join sheet directly; otherwise it falls
    /// to the server-rendered landing page that names the plan and prompts the
    /// download. The bearer token, when present, rides in `t` so the installed
    /// app can seat the holder without the landing page.
    static func inviteLink(planId: String, token: String? = nil) -> URL? {
        guard let encoded = planId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        guard let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty,
              let encodedToken = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return URL(string: "https://bytspot.app/plan/\(encoded)")
        }
        // The token is the bearer credential the app consumes; it rides in the
        // link so an installed app can seat the holder without the landing page.
        return URL(string: "https://bytspot.app/plan/\(encoded)?t=\(encodedToken)")
    }

    /// De-duplicated, vocabulary-checked, and capped at the router's ceiling of
    /// twelve, so a list this client assembled can never be the reason a
    /// filled-in form comes back rejected. Ordered by the chip list rather
    /// than by the caller's selection, because a `Set` iterates arbitrarily
    /// and this order is stored and later printed back as "Still open".
    static func normalizedNeeds(_ needs: Set<String>) -> [String] {
        Array(selectableNeeds.filter(needs.contains).prefix(12))
    }

    /// Truncates to a UTF-16 budget without splitting a grapheme, matching what
    /// zod's `.max()` counts on the router.
    static func clamped(_ value: String, utf16Limit: Int) -> String {
        var result = value
        while result.utf16.count > utf16Limit && !result.isEmpty { result.removeLast() }
        return result
    }

    /// Named so the create sheet and the Plan detail cannot drift: the same
    /// sentence has to travel with the needs wherever they are shown.
    static let openNeedsFootnote = "Ask venues sends this Plan's time, place and group size to local businesses. Nothing is booked until you accept an offer."

    // MARK: - Prime Path display

    /// The fulfillment tier for a Prime Path candidate, matching the card atom
    /// accent contract: book → emerald, request → amber, details → neutral.
    static func candidateFulfillment(_ candidate: NativePrimePathCandidate) -> NativeDiscoverFulfillment {
        switch candidate.capability {
        case "book": return .book
        case "request": return .request
        default: return .details
        }
    }

    /// Human-readable seats line. Never lies about availability.
    static func seatsLabel(_ candidate: NativePrimePathCandidate) -> String {
        if !candidate.confirmableNow { return "Not available right now" }
        if candidate.seats <= 0 { return "Full" }
        return "\(candidate.seats) spot\(candidate.seats == 1 ? "" : "s") open"
    }

    /// Badge text for a discovered (B4c) candidate vs an attached item.
    static func sourceBadge(_ candidate: NativePrimePathCandidate) -> String {
        candidate.discovered == true ? "Suggestion" : "Your plan"
    }

    /// CTA label for Prime Path cards.
    static func primePathCTA(_ candidate: NativePrimePathCandidate) -> String {
        if candidate.discovered == true { return "Add to Plan" }
        switch candidate.capability {
        case "book": return "Book on Bytspot"
        case "request": return "Request"
        default: return "Details"
        }
    }

    static let placeFootnote = "Asking venues and nearby suggestions use this. Anyone with the invite link sees the area name."

    static let timeShortensLifeFootnote = "A Plan with a time stops waiting at that time. Without one it stays open for a week."

    /// A coffee hold tops out at eight seats, so a larger Plan cannot be met
    /// by that path in one ask. Said up front rather than clamped in silence.
    static func partySizeExceedsCoffeeNotice(_ partySize: Int) -> String? {
        guard partySize > 8 else { return nil }
        return "A coffee hold covers up to 8. A table for \(partySize) needs the spot's own say-so."
    }

    /// A short "when" line. Absent starts are printed as "When TBD" rather
    /// than the current date, because a Plan without a time is a real state.
    /// A Plan in another zone reads in that zone, with its abbreviation ("7:00 PM PDT").
    static func whenLabel(startsAt: String?, endsAt: String?, timeZone: TimeZone? = nil, device: TimeZone = .current) -> String {
        guard let starts = startsAt, let startsDate = ISO8601DateFormatter.partyControlDate(from: starts) else { return "When TBD" }
        let zone = timeZone ?? device
        let dayFormatter = DateFormatter(); dayFormatter.dateFormat = "EEE MMM d"; dayFormatter.timeZone = zone
        let timeFormatter = DateFormatter(); timeFormatter.dateFormat = "h:mm a"; timeFormatter.timeZone = zone
        let dayText = dayFormatter.string(from: startsDate)
        let startsText = timeFormatter.string(from: startsDate)
        let suffix = NativePlanTimeZone.suffix(timeZone, at: startsDate, device: device).map { " \($0)" } ?? ""
        if let ends = endsAt, let endsDate = ISO8601DateFormatter.partyControlDate(from: ends) {
            return "\(dayText) · \(startsText) - \(timeFormatter.string(from: endsDate))\(suffix)"
        }
        return "\(dayText) · \(startsText)\(suffix)"
    }
}

// MARK: - Discover Add to Plan

/// A frozen destination and create key survive retries. Reference attach is a
/// separate, at-most-once step: even a server error may follow a committed write.
@MainActor
final class NativeDiscoverAddToPlanModel: ObservableObject {
    enum Destination: Equatable {
        case existing(id: String, title: String)
        case newPlan
    }

    let selection: NativeDiscoverPlanSelection
    @Published var destination: Destination?
    @Published private(set) var plans: [NativePlan] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isSaving = false
    @Published private(set) var loadFailed = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var frozenDestination: Destination?
    @Published private(set) var referenceAttachStarted = false
    private var userID: String?
    private var generation = UUID()
    private var loadGeneration = UUID()
    private var creationKey = UUID().uuidString
    private var createdPlanID: String?

    init(selection: NativeDiscoverPlanSelection) { self.selection = selection }

    var allowsEdits: Bool { frozenDestination == nil && !isSaving }
    var canSubmit: Bool { selection.isValid && destination != nil && !isSaving && !referenceAttachStarted }

    static func isEditable(_ plan: NativePlan, userID: String?) -> Bool {
        ["proposed", "confirmed"].contains(plan.lifecycle) && NativePlanDisplay.canAddBookables(plan, userID: userID)
    }

    func bind(userID: String?) {
        guard self.userID != userID else { return }
        invalidate()
        self.userID = userID
        plans = []; destination = nil; frozenDestination = nil
        createdPlanID = nil; creationKey = UUID().uuidString
        referenceAttachStarted = false; errorMessage = nil; loadFailed = false
    }

    /// Invalidates work when the sheet disappears or credentials change. Keep
    /// retry identity and the at-most-once latch for the same member.
    func invalidate() {
        generation = UUID(); loadGeneration = UUID()
        isLoading = false; isSaving = false
    }

    func load(api: NativeDiscoverPlanAdding, userID: String, isCurrent: () -> Bool) async {
        guard isCurrent(), self.userID == userID else { return }
        let scope = generation
        let load = UUID(); loadGeneration = load
        isLoading = true; loadFailed = false
        do {
            let rows = try await api.list()
            guard isCurrent(), generation == scope, loadGeneration == load, !Task.isCancelled else { return }
            plans = rows.filter { Self.isEditable($0, userID: userID) }
            isLoading = false
        } catch {
            guard isCurrent(), generation == scope, loadGeneration == load, !Task.isCancelled else { return }
            isLoading = false; loadFailed = true
        }
    }

    /// Called only by the explicit confirmation button, never by a task on open.
    func save(api: NativeDiscoverPlanAdding, userID: String, isCurrent: () -> Bool) async -> String? {
        guard isCurrent(), self.userID == userID, canSubmit,
              let target = frozenDestination ?? destination else { return nil }
        frozenDestination = target
        isSaving = true; errorMessage = nil
        let scope = generation
        func current() -> Bool { isCurrent() && self.generation == scope && !Task.isCancelled }
        defer { if generation == scope { isSaving = false } }
        do {
            let planID: String
            switch target {
            case .existing(let id, _): planID = id
            case .newPlan:
                if let createdPlanID { planID = createdPlanID }
                else {
                    planID = try await api.create(selection.createRequest(idempotencyKey: creationKey))
                    guard current() else { return nil }
                    createdPlanID = planID
                    notifyChange(planID)
                }
                // createWithBookables is atomic. A matching retry returns the
                // same Plan, and cannot resurrect a deleted Plan or selection.
                if selection.offering != nil { return planID }
            }

            // Refresh ownership/lifecycle immediately before attaching; the
            // router repeats these checks in its write transaction.
            let plan = try await api.get(planID)
            guard current() else { return nil }
            guard Self.isEditable(plan, userID: userID) else {
                errorMessage = "This Plan is no longer editable by you. Close and choose another Plan."
                return nil
            }
            let request = selection.addRequest(planID: planID)
            if let offering = selection.offering {
                let matches = plan.items.filter {
                    NativePlanDisplay.selectedSourceIDs(in: [$0]).contains(offering.selection.id)
                }
                guard matches.count <= 1 else {
                    errorMessage = "This offering has multiple existing items. Open the Plan to resolve them before adding it."
                    return nil
                }
                if matches.contains(where: { $0.status == "cancelled" }) {
                    errorMessage = "This selection is in the Plan's cancelled history. Adding it cannot restore it."
                    return nil
                }
                if matches.isEmpty { _ = try await api.addBookables(request) }
            } else {
                // No source identity means no safe dedupe or read reconciliation.
                // Never infer success from another item with the same title.
                referenceAttachStarted = true
                try await api.attachReference(request)
            }
            guard current() else { return nil }
            notifyChange(planID)
            return planID
        } catch {
            guard current() else { return nil }
            if referenceAttachStarted {
                errorMessage = "The Reference may have been added. We won't send it again because that could duplicate it. Close and check the Plan before adding again."
                if case .existing(let id, _) = target { notifyChange(id) }
                else if let createdPlanID { notifyChange(createdPlanID) }
            } else if createdPlanID != nil {
                errorMessage = "Your Plan was created, but the selection wasn't sent yet. Retry to check the Plan and add it; no second Plan will be created."
            } else {
                errorMessage = "Couldn't verify the save. Retry uses the same destination and request, without reserving or paying. If you close, check Plans before starting again."
            }
            return nil
        }
    }

    private func notifyChange(_ planID: String) {
        NotificationCenter.default.post(name: .nativePlanDidChange, object: nil, userInfo: ["planId": planID])
    }
}

/// Reusable across all Discover capability cards. onAdded receives a Plan ID,
/// not a booking. If it opens detail, the caller should defer presentation until
/// this sheet's onDismiss. onSignIn similarly hands presentation to the caller.
@MainActor
struct NativeDiscoverAddToPlanSheet: View {
    let selection: NativeDiscoverPlanSelection
    @ObservedObject var sessionStore: BytspotSessionStore
    let onSignIn: () -> Void
    let onAdded: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: NativeDiscoverAddToPlanModel
    @State private var reloadGeneration = UUID()
    @State private var isVisible = false

    init(selection: NativeDiscoverPlanSelection, sessionStore: BytspotSessionStore,
         onSignIn: @escaping () -> Void, onAdded: @escaping (String) -> Void) {
        self.selection = selection
        self.sessionStore = sessionStore
        self.onSignIn = onSignIn
        self.onAdded = onAdded
        _model = StateObject(wrappedValue: NativeDiscoverAddToPlanModel(selection: selection))
    }

    private var signedIn: Bool {
        sessionStore.canAttachBearerToken && sessionStore.authenticatedUserID?.isEmpty == false
    }
    private var loadID: String { "\(sessionStore.authenticatedUserID ?? "signed-out"):\(reloadGeneration)" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Add to Plan").font(.title2.bold())
                    Spacer()
                    Button(model.allowsEdits ? "Cancel" : "Close") { dismiss() }
                        .frame(minWidth: 44, minHeight: 44).disabled(model.isSaving)
                }
                Text(selection.title).font(.headline)
                Text(selection.offering == nil
                     ? "Reference only. Saved as a title and category; nothing is requested, reserved or paid for."
                     : NativePlanDisplay.bookablesFootnote)
                    .font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                if !signedIn {
                    Text("Sign in to add to your Plans.")
                    Button("Sign in") { dismiss(); onSignIn() }.frame(minHeight: 44)
                } else if !selection.isValid {
                    Text("This selection needs a title and a valid category before it can be added.")
                        .foregroundColor(NativeTheme.orange)
                } else {
                    destinations
                    if let error = model.errorMessage {
                        Text(error).font(.subheadline).foregroundColor(NativeTheme.orange)
                    }
                }
            }
            .padding(20)
        }
        .foregroundColor(NativeTheme.textPrimary)
        .background(NativeDeepSpaceGround())
        .safeAreaInset(edge: .bottom) {
            if signedIn && selection.isValid {
                VStack(alignment: .leading, spacing: 8) {
                    if let target = model.frozenDestination ?? model.destination {
                        Text(confirmation(for: target)).font(.footnote).foregroundColor(NativeTheme.textSecondary)
                    }
                    Button(action: save) {
                        HStack {
                            if model.isSaving { ProgressView().tint(.black) }
                            Text(model.isSaving ? "Adding…" : model.referenceAttachStarted ? "Check Plan before adding again" :
                                 model.frozenDestination != nil ? "Retry same request" : model.destination == .newPlan ? "Create Plan & add" : "Add to selected Plan")
                                .font(.headline)
                        }
                        .foregroundColor(.black).frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain).disabled(!model.canSubmit)
                    .accessibilityIdentifier("native-discover-plan-confirm")
                }
                .padding(16).background(.ultraThinMaterial)
            }
        }
        .interactiveDismissDisabled(model.isSaving)
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false; model.invalidate() }
        .onChange(of: sessionStore.token) { _ in
            model.invalidate(); reloadGeneration = UUID()
        }
        .task(id: loadID) { await load() }
        .accessibilityIdentifier("native-discover-add-to-plan")
    }

    @ViewBuilder private var destinations: some View {
        Text("Your editable Plans").font(.headline)
        if model.isLoading { ProgressView("Loading Plans…") }
        if model.loadFailed {
            Text("Couldn't load Plans.").foregroundColor(NativeTheme.orange)
            Button("Retry loading Plans") { reloadGeneration = UUID() }
                .frame(minHeight: 44).disabled(model.isSaving)
        } else if !model.isLoading && model.plans.isEmpty {
            Text("No editable Plans yet. Create one with this selection.")
                .foregroundColor(NativeTheme.textSecondary)
        }
        ForEach(model.plans) { plan in
            destinationRow(.existing(id: plan.id, title: plan.title), title: plan.title,
                           subtitle: NativePlanDisplay.rowSubtitle(state: plan.state, readiness: plan.readiness))
        }
        destinationRow(.newPlan, title: "Create a new Plan", subtitle: "\(NativePlanDisplay.clamped(selection.referenceTitle, utf16Limit: 80)) · When TBD")
    }

    private func destinationRow(_ target: NativeDiscoverAddToPlanModel.Destination, title: String, subtitle: String) -> some View {
        Button { model.destination = target } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.footnote).foregroundColor(NativeTheme.textSecondary)
                }
                Spacer()
                Image(systemName: model.destination == target ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(NativeTheme.textPrimary)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(12).background(planRowBackground)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain).disabled(!model.allowsEdits)
        .accessibilityAddTraits(model.destination == target ? .isSelected : [])
    }

    private func confirmation(for target: NativeDiscoverAddToPlanModel.Destination) -> String {
        switch target {
        case .existing(_, let title): return "Add this selection to “\(title)”?"
        case .newPlan: return "Create a Plan with this selection? The time stays TBD."
        }
    }

    @MainActor private func load() async {
        model.bind(userID: signedIn ? sessionStore.authenticatedUserID : nil)
        guard signedIn, let userID = sessionStore.authenticatedUserID, let credential = sessionStore.token else { return }
        // Freeze the credential for this operation: never obtain another user's
        // bearer from a provider after an await. Never persist or log it.
        let api = NativePlanAPI(client: BytspotAPIClient(tokenProvider: { credential }))
        await model.load(api: api, userID: userID, isCurrent: {
            sessionStore.canAttachBearerToken && sessionStore.authenticatedUserID == userID && sessionStore.token == credential
        })
    }

    @MainActor private func save() {
        guard signedIn, let userID = sessionStore.authenticatedUserID, let credential = sessionStore.token else { return }
        let api = NativePlanAPI(client: BytspotAPIClient(tokenProvider: { credential }))
        Task { @MainActor in
            let current = { isVisible && sessionStore.canAttachBearerToken && sessionStore.authenticatedUserID == userID && sessionStore.token == credential }
            if let planID = await model.save(api: api, userID: userID, isCurrent: current), current() {
                onAdded(planID)
                dismiss()
            }
        }
    }
}

private let planRowBackground = Color.white.opacity(0.06)

private struct NativePlanAvatar: View {
    let initial: String
    let index: Int
    var isOverflow = false
    private static let colors = [NativeTheme.cyan, NativeTheme.purple, NativeTheme.pink, NativeTheme.orange]
    @ScaledMetric(relativeTo: .footnote) private var scaled: CGFloat = 30
    private var size: CGFloat { min(scaled, 44) }

    var body: some View {
        Text(initial)
            .font(.system(size: size * 0.42, weight: .black)).foregroundColor(.white)
            .lineLimit(1).minimumScaleFactor(0.6)
            .frame(width: size, height: size)
            .background(Circle().fill(isOverflow ? Color(white: 0.3) : Self.colors[index % Self.colors.count]))
            .overlay(Circle().stroke(NativeTheme.panel, lineWidth: 2))
            .accessibilityHidden(true)
    }
}

private struct NativePlanBookableSelectionRows: View {
    @Binding var draft: NativePlanBookableDraft
    var allowsRemoval = true

    var body: some View {
        ForEach(draft.offerings, id: \.selection.id) { offering in
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(offering.title).font(.headline).foregroundColor(NativeTheme.textPrimary)
                    Text("\(NativePlanDisplay.unbookedLabel) · \(NativePlanDisplay.capabilityLabel(offering.capability))")
                        .font(.footnote).foregroundColor(NativeTheme.textSecondary)
                }
                Spacer(minLength: 0)
                if allowsRemoval {
                    Button(action: { draft.remove(offering.selection.id) }) {
                        Image(systemName: "minus.circle").frame(width: 44, height: 44)
                    }
                    .foregroundColor(NativeTheme.textSecondary)
                    .accessibilityLabel("Remove \(offering.title)")
                    .accessibilityIdentifier("native-plan-bookable-remove-\(offering.selection.id)")
                }
            }
            .padding(12).background(planRowBackground)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

/// The SAME category/offering picker stages create-draft selections and adds
/// to existing plans. Only its explicit Add to Plan action can perform a write.
private struct NativePlanBookablesPickerSheet: View {
    @ObservedObject var sessionStore: BytspotSessionStore
    let planID: String?
    let existingSourceIDs: Set<String>
    let plan: NativeWindowAskPlanChoice?
    let planPlace: NativePlanPlace?
    let onSelected: (NativePlanBookableDraft) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: NativePlanBookableDraft
    @State private var category = BookableDomainID.coffee.rawValue
    @State private var retryGeneration = UUID()
    @State private var catalog = NativePlanBookableLoadState()
    @State private var submission = NativePlanWriteDraft()
    @State private var errorMessage: String?
    @State private var businesses: [NativeWindowListing] = []
    @State private var asking: NativeWindowListing?

    init(sessionStore: BytspotSessionStore, initialDraft: NativePlanBookableDraft = .init(),
         planID: String? = nil, existingSourceIDs: Set<String> = [],
         plan: NativeWindowAskPlanChoice? = nil, planPlace: NativePlanPlace? = nil,
         onSelected: @escaping (NativePlanBookableDraft) -> Void) {
        self.sessionStore = sessionStore
        self.planID = planID
        self.existingSourceIDs = existingSourceIDs
        self.plan = plan
        self.planPlace = planPlace
        self.onSelected = onSelected
        _draft = State(initialValue: initialDraft)
    }

    private var loadID: String { "\(category):\(retryGeneration)" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Add Bookables").font(.title2.bold()).foregroundColor(NativeTheme.textPrimary)
                    Spacer()
                    Button(submission.allowsEdits ? "Cancel" : "Close") { dismiss() }
                        .frame(minWidth: 44, minHeight: 44).disabled(submission.isSaving)
                }
                Text(NativePlanDisplay.bookablesFootnote).font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Selected · \(draft.offerings.count)/\(NativePlanBookableDraft.limit)")
                        .font(.headline).foregroundColor(NativeTheme.textPrimary)
                    NativePlanBookableSelectionRows(draft: $draft, allowsRemoval: submission.allowsEdits)
                    categoryRail
                    catalogContent
                }
                .disabled(!submission.allowsEdits)
                businessesSection
                if let errorMessage {
                    Text(errorMessage).font(.subheadline).foregroundColor(NativeTheme.orange)
                }
            }
            .padding(20)
        }
        .background(NativeDeepSpaceGround())
        .safeAreaInset(edge: .bottom) {
            Button(action: save) {
                Text(submission.isSaving ? "Saving…" : !submission.allowsEdits ? "Retry same selections" : planID == nil ? "Done" : "Add to Plan")
                    .font(.headline).foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(NativeTheme.purple)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(submission.isSaving || (planID != nil && draft.offerings.isEmpty))
            .padding(16).background(.ultraThinMaterial)
            .accessibilityIdentifier("native-plan-bookables-done")
        }
        .interactiveDismissDisabled(submission.isSaving)
        .task(id: loadID) { await loadCategory() }
        .task(id: loadID) { await loadBusinesses() }
        .sheet(item: $asking) { listing in
            NativeWindowAskSheet(listing: listing, windows: windowsAPI(), demand: demandAPI(), fixedPlan: plan)
        }
        .accessibilityIdentifier("native-plan-bookables-picker")
    }

    private var categoryRail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(NativePlanBookableCategories.bookables) { item in
                    let selected = category == item.id
                    Button(action: { nativeImpactLight(); category = item.id }) {
                        Label(item.title, systemImage: item.icon)
                            .font(.footnote.bold()).lineLimit(1).fixedSize()
                            .foregroundColor(selected ? .black : NativeTheme.textPrimary)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(Capsule(style: .continuous).fill(selected ? NativeTheme.cyan : Color.white.opacity(0.06)))
                            .overlay(Capsule(style: .continuous).stroke(selected ? Color.white.opacity(0.25) : NativePolish.softBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("native-plan-bookables-category-\(item.id)")
                }
            }
            .padding(.vertical, 2)
        }
        .accessibilityIdentifier("native-plan-bookables-category")
    }

    /// Local businesses that take asks in this category, near the Plan.
    @ViewBuilder private var businessesSection: some View {
        if planID == nil {
            Text(NativePlanDisplay.businessesAfterSaveNote)
                .font(.footnote).foregroundColor(NativeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if planPlace == nil {
            Text(NativePlanDisplay.businessesNeedPlaceNote)
                .font(.footnote).foregroundColor(NativeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if !businesses.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Ask a local business").font(.headline).foregroundColor(NativeTheme.textPrimary)
                Text(NativePlanDisplay.businessesFootnote)
                    .font(.footnote).foregroundColor(NativeTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(businesses) { listing in
                            NativeWindowListingCard(listing: listing) { asking = listing }
                        }
                    }
                }
            }
            .accessibilityIdentifier("native-plan-bookables-businesses")
        }
    }

    @ViewBuilder private var catalogContent: some View {
        if catalog.isLoading {
            ProgressView("Loading Bookables…").tint(NativeTheme.textSecondary)
        } else if catalog.failed {
            Text("Couldn't load Bookables. Please try again.")
                .font(.subheadline).foregroundColor(NativeTheme.orange)
            Button("Retry loading") { retryGeneration = UUID() }.frame(minHeight: 44)
        } else if catalog.offerings.isEmpty {
            Text("No offerings in this category yet. You can choose another category or create your Plan without Bookables.")
                .font(.subheadline).foregroundColor(NativeTheme.textSecondary)
        } else {
            ForEach(catalog.offerings, id: \.selection.id) { offering in
                Button(action: { draft.toggle(offering) }) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(offering.title).font(.headline).foregroundColor(NativeTheme.textPrimary)
                            if let subtitle = offering.subtitle {
                                Text(subtitle).font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                            }
                            Text("\(NativePlanDisplay.unbookedLabel) · \(NativePlanDisplay.capabilityLabel(offering.capability))")
                                .font(.footnote).foregroundColor(NativeTheme.textSecondary)
                        }
                        Spacer(minLength: 0)
                        if existingSourceIDs.contains(offering.selection.id) {
                            Text("In Plan").font(.footnote).foregroundColor(NativeTheme.textSecondary)
                        } else {
                            Image(systemName: draft.contains(offering) ? "checkmark.circle.fill" : "plus.circle")
                                .foregroundColor(NativeTheme.purple)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(12).background(planRowBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(existingSourceIDs.contains(offering.selection.id) || (!draft.contains(offering) && draft.offerings.count >= NativePlanBookableDraft.limit))
                .accessibilityAddTraits(draft.contains(offering) ? .isSelected : [])
                .accessibilityIdentifier("native-plan-bookable-\(offering.selection.id)")
            }
        }
    }

    private func api() -> NativePlanAPI {
        NativePlanAPI(client: BytspotAPIClient(tokenProvider: { [weak sessionStore] in sessionStore?.token }))
    }

    private func windowsAPI() -> NativeWindowAsking { NativeWindowAskAPI(client: api().client) }
    private func demandAPI() -> NativePlanDemandAsking { NativePlanDemandAPI(client: api().client) }

    private func loadBusinesses() async {
        let requestedCategory = category
        businesses = []
        guard planID != nil, let planPlace, sessionStore.canAttachBearerToken else { return }
        let near = NativeLocationCoordinate(latitude: planPlace.latitude, longitude: planPlace.longitude, isFallback: false)
        // A rail that fails to load is absent, not an error: the Plan still works.
        guard let found = try? await windowsAPI().listings(near: near, domain: requestedCategory),
              !Task.isCancelled, category == requestedCategory else { return }
        businesses = found.filter(\.takesAsks)
    }

    private func loadCategory() async {
        let requestedCategory = category
        let generation = catalog.begin()
        do {
            guard sessionStore.canAttachBearerToken else { throw BytspotAPIClient.APIError.invalidResponse }
            let rows = try await api().bookables(category: requestedCategory)
            guard !Task.isCancelled, category == requestedCategory else { return }
            catalog.finish(rows, generation: generation)
        } catch {
            guard !Task.isCancelled, category == requestedCategory else { return }
            catalog.finish(nil, generation: generation)
        }
    }

    private func save() {
        guard let planID else { onSelected(draft); dismiss(); return }
        guard sessionStore.canAttachBearerToken else { errorMessage = "Sign in to update this Plan."; return }
        guard !draft.offerings.isEmpty,
              let request = submission.begin(NativePlanContract.addRequest(planID: planID, selections: draft.selections)) else { return }
        Task {
            defer { submission.finish() }
            do {
                // Revalidate a plan that may have become terminal while browsing.
                // The mutation must also enforce ownership/lifecycle atomically.
                let current = try await api().get(planID)
                guard NativePlanDisplay.canAddBookables(current, userID: sessionStore.authenticatedUserID) else {
                    errorMessage = "Only the creator can add to a mutable Plan. Close to refresh this Plan."
                    return
                }
                // A lost success response can be reconciled without another
                // mutation when all source references are already on the Plan.
                let attached = NativePlanDisplay.selectedSourceIDs(in: current.items)
                if !draft.selections.allSatisfy({ attached.contains($0.id) }) {
                    _ = try await api().addBookables(request)
                }
                onSelected(draft)
                dismiss()
            } catch {
                errorMessage = "Couldn't verify the save. Retry sends the same selections, without booking anything. If you close, refresh the Plan before adding again."
            }
        }
    }
}

/// The Plans surface. The caller can see their plans, confirm or cancel the
/// ones they own, and respond to the ones they're invited to. Phase 2 adds the
/// surface that produces a Plan in the first place. Discover can add canonical
/// Bookables or plain References through NativeDiscoverAddToPlanSheet without
/// invoking the separate reservation or payment paths.
struct NativePlansPanel: View {
    @ObservedObject var sessionStore: BytspotSessionStore
    /// When set, a still-open need in a Plan becomes a one-tap route to the
    /// surface that can fill it. Left nil in the Profile sheet, where a tab
    /// switch underneath a sheet has nowhere to land.
    var onOpenNeed: ((String) -> Void)? = nil
    /// When true, the tab offers quick-start ideas above the list. Off in the
    /// Profile sheet, which is a viewer, not a starting surface.
    var showsSuggestions: Bool = false
    /// The Plan tab owns creation. In the Profile sheet this is a read view of
    /// the plans you're part of, so it drops the create surface and points at
    /// the tab instead - one home for starting a Plan, not two.
    var showsCreate: Bool = true
    @State private var plans: [NativePlan] = []
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var reloadGeneration = UUID()
    @State private var selectedPlanID: String?
    @State private var showCreate = false
    @State private var planToDelete: NativePlan?
    @State private var deletingPlanID: String?
    @State private var deletionError: String?
    /// Held until the create sheet has finished dismissing. Assigning
    /// `selectedPlanID` while that sheet is still on screen asks one host to
    /// present a second sheet mid-teardown, which UIKit drops rather than
    /// queues - the detail would never open, and the id would be left set so
    /// the row for that Plan could no longer be tapped.
    @State private var pendingCreatedPlanID: String?
    /// The idea a caller tapped, prefilled into the create sheet and cleared
    /// once it closes so a plain "Start a Plan" opens empty.
    @State private var pendingTemplate: NativePlanDisplay.PlanTemplate?

    var body: some View {
        planList
        .alert("Delete Plan?", isPresented: Binding(
            get: { planToDelete != nil }, set: { if !$0 { planToDelete = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let plan = planToDelete { Task { await deletePlan(plan) } }
            }
            Button("Keep Plan", role: .cancel) { planToDelete = nil }
        } message: {
            Text("This removes the Plan for everyone and disables its invite link. Plans with bookings, pending reservations or payments in progress cannot be deleted.")
        }
        .alert("Couldn't delete Plan", isPresented: Binding(
            get: { deletionError != nil }, set: { if !$0 { deletionError = nil } }
        )) {
            Button("OK", role: .cancel) { deletionError = nil }
        } message: { Text(deletionError ?? "Try again.") }
    }

    @ViewBuilder private var planList: some View {
        if #available(iOS 16.0, *) {
            listContent.scrollContentBackground(.hidden)
        } else {
            listContent
        }
    }

    private var listContent: some View {
        List {
            Group {
            if !sessionStore.canAttachBearerToken {
                Text("Sign in to see your plans.").font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
            } else if isLoading && plans.isEmpty {
                ProgressView().tint(NativeTheme.textSecondary)
            } else {
                // The CTA sits above every other state, so a list that failed
                // to load still leaves the caller able to start a Plan. The
                // Profile viewer has no CTA and points at the tab instead.
                if showsCreate {
                    startPlanButton
                    if showsSuggestions { suggestionsRail }
                } else {
                    savedPlansNote
                }
                if let message = errorMessage, plans.isEmpty {
                    Text(message).font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.orange)
                } else if plans.isEmpty {
                    NativePlansEmptyState(showsCreate: showsCreate)
                }
                ForEach(plans) { plan in
                    if NativePlanDisplay.canDelete(plan, userID: sessionStore.authenticatedUserID) {
                        planRow(plan)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) { requestDelete(plan) } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                // List swipe buttons must not inherit the row's
                                // plain style (or a presenting surface's style).
                                .buttonStyle(.automatic)
                                .disabled(deletingPlanID != nil)
                                .accessibilityIdentifier("native-plan-delete-\(plan.id)")
                            }
                            .accessibilityAction(named: Text("Delete Plan")) { requestDelete(plan) }
                    } else {
                        planRow(plan)
                    }
                }
            }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .background(Color.clear)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .task(id: sessionStore.authenticatedUserID) { await reload() }
        .refreshable { await reload() }
        // The join sheet seats a link holder while this list is already loaded;
        // reload so the newly joined Plan is present when the sheet dismisses.
        .onReceive(NotificationCenter.default.publisher(for: .nativePlanDidJoin)) { _ in
            Task { await reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nativePlanDidChange)) { _ in
            Task { await reload() }
        }
        .sheet(item: Binding<PlanSheetID?>(
            get: { selectedPlanID.map(PlanSheetID.init) },
            set: { selectedPlanID = $0?.id }
        )) { sheet in
            NativePlanDetailSheet(planID: sheet.id, sessionStore: sessionStore, onChanged: { Task { await reload() } }, onOpenNeed: onOpenNeed)
        }
        .sheet(isPresented: $showCreate, onDismiss: {
            // Drained after the create sheet is fully gone, so the detail
            // presents against a free host. A new Plan therefore opens
            // straight into its own detail and the attach paths are one tap
            // from the thing the caller just made.
            if let planID = pendingCreatedPlanID {
                pendingCreatedPlanID = nil
                selectedPlanID = planID
            }
            pendingTemplate = nil
        }) {
            NativePlanCreateSheet(sessionStore: sessionStore, template: pendingTemplate, onCreated: { planID in
                pendingCreatedPlanID = planID
                Task { await reload() }
            })
        }
    }

    // The Profile viewer lists the plans you're part of and opens each one,
    // but starting and shaping a Plan happens in the tab. This one honest line
    // says where, so the read view is not read as a dead end.
    private var savedPlansNote: some View {
        Text("Plans you've created or joined. Swipe left to delete your Plans without bookings, pending reservations or payments. Use Start Plan to make a new one.")
            .font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
    }

    @ViewBuilder private var startPlanButton: some View {
        // "Start a Plan" is a promise Bytspot keeps entirely on its own side:
        // it writes a Plan row. It is deliberately not a settlement verb.
        // The pending id is cleared on the way in, not only on the way out: a
        // create that lands after its sheet was dismissed has no drain to run,
        // and a stale id left behind would open that earlier Plan unprompted
        // the next time this sheet is closed.
        Button(action: { pendingCreatedPlanID = nil; pendingTemplate = nil; showCreate = true }) {
            HStack(spacing: 6) {
                Image(systemName: "plus.circle.fill").font(.system(size: 13, weight: .black))
                Text("Start a Plan").font(.system(size: 14, weight: .black))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(NativeTheme.purple)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("native-plan-start")
    }

    // Quick-start ideas. Tapping one opens the create sheet prefilled; the
    // footnote says plainly that an idea is a starting point, not a Plan
    // Bytspot made or a promise it filled the needs.
    @ViewBuilder private var suggestionsRail: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("QUICK IDEAS").font(.system(size: 11, weight: .black)).foregroundColor(NativeTheme.textTertiary).tracking(1.2)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(NativePlanDisplay.planTemplates) { template in
                        Button(action: { pendingCreatedPlanID = nil; pendingTemplate = template; showCreate = true }) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(template.title).font(.system(size: 13, weight: .black)).foregroundColor(NativeTheme.textPrimary)
                                Text(template.needsSummary).font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
                            }
                            .padding(12)
                            .frame(width: 150, alignment: .leading)
                            .background(planRowBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("native-plan-idea-\(template.id)")
                    }
                }
            }
            Text("A starting point - you edit everything before it's a Plan.")
                .font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textTertiary)
        }
    }

    private func planRow(_ plan: NativePlan) -> some View {
        Button(action: { selectedPlanID = plan.id }) {
            NativePlanListRow(plan: plan)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("native-plan-row-\(plan.id)")
        .disabled(deletingPlanID != nil)
    }

    private func requestDelete(_ plan: NativePlan) {
        guard deletingPlanID == nil, sessionStore.canAttachBearerToken,
              NativePlanDisplay.canDelete(plan, userID: sessionStore.authenticatedUserID) else { return }
        planToDelete = plan
    }

    private func deletePlan(_ plan: NativePlan) async {
        guard deletingPlanID == nil, sessionStore.canAttachBearerToken,
              NativePlanDisplay.canDelete(plan, userID: sessionStore.authenticatedUserID) else { return }
        deletingPlanID = plan.id
        planToDelete = nil
        defer { deletingPlanID = nil }
        do {
            let client = BytspotAPIClient(tokenProvider: { [weak sessionStore] in sessionStore?.token })
            try await NativePlanAPI(client: client).delete(plan.id)
            plans.removeAll { $0.id == plan.id }
            await reload()
        } catch {
            // The server rechecks bookings: a stale swipe must never delete one.
            deletionError = "The Plan may now have a booking, pending reservation or payment, or the connection failed. Pull to refresh and try again if Delete is still available."
            await reload()
        }
    }

    private func reload() async {
        let generation = UUID()
        reloadGeneration = generation
        guard sessionStore.canAttachBearerToken else { plans = []; isLoading = false; return }
        let userID = sessionStore.authenticatedUserID
        isLoading = true
        defer { if reloadGeneration == generation { isLoading = false } }
        do {
            let client = BytspotAPIClient(tokenProvider: { [weak sessionStore] in sessionStore?.token })
            let loaded = try await NativePlanAPI(client: client).list()
            // A pre-delete refresh or prior account must not restore stale rows
            // or stale canDelete permissions over a more recent response.
            guard !Task.isCancelled, reloadGeneration == generation,
                  sessionStore.authenticatedUserID == userID else { return }
            plans = loaded
            errorMessage = nil
            let snapshot = loaded
            let api = client
            let store = sessionStore
            let stillSignedIn = { [weak store] in
                store?.canAttachBearerToken == true && store?.authenticatedUserID == userID
            }
            Task { @MainActor in
                guard stillSignedIn() else { return }
                await BytspotPlanSurfaceSync.apply(plans: snapshot, client: api, selfUserID: userID, stillCurrent: stillSignedIn)
            }
        } catch {
            guard !Task.isCancelled, reloadGeneration == generation,
                  sessionStore.authenticatedUserID == userID else { return }
            errorMessage = "Couldn't load your plans. Pull to refresh."
        }
    }
}

private struct PlanSheetID: Identifiable { let id: String }

private struct NativePlansEmptyState: View {
    // In the Profile viewer there is no Start button on this screen, so the
    // copy sends the caller to the tab instead of to a button that isn't here.
    var showsCreate: Bool = true
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No plans yet.").font(.system(size: 15, weight: .black)).foregroundColor(NativeTheme.textPrimary)
            Text(showsCreate
                 ? "A Plan holds who's coming and what you still need, in one place. Start one and it lands here."
                 : "A Plan holds who's coming and what you still need, in one place. Use Start Plan in the tab bar and it lands here.")
                .font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
        }
    }
}

private struct NativePlanListRow: View {
    let plan: NativePlan

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(plan.title).font(.system(size: 15, weight: .black)).foregroundColor(NativeTheme.textPrimary)
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .black)).foregroundColor(NativeTheme.textTertiary)
            }
            Text(NativePlanDisplay.whenLabel(startsAt: plan.startsAt, endsAt: plan.endsAt, timeZone: NativePlanTimeZone.zone(plan.timeZone)))
                .font(.system(size: 12, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
            // Status and readiness are printed together; a bare "Confirmed"
            // never appears, because a confirmed Plan is only the creator's
            // decision, not the crew's.
            Text(NativePlanDisplay.rowSubtitle(state: plan.state, readiness: plan.readiness))
                .font(.system(size: 12, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
        }
        .padding(12)
        .background(planRowBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// "I booked it": when the guest says they booked a listed place with
/// OpenTable or Resy. Only a note on their Plan; Bytspot books nothing.
private struct NativePlanGuestBookingSheet: View {
    let title: String
    let provider: String
    let onSave: (Date?) -> Void
    @State private var when: Date
    @Environment(\.dismiss) private var dismiss

    init(title: String, provider: String, suggested: Date, onSave: @escaping (Date?) -> Void) {
        self.title = title
        self.provider = provider
        self.onSave = onSave
        _when = State(initialValue: suggested)
    }

    var body: some View {
        NavigationView {
            Form {
                Section(footer: Text("This notes it on your Plan. Your booking stays with \(provider).")) {
                    DatePicker("Booked for", selection: $when)
                }
                Section {
                    Button("Save") { onSave(when) }.accessibilityIdentifier("native-plan-guest-booking-save")
                    Button("Save without a time") { onSave(nil) }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .environment(\.nativeDeepSpaceGroundDrawn, false)
        .preferredColorScheme(.dark)
    }
}

struct NativePlanDetailSheet: View {
    let planID: String
    @ObservedObject var sessionStore: BytspotSessionStore
    let onChanged: () -> Void
    var onOpenNeed: ((String) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var plan: NativePlan?
    @State private var errorMessage: String?
    @State private var busy = false
    @State private var showCoffeeAttach = false
    @State private var suggestedCoffeeSpotID: String?
    @State private var showBookables = false
    @State private var showInvite = false
    /// Shared by the invite picker and the People-list name book.
    @State private var connectionsState = NativePlanConnectionsState()
    private var connections: [NativePlanConnection] {
        connectionsState.rows(for: sessionStore.canAttachBearerToken ? sessionStore.authenticatedUserID : nil)
    }
    /// C3: Prime Path ranked candidates, loaded after the Plan to avoid
    /// blocking the initial render.
    @State private var primePathNeeds: [NativePrimePathNeed] = []
    /// Asking venues to fill the gaps this Plan still has.
    @State private var demandState = NativePlanDemandState()
    /// Whether the Plan actually works. Nil until the answer arrives, and nil
    /// again if it cannot be fetched — an unanswered question shows nothing
    /// rather than a reassuring blank.
    @State private var feasibility: NativePlanFeasibility?
    /// The suggested timeline. Cleared on reload like the Quick check.
    @State private var itinerary: NativePlanItinerary?
    /// Photo, hours at the stop's time and how to book each place. Info only.
    @State private var stopDetails: NativePlanStopDetails?
    /// The member's own flights, and friends' shared ones.
    @State private var flights: NativePlanFlights?
    @State private var showAddFlight = false
    /// Typical summaries for stops that already name a venue. Info only.
    @State private var bestTimeSummaries: [String: String] = [:]
    /// Identifies the newest reload so an older one that finishes later is
    /// discarded instead of overwriting it.
    @State private var loadGeneration = UUID()
    /// The ask whose offers are open, if any.
    @State private var showingOffers: NativePlanDemandAsk?
    /// The item whose OpenTable or Resy page the creator just left for, so
    /// coming back can ask whether they booked it.
    @State private var leftForTableBooking: NativePlan.Item?
    @State private var askDidBook: NativePlan.Item?
    @State private var recordingBooking: NativePlan.Item?
    @State private var safetyAction: NativeSafetyAction?
    @State private var hiddenMembers = NativeSafetyHiddenSet()
    @State private var showEdit = false
    @State private var partyPass: NativePlanPartyPassTarget?
    @State private var showBookingRequest = false
    @State private var changingRequest: NativePlanChangingRequest?
    @State private var cancellingBooking: NativePlan.Item?
    @State private var removingItem: NativePlan.Item?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var stopMarkSize: CGFloat = 30

    private var isCreator: Bool { plan?.creatorUserId == sessionStore.authenticatedUserID }

    /// Overlapping initials and honest attendance, as on the Plan card people see first.
    private func peopleStrip(_ plan: NativePlan) -> some View {
        let seats = hiddenMembers.visible(NativePlanDisplay.visibleParticipants(plan.participants), id: \.userId)
        let summary = NativePlanDisplay.companionSummary(plan.participants, selfUserId: sessionStore.authenticatedUserID, connections: connections)
            ?? NativePlanDisplay.peopleSummary(plan.participants)
        return stack(alignment: .leading) {
            HStack(spacing: -8) {
                ForEach(Array(seats.prefix(4).enumerated()), id: \.element.userId) { index, seat in
                    let name = NativePlanDisplay.participantDisplayName(seat, selfUserId: sessionStore.authenticatedUserID, connections: connections)
                    NativePlanAvatar(initial: avatarInitial(seat, name: name), index: index)
                }
                if seats.count > 4 {
                    NativePlanAvatar(initial: "+\(seats.count - 4)", index: 4, isOverflow: true)
                }
            }
            Text(summary)
                .font(.subheadline.weight(.semibold)).foregroundColor(NativeTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
        .accessibilityIdentifier("native-plan-people-strip")
    }

    private var header: some View {
        HStack {
            if plan == nil {
                Text("Plan").font(.title2.weight(.black)).foregroundColor(NativeTheme.textPrimary)
            }
            Spacer()
            Button(action: { dismiss() }) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 24, weight: .bold)).foregroundColor(NativeTheme.textSecondary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close")
        }
    }

    private var isLive: Bool {
        guard let plan else { return false }
        return plan.lifecycle != "cancelled" && plan.state != "expired" && plan.state != "completed"
    }

    /// The Plan at a glance: what, when, who, and the stops in order. Details
    /// and controls for each part stay below.
    private func planCard(_ plan: NativePlan) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text(NativePlanDisplay.stateLabel(plan.state).uppercased())
                    .font(.caption2.weight(.black)).tracking(1.2).foregroundColor(NativeTheme.cyan)
                Text(plan.title).font(.title2.weight(.black)).foregroundColor(NativeTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text([NativePlanDisplay.whenLabel(startsAt: plan.startsAt, endsAt: plan.endsAt, timeZone: NativePlanTimeZone.zone(plan.timeZone)), plan.areaLabel].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline.weight(.semibold)).foregroundColor(NativeTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                peopleStrip(plan).padding(.top, 8)
            }
            stops(plan)
            cardActions(plan)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativePolish.glassSurface)
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(NativeTheme.cyan.opacity(0.22), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-plan-card")
    }

    @ViewBuilder private func stops(_ plan: NativePlan) -> some View {
        if plan.items.isEmpty {
            Text(NativePlanDisplay.emptyStopsLabel(isCreator: isCreator))
                .font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("native-plan-stops-empty")
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(plan.items.enumerated()), id: \.element.id) { index, item in
                    stopRow(item, number: index + 1, isLast: index == plan.items.count - 1)
                }
            }
            .accessibilityIdentifier("native-plan-stops")
        }
    }

    private func stopRow(_ item: NativePlan.Item, number: Int, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                Text("\(number)").font(.subheadline.weight(.black)).foregroundColor(NativeTheme.cyan)
                    .frame(width: stopMarkSize, height: stopMarkSize)
                    .background(Circle().fill(NativeTheme.cyan.opacity(0.12)))
                    .overlay(Circle().stroke(NativeTheme.cyan.opacity(0.7), lineWidth: 1.5))
                if !isLast {
                    Rectangle().fill(NativeTheme.cyan.opacity(0.35)).frame(width: 1.5).frame(maxHeight: .infinity)
                }
            }
            let details = stopDetails?.byItem[item.id]
            let facts = NativePlanDisplay.stopFacts(details, timeZone: stopDetails?.timeZone)
            let booking = NativePlanDisplay.stopBooking(item, details: details)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.body.weight(.bold)).foregroundColor(NativeTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(NativePlanDisplay.stopDetail(item)).font(.footnote.weight(.semibold)).foregroundColor(NativeTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let facts {
                            Text(facts).font(.footnote.weight(.semibold)).foregroundColor(NativeTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("native-plan-stop-facts-\(item.id)")
                        }
                    }
                    Spacer(minLength: 0)
                    if let photo = details?.photoUrl.flatMap(NativeVenueDetailsDTO.safeHTTPSURL) {
                        AsyncImage(url: photo, transaction: Transaction(animation: nil)) { phase in
                            if let image = phase.image { image.resizable().scaledToFill() } else { Color.white.opacity(0.06) }
                        }
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityHidden(true)
                    }
                }
                if let booking {
                    Button { openTableBooking(item) } label: {
                        Text(booking.isProvider ? "\(booking.title) · outside Bytspot ↗" : "\(booking.title) ↗")
                            .font(.footnote.weight(.bold)).foregroundColor(NativeTheme.cyan)
                            .frame(minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("native-plan-stop-book-\(item.id)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 3)
            .padding(.bottom, isLast ? 0 : 20)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(number): \(item.title), \(NativePlanDisplay.stopDetail(item))")
        .accessibilityIdentifier("native-plan-stop-\(item.id)")
    }

    @ViewBuilder private func cardActions(_ plan: NativePlan) -> some View {
        if isCreator && NativePlanDisplay.canAddBookables(plan, userID: sessionStore.authenticatedUserID) {
            stack {
                Button(action: { inviteByText(for: plan) }) {
                    Label("Share invite link", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.bold)).foregroundColor(.black)
                        .multilineTextAlignment(.center).lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.8).padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 16 : 10).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Capsule().fill(NativeTheme.cyan))
                }
                .buttonStyle(.plain)
                .disabled(busy || plan.joinToken?.isEmpty != false)
                .opacity(plan.joinToken?.isEmpty != false ? 0.5 : 1)
                .accessibilityIdentifier("native-plan-share-invite")
                Button(action: { showBookables = true }) {
                    Label("Add to plan", systemImage: "plus")
                        .font(.subheadline.weight(.bold)).foregroundColor(NativeTheme.textPrimary)
                        .multilineTextAlignment(.center).lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.8).padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 16 : 10).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Capsule().fill(planRowBackground))
                        .overlay(Capsule().stroke(NativeTheme.cyan.opacity(0.35), lineWidth: 1))
                }
                .buttonStyle(.plain).disabled(busy)
                .accessibilityIdentifier("native-plan-add-bookables")
            }
        } else if !isCreator && isLive {
            let own = plan.participants.first { $0.userId == sessionStore.authenticatedUserID }?.status
            VStack(alignment: .leading, spacing: 10) {
                Text("Are you in?").font(.subheadline.weight(.bold)).foregroundColor(NativeTheme.textPrimary)
                stack {
                    responseButton("Going", value: "accepted", current: own)
                    responseButton("Maybe", value: "maybe", current: own)
                    responseButton("Can't go", value: "declined", current: own)
                }
            }
        }
    }

    /// Side by side normally; stacked at accessibility text sizes.
    @ViewBuilder private func stack<Content: View>(alignment: HorizontalAlignment = .center, @ViewBuilder _ content: () -> Content) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: alignment, spacing: 10) { content() }
        } else {
            HStack(spacing: 10) { content() }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let plan { content(for: plan) } else if let errorMessage {
                    Text(errorMessage).font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.orange)
                } else {
                    ProgressView().tint(NativeTheme.textSecondary)
                }
            }
            .padding(20)
        }
        .background(NativeDeepSpaceGround())
        .interactiveDismissDisabled(busy)
        .disabled(busy)
        .accessibilityIdentifier("native-plan-detail-\(planID)")
        .nativeSafetyActions($safetyAction, hidden: $hiddenMembers, sessionStore: sessionStore)
        .task { await reload() }
        // Do not wait for Plan/Prime Path requests before loading invite targets.
        .task(id: sessionStore.authenticatedUserID) { await loadConnections() }
        .onChange(of: sessionStore.authenticatedUserID) { _ in showInvite = false }
        .sheet(isPresented: $showCoffeeAttach) {
            NativeCoffeeAttachSheet(
                planID: planID,
                suggestedPartySize: plan?.partySize,
                suggestedTime: plan?.startsAt.flatMap { ISO8601DateFormatter.partyControlDate(from: $0) },
                sessionStore: sessionStore,
                onAttached: { onChanged(); Task { await reload() } },
                suggestedSpotID: suggestedCoffeeSpotID
            )
        }
        .sheet(isPresented: $showBookables, onDismiss: { Task { await reload() } }) {
            NativePlanBookablesPickerSheet(sessionStore: sessionStore, planID: planID,
                                          existingSourceIDs: NativePlanDisplay.selectedSourceIDs(in: plan?.items ?? []),
                                          plan: plan.map { NativeWindowAskPlanChoice(id: $0.id, title: $0.title) },
                                          planPlace: plan?.place) { _ in
                onChanged()
            }
        }
        .sheet(isPresented: $showInvite) {
            NativePlanInviteSheet(
                connectionsState: $connectionsState,
                participants: plan?.participants ?? [],
                onRetry: { await loadConnections() },
                onInvite: { userId in await inviteUser(userId) },
                onInviteByText: { if let plan { inviteByText(for: plan) } }
            )
            .id(sessionStore.authenticatedUserID)
        }
        .sheet(item: $showingOffers) { ask in
            NativePlanOffersSheet(ask: ask, accept: { offer in await take(offer, from: ask) })
        }
        .sheet(isPresented: $showAddFlight, onDismiss: { Task { await reload() } }) {
            NativePlanAddFlightSheet(planID: planID, api: NativePlanFlightsAPI(client: authorizedClient()))
        }
        .sheet(isPresented: $showEdit) {
            if let plan {
                NativePlanEditSheet(plan: plan) { input in await saveEdit(input) }
            }
        }
        .sheet(item: $partyPass) { target in
            NativePartyPassPreview(route: target.route)
                .environmentObject(sessionStore)
        }
        .onChange(of: scenePhase) { phase in
            guard phase == .active, let item = leftForTableBooking else { return }
            leftForTableBooking = nil
            askDidBook = item
        }
        .confirmationDialog(
            askDidBook.map { "Did you book \($0.title)?" } ?? "",
            isPresented: Binding(get: { askDidBook != nil }, set: { if !$0 { askDidBook = nil } }),
            titleVisibility: .visible,
            presenting: askDidBook
        ) { item in
            Button("Yes, I booked it") { recordingBooking = item }
            Button("No", role: .cancel) {}
        } message: { item in
            Text("Bytspot can't see bookings made on \(NativePlanDisplay.tableBooking(item)?.label ?? "the provider"), so this only notes it on your Plan.")
        }
        .sheet(item: $recordingBooking) { item in
            NativePlanGuestBookingSheet(
                title: item.title,
                provider: NativePlanDisplay.tableBooking(item)?.label ?? "the provider",
                suggested: plan?.startsAt.flatMap { ISO8601DateFormatter.partyControlDate(from: $0) } ?? Date()
            ) { bookedFor in
                recordingBooking = nil
                Task { await run { try await api().reportTableBooking(planID: planID, itemID: item.id, booked: true, bookedFor: bookedFor) } }
            }
        }
        .sheet(isPresented: $showBookingRequest, onDismiss: { Task { await loadAsks() } }) {
            if let plan {
                if let place = plan.place {
                    NativePlanBookingRequestSheet(
                        plan: NativeWindowAskPlanChoice(id: plan.id, title: plan.title),
                        coordinate: NativeLocationCoordinate(latitude: place.latitude, longitude: place.longitude, isFallback: false),
                        client: authorizedClient(),
                        onSent: { Task { await loadAsks() } }
                    )
                } else {
                    NativePlanNeedsPlaceView(onEdit: { showBookingRequest = false; showEdit = true })
                }
            }
        }
        .sheet(item: $changingRequest, onDismiss: { Task { await loadAsks() } }) { target in
            NativeWindowAskSheet(
                listing: target.listing, windows: NativeWindowAskAPI(client: authorizedClient()), demand: demandAPI(),
                fixedPlan: NativeWindowAskPlanChoice(id: planID, title: plan?.title ?? "this Plan"),
                changing: target.request,
                changeRequest: { size, startsAt, note in
                    try await NativePlanBookingAPI(client: authorizedClient()).change(demandID: target.request.id, partySize: size, startsAt: startsAt, note: note)
                }
            )
        }
        .confirmationDialog(
            cancellingBooking.map { "Cancel \($0.title)?" } ?? "",
            isPresented: Binding(get: { cancellingBooking != nil }, set: { if !$0 { cancellingBooking = nil } }),
            titleVisibility: .visible,
            presenting: cancellingBooking
        ) { item in
            Button("Cancel booking", role: .destructive) {
                guard let offerID = item.offerId else { return }
                Task { await run { try await NativePlanBookingAPI(client: authorizedClient()).cancelBooking(offerID: offerID) } }
            }
            Button("Keep it", role: .cancel) {}
        } message: { _ in
            Text("The business is told and the time goes back on sale. Bookings paid in Bytspot are cancelled with the business directly.")
        }
        .confirmationDialog(
            removingItem.map { "Remove \($0.title) from this Plan?" } ?? "",
            isPresented: Binding(get: { removingItem != nil }, set: { if !$0 { removingItem = nil } }),
            titleVisibility: .visible,
            presenting: removingItem
        ) { item in
            Button("Remove", role: .destructive) { Task { await run { try await api().detach(planID: planID, itemID: item.id) } } }
            Button("Keep it", role: .cancel) {}
        }
    }

    private func requestRow(_ request: NativePlanDemandAsk) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(NativeWindowAskRules.name(of: request)).font(.system(size: 13, weight: .bold)).foregroundColor(NativeTheme.textPrimary)
                Text(NativeWindowAskRules.detail(of: request)).font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if request.offers.isEmpty {
                    Text(request.status).font(.footnote).foregroundColor(NativeTheme.textSecondary)
                } else {
                    Button(action: { showingOffers = request }) {
                        Text("\(request.status) · See").font(.footnote.weight(.bold)).foregroundColor(NativeTheme.cyan)
                    }
                    .buttonStyle(.plain).frame(minHeight: 32)
                    .accessibilityIdentifier("native-plan-request-offers-\(request.id)")
                }
            }
            Spacer()
            Menu {
                Button { Task { await openChange(request) } } label: { Label("Change time, size or note", systemImage: "pencil") }
                Button(role: .destructive) { Task { await withdrawRequest(request) } } label: { Label("Cancel request", systemImage: "xmark") }
            } label: {
                NativePlanItemChip(title: "Request", editable: true)
            }
            .disabled(busy)
            .accessibilityIdentifier("native-plan-request-menu-\(request.id)")
        }
        .padding(10)
        .background(planRowBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private func itemChip(_ item: NativePlan.Item, plan: NativePlan) -> some View {
        let options = NativePlanDisplay.itemOptions(item, isCreator: isCreator, canEdit: NativePlanDisplay.canAddBookables(plan, userID: sessionStore.authenticatedUserID), details: stopDetails?.byItem[item.id])
        if options.isEmpty {
            NativePlanItemChip(title: NativePlanDisplay.capabilityLabel(item.capability), editable: false)
        } else {
            Menu {
                ForEach(options, id: \.self) { option in
                    switch option {
                    case .book(let label):
                        Button { openTableBooking(item) } label: { Label("\(label) ↗", systemImage: "arrow.up.right") }
                    case .markBooked:
                        Button { recordingBooking = item } label: { Label("I booked it", systemImage: "checkmark") }
                    case .cancelBooking:
                        Button(role: .destructive) { cancellingBooking = item } label: { Label("Cancel booking", systemImage: "xmark.circle") }
                    case .remove:
                        Button(role: .destructive) { removingItem = item } label: { Label("Remove from Plan", systemImage: "trash") }
                    }
                }
            } label: {
                NativePlanItemChip(title: NativePlanDisplay.capabilityLabel(item.capability), editable: true)
            }
            .disabled(busy)
            .accessibilityIdentifier("native-plan-item-menu-\(item.id)")
        }
    }

    private func authorizedClient() -> BytspotAPIClient {
        BytspotAPIClient(tokenProvider: { [weak sessionStore] in sessionStore?.token })
    }

    private func openTableBooking(_ item: NativePlan.Item) {
        guard let booking = NativePlanDisplay.stopBooking(item, details: stopDetails?.byItem[item.id]) else { return }
        if isCreator && booking.isProvider { leftForTableBooking = item }
        if let placeID = item.placeId {
            let client = authorizedClient()
            Task { await NativeTableBookingTapAPI(client: client).record(placeID: placeID, surface: .plan) }
        }
        openURL(booking.url)
    }

    private func openChange(_ request: NativePlanDemandAsk) async {
        guard let windowID = request.targetWindowId else { return }
        do {
            let listing = try await NativePlanBookingAPI(client: authorizedClient()).window(id: windowID)
            changingRequest = NativePlanChangingRequest(request: request, listing: listing)
        } catch {
            errorMessage = NativePlanDemandFailure.message(for: error)
        }
    }

    private func withdrawRequest(_ request: NativePlanDemandAsk) async {
        do {
            try await demandAPI().withdraw(demandID: request.id)
            await loadAsks()
        } catch {
            errorMessage = NativePlanDemandFailure.message(for: error)
        }
    }

    private func avatarInitial(_ seat: NativePlan.Participant, name: String) -> String {
        if seat.userId == sessionStore.authenticatedUserID,
           let own = UserDefaults.standard.string(forKey: NativeSignedInIdentity.displayNameKey), !own.isEmpty {
            return NativePlanDisplay.initial(own)
        }
        return name == "Bytspot member" ? "?" : NativePlanDisplay.initial(name)
    }

    private func avatarIndex(_ seat: NativePlan.Participant, in plan: NativePlan) -> Int {
        NativePlanDisplay.visibleParticipants(plan.participants).firstIndex { $0.userId == seat.userId } ?? 0
    }

    @ViewBuilder private var flightsSection: some View {
        // Added flights are listed here; a flight is added from the Plan's Flight need.
        let list = flights?.flights ?? []
        if !list.isEmpty {
            sectionHeader("Flights")
            VStack(alignment: .leading, spacing: 8) {
                ForEach(list) { flight in flightRow(flight) }
            }
            .accessibilityIdentifier("native-plan-flights")
        }
    }

    /// Always where a member looks for it. While flight tracking is off it says so rather than disappearing.
    @ViewBuilder private func addFlightButton(id: String) -> some View {
        let tracking = flights?.tracking != false
        VStack(alignment: .leading, spacing: 2) {
            Button { showAddFlight = true } label: {
                Label("Add your flight", systemImage: "airplane")
                    .font(.subheadline.weight(.bold)).foregroundColor(tracking ? NativeTheme.cyan : NativeTheme.textTertiary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(busy || !tracking)
            .accessibilityIdentifier(id)
            if !tracking {
                Text(NativePlanFlightDisplay.trackingOffNote)
                    .font(.footnote.weight(.semibold)).foregroundColor(NativeTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func flightRow(_ flight: NativePlanFlight) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(NativePlanFlightDisplay.title(flight)).font(.subheadline.weight(.bold)).foregroundColor(NativeTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text(NativePlanFlightDisplay.status(flight)).font(.caption.weight(.bold))
                    .foregroundColor(flight.cancelled || flight.departureDelayMins >= 5 ? NativeTheme.orange : NativeTheme.textSecondary)
            }
            Text(NativePlanFlightDisplay.times(flight)).font(.footnote.weight(.semibold)).foregroundColor(NativeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(NativePlanFlightDisplay.ownerLines(flight), id: \.self) { line in
                Text(line).font(.footnote.weight(.semibold)).foregroundColor(NativeTheme.textPrimary)
            }
            if let warning = NativePlanFlightDisplay.warning(flight) {
                Text(warning).font(.footnote.weight(.semibold)).foregroundColor(NativeTheme.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("native-plan-flight-warning-\(flight.id)")
            }
            if flight.mine {
                Toggle(isOn: Binding(get: { flight.sharedWithPlan }, set: { shared in Task { await setFlightSharing(flight, shared) } })) {
                    Text("Share with the Plan").font(.footnote.weight(.semibold)).foregroundColor(NativeTheme.textSecondary)
                }
                .tint(NativeTheme.cyan).frame(minHeight: 44).disabled(busy)
                .accessibilityHint("Friends on this Plan see the flight's times and delays, never your gate.")
                .accessibilityIdentifier("native-plan-flight-share-\(flight.id)")
                Button(role: .destructive) { Task { await removeFlight(flight) } } label: {
                    Text("Remove flight").font(.footnote.weight(.semibold)).frame(minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.plain).foregroundColor(NativeTheme.orange).disabled(busy)
                .accessibilityIdentifier("native-plan-flight-remove-\(flight.id)")
            }
        }
        .padding(12)
        .background(planRowBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("native-plan-flight-\(flight.id)")
    }

    @ViewBuilder private func content(for plan: NativePlan) -> some View {
        planCard(plan)

        if NativePlanDisplay.closesLabel(plan) != nil || (isCreator && NativePlanDisplay.canAddBookables(plan, userID: sessionStore.authenticatedUserID)) {
            VStack(alignment: .leading, spacing: 4) {
                if let closes = NativePlanDisplay.closesLabel(plan) {
                    Text(closes).font(.footnote.weight(.semibold)).foregroundColor(NativeTheme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("native-plan-closes")
                }
                if isCreator && NativePlanDisplay.canAddBookables(plan, userID: sessionStore.authenticatedUserID) {
                    Button("Edit time, size & place") { showEdit = true }
                        .font(.footnote.weight(.bold)).foregroundColor(NativeTheme.cyan)
                        .frame(minHeight: 44).disabled(busy)
                        .accessibilityIdentifier("native-plan-edit")
                }
            }
        }

        if isCreator && NativePlanDisplay.canAddBookables(plan, userID: sessionStore.authenticatedUserID) {
            Button(action: { showInvite = true }) {
                ctaLabel("Invite Bytspot connections", background: planRowBackground, foreground: NativeTheme.textPrimary)
            }
            .buttonStyle(.plain).disabled(busy).accessibilityIdentifier("native-plan-invite")
        }

        // Above the item list, and only when a check found a problem.
        if let feasibility, !NativePlanFeasibilityDisplay.problems(feasibility.checks).isEmpty {
            sectionHeader("Quick check")
            NativePlanFeasibilityView(feasibility: feasibility)
        }

        if let itinerary, itinerary.status != "empty" {
            sectionHeader("Timeline")
            NativePlanTimelineView(itinerary: itinerary, points: NativePlanDisplay.timelinePoints(plan.items), bestTimeSummaries: bestTimeSummaries)
        }

        flightsSection

        if !plan.openNeeds.isEmpty {
            sectionHeader("Still open")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(plan.openNeeds, id: \.self) { need in
                    VStack(alignment: .leading, spacing: 4) {
                        openNeedRow(need)
                        // Only the creator may ask: the request is raised in
                        // their name and counts against their open limit.
                        if isCreator { askRow(plan: plan, need: need) }
                        if isLive && NativePlanFlightDisplay.offersFlight(forNeed: need) {
                            addFlightButton(id: "native-plan-need-add-flight")
                        }
                    }
                }
                // Without this the list reads as outstanding arrangements
                // Bytspot is working on. Only coffee has an attach path, and
                // this is the durable surface - the create sheet's footnote is
                // long gone by the time anyone reads this.
                Text(NativePlanDisplay.openNeedsFootnote)
                    .font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textTertiary)
            }
        }

        if isCreator && !demandState.requests.isEmpty {
            sectionHeader("Requests")
            VStack(alignment: .leading, spacing: 8) {
                ForEach(demandState.requests) { request in
                    requestRow(request)
                }
            }
        }

        if !plan.items.isEmpty {
            sectionHeader("Bookables & reservations")
            VStack(alignment: .leading, spacing: 8) {
                ForEach(plan.items) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.system(size: 13, weight: .bold)).foregroundColor(NativeTheme.textPrimary)
                            // Same words as the create sheet and the "Still
                            // open" list above; `capitalized` would print the
                            // raw token and rename the caller's choice.
                            Text(NativePlanDisplay.needLabel(item.needKind)).font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
                            Text(NativePlanDisplay.itemStatusLabel(item))
                                .font(.footnote).foregroundColor(NativeTheme.textSecondary)
                            if NativePlanDisplay.canAddBookables(plan, userID: sessionStore.authenticatedUserID),
                               let spotID = NativePlanDisplay.coffeeRequestSpotID(item) {
                                Button("Request a table") {
                                    suggestedCoffeeSpotID = spotID
                                    showCoffeeAttach = true
                                }
                                .frame(minHeight: 44).disabled(busy)
                                .accessibilityIdentifier("native-plan-request-coffee-\(item.id)")
                            }
                            // Only an item with a hold behind it carries this
                            // line; a room or reference item has no countdown
                            // to state and renders nothing.
                            if let footnote = NativeCoffeeDisplay.itemFootnote(status: item.reservation?.status, holdExpiresAt: item.reservation?.holdExpiresAt) {
                                Text(footnote).font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textTertiary)
                            }
                            if let stop = item.destination {
                                let origin = NativePlanRideLink.origin(for: item, in: plan.items)
                                HStack(spacing: 8) {
                                    Text("Get there").font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
                                    ForEach(NativePlanRideLink.Provider.allCases, id: \.self) { provider in
                                        if let url = NativePlanRideLink.url(provider, to: stop, from: origin) {
                                            Link(provider.title, destination: url)
                                                .font(.system(size: 12, weight: .bold))
                                                .frame(minHeight: 44)
                                                .accessibilityIdentifier("native-plan-ride-\(provider.rawValue)-\(item.id)")
                                        }
                                    }
                                }
                            }
                            if let booking = NativePlanDisplay.tableBooking(item) {
                                if let time = NativePlanDisplay.guestBookingTimeLabel(item) {
                                    Text(time).font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textTertiary)
                                }
                                HStack(spacing: 12) {
                                    if item.guestBooking == nil {
                                        Button("Book on \(booking.label) ↗") {
                                            if isCreator { leftForTableBooking = item }
                                            if let placeID = item.placeId {
                                                let client = BytspotAPIClient(tokenProvider: { [weak sessionStore] in sessionStore?.token })
                                                Task { await NativeTableBookingTapAPI(client: client).record(placeID: placeID, surface: .plan) }
                                            }
                                            openURL(booking.url)
                                        }
                                        .frame(minHeight: 44)
                                        .accessibilityIdentifier("native-plan-table-booking-\(item.id)")
                                        if isCreator {
                                            Button("I booked it") { recordingBooking = item }
                                                .frame(minHeight: 44)
                                                .accessibilityIdentifier("native-plan-guest-booked-\(item.id)")
                                        }
                                    } else if isCreator {
                                        Button("Not booked after all") {
                                            Task { await run { try await api().reportTableBooking(planID: planID, itemID: item.id, booked: false, bookedFor: nil) } }
                                        }
                                        .frame(minHeight: 44)
                                        .accessibilityIdentifier("native-plan-guest-unbooked-\(item.id)")
                                    }
                                }
                                .font(.system(size: 12, weight: .bold))
                            }
                        }
                        Spacer()
                        itemChip(item, plan: plan)
                    }
                    .padding(10)
                    .background(planRowBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }

        sectionHeader("People")
        VStack(alignment: .leading, spacing: 4) {
            ForEach(hiddenMembers.visible(NativePlanDisplay.visibleParticipants(plan.participants), id: \.userId), id: \.userId) { seat in
                let name = NativePlanDisplay.participantDisplayName(seat, selfUserId: sessionStore.authenticatedUserID, connections: connections)
                HStack(spacing: 10) {
                    NativePlanAvatar(initial: avatarInitial(seat, name: name), index: avatarIndex(seat, in: plan))
                    Text(name).font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textPrimary)
                    if seat.role == "creator" { Text("HOST").font(.system(size: 10, weight: .black)).foregroundColor(NativeTheme.purple) }
                    Spacer()
                    Text(NativePlanDisplay.seatStatusLabel(seat.status)).font(.system(size: 12, weight: .semibold))
                        .foregroundColor(seat.status == "accepted" ? NativeTheme.cyan : NativeTheme.textSecondary)
                    // Only the creator can remove, and never themselves - the
                    // creator leaves by cancelling the Plan, which the router
                    // enforces too.
                    if isCreator && seat.role != "creator" && seat.userId != sessionStore.authenticatedUserID {
                        Button(action: { Task { await run { try await api().remove(planID, userId: seat.userId) } } }) {
                            Text("Remove").font(.system(size: 11, weight: .bold)).foregroundColor(NativeTheme.orange)
                        }
                        .buttonStyle(.plain).disabled(busy).accessibilityIdentifier("native-plan-remove-\(seat.userId)")
                    }
                    if sessionStore.canAttachBearerToken, seat.userId != sessionStore.authenticatedUserID {
                        NativeSafetyMenu(target: NativeSafetyTarget(kind: .user, targetID: seat.userId, ownerName: name), action: $safetyAction)
                            .padding(.vertical, -10)
                    }
                }
            }
        }

        // MARK: Prime Path (C3)
        if !primePathNeeds.isEmpty {
            primePathSection
        }

        if let errorMessage {
            Text(errorMessage).font(.subheadline).foregroundColor(NativeTheme.orange)
        }
        if plan.lifecycle != "cancelled" && plan.state != "expired" && plan.state != "completed" {
            actions(for: plan)
        }
    }

    // The same words the caller ticked on the create sheet; `capitalized`
    // would rename their choice on the next screen. A routable need becomes a
    // one-tap shortcut to the surface that can fill it; the hint names where
    // it goes so the row is not read as an arrangement Bytspot made.
    /// Ask venues to fill this gap, and what came back.
    ///
    /// The button is offered for every open need rather than only the ones the
    /// server can express. The vendor vocabulary is the server's to own, and a
    /// second copy here would drift; a refusal is shown in full instead, which
    /// also tells the guest what to add when the Plan itself is the problem.
    @ViewBuilder private func askRow(plan: NativePlan, need: String) -> some View {
        if let ask = demandState.asks[need] {
            HStack(spacing: 8) {
                // Offers are the whole point of having asked, so the count is
                // the way into them. With none yet there is nothing to open, and
                // a button leading to an empty list would be a false promise.
                if let booked = ask.booked {
                    // A table they hold. Green, and not a button: there is
                    // nothing left to choose, and the row must not invite a tap
                    // that would re-open a decision already made.
                    Text("\(booked.where) · \(ask.status)")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(NativeTheme.emerald)
                        .accessibilityIdentifier("native-plan-ask-booked-\(need)")
                } else if ask.offers.isEmpty {
                    Text(ask.status)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(NativeTheme.textSecondary)
                } else {
                    Button(action: { showingOffers = ask }) {
                        HStack(spacing: 4) {
                            Text(ask.status).font(.system(size: 11, weight: .bold))
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                        }
                        .foregroundColor(NativeTheme.cyan)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("native-plan-ask-offers-\(need)")
                }
                Spacer()
                if ask.booked == nil {
                    Button("Cancel ask") { Task { await withdrawAsk(ask, need: need) } }
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(NativeTheme.textTertiary)
                        .buttonStyle(.plain)
                        .disabled(busy)
                }
            }
            .padding(.leading, 12)
            .accessibilityIdentifier("native-plan-ask-state-\(need)")
        } else {
            HStack(spacing: 8) {
                Button(action: { Task { await ask(plan: plan, need: need) } }) {
                    HStack(spacing: 5) {
                        if demandState.asking == need {
                            ProgressView().controlSize(.mini).tint(NativeTheme.textSecondary)
                        }
                        Text("Ask venues").font(.system(size: 11, weight: .bold))
                    }
                    .foregroundColor(NativeTheme.cyan)
                }
                .buttonStyle(.plain)
                .disabled(busy || demandState.asking != nil)
                .accessibilityIdentifier("native-plan-ask-\(need)")

                if let refusal = demandState.refusal[need] {
                    Text(refusal)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(NativeTheme.orange)
                        .accessibilityIdentifier("native-plan-ask-refusal-\(need)")
                }
                Spacer()
            }
            .padding(.leading, 12)
        }
    }

    @ViewBuilder private func openNeedRow(_ need: String) -> some View {
        if let onOpenNeed, let hint = NativePlanDisplay.needDestinationHint(need) {
            Button(action: { dismiss(); onOpenNeed(need) }) {
                HStack(spacing: 8) {
                    Text("• \(NativePlanDisplay.needLabel(need))").font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textPrimary)
                    Spacer()
                    Text(hint).font(.system(size: 11, weight: .bold)).foregroundColor(NativeTheme.textSecondary)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .black)).foregroundColor(NativeTheme.textTertiary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("native-plan-need-\(need)")
        } else {
            Text("• \(NativePlanDisplay.needLabel(need))").font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
        }
    }

    // MARK: - Prime Path section (C3)

    private var primePathSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(primePathNeeds, id: \.needKind) { need in
                sectionHeader("\(NativePlanDisplay.needLabel(need.needKind)) — Prime Path")

                if let prime = need.prime, let reason = need.reason {
                    primePathCard(prime, reason: reason, isPrime: true)
                }

                if !need.alternates.isEmpty {
                    if need.prime != nil {
                        Text("Alternates").font(.system(size: 11, weight: .black)).foregroundColor(NativeTheme.textTertiary).padding(.top, 4)
                    }
                    ForEach(need.alternates) { candidate in
                        primePathCard(candidate, reason: nil, isPrime: false)
                    }
                }
            }
        }
    }

    private func primePathCard(_ candidate: NativePrimePathCandidate, reason: String?, isPrime: Bool) -> some View {
        let fulfillment = NativePlanDisplay.candidateFulfillment(candidate)
        let accent: Color = {
            switch fulfillment {
            case .book: return NativeTheme.emerald
            case .request: return NativeTheme.amber
            case .details: return NativeTheme.neutral
            }
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(accent).frame(width: 8, height: 8)
                Text(candidate.label)
                    .font(.system(size: 15, weight: .black))
                    .foregroundColor(NativeTheme.textPrimary)
                    .lineLimit(2)
                Spacer()
                Text(NativePlanDisplay.sourceBadge(candidate))
                    .font(.system(size: 10, weight: .black))
                    .foregroundColor(candidate.discovered == true ? NativeTheme.purple : NativeTheme.textSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(candidate.discovered == true ? NativeTheme.purple.opacity(0.15) : NativeTheme.selectedControlSurface)
                    .clipShape(Capsule())
            }

            HStack(spacing: 12) {
                Text(NativePlanDisplay.seatsLabel(candidate))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(candidate.confirmableNow ? accent : NativeTheme.textTertiary)
                if let action = primePathAction(candidate) {
                    Button(action: { perform(action) }) {
                        Text(NativePlanDisplay.primePathCTA(candidate))
                            .font(.system(size: 11, weight: .black))
                            .foregroundColor(fulfillment == .details ? accent : .black)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(fulfillment == .details ? NativeTheme.selectedControlSurface : accent)
                            .overlay(fulfillment == .details ? Capsule().stroke(accent.opacity(0.38), lineWidth: 1) : nil)
                            .clipShape(Capsule())
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .accessibilityIdentifier("native-prime-path-action-\(candidate.id)")
                }
            }

            if let reason {
                Text(reason)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(NativeTheme.textSecondary)
                    .lineLimit(2)
            }
        }
        .padding(14)
        .background(isPrime ? accent.opacity(0.06) : NativePolish.glassSurface)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isPrime ? accent.opacity(0.32) : NativePolish.softBorder, lineWidth: isPrime ? 1.4 : 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("native-prime-path-card-\(candidate.id)")
    }

    private func primePathAction(_ candidate: NativePrimePathCandidate) -> NativePlanDisplay.PrimePathAction? {
        guard let plan else { return nil }
        return NativePlanDisplay.primePathAction(candidate, items: plan.items,
                                                 canEdit: NativePlanDisplay.canAddBookables(plan, userID: sessionStore.authenticatedUserID))
    }

    private func perform(_ action: NativePlanDisplay.PrimePathAction) {
        switch action {
        case .addParty(let partyID):
            let request = NativePlanContract.addRequest(planID: planID, selections: [NativePlanBookableSelection(sourceKind: .party, sourceId: partyID)])
            Task { await run { _ = try await api().addBookables(request) } }
        case .openParty(let partyID):
            partyPass = NativePlanPartyPassTarget(partyID: partyID)
        case .requestCoffee(let spotID):
            suggestedCoffeeSpotID = spotID
            showCoffeeAttach = true
        }
    }

    /// Nil on success; otherwise what to tell the guest, kept on the edit sheet.
    private func saveEdit(_ input: [String: Any]) async -> String? {
        guard sessionStore.canAttachBearerToken else { return "Sign in to update this Plan." }
        busy = true; defer { busy = false }
        do {
            try await api().update(input)
            errorMessage = nil
            onChanged()
            demandState.refusal = [:]
            Task { await reload() }
            return nil
        } catch {
            return NativePlanDisplay.actionFailureMessage(for: error)
        }
    }

    @ViewBuilder private func actions(for plan: NativePlan) -> some View {
        // Add a stop, sharing the link and a guest's answer live on the card.
        if isCreator {
            // Requests go only to Bytspot businesses; what follows is an ask
            // the business still has to answer.
            Button(action: { showBookingRequest = true }) {
                ctaLabel("Request a booking", background: planRowBackground, foreground: NativeTheme.textPrimary)
            }
            .buttonStyle(.plain).disabled(busy).accessibilityIdentifier("native-plan-request-booking")
            if plan.lifecycle == "proposed" {
                Button(action: { Task { await run { try await api().confirm(planID) } } }) {
                    ctaLabel(busy ? "Working..." : "Confirm this Plan", background: NativeTheme.purple, foreground: .white)
                }
                .buttonStyle(.plain).disabled(busy).accessibilityIdentifier("native-plan-confirm")
            }
            Button(action: { Task { await run { try await api().cancel(planID) } } }) {
                ctaLabel("Cancel Plan", background: planRowBackground, foreground: NativeTheme.textPrimary)
            }
            .buttonStyle(.plain).disabled(busy).accessibilityIdentifier("native-plan-cancel")
        }
    }

    private func responseButton(_ title: String, value: String, current: String?) -> some View {
        let chosen = current == value
        return Button(action: { Task { await run { try await api().respond(planID, response: value) } } }) {
            Text(title).font(.subheadline.weight(.bold))
                .foregroundColor(chosen ? .black : NativeTheme.textPrimary)
                .multilineTextAlignment(.center).lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.8).padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 16 : 10).padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Capsule().fill(chosen ? NativeTheme.cyan : planRowBackground))
        }
        .buttonStyle(.plain).disabled(busy)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("native-plan-respond-\(value)")
    }

    private func ctaLabel(_ title: String, background: Color, foreground: Color) -> some View {
        Text(title).font(.system(size: 14, weight: .black)).foregroundColor(foreground)
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased()).font(.system(size: 11, weight: .black)).foregroundColor(NativeTheme.textTertiary).tracking(1.2)
    }

    private func api() -> NativePlanAPI {
        NativePlanAPI(client: BytspotAPIClient(tokenProvider: { [weak sessionStore] in sessionStore?.token }))
    }

    private func demandAPI() -> NativePlanDemandAsking {
        NativePlanDemandAPI(client: BytspotAPIClient(tokenProvider: { [weak sessionStore] in sessionStore?.token }))
    }

    /// Ask, and say plainly whatever comes back.
    private func ask(plan: NativePlan, need: String) async {
        guard sessionStore.canAttachBearerToken else { return }
        demandState.asking = need
        do {
            let raised = try await demandAPI().ask(planID: plan.id, needKind: need)
            demandState.record(raised, for: need)
        } catch {
            // The server's refusals are written for the guest and name what to
            // fix, so they are shown as sent rather than replaced with a
            // generic failure that teaches nothing.
            demandState.refuse(NativePlanDemandFailure.message(for: error), for: need)
        }
    }

    /// Accepting is the point the rail stops being a search and becomes a
    /// booking, so the Plan is reloaded rather than patched locally: what the
    /// guest now holds should come from the server that committed it.
    private func take(_ offer: NativePlanDemandOffer, from ask: NativePlanDemandAsk) async -> String? {
        do {
            _ = try await demandAPI().accept(offerID: offer.id)
            showingOffers = nil
            // Re-read rather than patching locally: what the guest now holds
            // should come from the server that committed it. The ask stays on
            // the row, as a booking rather than an open question.
            await loadAsks()
            onChanged()
            await reload()
            return nil
        } catch {
            // A slot taken a moment ago is the common case and the server says
            // so plainly. Refresh so the offer that has gone stops being shown.
            await loadAsks()
            // Only refresh a sheet the guest still has open. Re-presenting one
            // they closed while the request was in flight would reopen a
            // decision they walked away from.
            guard showingOffers?.id == ask.id else { return NativePlanDemandFailure.message(for: error) }
            if let refreshed = demandState.asks.values.first(where: { $0.id == ask.id }) ?? demandState.requests.first(where: { $0.id == ask.id }) {
                showingOffers = refreshed
            }
            return NativePlanDemandFailure.message(for: error)
        }
    }

    private func withdrawAsk(_ ask: NativePlanDemandAsk, need: String) async {
        guard sessionStore.canAttachBearerToken else { return }
        do {
            try await demandAPI().withdraw(demandID: ask.id)
            demandState.asks[need] = nil
        } catch {
            demandState.refuse("Couldn't cancel that. Try again.", for: need)
        }
    }

    /// Asks survive closing the sheet, so they are read back with the Plan.
    private func loadAsks() async {
        guard sessionStore.canAttachBearerToken, let plan else { return }
        guard let mine = try? await demandAPI().mine() else { return }
        demandState.adopt(mine, planID: plan.id, needs: plan.needs)
    }

    private func run(_ operation: @escaping () async throws -> Void) async {
        // Same auth guard as the outer panel: a session dropped mid-sheet
        // must never issue an authenticated tRPC call with a nil token.
        guard sessionStore.canAttachBearerToken else { errorMessage = "Sign in to update this Plan."; return }
        busy = true; defer { busy = false }
        do { try await operation(); errorMessage = nil; onChanged(); await reload() } catch { errorMessage = NativePlanDisplay.actionFailureMessage(for: error) }
    }

    /// Reloads are started from several places at once — the task on appear,
    /// pull to refresh, and every edit that calls `run` — so two can be in
    /// flight together and finish out of order. Each takes a token and only
    /// the newest may write, otherwise an older answer lands last and wins.
    ///
    /// Feasibility is cleared up front rather than left in place. A verdict
    /// was computed against the Plan as it was; once that Plan is being
    /// refetched the verdict describes something the guest is no longer
    /// looking at, and a stale `This works` sitting above a changed list is
    /// the exact false pass this feature exists to prevent. Showing nothing
    /// claims nothing.
    private func reload() async {
        guard sessionStore.canAttachBearerToken else { errorMessage = "Sign in to see this Plan."; return }
        let token = UUID()
        loadGeneration = token
        feasibility = nil
        itinerary = nil
        bestTimeSummaries = [:]
        do {
            let fetched = try await api().get(planID)
            guard loadGeneration == token else { return }
            plan = fetched; errorMessage = nil
        } catch {
            guard loadGeneration == token else { return }
            errorMessage = "Couldn't load this Plan."
        }
        guard loadGeneration == token else { return }
        await loadPrimePath()
        guard loadGeneration == token else { return }
        await loadFeasibility(token)
        guard loadGeneration == token else { return }
        await loadItinerary(token)
        guard loadGeneration == token else { return }
        await loadStopDetails(token)
        guard loadGeneration == token else { return }
        await loadFlights(token)
        guard loadGeneration == token else { return }
        await loadBestTimeSummaries(token)
        guard loadGeneration == token else { return }
        await loadAsks()
    }

    /// Loaded after the Plan, like Prime Path. A failure is silent: the
    /// section disappears rather than claiming the Plan is fine.
    private func loadFeasibility(_ token: UUID) async {
        guard sessionStore.canAttachBearerToken else { feasibility = nil; return }
        guard let plan, plan.lifecycle != "cancelled", plan.state != "expired", plan.state != "completed" else {
            feasibility = nil
            return
        }
        let fetched = try? await api().feasibility(planID)
        // A newer reload started while this was in flight; its answer is the
        // current one and this reply describes a Plan already replaced.
        guard loadGeneration == token else { return }
        feasibility = fetched
    }

    /// Loaded after the Quick check. A failure hides the section.
    private func loadItinerary(_ token: UUID) async {
        guard sessionStore.canAttachBearerToken else { itinerary = nil; return }
        guard let plan, plan.lifecycle != "cancelled", plan.state != "expired", plan.state != "completed" else {
            itinerary = nil
            return
        }
        let fetched = try? await api().itinerary(planID)
        guard loadGeneration == token else { return }
        itinerary = fetched
    }

    /// Kept from the last load until the new one answers, so photos do not
    /// flash out on every refresh. A failure keeps what was shown.
    private func loadStopDetails(_ token: UUID) async {
        guard sessionStore.canAttachBearerToken, let plan, plan.items.contains(where: { $0.placeId != nil }) else { stopDetails = nil; return }
        guard let fetched = try? await api().stopDetails(planID), loadGeneration == token else { return }
        stopDetails = fetched
    }

    /// Kept on failure, like stop details, so a dropped request does not hide a flight.
    private func loadFlights(_ token: UUID) async {
        guard sessionStore.canAttachBearerToken else { flights = nil; return }
        guard let fetched = try? await NativePlanFlightsAPI(client: authorizedClient()).list(planID), loadGeneration == token else { return }
        flights = fetched
    }

    private func setFlightSharing(_ flight: NativePlanFlight, _ shared: Bool) async {
        do {
            try await NativePlanFlightsAPI(client: authorizedClient()).setSharing(flight.id, shared: shared)
            await reload()
        } catch {
            errorMessage = NativePlanDemandFailure.message(for: error)
        }
    }

    private func removeFlight(_ flight: NativePlanFlight) async {
        do {
            try await NativePlanFlightsAPI(client: authorizedClient()).remove(flight.id)
            await reload()
        } catch {
            errorMessage = NativePlanDemandFailure.message(for: error)
        }
    }

    /// The summary sits under an arrival time the timeline already shows.
    /// Stops without a venue slug are skipped. Ranking and booking are untouched.
    private func loadBestTimeSummaries(_ token: UUID) async {
        guard let plan, let itinerary else { bestTimeSummaries = [:]; return }
        let arrivals = NativeBestTimePlan.arrivalSlugs(stops: itinerary.stops, items: plan.items)
        guard !arrivals.isEmpty else { bestTimeSummaries = [:]; return }
        let api = NativeBestTimeAPI(client: BytspotAPIClient(tokenProvider: { [credential = sessionStore.canAttachBearerToken ? sessionStore.token : nil] in credential }))
        var summaries: [String: String] = [:]
        for arrival in arrivals.prefix(NativeBestTimePlan.maxLookups) {
            if Task.isCancelled || loadGeneration != token { return }
            guard let estimate = try? await api.estimate(slug: arrival.slug, driveMinutes: nil, originLat: nil, originLng: nil) else { continue }
            summaries[arrival.itemId] = estimate.summary
        }
        guard loadGeneration == token else { return }
        bestTimeSummaries = summaries
    }

    /// C3: Load Prime Path candidates after the Plan itself. A failure is
    /// silent — the section simply doesn't appear.
    private func loadPrimePath() async {
        guard sessionStore.canAttachBearerToken else { return }
        guard let plan, plan.lifecycle != "cancelled", plan.state != "expired", plan.state != "completed" else { primePathNeeds = []; return }
        do {
            let response = try await api().primePath(planID)
            primePathNeeds = response.needs.filter { need in
                need.prime != nil || !need.alternates.isEmpty
            }
        } catch {
            primePathNeeds = []
        }
    }

    private func socialAPI() -> NativeProfileDataAPI {
        NativeProfileDataAPI(client: BytspotAPIClient(tokenProvider: { [weak sessionStore] in sessionStore?.token }))
    }

    private func loadConnections() async {
        let userID = sessionStore.canAttachBearerToken ? sessionStore.authenticatedUserID : nil
        let generation = connectionsState.begin(userID: userID)
        guard let userID else { return }
        do {
            let invitations = try await socialAPI().listSocialInvitationsViaRpc()
            guard !Task.isCancelled, sessionStore.canAttachBearerToken,
                  sessionStore.authenticatedUserID == userID else { return }
            connectionsState.finish(invitations, generation: generation)
        } catch {
            guard !Task.isCancelled, sessionStore.canAttachBearerToken,
                  sessionStore.authenticatedUserID == userID else { return }
            connectionsState.finish(nil, generation: generation)
        }
    }

    // Reaching someone not on Bytspot: hand the OS share sheet a plan link and
    // a short line the creator sends from their own device. Bytspot never sees
    // the recipient's number - the phone invariant is the API's, and the client
    // must not route around it. The link opens the /plan landing page.
    private func inviteByText(for plan: NativePlan) {
        guard let url = NativePlanDisplay.inviteLink(planId: plan.id, token: plan.joinToken) else { return }
        _ = NativePartySharePresentation.share([NativePlanDisplay.inviteMessage(title: plan.title), url])
    }

    // Mirrors `run` but returns whether the invite landed, so the sheet only
    // marks a row "Invited" on success and leaves it retryable on failure.
    // Nil when the invite landed; otherwise why it did not.
    private func inviteUser(_ userId: String) async -> String? {
        let tryAgain = "Try again."
        guard !busy, sessionStore.canAttachBearerToken,
              let plan, NativePlanDisplay.canAddBookables(plan, userID: sessionStore.authenticatedUserID),
              connections.contains(where: { $0.id == userId }) else { return tryAgain }
        let userID = sessionStore.authenticatedUserID
        busy = true; defer { busy = false }
        do {
            try await api().invite(planID, userId: userId)
            guard sessionStore.canAttachBearerToken, sessionStore.authenticatedUserID == userID else { return tryAgain }
            errorMessage = nil
            onChanged()
            // A successful invitation is visible immediately; refreshing Plan
            // and Prime Path must not keep the row stuck on Sending.
            Task { await reload() }
            return nil
        } catch { return NativePlanDisplay.actionFailureMessage(for: error) }
    }
}

private struct NativePlanPartyPassTarget: Identifiable {
    let id: String
    let route: NativePartyPassRoute

    init?(partyID: String) {
        guard let url = URL(string: "bytspot://party/\(partyID)"),
              let route = NativePartyPassRoute(url: url), route.partyID == partyID else { return nil }
        self.id = partyID
        self.route = route
    }
}

/// Time, size and place after creation. Only what changed is sent.
private struct NativePlanEditSheet: View {
    let plan: NativePlan
    let onSave: ([String: Any]) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var setsTime: Bool
    @State private var startsAt: Date
    @State private var setsPartySize: Bool
    @State private var partySize: Int
    @State private var place: NativePlanPlace?
    @State private var placeQuery: String
    @State private var saving = false
    @State private var errorMessage: String?
    private let originalStart: Date?

    init(plan: NativePlan, onSave: @escaping ([String: Any]) async -> String?) {
        self.plan = plan
        self.onSave = onSave
        let start = plan.startsAt.flatMap { ISO8601DateFormatter.partyControlDate(from: $0) }
        originalStart = start
        _setsTime = State(initialValue: start != nil)
        _startsAt = State(initialValue: start ?? Date().addingTimeInterval(60 * 60))
        _setsPartySize = State(initialValue: plan.partySize != nil)
        _partySize = State(initialValue: min(max(plan.partySize ?? 2, 1), 20))
        _place = State(initialValue: plan.place)
        _placeQuery = State(initialValue: plan.place?.label ?? "")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Edit Plan").font(.system(size: 22, weight: .black)).foregroundColor(NativeTheme.textPrimary)
                    Spacer()
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 24, weight: .bold)).foregroundColor(NativeTheme.textSecondary)
                            .frame(width: 44, height: 44)
                    }
                    .disabled(saving)
                    .accessibilityLabel("Close")
                }
                header("Where")
                NativePlanPlaceField(place: $place, query: $placeQuery)
                Toggle(isOn: $setsTime) {
                    Text("Set a time").font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textPrimary)
                }
                .accessibilityIdentifier("native-plan-edit-sets-time")
                if setsTime {
                    DatePicker("", selection: $startsAt, in: min(originalStart ?? Date(), Date())...)
                        .datePickerStyle(.compact).labelsHidden()
                        .environment(\.timeZone, NativePlanTimeZone.zone(plan.timeZone) ?? .current)
                        .accessibilityIdentifier("native-plan-edit-starts-at")
                    if let note = NativePlanTimeZone.note(NativePlanTimeZone.zone(plan.timeZone), at: startsAt) {
                        Text(note).font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textTertiary)
                    }
                    if plan.lifecycle == "proposed" {
                        Text(NativePlanDisplay.timeShortensLifeFootnote)
                            .font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textTertiary)
                    }
                }
                Toggle(isOn: $setsPartySize) {
                    Text("Set a size").font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textPrimary)
                }
                .accessibilityIdentifier("native-plan-edit-sets-size")
                if setsPartySize {
                    Stepper(value: $partySize, in: 1...20) {
                        Text("\(partySize) \(partySize == 1 ? "person" : "people")")
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textPrimary)
                    }
                    .accessibilityIdentifier("native-plan-edit-party-size")
                }
                if let errorMessage {
                    Text(errorMessage).font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.orange)
                        .accessibilityIdentifier("native-plan-edit-error")
                }
                Button(action: { Task { await save() } }) {
                    Text(saving ? "Saving…" : "Save").font(.system(size: 14, weight: .black)).foregroundColor(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(NativeTheme.purple)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain).disabled(saving)
                .accessibilityIdentifier("native-plan-edit-save")
            }
            .padding(20)
        }
        .background(NativeDeepSpaceGround())
        .interactiveDismissDisabled(saving)
        .accessibilityIdentifier("native-plan-edit-sheet")
    }

    private func header(_ title: String) -> some View {
        Text(title.uppercased()).font(.system(size: 11, weight: .black)).foregroundColor(NativeTheme.textTertiary).tracking(1.2)
    }

    @MainActor private func save() async {
        if place == nil, !placeQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorMessage = "Pick a match for “\(placeQuery.trimmingCharacters(in: .whitespacesAndNewlines))”, or clear it."
            return
        }
        let input = NativePlanContract.updateInput(
            planID: plan.id, original: plan,
            startsAt: setsTime ? startsAt : nil, partySize: setsPartySize ? partySize : nil, place: place
        )
        guard input.count > 1 else { dismiss(); return }
        saving = true
        defer { saving = false }
        if let failure = await onSave(input) { errorMessage = failure } else { dismiss() }
    }
}

/// Inviting from the Plan. The source is the caller's accepted Bytspot
/// connections - no phone numbers, no link to strangers - which is Option 2's
/// whole point: reach the people you already know. Each row is a plain add;
/// the invitee answers for themselves from their own Plan list.
private struct NativePlanInviteSheet: View {
    @Binding var connectionsState: NativePlanConnectionsState
    let participants: [NativePlan.Participant]
    let onRetry: () async -> Void
    let onInvite: (String) async -> String?
    let onInviteByText: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var invited: Set<String> = []
    @State private var busyID: String?
    @State private var inviteError: String?

    private var participantIDs: Set<String> {
        Set(NativePlanDisplay.visibleParticipants(participants).map(\.userId))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Invite people").font(.system(size: 22, weight: .black)).foregroundColor(NativeTheme.textPrimary)
                    Spacer()
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 24, weight: .bold)).foregroundColor(NativeTheme.textSecondary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain).disabled(busyID != nil)
                    .accessibilityLabel("Close invitations")
                }
                Text("People you're connected to on Bytspot. Inviting adds them to the Plan; each person still answers for themselves.")
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
                switch connectionsState.phase {
                case .loading:
                    ProgressView("Loading connections…").tint(NativeTheme.textSecondary)
                        .foregroundColor(NativeTheme.textSecondary)
                        .accessibilityIdentifier("native-plan-connections-loading")
                case .failed:
                    Text("Couldn't load your connections. Try again.")
                        .font(.subheadline).foregroundColor(NativeTheme.orange)
                        .accessibilityIdentifier("native-plan-connections-error")
                    Button("Retry") { Task { await onRetry() } }
                        .buttonStyle(.plain).foregroundColor(NativeTheme.cyan)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("native-plan-connections-retry")
                case .signedOut:
                    Text("Sign in to invite your Bytspot connections.")
                        .font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                case .loaded:
                    if let message = connectionsState.emptyMessage(participants: participants) {
                        Text(message).font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
                            .accessibilityIdentifier("native-plan-connections-empty")
                    }
                    ForEach(connectionsState.connections) { person in
                        HStack {
                            Text(person.name).font(.system(size: 14, weight: .semibold)).foregroundColor(NativeTheme.textPrimary)
                            Spacer()
                            if invited.contains(person.id) || participantIDs.contains(person.id) {
                                Text(invited.contains(person.id) ? "Invited" : "Already invited / in Plan")
                                    .font(.system(size: 12, weight: .black)).foregroundColor(NativeTheme.purple)
                            } else {
                                Button(action: { sendInvite(to: person) }) {
                                    Text(busyID == person.id ? "Sending…" : "Invite").font(.system(size: 12, weight: .black)).foregroundColor(.white)
                                        .padding(.horizontal, 12).frame(minHeight: 44)
                                        .background(NativeTheme.purple).clipShape(Capsule())
                                }
                                .buttonStyle(.plain).disabled(busyID != nil)
                                .accessibilityIdentifier("native-plan-invite-\(person.id)")
                            }
                        }
                        .padding(10).background(planRowBackground).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                if let inviteError {
                    Text(inviteError).font(.subheadline).foregroundColor(NativeTheme.orange)
                        .accessibilityIdentifier("native-plan-invite-error")
                }
                // Someone not on Bytspot yet: the creator shares the plan link
                // from their own device, so Bytspot never handles a phone
                // number. The link opens a page that names the plan and
                // prompts the download.
                Button(action: { onInviteByText() }) {
                    HStack(spacing: 10) {
                        Image(systemName: "message.fill").font(.system(size: 14, weight: .bold))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Not on Bytspot? Invite by text").font(.system(size: 14, weight: .black))
                            Text("Share a link so they can see the plan and join.").font(.system(size: 12, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
                        }
                        Spacer()
                        Image(systemName: "square.and.arrow.up").font(.system(size: 14, weight: .bold))
                    }
                    .foregroundColor(NativeTheme.textPrimary)
                    .padding(12).background(planRowBackground).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain).accessibilityIdentifier("native-plan-invite-by-text")
            }
            .padding(20)
        }
        // Sheets own their ground: white theme text is otherwise invisible
        // against the system's default Light Mode presentation background.
        .background(NativeDeepSpaceGround())
        .interactiveDismissDisabled(busyID != nil)
        .accessibilityIdentifier("native-plan-invite-sheet")
    }

    private func sendInvite(to person: NativePlanConnection) {
        guard busyID == nil, !invited.contains(person.id), !participantIDs.contains(person.id) else { return }
        busyID = person.id
        inviteError = nil
        Task {
            defer { busyID = nil }
            if let failure = await onInvite(person.id) {
                inviteError = "Couldn't invite \(person.name). \(failure)"
            } else {
                invited.insert(person.id)
            }
        }
    }
}

/// One fix on request, for "Use my location". Asks for permission the first
/// time; never reports a position it did not get.
@MainActor
final class NativePlanLocationFix: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum Outcome: Equatable { case located(NativePlanPlace), denied, failed }

    @Published private(set) var isLocating = false
    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var waiting: CheckedContinuation<CLLocation?, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func locate() async -> Outcome {
        guard waiting == nil else { return .failed }
        guard CLLocationManager.locationServicesEnabled() else { return .denied }
        let status = manager.authorizationStatus
        if status == .denied || status == .restricted { return .denied }
        isLocating = true
        defer { isLocating = false }
        let fix = await withCheckedContinuation { continuation in
            waiting = continuation
            if status == .notDetermined { manager.requestWhenInUseAuthorization() } else { manager.requestLocation() }
        }
        if fix == nil, manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted { return .denied }
        guard let fix else { return .failed }
        let placemark = try? await geocoder.reverseGeocodeLocation(fix).first
        let label = placemark?.subLocality ?? placemark?.locality
        guard let place = NativePlanPlace(fix: fix, label: label) else { return .failed }
        return .located(place)
    }

    private func finish(_ location: CLLocation?) {
        waiting?.resume(returning: location)
        waiting = nil
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            guard self.waiting != nil else { return }
            switch status {
            case .authorizedAlways, .authorizedWhenInUse: self.manager.requestLocation()
            case .notDetermined: break
            default: self.finish(nil)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor in self.finish(latest) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }
}

/// Where a Plan is happening: a searched area or the guest's own position.
/// Only a place with real coordinates is ever handed back.
private struct NativePlanPlaceField: View {
    @Binding var place: NativePlanPlace?
    @Binding var query: String
    @StateObject private var locationFix = NativePlanLocationFix()
    @State private var results: [NativePlaceSearchResult] = []
    @State private var searching = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let place {
                HStack(spacing: 8) {
                    Image(systemName: "mappin.circle.fill").foregroundColor(NativeTheme.purple)
                    Text(place.label).font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textPrimary)
                    Spacer()
                    Button("Change") { self.place = nil; query = "" }
                        .font(.system(size: 12, weight: .bold)).frame(minHeight: 44)
                        .accessibilityIdentifier("native-plan-place-clear")
                }
                .padding(.horizontal, 12)
                .background(planRowBackground)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityIdentifier("native-plan-place-set")
            } else {
                HStack(spacing: 8) {
                    TextField("Neighborhood, venue or address", text: $query)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(NativeTheme.textPrimary)
                        .submitLabel(.search)
                        .onSubmit { Task { await search() } }
                        .onChange(of: query) { value in
                            if value.utf16.count > NativePlanPlace.labelLimit { query = NativePlanDisplay.clamped(value, utf16Limit: NativePlanPlace.labelLimit) }
                            results = []
                        }
                        .accessibilityIdentifier("native-plan-place-query")
                    Button(action: { Task { await search() } }) {
                        if searching { ProgressView().controlSize(.small) } else { Text("Find").font(.system(size: 13, weight: .bold)) }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(searching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("native-plan-place-search")
                }
                .padding(.horizontal, 12)
                .background(planRowBackground)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                ForEach(results) { result in
                    Button(action: { choose(result) }) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(result.name).font(.system(size: 13, weight: .bold)).foregroundColor(NativeTheme.textPrimary)
                            if !result.address.isEmpty {
                                Text(result.address).font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("native-plan-place-result-\(result.id)")
                }
                Button(action: { Task { await useMyLocation() } }) {
                    HStack(spacing: 6) {
                        if locationFix.isLocating { ProgressView().controlSize(.small) }
                        Label("Use my location", systemImage: "location.fill").font(.system(size: 13, weight: .bold))
                    }
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain).foregroundColor(NativeTheme.purple)
                .disabled(locationFix.isLocating)
                .accessibilityIdentifier("native-plan-place-use-location")
            }
            if let message {
                Text(message).font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.orange)
                    .accessibilityIdentifier("native-plan-place-message")
            }
        }
    }

    private func choose(_ result: NativePlaceSearchResult) {
        guard let chosen = NativePlanPlace(result: result) else { message = "That place has no map location. Pick another."; return }
        place = chosen
        query = chosen.label
        results = []
        message = nil
    }

    @MainActor private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !searching else { return }
        searching = true
        defer { searching = false }
        message = nil
        do {
            let found = try await NativeLiveDiscoveryAPI(client: BytspotAPIClient()).placesTextSearchAnywhere(query: text)
            results = found.filter { NativePlanPlace(result: $0) != nil }
            if results.isEmpty { message = "No places found for “\(text)”. Try a neighborhood and city." }
        } catch {
            message = "Couldn't search places right now. Try again."
        }
    }

    @MainActor private func useMyLocation() async {
        message = nil
        switch await locationFix.locate() {
        case .located(let found):
            place = found
            query = found.label
            results = []
        case .denied:
            message = "Location is off for Bytspot. Turn it on in Settings, or search for the area instead."
        case .failed:
            message = "Couldn't get your location. Try again, or search for the area instead."
        }
    }
}

/// Starting a Plan. Title and intent are the only things the router demands;
/// a time and a size are offered because the coffee sheet prefills from them,
/// and needs are offered because "what a plan still needs" is the whole
/// point of the object. Everything optional is genuinely optional - a Plan
/// with no time is a real state the surface prints as "When TBD".
enum NativePlanCreationStep: Int, CaseIterable {
    case idea, details, review

    var title: String {
        switch self {
        case .idea: return "Idea"
        case .details: return "Details"
        case .review: return "Review"
        }
    }

    var next: Self? { Self(rawValue: rawValue + 1) }
    var previous: Self? { Self(rawValue: rawValue - 1) }
}

struct NativePlanCreateSheet: View {
    @ObservedObject var sessionStore: BytspotSessionStore
    let isEmbedded: Bool
    let onCancel: (() -> Void)?
    let onSavingChanged: (Bool) -> Void
    /// Signing in from the form keeps the draft: the form stays where it is.
    let onSignIn: (() -> Void)?
    let onCreated: (String) -> Void

    init(sessionStore: BytspotSessionStore, template: NativePlanDisplay.PlanTemplate? = nil, railTile: NativePlanRailTile? = nil, isEmbedded: Bool = false, onCancel: (() -> Void)? = nil, onSavingChanged: @escaping (Bool) -> Void = { _ in }, onSignIn: (() -> Void)? = nil, onCreated: @escaping (String) -> Void) {
        self.sessionStore = sessionStore
        self.isEmbedded = isEmbedded
        self.onCancel = onCancel
        self.onSavingChanged = onSavingChanged
        self.onSignIn = onSignIn
        self.onCreated = onCreated
        _title = State(initialValue: template?.title ?? "")
        _intent = State(initialValue: template?.intent ?? "")
        _needs = State(initialValue: Set(template?.needs ?? []))
        _railTile = State(initialValue: railTile)
        _appliedTemplate = State(initialValue: template)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = NativePlanCreationStep.idea
    @State private var submission = NativePlanWriteDraft()
    @State private var bookableDraft = NativePlanBookableDraft()
    @State private var showBookables = false
    @State private var railTile: NativePlanRailTile?
    /// The idea a tile last filled in, so choosing another tile replaces it but never what the guest typed.
    @State private var appliedTemplate: NativePlanDisplay.PlanTemplate?
    private var hasSubmitted: Bool { !submission.allowsEdits }
    private var busy: Bool { submission.isSaving }
    @State private var title: String
    @State private var intent: String
    @State private var setsTime = false
    @State private var startsAt = Date().addingTimeInterval(60 * 60)
    @State private var setsPartySize = false
    @State private var partySize = 2
    @State private var needs: Set<String>
    @State private var place: NativePlanPlace?
    @State private var placeQuery = ""
    @State private var errorMessage: String?
    /// One key for the whole form session, not one per tap. The client times
    /// out at 8s, so a create that commits slowly surfaces as a connection
    /// failure whose copy invites a retry - a fresh key each attempt would
    /// turn that retry into a second Plan instead of the router's idempotent
    /// re-read of the first.
    @State private var idempotencyKey = UUID().uuidString

    private var canSubmit: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !intent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header.id("plan-create-top")
                    progress
                    if !sessionStore.canAttachBearerToken { signInBanner }
                    Group {
                        switch step {
                        case .idea:
                            railTiles
                            field("What to call it", text: $title, limit: 80, identifier: "native-plan-create-title")
                            field("What the plan is", text: $intent, limit: 280, identifier: "native-plan-create-intent")
                        case .details:
                            bookablesRow
                            needsRow
                            whereRow
                            timeRow
                            partySizeRow
                        case .review:
                            review
                        }
                    }
                    .disabled(busy || hasSubmitted)
                    if let errorMessage {
                        Text(errorMessage).font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.orange)
                    }
                }
                .padding(16)
                // The shell owns the floating map/avatar chrome.
                .padding(.top, isEmbedded ? 52 : 0)
            }
            .onChange(of: step) { _ in proxy.scrollTo("plan-create-top", anchor: .top) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { navigationControls }
        .background(NativeDeepSpaceGround())
        // Keep a presented form in place while the write is in flight.
        .interactiveDismissDisabled(busy)
        .accessibilityIdentifier("native-plan-create")
        .sheet(isPresented: $showBookables) {
            NativePlanBookablesPickerSheet(sessionStore: sessionStore, initialDraft: bookableDraft) {
                bookableDraft = $0
            }
        }
    }

    private var railTiles: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("What kind of plan?")
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(NativePlanRailTile.allCases) { tile in
                            Button { chooseTile(tile) } label: { railTileLabel(tile) }
                                .buttonStyle(.plain)
                                .id(tile.id)
                                .accessibilityLabel(tile.label)
                                .accessibilityValue(railTile == tile ? "Selected" : "")
                                .accessibilityAddTraits(railTile == tile ? .isSelected : [])
                                .accessibilityIdentifier("native-plan-create-rail-\(tile.rawValue)")
                        }
                    }
                }
                .onAppear { if let railTile { proxy.scrollTo(railTile.id, anchor: .center) } }
            }
        }
    }

    private func railTileLabel(_ tile: NativePlanRailTile) -> some View {
        let selected = railTile == tile
        return Color.clear
            .frame(width: 116, height: 144)
            .overlay(Image(tile.imageName).resizable().scaledToFill().allowsHitTesting(false).accessibilityHidden(true))
            .overlay(LinearGradient(colors: [.clear, Color.black.opacity(0.80)], startPoint: .center, endPoint: .bottom))
            .overlay(alignment: .bottomLeading) {
                Text(tile.label)
                    .font(.system(size: 13, weight: .black)).foregroundColor(.white)
                    .lineLimit(2).minimumScaleFactor(0.85)
                    .padding(10)
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 18, weight: .bold))
                        .foregroundColor(NativeTheme.cyan).padding(8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(selected ? NativeTheme.cyan.opacity(0.9) : Color.white.opacity(0.12), lineWidth: selected ? 2 : 1))
            .scaleEffect(selected && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.8), value: selected)
    }

    private func chooseTile(_ tile: NativePlanRailTile) {
        nativeImpactLight()
        railTile = tile
        let next = tile.template
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title == appliedTemplate?.title { title = next.title }
        if intent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || intent == appliedTemplate?.intent { intent = next.intent }
        if needs.isEmpty || needs == Set(appliedTemplate?.needs ?? []) { needs = Set(next.needs) }
        appliedTemplate = next
    }

    private var bookablesRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Bookables · Optional")
            Button(action: { showBookables = true }) {
                Label("Add Bookables", systemImage: "plus.circle")
                    .font(.headline).foregroundColor(NativeTheme.textPrimary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.plain)
            .disabled(!sessionStore.canAttachBearerToken)
            .accessibilityIdentifier("native-plan-create-add-bookables")
            if !sessionStore.canAttachBearerToken {
                Text("Sign in to browse Bookables.").font(.footnote).foregroundColor(NativeTheme.textSecondary)
            }
            NativePlanBookableSelectionRows(draft: $bookableDraft, allowsRemoval: !hasSubmitted)
            Text(NativePlanDisplay.bookablesFootnote).font(.footnote).foregroundColor(NativeTheme.textSecondary)
        }
    }

    private var signInBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sign in to save this Plan. What you've written stays here.")
                .font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textPrimary)
            if let onSignIn {
                Button(action: onSignIn) {
                    Text("Sign in").font(.system(size: 13, weight: .black)).foregroundColor(.white)
                        .padding(.horizontal, 16).frame(minHeight: 44)
                        .background(NativeTheme.purple).clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("native-plan-create-sign-in")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(planRowBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("native-plan-create-signed-out")
    }

    private var whereRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Where · Optional")
            NativePlanPlaceField(place: $place, query: $placeQuery)
            Text(NativePlanDisplay.placeFootnote)
                .font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textTertiary)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Start Plan").font(.system(size: 22, weight: .black)).foregroundColor(NativeTheme.textPrimary)
                Spacer()
                Button(action: { if isEmbedded { onCancel?() } else { dismiss() } }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 24, weight: .bold)).foregroundColor(NativeTheme.textSecondary)
                        .frame(width: 44, height: 44)
                }
                .disabled(busy)
                .accessibilityLabel(hasSubmitted ? "Close plan creation" : "Cancel plan creation")
            }
            Text("A Plan is yours to shape. Nothing is booked and nobody is invited until you say so.")
                .font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
        }
    }

    private var progress: some View {
        HStack(spacing: 8) {
            ForEach(NativePlanCreationStep.allCases, id: \.rawValue) { item in
                VStack(alignment: .leading, spacing: 8) {
                    Capsule().fill(item == step ? NativeTheme.purple : NativeTheme.textTertiary.opacity(0.3)).frame(height: 4)
                    Text(item.title).font(.system(size: 13, weight: item == step ? .bold : .medium))
                        .foregroundColor(item == step ? NativeTheme.textPrimary : NativeTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(item.title), step \(item.rawValue + 1) of 3")
                .accessibilityAddTraits(item == step ? .isSelected : [])
                .accessibilityIdentifier("native-plan-step-\(item.rawValue)")
            }
        }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.system(size: 22, weight: .bold)).foregroundColor(NativeTheme.textPrimary)
            Text(intent.trimmingCharacters(in: .whitespacesAndNewlines))
                .foregroundColor(NativeTheme.textSecondary)
            sectionHeader("When")
            Text(setsTime ? startsAt.formatted(date: .abbreviated, time: .shortened) : "When TBD")
            sectionHeader("Where")
            Text(place?.label ?? "To be decided")
            sectionHeader("Group size")
            Text(setsPartySize ? "\(partySize) \(partySize == 1 ? "person" : "people")" : "To be decided")
            sectionHeader("Bookables")
            if bookableDraft.offerings.isEmpty {
                Text("No Bookables selected — you can add them later.").font(.subheadline)
            } else {
                NativePlanBookableSelectionRows(draft: $bookableDraft, allowsRemoval: !hasSubmitted)
            }
            sectionHeader("Still to arrange")
            Text(needs.isEmpty ? "No needs selected" : NativePlanDisplay.normalizedNeeds(needs).map { NativePlanDisplay.needLabel($0) }.joined(separator: ", "))
            Text("Creating a Plan does not book anything or confirm anyone's attendance.")
                .font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
        }
        .foregroundColor(NativeTheme.textPrimary)
        .accessibilityIdentifier("native-plan-create-review")
    }

    private var navigationControls: some View {
        HStack(spacing: 16) {
            if let previous = step.previous {
                Button("Back") { changeStep(previous) }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(busy || hasSubmitted)
                    .accessibilityIdentifier("native-plan-create-back")
            }
            if let next = step.next {
                Button(action: { advance(to: next) }) {
                    Text("Continue").font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white).frame(maxWidth: .infinity, minHeight: 44)
                        .background(NativeTheme.purple)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit || busy)
                .accessibilityIdentifier("native-plan-create-continue")
            } else {
                submitButton
            }
        }
        .padding(16)
        .background(.ultraThinMaterial)
    }

    /// A typed place that was never matched is not a place: say so rather
    /// than drop it on the way to Review.
    private func advance(to next: NativePlanCreationStep) {
        if step == .details, place == nil, !placeQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorMessage = "Pick a match for “\(placeQuery.trimmingCharacters(in: .whitespacesAndNewlines))”, or clear it."
            return
        }
        errorMessage = nil
        changeStep(next)
    }

    private func changeStep(_ next: NativePlanCreationStep) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 1)) {
            step = next
        }
    }

    private func field(_ label: String, text: Binding<String>, limit: Int, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(label)
            TextField("", text: text)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(NativeTheme.textPrimary)
                .padding(12)
                .background(planRowBackground)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                // Clamped to the router's own ceiling, so an over-long entry is
                // stopped while typing rather than rejected after submitting.
                // Counted in UTF-16 because that is what zod's `.max()` counts;
                // measuring grapheme clusters would let an emoji title pass the
                // clamp and still come back 400.
                .onChange(of: text.wrappedValue) { value in
                    if value.utf16.count > limit { text.wrappedValue = NativePlanDisplay.clamped(value, utf16Limit: limit) }
                }
                .accessibilityIdentifier(identifier)
        }
    }

    private var timeRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $setsTime) {
                Text("Set a time").font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textPrimary)
            }
            .accessibilityIdentifier("native-plan-create-sets-time")
            if setsTime {
                DatePicker("", selection: $startsAt, in: Date()...)
                    .datePickerStyle(.compact).labelsHidden()
                    .accessibilityIdentifier("native-plan-create-starts-at")
                // Setting a time also sets when the Plan stops waiting: the
                // router expires a proposed Plan at its start instead of the
                // default week, and the caller should not discover that by
                // finding it marked Expired.
                Text(NativePlanDisplay.timeShortensLifeFootnote)
                    .font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textTertiary)
            }
        }
    }

    private var partySizeRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $setsPartySize) {
                Text("Set a size").font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textPrimary)
            }
            .accessibilityIdentifier("native-plan-create-sets-size")
            if setsPartySize {
                // Twenty, not the router's 200: a Plan is a group going out
                // together, and every supply path Bytspot has today tops out
                // far below that. Raise this when a supply arrives that can
                // actually seat more.
                Stepper(value: $partySize, in: 1...20) {
                    Text("\(partySize) \(partySize == 1 ? "person" : "people")")
                        .font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textPrimary)
                }
                .accessibilityIdentifier("native-plan-create-party-size")
                // A coffee hold caps at eight, so a larger Plan would silently
                // ask for a smaller table. Say so here rather than let the
                // attach sheet quietly reduce the number.
                if let notice = NativePlanDisplay.partySizeExceedsCoffeeNotice(partySize) {
                    Text(notice).font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textTertiary)
                }
            }
        }
    }

    private var needsRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("What it still needs")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(NativePlanDisplay.selectableNeeds, id: \.self) { need in needChip(need) }
            }
            // Seven chips would otherwise read as seven things the app is about to
            // arrange; only the ones local businesses can answer have a supply path.
            Text(NativePlanDisplay.needsFootnote)
                .font(.system(size: 11, weight: .semibold)).foregroundColor(NativeTheme.textTertiary)
        }
    }

    private func needChip(_ need: String) -> some View {
        let chosen = needs.contains(need)
        return Button(action: { if chosen { needs.remove(need) } else { needs.insert(need) } }) {
            Color.white.opacity(0.06)
                .frame(height: 84)
                .overlay {
                    if let image = NativePlanDisplay.needImage(need) {
                        Image(image).resizable().scaledToFill().allowsHitTesting(false)
                    }
                }
                .overlay(LinearGradient(colors: [.clear, Color.black.opacity(0.78)], startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .bottomLeading) {
                    Text(NativePlanDisplay.needLabel(need))
                        .font(.system(size: 14, weight: .black)).foregroundColor(.white)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .padding(10)
                }
                .overlay(alignment: .topTrailing) {
                    if chosen {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20, weight: .bold)).foregroundColor(NativeTheme.purple)
                            .background(Circle().fill(Color.white).padding(3))
                            .padding(8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(chosen ? NativeTheme.purple : Color.white.opacity(0.10), lineWidth: chosen ? 2.5 : 1))
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(NativePlanDisplay.needLabel(need))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("native-plan-create-need-\(need)")
    }

    private var submitButton: some View {
        Button(action: { Task { await submit() } }) {
            Text(busy ? "Working..." : hasSubmitted ? "Retry" : "Create Plan")
                .font(.system(size: 14, weight: .black)).foregroundColor(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(canSubmit ? NativeTheme.purple : NativeTheme.purple.opacity(0.35))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(busy || !canSubmit)
        .accessibilityIdentifier("native-plan-create-submit")
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased()).font(.system(size: 11, weight: .black)).foregroundColor(NativeTheme.textTertiary).tracking(1.2)
    }

    private func submit() async {
        guard step == .review, canSubmit, !busy else { return }
        guard sessionStore.canAttachBearerToken else { errorMessage = "Sign in to start a Plan."; return }
        guard let request = submission.begin(NativePlanContract.createRequest(
            idempotencyKey: idempotencyKey, title: title, intent: intent,
            startsAt: setsTime ? startsAt : nil, partySize: setsPartySize ? partySize : nil,
            needs: needs, bookableSelections: bookableDraft.selections, place: place
        )) else { return }
        onSavingChanged(true)
        defer { submission.finish(); onSavingChanged(false) }
        let api = NativePlanAPI(client: BytspotAPIClient(tokenProvider: { [weak sessionStore] in sessionStore?.token }))
        do {
            let planID = try await api.create(request)
            errorMessage = nil
            onCreated(planID)
            if !isEmbedded { dismiss() }
        } catch {
            if NativePlanDisplay.createFailureIsFinal(error) {
                // Nothing was created, so the next attempt is a new request.
                submission.release()
                idempotencyKey = UUID().uuidString
                errorMessage = NativePlanDisplay.createFailureMessage(for: error)
            } else {
                errorMessage = NativePlanDisplay.createFailureMessage(for: error)
                    + " Retry sends the same Plan and selections. If you close, check My Plans before starting another."
            }
        }
    }
}

extension NativePlanDisplay {
    /// App-authored failure copy, chosen from the status code. Server wording
    /// is never echoed, so an API message cannot rewrite a Bytspot promise.
    static func createFailureMessage(for error: Error) -> String {
        if let urlError = error as? URLError,
           [.timedOut, .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost].contains(urlError.code) {
            return "We couldn't connect. Check your internet and try again."
        }
        guard case let BytspotAPIClient.APIError.server(status, body) = error else { return "That didn't go through." }
        if let known = knownServerMessage(in: body) { return known }
        switch status {
        case 400: return "Check the title and what the plan is, then try again."
        case 401: return "Sign in to start a Plan."
        case 404: return "Something you picked isn't available anymore. Remove it and try again."
        case 409: return "This clashed with an earlier attempt. Change the plan and try again."
        case 429: return "Too many plans just now. Wait a moment and try again."
        default: return "That didn't go through."
        }
    }

    /// Resending the identical request can never fix these, so the draft is
    /// unfrozen for editing instead of offering a Retry that always fails.
    static func createFailureIsFinal(_ error: Error) -> Bool {
        guard case let BytspotAPIClient.APIError.server(status, _) = error else { return false }
        return [400, 404, 409].contains(status)
    }

    /// Server refusals the app repeats word for word. Anything else is
    /// replaced with app copy, so an API message cannot rewrite a promise.
    static let knownServerMessages: Set<String> = [
        "This Plan expired.", "This Plan was cancelled.", "This Plan is full.",
        "A Plan cannot start in the past.", "A Plan cannot end before it starts.", "That location is not valid.",
        "That offering is not available.", "That person could not be found.", "That person is not on this Plan.",
        "Cancel the booking before removing it from the Plan.",
        "This Plan has a booking or pending hold and cannot be deleted.",
        "Another change to this Plan is in flight. Try again.",
    ]

    static func knownServerMessage(in body: String) -> String? {
        let said = NativePlanDemandFailure.serverMessage(in: body)
        return knownServerMessages.contains(said) ? said : nil
    }

    /// Copy for a failed change to an existing Plan.
    static func actionFailureMessage(for error: Error) -> String {
        if let urlError = error as? URLError,
           [.timedOut, .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost].contains(urlError.code) {
            return "We couldn't connect. Check your internet and try again."
        }
        guard case let BytspotAPIClient.APIError.server(status, body) = error else { return "That didn't go through. Try again." }
        if let known = knownServerMessage(in: body) { return known }
        switch status {
        case 401: return "Sign in again to update this Plan."
        case 404: return "This Plan isn't available anymore."
        case 429: return "Too many changes just now. Wait a moment and try again."
        default: return "That didn't go through. Try again."
        }
    }

    /// When the Plan stops working, said before it happens rather than found
    /// out by seeing it marked Expired.
    static func closesLabel(_ plan: NativePlan, now: Date = Date()) -> String? {
        guard let raw = plan.expiresAt, let closes = ISO8601DateFormatter.partyControlDate(from: raw), closes > now else { return nil }
        let when = closes.formatted(date: .abbreviated, time: .shortened)
        switch plan.lifecycle {
        case "proposed": return "Confirm by \(when) or this Plan expires."
        case "confirmed": return "This Plan and its invite link close \(when)."
        default: return nil
        }
    }

    enum PrimePathAction: Equatable {
        case addParty(String)
        case openParty(String)
        case requestCoffee(String)
    }

    /// What a Prime Path card's button does, or nil when it does nothing and
    /// must not be drawn as a button. Suggestions are added by the creator;
    /// an attached room opens its pass; a coffee selection asks for a table.
    static func primePathAction(_ candidate: NativePrimePathCandidate, items: [NativePlan.Item], canEdit: Bool) -> PrimePathAction? {
        if candidate.discovered == true {
            let prefix = "discovered:"
            guard canEdit, candidate.id.hasPrefix(prefix) else { return nil }
            let partyID = String(candidate.id.dropFirst(prefix.count))
            return partyID.isEmpty ? nil : .addParty(partyID)
        }
        guard let item = items.first(where: { $0.id == candidate.id }), item.status != "cancelled" else { return nil }
        if let partyID = item.partyId, !partyID.isEmpty, candidate.capability != "details" { return .openParty(partyID) }
        if canEdit, let spotID = coffeeRequestSpotID(item) { return .requestCoffee(spotID) }
        return nil
    }
}

/// An item's capability chip. Editable chips open a menu, so they show a chevron.
struct NativePlanItemChip: View {
    let title: String
    let editable: Bool

    var body: some View {
        HStack(spacing: 3) {
            Text(title).font(.system(size: 11, weight: .black))
            if editable { Image(systemName: "chevron.down").font(.system(size: 8, weight: .black)) }
        }
        .foregroundColor(NativeTheme.textPrimary)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(NativeTheme.purple.opacity(editable ? 0.4 : 0.25))
        .clipShape(Capsule())
        .frame(minHeight: 32)
        .accessibilityHint(editable ? "Shows options for this item" : "")
    }
}

/// A sent request and the offering it went to, opened to change it.
struct NativePlanChangingRequest: Identifiable {
    let request: NativePlanDemandAsk
    let listing: NativeWindowListing
    var id: String { request.id }
}

/// Requests go to businesses near the Plan, so a Plan without a place cannot send one yet.
struct NativePlanNeedsPlaceView: View {
    let onEdit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Where is this Plan?").font(.system(size: 17, weight: .bold)).foregroundColor(NativeTheme.textPrimary)
            Text("Add a place to the Plan to see Bytspot businesses you can request a booking from.")
                .font(.system(size: 14, weight: .medium)).foregroundColor(NativeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onEdit) {
                Text("Edit time, size & place").font(.system(size: 15, weight: .bold)).foregroundColor(.black)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(NativeTheme.cyan))
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(18)
        .background(NativeDeepSpaceGround())
        .preferredColorScheme(.dark)
    }
}


/// Adds the member's own flight from the number and date on their ticket.
struct NativePlanAddFlightSheet: View {
    let planID: String
    let api: NativePlanFlightsAPI
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var day = Date()
    @State private var share = false
    @State private var saving = false
    @State private var message: String?

    private var trimmed: String { number.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationView {
            Form {
                Section(footer: Text("Use the flight number and date on your ticket. Bytspot follows it on FlightAware and tells you when to leave, about delays and about gate changes.")) {
                    TextField("Flight number, e.g. DL 1234", text: $number)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .accessibilityIdentifier("native-plan-flight-number")
                    DatePicker("Departure date", selection: $day, in: Calendar.current.startOfDay(for: Date())..., displayedComponents: .date)
                        .accessibilityIdentifier("native-plan-flight-date")
                }
                Section(footer: Text("Off: only you see it and get its reminders. On: friends on this Plan see its times and delays, never your gate.")) {
                    Toggle("Share with the Plan", isOn: $share).tint(NativeTheme.cyan)
                        .accessibilityIdentifier("native-plan-flight-share")
                }
                if let message {
                    Text(message).foregroundColor(NativeTheme.orange).accessibilityIdentifier("native-plan-flight-error")
                }
            }
            .navigationTitle("Add your flight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Finding…" : "Add") { Task { await save() } }
                        .disabled(saving || trimmed.count < 3)
                        .accessibilityIdentifier("native-plan-flight-save")
                }
            }
        }
    }

    @MainActor private func save() async {
        saving = true
        defer { saving = false }
        do {
            _ = try await api.add(planID: planID, flight: trimmed, date: NativePlanFlightDisplay.dayString(day), share: share)
            dismiss()
        } catch {
            message = NativePlanDemandFailure.message(for: error)
        }
    }
}
