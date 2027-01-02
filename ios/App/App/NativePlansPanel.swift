import CoreLocation
import EventKit
import EventKitUI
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
        var thumbnailURL: String? = nil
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
        var offerPriceCents: Int? = nil
        /// A venue slug, when the Plan item names one. Absent on today's rows.
        var venueSlug: String? = nil
        /// A ride or car the creator books with the provider. Absent on a guest's copy.
        var handoff: Handoff? = nil
    }
    struct Handoff: Codable, Equatable {
        let kind: String
        let provider: String
        let label: String
        let url: String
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
    var budgetCents: Int? = nil
    var sharedEstimateCents: Int? = nil
    var eachEstimateCents: Int? = nil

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

    /// The zone the place keeps, from Apple's geocoder. Nil when it can't be told.
    func timeZone() async -> TimeZone? {
        let point = CLLocation(latitude: latitude, longitude: longitude)
        return (try? await CLGeocoder().reverseGeocodeLocation(point))?.first?.timeZone
    }
}

struct NativePlansList: Codable { let plans: [NativePlan] }

/// Catalog identity is a source reference, never a persisted BYT Bookable ID.
struct NativePlanBookableSelection: Codable, Equatable, Hashable, Identifiable {
    enum SourceKind: String, Codable { case coffeeSpot, party, listedPlace, googlePlace }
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
    /// The source's own cover. Neither this nor the provider label is a booking action.
    let coverURL: URL?
    var motionURL: URL? = nil
    var thumbnailURL: URL? = nil
    var photoAttribution: String? = nil
    var googlePlaceId: String? = nil
    let bookingProviderLabel: String?

    init(id: String, sourceKind: NativePlanBookableSelection.SourceKind, sourceId: String,
         category: String, title: String, subtitle: String?, capability: String,
         startsAt: String? = nil, endsAt: String? = nil, capacity: Int? = nil,
         spacesRemaining: Int? = nil, requiredMembershipTier: String? = nil,
         venueName: String? = nil, latitude: Double? = nil, longitude: Double? = nil, coverURL: URL? = nil,
         bookingProviderLabel: String? = nil) {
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
        self.bookingProviderLabel = bookingProviderLabel
    }
    var selection: NativePlanBookableSelection { .init(sourceKind: sourceKind, sourceId: sourceId) }

    var listedStopMetadata: String {
        let label = NativePlanListedCategory(rawValue: category)?.title ?? category.capitalized
        return [label, bookingProviderLabel?.trimmingCharacters(in: .whitespacesAndNewlines)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct NativePlanBookables: Codable { let offerings: [NativePlanBookableOffering] }

enum NativePlanListedCategory: String, CaseIterable {
    case all, dining, stay, parking, coffee, nightlife

    var title: String { self == .dining ? "Dinner" : rawValue.capitalized }
    var icon: String {
        switch self {
        case .all: return "mappin"
        case .dining: return "fork.knife"
        case .stay: return "bed.double.fill"
        case .parking: return "parkingsign.circle.fill"
        case .coffee: return "cup.and.saucer.fill"
        case .nightlife: return "music.note"
        }
    }
}

/// Getting there, on Add a stop: a ride or a car the guest books with the provider.
enum NativePlanTransport: String, CaseIterable {
    case ride, car

    var title: String { self == .ride ? "Ride" : "Car pickup" }

    static func providerName(_ id: String) -> String {
        if id == "uber" { return "Uber" }
        if id == "lyft" { return "Lyft" }
        return carProviders.first { $0.id == id }?.name ?? id.capitalized
    }

    struct CarProvider { let id: String; let name: String; let detail: String }
    static let carProviders: [CarProvider] = [
        .init(id: "turo", name: "Turo", detail: "Cars from local hosts"),
        .init(id: "zipcar", name: "Zipcar", detail: "Cars by the hour or day"),
        .init(id: "enterprise", name: "Enterprise", detail: "Rental car"),
        .init(id: "hertz", name: "Hertz", detail: "Rental car"),
        .init(id: "avis", name: "Avis", detail: "Rental car"),
    ]
}

/// No implicit device location or default city. Coordinates always travel together.
struct NativePlanListedStopQuery: Equatable {
    let query: String
    let category: NativePlanListedCategory
    let origin: NativePlanPlace?

    init(query: String, category: NativePlanListedCategory, origin: NativePlanPlace?) {
        self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.category = category
        self.origin = origin
    }

    var input: [String: Any] {
        var input: [String: Any] = ["category": category.rawValue, "includePlaces": true]
        if !query.isEmpty { input["query"] = query }
        if let origin { input["latitude"] = origin.latitude; input["longitude"] = origin.longitude }
        return input
    }

    /// How far browsing reaches from the Plan, matching the server. A stay is worth a longer drive.
    static func radiusMiles(for category: NativePlanListedCategory) -> Double { category == .stay ? 50 : 25 }

    /// A searched place outside the distance Bytspot calls "near" this Plan.
    func isFar(_ offering: NativePlanBookableOffering) -> Bool {
        let category = NativePlanListedCategory(rawValue: offering.category) ?? self.category
        return miles(to: offering).map { $0 > Self.radiusMiles(for: category) } ?? false
    }

    func miles(to offering: NativePlanBookableOffering) -> Double? {
        guard let origin, let lat = offering.latitude, let lng = offering.longitude,
              NativeVenueSummary.hasValidMapCoordinate(latitude: lat, longitude: lng) else { return nil }
        let coordinate = NativeLocationCoordinate(latitude: origin.latitude, longitude: origin.longitude, isFallback: false)
        guard let miles = coordinate.distanceMiles(toLatitude: lat, longitude: lng), miles.isFinite else { return nil }
        return miles
    }

    func ordered(_ rows: [NativePlanBookableOffering]) -> [NativePlanBookableOffering] {
        guard origin != nil else { return rows }
        // Unknown distances follow known ones; keep the API order for ties.
        let ranked = rows.enumerated().map { index, row in
            (index: index, row: row, distance: miles(to: row) ?? Double.infinity)
        }
        return ranked.sorted { ($0.distance, $0.index) < ($1.distance, $1.index) }.map { $0.row }
    }
}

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
/// A ride or car chosen while starting a Plan. It becomes a Plan line when the Plan is created.
struct NativePlanDraftHandoff: Equatable, Identifiable {
    let id = UUID()
    let kind: NativePlanTransport
    let provider: String
    /// Only a ride has one.
    let dropoff: NativeValetPlace?
    /// The guest's own word that they booked it during Start plan.
    var bookedFor: Date?
    var booked = false

    var providerName: String { NativePlanTransport.providerName(provider) }

    func title(area: NativePlanPlace?) -> String {
        if kind == .ride, let dropoff { return "Ride to \(dropoff.name) · \(providerName)" }
        if let area, area.label != NativePlanPlace.fallbackLabel { return "Car near \(area.label) · \(providerName)" }
        return "Car pickup · \(providerName)"
    }

    var input: [String: Any] {
        var line: [String: Any] = ["kind": kind.rawValue, "provider": provider]
        if kind == .ride, let dropoff {
            line["dropoff"] = ["label": NativePlanDisplay.clamped(dropoff.name, utf16Limit: 80), "latitude": dropoff.latitude, "longitude": dropoff.longitude]
        }
        if booked {
            line["booked"] = true
            if let bookedFor { line["bookedFor"] = ISO8601DateFormatter().string(from: bookedFor) }
        }
        return line
    }
}

struct NativePlanBookableDraft: Equatable {
    static let limit = 12
    static let handoffLimit = 4
    private(set) var offerings: [NativePlanBookableOffering] = []
    /// Rides and cars chosen while starting a Plan.
    var handoffs: [NativePlanDraftHandoff] = []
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

/// A saved-plan Done is a single atomic selection write. After a lost reply,
/// keep the exact account, destination and source IDs until a fresh read can
/// establish success (or the same deduplicated request needs to be replayed).
@MainActor
final class NativePlanStopSubmission: ObservableObject {
    private struct Attempt {
        let planID: String
        let userID: String
        let selections: [NativePlanBookableSelection]
        var request: NativePlanWriteRequest { NativePlanContract.addRequest(planID: planID, selections: selections) }
    }

    private enum Presence { case complete, missing, blocked }

    @Published private(set) var isSaving = false
    @Published private(set) var message: String?
    private var pending: Attempt?
    var allowsEdits: Bool { !isSaving && pending == nil }

    func save(planID: String, userID: String, selections: [NativePlanBookableSelection],
              api: NativeDiscoverPlanAdding, isCurrent: () -> Bool) async -> Bool {
        guard !isSaving, isCurrent() else { return false }
        let reconciling = pending != nil
        let attempt = pending ?? Attempt(planID: planID, userID: userID, selections: selections)
        guard attempt.planID == planID, attempt.userID == userID, !attempt.selections.isEmpty else { return false }
        isSaving = true
        message = nil
        defer { isSaving = false }
        func presence(in current: NativePlan) -> Presence {
            guard current.id == planID, NativeDiscoverAddToPlanModel.isEditable(current, userID: userID) else {
                message = "This plan is no longer editable by you. Close to see its latest itinerary."
                return .blocked
            }
            var complete = true
            for selection in attempt.selections {
                let matches = current.items.filter { NativePlanDisplay.selectedSourceIDs(in: [$0]).contains(selection.id) }
                let active = matches.filter { $0.status != "cancelled" }
                guard active.count <= 1, matches.isEmpty || !active.isEmpty else {
                    message = "This stop has conflicting or cancelled entries. Check the itinerary before adding it."
                    return .blocked
                }
                if active.isEmpty { complete = false }
            }
            return complete ? .complete : .missing
        }

        do {
            let before = try await api.get(planID)
            guard isCurrent(), !Task.isCancelled else { return false }
            switch presence(in: before) {
            case .complete: pending = nil; return true
            case .blocked: return false
            case .missing: break
            }
            pending = attempt
            do {
                _ = try await api.addBookables(attempt.request)
            } catch {
                guard isCurrent(), !Task.isCancelled else { return false }
                // Only the mutation itself can definitively refuse a first attempt.
                if !reconciling, case let BytspotAPIClient.APIError.server(status, _) = error,
                   [400, 403, 404, 409, 422].contains(status) {
                    pending = nil
                    message = "The plan didn’t accept these stops. Review your selections or close to refresh the itinerary."
                    return false
                }
                // A lost reply may still have committed. Check exactly as for an acknowledgement.
            }
            guard isCurrent(), !Task.isCancelled else { return false }
            let after = try await api.get(planID)
            guard isCurrent(), !Task.isCancelled else { return false }
            switch presence(in: after) {
            case .complete: pending = nil; return true
            case .blocked: return false
            case .missing: break
            }
        } catch {
            guard isCurrent(), !Task.isCancelled else { return false }
        }
        message = pending == nil ? "Couldn’t check the plan. Try Done again."
            : "The stops may already be in your plan. Check save to verify them before retrying the same selections."
        return false
    }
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

/// One Add a stop answer: Bytspot's listings first, then Google places Bytspot hasn't listed.
struct NativePlanStopSearchResults: Equatable {
    /// `nearby` is browsing around the Plan within `radiusMiles`; `search` is a typed name anywhere.
    enum Scope: String { case nearby, search, all }
    var listed: [NativePlanBookableOffering] = []
    var places: [NativePlanBookableOffering] = []
    var scope: Scope = .all
    var radiusMiles: Double?
    /// Google was asked and couldn't answer, which is not the same as "nothing here".
    var placesUnavailable = false
}

private struct NativePlanStopSearchPayload: Decodable {
    let offerings: [NativePlanBookableOffering]
    let places: [NativePlanBookableOffering]?
    let scope: String?
    let radiusMiles: Double?
    let placesSource: String?
}

/// Generation, not just category equality: Coffee → Party → Coffee must not
/// accept the first Coffee response after the last request starts.
struct NativePlanBookableLoadState {
    private(set) var generation = UUID()
    private(set) var offerings: [NativePlanBookableOffering] = []
    private(set) var places: [NativePlanBookableOffering] = []
    private(set) var scope = NativePlanStopSearchResults.Scope.all
    private(set) var placesUnavailable = false
    private(set) var isLoading = false
    private(set) var failed = false
    mutating func begin() -> UUID {
        generation = UUID(); offerings = []; places = []; placesUnavailable = false; failed = false; isLoading = true
        return generation
    }
    mutating func finish(_ rows: [NativePlanBookableOffering]?, generation: UUID) {
        finish(results: rows.map { NativePlanStopSearchResults(listed: $0) }, generation: generation)
    }
    mutating func finish(results: NativePlanStopSearchResults?, generation: UUID) {
        guard generation == self.generation else { return }
        isLoading = false; failed = results == nil
        var seen = Set<String>()
        offerings = (results?.listed ?? []).filter { seen.insert($0.selection.id).inserted }
        places = (results?.places ?? []).filter { seen.insert($0.selection.id).inserted }
        scope = results?.scope ?? .all
        placesUnavailable = results?.placesUnavailable ?? false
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

    func stopSearch(_ query: NativePlanListedStopQuery) async throws -> NativePlanStopSearchResults {
        let payload = try await client.trpcQueryPayload(path: "/trpc/plans.listedStops", input: query.input)
        guard let object = payload as? [String: Any] else { throw BytspotAPIClient.APIError.invalidResponse }
        let decoded = try JSONDecoder().decode(NativePlanStopSearchPayload.self, from: JSONSerialization.data(withJSONObject: object))
        func valid(_ rows: [NativePlanBookableOffering], _ kind: NativePlanBookableSelection.SourceKind) -> Bool {
            rows.allSatisfy { $0.sourceKind == kind && $0.capability == "details" && !$0.sourceId.isEmpty && $0.id == $0.selection.id }
        }
        let places = decoded.places ?? []
        guard valid(decoded.offerings, .listedPlace), valid(places, .googlePlace) else { throw BytspotAPIClient.APIError.invalidResponse }
        // An older server sends no scope and never limits by distance, so claim nothing about nearness.
        let scope = decoded.scope.flatMap(NativePlanStopSearchResults.Scope.init(rawValue:)) ?? (query.query.isEmpty ? .all : .search)
        return NativePlanStopSearchResults(listed: query.ordered(decoded.offerings), places: places, scope: scope,
                                           radiusMiles: scope == .nearby ? decoded.radiusMiles : nil,
                                           placesUnavailable: decoded.placesSource == "unavailable")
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

    struct AddedHandoff: Decodable { let id: String; let title: String; let url: String? }

    /// A ride line: the app the guest opened and where it drops off. Nothing is booked.
    func addRide(planID: String, provider: String, dropoff: NativeValetPlace) async throws -> AddedHandoff {
        try await client.trpcDecode(AddedHandoff.self, path: "/trpc/plans.addHandoff", method: "POST", input: [
            "planId": planID, "kind": "ride", "provider": provider,
            "dropoff": ["label": NativePlanDisplay.clamped(dropoff.name, utf16Limit: 80), "latitude": dropoff.latitude, "longitude": dropoff.longitude],
        ])
    }

    /// A car line for the Plan's area. Nothing is booked.
    func addCar(planID: String, provider: String) async throws -> AddedHandoff {
        try await client.trpcDecode(AddedHandoff.self, path: "/trpc/plans.addHandoff", method: "POST", input: ["planId": planID, "kind": "car", "provider": provider])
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
        let payload = try await client.trpcQueryPayload(path: "/trpc/plans.stopDetails", input: ["planId": planID, "includeManualListings": true])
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
        let placeId: String?
        let photoUrl: String?
        var photoAttribution: String? = nil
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
    /// Whether Find a flight may be offered. Older servers omit it, so it stays hidden.
    var search: Bool? = nil
}

/// A city or airport to fly from or to. A city code covers all of its airports.
struct NativeFlightPlace: Codable, Equatable, Identifiable {
    let code: String
    let kind: String
    let name: String
    let country: String?
    let lat: Double?
    let lng: Double?
    /// The city an airport serves. Older servers omit it.
    var city: String? = nil

    var id: String { code }
    var label: String { "\(name) (\(code))" }
    var detail: String { [kind == "city" ? "All airports" : "Airport", country].compactMap { $0 }.joined(separator: " · ") }
}

/// A trip to look up. Days are the ones the member picked on their own calendar.
struct NativeFlightTrip: Equatable {
    static let travelerRange = 1...9
    /// The booking link carries no year, so the server takes dates up to about 11 months ahead.
    static let furthestDays = 329
    let from: String
    let to: String
    let departOn: String
    let returnOn: String?
    let travelers: Int

    var input: [String: Any] {
        var value: [String: Any] = ["from": from, "to": to, "departOn": departOn, "travelers": travelers]
        if let returnOn { value["returnOn"] = returnOn }
        return value
    }
}

struct NativeFlightFares: Decodable, Equatable {
    struct Hint: Decodable, Equatable {
        /// "dates" is the member's own dates; "month" is any day in the same month.
        let scope: String
        let fromUsd: Int
    }
    let url: String
    let hint: Hint?

    /// Only Travelpayouts' own redirect opens. Anything else is refused.
    var link: URL? {
        guard let url = URL(string: url), url.scheme == "https", url.host == "tp.media", url.user == nil, url.port == nil else { return nil }
        return url
    }
}

/// Where Find a flight was opened. Travelpayouts reports clicks by it.
enum NativeFlightSurface: String { case plan, discover, home }

struct NativeFlightSearchAPI {
    let client: BytspotAPIClient
    var surface = NativeFlightSurface.plan

    /// Needs no sign-in. An older server has no such route, which reads as off.
    func isOffered() async throws -> Bool {
        struct Status: Decodable { let search: Bool }
        let payload = try await client.trpcQueryPayload(path: "/trpc/flightSearch.status", input: [:])
        return try JSONDecoder().decode(Status.self, from: JSONSerialization.data(withJSONObject: payload)).search
    }

    func places(_ term: String) async throws -> [NativeFlightPlace] {
        struct Found: Decodable { let places: [NativeFlightPlace] }
        let payload = try await client.trpcQueryPayload(path: "/trpc/flightSearch.places", input: ["term": term])
        return try JSONDecoder().decode(Found.self, from: JSONSerialization.data(withJSONObject: payload)).places
    }

    func fares(_ trip: NativeFlightTrip) async throws -> NativeFlightFares {
        let payload = try await client.trpcQueryPayload(path: "/trpc/flightSearch.trip", input: trip.input.merging(["surface": surface.rawValue]) { $1 })
        return try JSONDecoder().decode(NativeFlightFares.self, from: JSONSerialization.data(withJSONObject: payload))
    }
}

enum NativeFlightSearchDisplay {
    static let disclosure = "Paid link. Aviasales shows live fares and sends you to an airline or agency to book. Nothing is booked in Bytspot."
    static let originKey = "bytspot.flightSearch.origin"

    /// A recent fare in plain words. It is never presented as the price of the member's trip.
    static func hint(_ hint: NativeFlightFares.Hint?, trip: NativeFlightTrip) -> String? {
        guard let hint, hint.fromUsd > 0 else { return nil }
        let price = "$\(hint.fromUsd) per person"
        if hint.scope == "dates" { return "Recently seen for your dates: from \(price). Live prices may differ, and bags may cost extra." }
        guard hint.scope == "month", let leaving = month(trip.departOn) else { return nil }
        let back = trip.returnOn.flatMap(month)
        let months = back.map { $0 == leaving ? leaving : "\(leaving)–\($0)" } ?? leaving
        return "Recent \(months) \(trip.returnOn == nil ? "one-way fares" : "round trips"): from \(price). Your dates may cost more, and bags may cost extra."
    }

    private static func month(_ day: String) -> String? {
        let parts = day.split(separator: "-")
        guard parts.count == 3, let number = Int(parts[1]), (1...12).contains(number) else { return nil }
        return Calendar(identifier: .gregorian).monthName(number)
    }

    /// The Plan's day at its own place, as the same day on the member's calendar.
    static func day(_ iso: String?, zone: TimeZone?, calendar: Calendar = .current) -> Date? {
        guard let date = NativePlanTimelineDisplay.date(iso) else { return nil }
        var here = Calendar(identifier: .gregorian)
        here.timeZone = calendar.timeZone
        var there = here
        there.timeZone = zone ?? here.timeZone
        return here.date(from: there.dateComponents([.year, .month, .day], from: date))
    }

    /// Every day a trip may use.
    static func days(_ now: Date, calendar: Calendar = .current) -> ClosedRange<Date> {
        let today = calendar.startOfDay(for: now)
        return today...(calendar.date(byAdding: .day, value: NativeFlightTrip.furthestDays, to: today) ?? today)
    }

    /// The Plan's days, or two nights from its start when it has no end. Both always fall inside `days`.
    static func tripDays(startsAt: String?, endsAt: String?, zone: TimeZone?, now: Date, calendar: Calendar = .current) -> (leave: Date, back: Date) {
        let range = days(now, calendar: calendar)
        func within(_ date: Date) -> Date { min(max(date, range.lowerBound), range.upperBound) }
        let leave = within(day(startsAt, zone: zone, calendar: calendar) ?? range.lowerBound)
        let back = day(endsAt, zone: zone, calendar: calendar) ?? calendar.date(byAdding: .day, value: 2, to: leave) ?? leave
        return (leave, max(leave, within(back)))
    }

    /// What to look the Plan's area up as: "Midtown, Atlanta" tries both parts.
    static func areaTerms(_ label: String?) -> [String] {
        (label ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 && $0.lowercased() != NativePlanPlace.fallbackLabel.lowercased() }.prefix(2).map { String($0.prefix(60)) }
    }

    /// The match that is really where the Plan is, so another city of the same name is never filled in.
    static func destination(_ places: [NativeFlightPlace], latitude: Double?, longitude: Double?) -> NativeFlightPlace? {
        guard let latitude, let longitude else { return nil }
        let plan = NativeLocationCoordinate(latitude: latitude, longitude: longitude, isFallback: false)
        return places.first { place in (plan.distanceMiles(toLatitude: place.lat, longitude: place.lng) ?? .infinity) <= 60 }
    }

    static func savedOrigin(_ defaults: UserDefaults = .standard) -> NativeFlightPlace? {
        defaults.data(forKey: originKey).flatMap { try? JSONDecoder().decode(NativeFlightPlace.self, from: $0) }
    }

    static func saveOrigin(_ place: NativeFlightPlace, _ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(place), forKey: originKey)
    }
}

private extension Calendar {
    func monthName(_ number: Int) -> String {
        var english = self
        english.locale = Locale(identifier: "en_US_POSIX")
        return english.monthSymbols[number - 1]
    }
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

    /// YYYY-MM-DD for the day the member picked. Always Gregorian, whatever calendar the iPhone shows.
    static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

struct NativePlanBudget {
    var limit: String
    var shared: String
    var each: String

    init(plan: NativePlan? = nil) {
        func amount(_ cents: Int?) -> String {
            cents.map { String(format: "%d.%02d", $0 / 100, $0 % 100) } ?? ""
        }
        limit = amount(plan?.budgetCents)
        shared = amount(plan?.sharedEstimateCents)
        each = amount(plan?.eachEstimateCents)
    }

    static func cents(_ text: String) -> Int? {
        guard !text.isEmpty, text.range(of: #"\A[0-9]+(?:[.,][0-9]{1,2})?\z"#, options: .regularExpression) != nil else { return nil }
        let parts = text.split(whereSeparator: { $0 == "." || $0 == "," })
        guard let dollars = Int(parts[0]), dollars <= 100_000 else { return nil }
        let fraction = parts.count == 2 ? Int((String(parts[1]) + "0").prefix(2)) ?? 0 : 0
        let value = dollars * 100 + fraction
        return value <= 10_000_000 ? value : nil
    }

    static func money(_ cents: Int) -> String {
        (Double(cents) / 100).formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }

    var problem: String? {
        [limit, shared, each].contains { !$0.isEmpty && Self.cents($0) == nil }
            ? "Use $0–$100,000 with up to two decimal places per amount." : nil
    }

    var isEmpty: Bool { limit.isEmpty && shared.isEmpty && each.isEmpty }

    func write(to input: inout [String: Any], original: NativePlan? = nil) {
        func set(_ key: String, _ text: String, _ old: Int?) {
            let amount = Self.cents(text)
            if amount != old { input[key] = amount.map { $0 as Any } ?? NSNull() }
        }
        set("budgetCents", limit, original?.budgetCents)
        set("sharedEstimateCents", shared, original?.sharedEstimateCents)
        set("eachEstimateCents", each, original?.eachEstimateCents)
    }

    func summary(size: Int?, items: [NativePlan.Item] = []) -> [String] {
        if let problem { return [problem] }
        let active = items.filter { $0.status != "cancelled" }
        let offers = active.compactMap(\.offerPriceCents)
        let cap = Self.cents(limit)
        var lines: [String] = []
        if let cap { lines.append("Group budget: \(Self.money(cap))") }
        if let shared = Self.cents(shared) { lines.append("Shared estimate: \(Self.money(shared))") }
        if let each = Self.cents(each) { lines.append("Other estimate: \(Self.money(each)) per person") }
        let offerTotal = offers.reduce(0, +)
        if !offers.isEmpty { lines.append("Accepted offers: \(Self.money(offerTotal)) per person") }
        if let size, size > 0 {
            func share(_ amount: Int) -> String { Self.money(Int((Double(amount) / Double(size)).rounded())) }
            if let cap { lines[0] += " · about \(share(cap)) each" }
            if !offers.isEmpty || !shared.isEmpty || !each.isEmpty {
                let total = (offerTotal + (Self.cents(each) ?? 0)) * size + (Self.cents(shared) ?? 0)
                lines.append("Estimated so far: \(Self.money(total)) · about \(share(total)) each")
                if let cap {
                    lines.append(total > cap ? "\(Self.money(total - cap)) over budget" : "\(Self.money(cap - total)) left before any missing costs")
                }
            } else { lines.append("No costs entered or verified yet.") }
        } else { lines.append("Set a group size to calculate shares.") }
        if active.count > offers.count { lines.append("Stops without an offer price: \(active.count - offers.count). Include these in your estimates.") }
        return lines
    }
}

struct NativePlanDates: Equatable {
    var enabled: Bool
    var start: Date
    var end: Date?
    var zone: TimeZone?
    let originalStart: Date?

    init(plan: NativePlan? = nil, now: Date = Date()) {
        let saved = NativePlanTimelineDisplay.date(plan?.startsAt)
        originalStart = saved
        enabled = saved != nil
        start = saved ?? Self.minute(now).addingTimeInterval(3600)
        end = NativePlanTimelineDisplay.date(plan?.endsAt)
        zone = NativePlanTimeZone.zone(plan?.timeZone)
    }

    static func minute(_ date: Date) -> Date { Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 / 60) * 60) }
    var startsAt: Date? { enabled ? start : nil }
    var endsAt: Date? { enabled ? end : nil }

    func problem(now: Date = Date()) -> String? {
        guard enabled else { return nil }
        if start != originalStart && start < Self.minute(now) { return "Choose a start time that hasn’t passed." }
        if let end, Self.minute(end) <= Self.minute(start) || end <= now { return "Choose an end after the start and in the future." }
        return nil
    }

    mutating func changeZone(to next: TimeZone?) {
        let old = zone ?? .current
        start = NativePlanTimeZone.sameWallTime(start, from: old, to: next ?? .current)
        end = end.map { NativePlanTimeZone.sameWallTime($0, from: old, to: next ?? .current) }
        zone = next
    }

    /// Moves suggested times that have already passed to an hour from now. Never used on times the member picked.
    mutating func bringForward(now: Date = Date()) {
        guard enabled else { return }
        let soonest = Self.minute(now).addingTimeInterval(3600)
        start = max(start, soonest)
        end = end.map { max($0, start.addingTimeInterval(3600)) }
    }

    var label: String {
        func stamp(_ date: Date) -> String {
            let suffix = NativePlanTimeZone.suffix(zone, at: date).map { " \($0)" } ?? ""
            return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone ?? .current)) + suffix
        }
        return stamp(start) + (end.map { " – " + stamp($0) } ?? "")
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
        place: NativePlanPlace? = nil, handoffs: [NativePlanDraftHandoff] = [],
        endsAt: Date? = nil, budget: NativePlanBudget = NativePlanBudget()
    ) -> NativePlanWriteRequest {
        var input = createInput(idempotencyKey: idempotencyKey, title: title, intent: intent,
                                startsAt: startsAt, partySize: partySize, needs: needs, place: place, endsAt: endsAt, budget: budget)
        let selections = selectionInput(bookableSelections)
        // Preserve the existing no-selection create contract. Selected creation
        // is ONE atomic write, never create followed by a series of attaches.
        let selected = !selections.isEmpty || !handoffs.isEmpty
        if selected { input["bookableSelections"] = selections }
        if !handoffs.isEmpty { input["handoffs"] = handoffs.map(\.input) }
        return NativePlanWriteRequest(path: selected ? "/trpc/plans.createWithBookables" : "/trpc/plans.create", input: input)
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
        place: NativePlanPlace? = nil,
        endsAt: Date? = nil, budget: NativePlanBudget = NativePlanBudget()
    ) -> [String: Any] {
        var input: [String: Any] = [
            "idempotencyKey": idempotencyKey,
            "title": title.trimmingCharacters(in: .whitespacesAndNewlines),
            "intent": intent.trimmingCharacters(in: .whitespacesAndNewlines),
            "needs": NativePlanDisplay.normalizedNeeds(needs),
        ]
        if let startsAt {
            input["startsAt"] = ISO8601DateFormatter.partyControlInstant.string(from: startsAt)
            if let endsAt { input["endsAt"] = ISO8601DateFormatter.partyControlInstant.string(from: endsAt) }
        }
        budget.write(to: &input)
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
    static func updateInput(planID: String, original: NativePlan, startsAt: Date?, partySize: Int?, place: NativePlanPlace?,
                            endsAt: Date? = nil, budget: NativePlanBudget? = nil) -> [String: Any] {
        var input: [String: Any] = ["planId": planID]
        let originalStart = original.startsAt.flatMap { ISO8601DateFormatter.partyControlDate(from: $0) }
        if originalStart.map({ Int($0.timeIntervalSince1970 / 60) }) != startsAt.map({ Int($0.timeIntervalSince1970 / 60) }) {
            input["startsAt"] = startsAt.map { ISO8601DateFormatter.partyControlInstant.string(from: $0) as Any } ?? NSNull()
        }
        let end = startsAt == nil ? nil : endsAt
        if NativePlanTimelineDisplay.date(original.endsAt).map(NativePlanDates.minute) != end.map(NativePlanDates.minute) {
            input["endsAt"] = end.map { ISO8601DateFormatter.partyControlInstant.string(from: $0) as Any } ?? NSNull()
        }
        budget?.write(to: &input, original: original)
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

/// A flight search turned into the start of a Plan. Everything stays editable in Start Plan.
struct NativePlanTripDraft: Equatable {
    let city: String
    let place: NativePlanPlace?
    let startsAt: Date
    let endsAt: Date?
    let partySize: Int

    /// Noon on the day they leave to 6 PM on the day they return, on the member's calendar.
    init(to destination: NativeFlightPlace, departs: Date, returns: Date?, travelers: Int, now: Date = Date(), calendar: Calendar = .current) {
        func at(_ hour: Int, _ day: Date) -> Date { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day }
        city = destination.city ?? destination.name
        place = destination.lat.flatMap { lat in destination.lng.flatMap { NativePlanPlace(label: destination.city ?? destination.name, latitude: lat, longitude: $0) } }
        let start = max(at(12, departs), NativePlanDates.minute(now).addingTimeInterval(3600))
        startsAt = start
        endsAt = returns.map { max(at(18, $0), start.addingTimeInterval(3600)) }
        partySize = travelers
    }

    var template: NativePlanDisplay.PlanTemplate {
        .init(id: "trip", title: NativePlanDisplay.clamped("Trip to \(city)", utf16Limit: 80), intent: NativePlanDisplay.clamped("A trip to \(city).", utf16Limit: 280), needs: ["stay", "flight"])
    }

    var dates: NativePlanDates {
        var dates = NativePlanDates()
        dates.enabled = true
        dates.start = startsAt
        dates.end = endsAt
        return dates
    }
}

/// A Plan card on Home opening Start Plan on a rail, with an optional idea in place of the rail's own.
struct NativePlanHandoff: Equatable {
    let tile: NativePlanRailTile
    var templateID: String?
    var trip: NativePlanTripDraft?
    let id = UUID()

    var template: NativePlanDisplay.PlanTemplate {
        trip?.template ?? templateID.flatMap(NativePlanDisplay.planTemplate(id:)) ?? tile.template
    }
}

extension NativePlanRailTile {
    /// Where Add a stop opens for this kind of Plan. Nil opens All.
    var stopCategory: NativePlanListedCategory? {
        switch self {
        case .eatDrink, .celebrate: return .dining
        case .nightlife: return .nightlife
        case .stay: return .stay
        case .move: return .parking
        default: return nil
        }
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

    static func itemStatusLabel(_ item: NativePlan.Item, isCreator: Bool = true) -> String {
        if item.status == "cancelled" { return itemStatusLabel(item.status) }
        if item.booked == true || item.status == "booked" { return "Booked" }
        // The guest's word, labelled as theirs so it never reads as Bytspot's.
        if item.guestBooking != nil { return isCreator ? "Booked (by you)" : "Booked (reported by host)" }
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
        let site: String?
        var isProvider: Bool { site != nil }
        var title: String { site.map { "Book on \($0)" } ?? (url.scheme == "tel" ? "Call" : "Visit website") }
    }

    static func stopBooking(_ item: NativePlan.Item, details: NativePlanStopDetails.Stop?) -> StopBookingAction? {
        guard item.status == "available", item.booked != true, item.guestBooking == nil else { return nil }
        if let handoff = item.handoff {
            guard let url = handoffURL(handoff) else { return nil }
            return StopBookingAction(url: url, site: handoff.label)
        }
        let booking = details?.itemId == item.id ? details?.booking : nil
        if let booking, booking.kind == "provider", let provider = booking.provider,
           let checked = NativeVenueDetailsDTO.tableBooking(["provider": provider, "url": booking.url]) {
            return StopBookingAction(url: checked.url, site: checked.label)
        }
        if let listed = tableBooking(item) { return StopBookingAction(url: listed.url, site: listed.label) }
        if let booking {
            switch booking.kind {
            case "website":
                if let url = NativeVenueDetailsDTO.safeHTTPSURL(booking.url) {
                    return StopBookingAction(url: url, site: nil)
                }
            case "phone":
                if booking.url.range(of: #"\Atel:\+?[0-9]{7,15}\z"#, options: .regularExpression) != nil,
                   let url = URL(string: booking.url) {
                    return StopBookingAction(url: url, site: nil)
                }
            default: break
            }
        }
        return nil
    }

    /// Where a ride from Add a stop drops off first: the first stop with a known
    /// place, else the Plan's own place. The guest can change it in the sheet.
    static func rideDropoff(_ plan: NativePlan) -> NativeValetPlace? {
        if let stop = plan.items.first(where: { $0.status != "cancelled" && $0.handoff == nil && $0.destination != nil }),
           let destination = stop.destination {
            return NativeValetPlace(name: destination.name, subtitle: destination.address ?? "", latitude: destination.lat, longitude: destination.lng)
        }
        guard let place = plan.place else { return nil }
        return NativeValetPlace(name: place.label, subtitle: "", latitude: place.latitude, longitude: place.longitude)
    }

    /// The same rule while starting a Plan: the first picked stop with a known place, else the Plan's place.
    static func rideDropoff(stops: [NativePlanBookableOffering], place: NativePlanPlace?) -> NativeValetPlace? {
        if let stop = stops.first(where: { $0.latitude != nil && $0.longitude != nil }), let lat = stop.latitude, let lng = stop.longitude {
            return NativeValetPlace(name: stop.title, subtitle: stop.subtitle ?? "", latitude: lat, longitude: lng)
        }
        guard let place else { return nil }
        return NativeValetPlace(name: place.label, subtitle: "", latitude: place.latitude, longitude: place.longitude)
    }

    /// The providers a ride or car line may open, and only over HTTPS.
    static let handoffHosts: [String: String] = [
        "uber": "m.uber.com", "lyft": "ride.lyft.com", "turo": "turo.com", "zipcar": "www.zipcar.com",
        "enterprise": "www.enterprise.com", "hertz": "www.hertz.com", "avis": "www.avis.com",
    ]

    static func handoffURL(_ handoff: NativePlan.Handoff) -> URL? {
        guard let url = NativeVenueDetailsDTO.safeHTTPSURL(handoff.url),
              let host = url.host?.lowercased(), host == handoffHosts[handoff.provider] else { return nil }
        return url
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

    static func guestBookingTimeLabel(_ item: NativePlan.Item, timeZone: TimeZone = .current) -> String? {
        guard item.status == "available", item.booked != true, let raw = item.guestBooking?.bookedFor,
              let date = ISO8601DateFormatter.partyControlDate(from: raw) else { return nil }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium; formatter.timeStyle = .short; formatter.timeZone = timeZone
        return "For " + formatter.string(from: date)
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
            // The server keeps one stop per Google place, however it was added.
            if let id = item.placeId, !id.isEmpty { ids.append(NativePlanBookableSelection(sourceKind: .googlePlace, sourceId: id).id) }
            return ids
        })
    }

    /// Said beside a chosen stop that is far from where the Plan is.
    static func farStopNote(_ stop: NativePlanBookableOffering, from place: NativePlanPlace?) -> String? {
        guard let place else { return nil }
        let query = NativePlanListedStopQuery(query: "", category: .all, origin: place)
        guard query.isFar(stop), let miles = query.miles(to: stop) else { return nil }
        let label = place.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let area = label.isEmpty || label == NativePlanPlace.fallbackLabel ? "your plan’s location" : label
        return "About \(Int(miles.rounded())) mi from \(area)"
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
        case markBooked
        case clearReportedBooking
        case cancelBooking
        case remove
    }

    /// A Bytspot booking can be cancelled; an outside place can be booked there,
    /// marked booked, or removed. Anything booked stays until its booking is cancelled.
    static func itemOptions(_ item: NativePlan.Item, isCreator: Bool, canEdit: Bool, details: NativePlanStopDetails.Stop? = nil) -> [ItemOption] {
        guard isCreator, item.status != "cancelled" else { return [] }
        if item.offerId != nil, item.status == "booked" || item.booked == true { return [.cancelBooking] }
        guard canEdit, item.booked != true, item.status != "booked" else { return [] }
        var options: [ItemOption] = []
        if item.guestBooking != nil { options.append(.clearReportedBooking) }
        else if stopBooking(item, details: details)?.isProvider == true { options.append(.markBooked) }
        options.append(.remove)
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
    static let needsFootnote = "Where Bytspot has partner businesses, it can ask them for Coffee, Dinner, Nightlife and Somewhere to stay. Parking and Ride stay your own checklist. Pick Flight to add your flight and be told when to leave."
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

    static func emptyStopsLabel(canAddStop: Bool) -> String {
        canAddStop ? "Add your first stop to start the itinerary." : "No stops have been added to this Plan."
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
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let endSuffix = NativePlanTimeZone.suffix(timeZone, at: endsDate, device: device).map { " \($0)" } ?? ""
            if !calendar.isDate(startsDate, inSameDayAs: endsDate) || endSuffix != suffix {
                if !calendar.isDate(startsDate, equalTo: endsDate, toGranularity: .year) { dayFormatter.dateFormat = "EEE MMM d, yyyy" }
                return "\(dayFormatter.string(from: startsDate)) · \(startsText)\(suffix) – \(dayFormatter.string(from: endsDate)) · \(timeFormatter.string(from: endsDate))\(endSuffix)"
            }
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

struct NativeStopThumbnail: View {
    let url: URL?
    let category: String
    var fallbackPlaceID: String? = nil
    @State private var google: NativePlaceCardFacts?

    private var lookup: String? {
        guard url == nil, let fallbackPlaceID else { return nil }
        return NativeVenueDetailsDTO.exactGooglePlaceID(fallbackPlaceID)
    }

    var body: some View {
        VStack(spacing: 4) {
            square
            if lookup != nil, let credit = google?.photoAttribution {
                Text("Photo: \(credit)").font(.caption2).frame(width: 72)
            }
        }
        .task(id: lookup) {
            google = nil
            guard let id = lookup else { return }
            let store = NativeSessionRenewer.shared.sessionStore
            let credential = store?.canAttachBearerToken == true ? store?.token : nil
            let client = BytspotAPIClient(tokenProvider: { credential })
            guard let payload = try? await client.trpcQueryPayload(path: NativePlaceCardFactsStore.path,
                input: ["placeIds": [id], "thumbnail": true]), !Task.isCancelled else { return }
            google = NativePlaceCardFacts.decode(payload)[id]
        }
    }

    private var square: some View {
        NativePolish.elevatedSurface
            .frame(width: 56, height: 56)
            .overlay {
                AsyncImage(url: NativeVenueDetailsDTO.safeHTTPSURL((url ?? google?.photoURL)?.absoluteString), transaction: Transaction(animation: nil)) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else { Image(systemName: icon).foregroundColor(NativeTheme.cyan) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
    }

    private var icon: String {
        if let listed = NativePlanListedCategory(rawValue: category) { return listed.icon }
        switch category {
        case "events", "party", "entertainment": return "ticket.fill"
        case "move", "mobility", "ride", "car": return "car.fill"
        case "outdoors": return "leaf.fill"
        default: return "mappin"
        }
    }
}

private struct NativePlanBookableSelectionRows: View {
    @Binding var draft: NativePlanBookableDraft
    var allowsRemoval = true

    var body: some View {
        ForEach(draft.offerings, id: \.selection.id) { offering in
            HStack(alignment: .top, spacing: 12) {
                NativeStopThumbnail(url: offering.thumbnailURL ?? offering.coverURL, category: offering.category, fallbackPlaceID: offering.googlePlaceId)
                VStack(alignment: .leading, spacing: 4) {
                    Text(offering.title).font(.headline).foregroundColor(NativeTheme.textPrimary)
                    if let credit = offering.photoAttribution { Text("Photo: \(credit)").font(.caption) }
                    Text([.listedPlace, .googlePlace].contains(offering.sourceKind) ? offering.listedStopMetadata : "\(NativePlanDisplay.unbookedLabel) · \(NativePlanDisplay.capabilityLabel(offering.capability))")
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

/// Both entry points edit a local value. Only Done on an existing plan writes.
@MainActor
private struct NativePlanBookablesPickerSheet: View {
    @ObservedObject var sessionStore: BytspotSessionStore
    let initialDraft: NativePlanBookableDraft
    let planID: String?
    let existingSourceIDs: Set<String>
    let planTitle: String?
    let planPlace: NativePlanPlace?
    /// Where a ride starts its drop-off: the Plan's first stop, else its place.
    let rideDropoff: NativeValetPlace?
    let onSelected: (NativePlanBookableDraft) -> Void
    /// Told the id of a ride or car line once it is on the Plan.
    let onHandoffAdded: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @FocusState private var searchFocused: Bool
    @State private var transport: NativePlanTransport?
    @State private var showRide = false
    @State private var handoffBusy = false
    @State private var handoffMessage: String?
    @State private var draft: NativePlanBookableDraft
    @State private var category: NativePlanListedCategory
    @State private var search = ""
    @State private var retryGeneration = UUID()
    @State private var catalog = NativePlanBookableLoadState()
    @State private var displayedLoad: LoadID?
    @StateObject private var submission = NativePlanStopSubmission()
    @State private var confirmDiscard = false
    @State private var reviewExpanded = false
    @State private var showLimit = false
    @State private var visible = false

    init(sessionStore: BytspotSessionStore, initialDraft: NativePlanBookableDraft = .init(),
         planID: String? = nil, existingSourceIDs: Set<String> = [],
         plan: NativeWindowAskPlanChoice? = nil, planPlace: NativePlanPlace? = nil,
         planTitle: String? = nil, initialCategory: String? = nil, rideDropoff: NativeValetPlace? = nil,
         onHandoffAdded: ((String) -> Void)? = nil,
         onSelected: @escaping (NativePlanBookableDraft) -> Void) {
        self.sessionStore = sessionStore
        self.initialDraft = initialDraft
        self.planID = planID
        self.existingSourceIDs = existingSourceIDs
        self.planTitle = planTitle ?? plan?.title
        self.planPlace = planPlace
        self.rideDropoff = rideDropoff
        self.onSelected = onSelected
        self.onHandoffAdded = onHandoffAdded
        _draft = State(initialValue: initialDraft)
        _category = State(initialValue: initialCategory.flatMap { NativePlanListedCategory(rawValue: $0.lowercased()) } ?? .all)
    }

    private struct LoadID: Equatable {
        let search: NativePlanListedStopQuery
        let userID: String?
        let retry: UUID
    }
    private var loadID: LoadID {
        LoadID(search: .init(query: search, category: category, origin: planPlace),
               userID: sessionStore.canAttachBearerToken ? sessionStore.authenticatedUserID : nil, retry: retryGeneration)
    }
    private var contextTitle: String {
        if let title = planTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return "For \(title)" }
        return planID == nil ? "For your new plan" : "For your plan"
    }
    private var areaName: String? {
        guard let planPlace else { return nil }
        let label = planPlace.label.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty || label == NativePlanPlace.fallbackLabel ? "your plan’s location" : label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        Text("Add a stop").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        Text(areaName.map { "Places near \($0). Search to find one anywhere." }
                             ?? "Add where your plan is to see places near it, or search by name or city.")
                            .foregroundColor(NativeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                        if transport == nil { searchField.id("stop-search") }
                        categoryRail
                        if let transport { transportContent(transport) } else { catalogContent }
                        if !draft.offerings.isEmpty {
                            DisclosureGroup(isExpanded: $reviewExpanded) {
                                NativePlanBookableSelectionRows(draft: $draft, allowsRemoval: submission.allowsEdits)
                            } label: { Text("Review selected stops (\(draft.offerings.count))").font(.subheadline.bold()) }
                            .padding(.vertical, 6)
                        }
                        if transport == nil {
                            Divider().background(NativePolish.softBorder)
                            Text("Not seeing the place you want?").font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                            Button {
                                search = ""; category = .all
                                proxy.scrollTo("stop-search", anchor: .top)
                                searchFocused = true
                            } label: { Label("Search by name or city", systemImage: "magnifyingglass").frame(minHeight: 44) }
                            .font(.subheadline.bold())
                        }
                        Text(planID == nil ? "Done keeps your choices for when you create the plan. Nothing is booked." : "Done adds your choices to the itinerary. Nothing is booked.")
                            .font(.footnote).foregroundColor(NativeTheme.textSecondary)
                    }
                    .padding(.horizontal, NativePolish.screenPadding).padding(.vertical, 12)
                }
                .disabled(!submission.allowsEdits)
            }
        }
        .foregroundColor(NativeTheme.textPrimary)
        .tint(NativeTheme.cyan)
        .background(NativeDeepSpaceGround().environment(\.nativeDeepSpaceGroundDrawn, false))
        .interactiveDismissDisabled(submission.isSaving || draft != initialDraft)
        .confirmationDialog("Discard your stop changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive, action: close)
            Button("Keep choosing", role: .cancel) { }
        } message: { Text("Your plan will stay as it was before you opened this picker.") }
        .alert("Review your selected stops", isPresented: $showLimit) {
            Button("OK", role: .cancel) { }
        } message: { Text("You can choose up to \(NativePlanBookableDraft.limit) stops at a time. Remove one of your selections to choose another.") }
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .onChange(of: sessionStore.authenticatedUserID) { _ in close() }
        .onChange(of: sessionStore.token) { _ in retryGeneration = UUID() }
        .task(id: loadID) { [id = loadID] in await load(id) }
        .sheet(isPresented: $showRide) {
            NativePlanRideSheet(dropoff: rideDropoff) { provider, dropoff in addRide(provider: provider, dropoff: dropoff) }
                .environmentObject(sessionStore)
        }
        .accessibilityIdentifier("native-plan-bookables-picker")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button {
                    if submission.allowsEdits && draft != initialDraft { confirmDiscard = true } else { close() }
                } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                .accessibilityLabel(submission.allowsEdits ? "Cancel" : "Close and refresh plan")
                Text(contextTitle).font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                Spacer(minLength: 4)
                Button(action: done) {
                    Text(submission.isSaving ? "Saving…" : submission.allowsEdits ? "Done" : "Check save")
                        .font(.headline).frame(minWidth: 44, minHeight: 44)
                }
                .foregroundColor(NativeTheme.cyan)
                .accessibilityIdentifier("native-plan-bookables-done")
            }
            .disabled(submission.isSaving)
            if let message = submission.message {
                Text(message).font(.subheadline).foregroundColor(NativeTheme.amber).padding(.bottom, 8)
            }
        }
        .padding(.leading, 8).padding(.trailing, NativePolish.screenPadding).padding(.top, 8)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundColor(NativeTheme.textSecondary).accessibilityHidden(true)
            TextField("Search by name or area", text: $search)
                .focused($searchFocused).submitLabel(.search).textInputAutocapitalization(.words)
                .disableAutocorrection(true).accessibilityLabel("Search by name or area")
            if !search.isEmpty {
                Button { search = ""; searchFocused = true } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                }.accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12).frame(minHeight: 48)
        .background(RoundedRectangle(cornerRadius: 14).fill(NativePolish.elevatedSurface))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(NativePolish.strongBorder))
    }

    private var categoryRail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(NativePlanListedCategory.allCases, id: \.self) { option in
                    let selected = transport == nil && category == option
                    Button {
                        category = option; transport = nil; searchFocused = false
                    } label: { railPill(option.title, selected: selected) }
                    .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("native-plan-bookables-category-\(option.rawValue)")
                }
                ForEach(NativePlanTransport.allCases, id: \.self) { option in
                    let selected = transport == option
                    Button {
                        transport = option; handoffMessage = nil; searchFocused = false
                    } label: { railPill(option.title, selected: selected) }
                    .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("native-plan-bookables-transport-\(option.rawValue)")
                }
            }
        }.accessibilityIdentifier("native-plan-bookables-category")
    }

    private func railPill(_ title: String, selected: Bool) -> some View {
        Text(title).font(.subheadline.weight(selected ? .bold : .regular)).fixedSize()
            .foregroundColor(selected ? NativeTheme.inverseText : NativeTheme.textPrimary)
            .padding(.horizontal, 14).frame(minHeight: 38)
            .background(Capsule().fill(selected ? NativeTheme.cyan : NativePolish.elevatedSurface))
            .overlay(Capsule().stroke(NativePolish.softBorder)).frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    @ViewBuilder private func transportContent(_ option: NativePlanTransport) -> some View {
        switch option {
        case .ride:
            Text("Set your pickup and drop-off, then open Uber or Lyft. You book and pay in their app.")
                .foregroundColor(NativeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
            Button { handoffMessage = nil; showRide = true } label: {
                Label("Get a ride", systemImage: "car.fill").font(.headline).frame(maxWidth: .infinity, minHeight: 46)
            }
            .buttonStyle(.borderedProminent).disabled(handoffBusy)
            .accessibilityIdentifier("native-plan-transport-get-ride")
        case .car:
            Text("Pick up a car near \(areaName ?? "your plan"). You choose the car, dates and pay on their site.")
                .foregroundColor(NativeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
            ForEach(NativePlanTransport.carProviders, id: \.id) { provider in
                Button { addCar(provider.id) } label: {
                    HStack {
                        Image(systemName: "car.side.fill").frame(width: 28).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(provider.name).font(.headline)
                            Text(provider.detail).font(.footnote).foregroundColor(NativeTheme.textSecondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.right").foregroundColor(NativeTheme.textSecondary).accessibilityHidden(true)
                    }
                    .frame(minHeight: 52).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(handoffBusy)
                .accessibilityHint("Adds it to your plan and opens \(provider.name)")
                .accessibilityIdentifier("native-plan-transport-car-\(provider.id)")
            }
        }
        if handoffBusy { ProgressView("Adding to your plan…").frame(minHeight: 44) }
        if let handoffMessage {
            Text(handoffMessage).font(.subheadline).foregroundColor(NativeTheme.amber).fixedSize(horizontal: false, vertical: true)
        }
        Text(planID == nil && option == .car
             ? "It's added to your plan as Not booked. Once the plan is created, Book on opens the site, and you can mark it booked."
             : "It's added to your plan as Not booked. Bytspot can't see bookings made there, so you can mark it booked when you're back.")
            .font(.footnote).foregroundColor(NativeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
    }

    private func handoffAPI() -> NativePlanAPI? {
        guard sessionStore.canAttachBearerToken, let credential = sessionStore.token else { return nil }
        return NativePlanAPI(client: BytspotAPIClient().pinned(to: credential))
    }

    /// Start plan keeps the line with the draft; the Plan is created with it.
    private func draftHandoff(_ line: NativePlanDraftHandoff) -> Bool {
        guard planID == nil else { return false }
        guard draft.handoffs.count < NativePlanBookableDraft.handoffLimit else {
            handoffMessage = "You can add up to \(NativePlanBookableDraft.handoffLimit) rides or cars while starting a plan."
            return true
        }
        draft.handoffs.append(line)
        onSelected(draft)
        if line.kind == .ride { onHandoffAdded?(line.id.uuidString) }
        close()
        return true
    }

    private func addRide(provider: String, dropoff: NativeValetPlace) {
        showRide = false
        if draftHandoff(.init(kind: .ride, provider: provider, dropoff: dropoff)) { return }
        guard let planID, let api = handoffAPI(), !handoffBusy else { return }
        handoffBusy = true; handoffMessage = nil
        Task { @MainActor in
            defer { handoffBusy = false }
            do {
                let added = try await api.addRide(planID: planID, provider: provider, dropoff: dropoff)
                onHandoffAdded?(added.id); close()
            } catch {
                handoffMessage = "Your ride app opened, but the ride couldn't be added to your plan. Try again."
            }
        }
    }

    private func addCar(_ provider: String) {
        if draftHandoff(.init(kind: .car, provider: provider, dropoff: nil)) { return }
        guard let planID, let api = handoffAPI(), !handoffBusy else { return }
        handoffBusy = true; handoffMessage = nil
        Task { @MainActor in
            defer { handoffBusy = false }
            do {
                let added = try await api.addCar(planID: planID, provider: provider)
                onHandoffAdded?(added.id)
                let link = added.url.flatMap { NativePlanDisplay.handoffURL(.init(kind: "car", provider: provider, label: "", url: $0)) }
                if let link { openURL(link) }
                close()
            } catch {
                handoffMessage = "Couldn't add that to your plan. Try again."
            }
        }
    }

    @ViewBuilder private var catalogContent: some View {
        if loadID.userID == nil {
            Text("Sign in to browse listed places.").foregroundColor(NativeTheme.textSecondary)
        } else if displayedLoad != loadID || catalog.isLoading {
            ProgressView("Finding places…").frame(minHeight: 58)
        } else if catalog.failed {
            Text("Couldn’t load places.").font(.headline)
            Button("Try again") { retryGeneration = UUID() }.frame(minHeight: 44)
        } else {
            if catalog.offerings.isEmpty, catalog.scope == .nearby, let areaName {
                Text("Bytspot hasn’t listed places near \(areaName) yet.").font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("native-plan-bookables-none-listed-nearby")
            } else if !catalog.offerings.isEmpty {
                sectionHeader(catalog.scope == .all ? "Listed places" : "Listed on Bytspot", count: catalog.offerings.count)
                ForEach(catalog.offerings, id: \.selection.id) { stopRow($0) }
            }
            if !catalog.places.isEmpty {
                sectionHeader(catalog.scope == .nearby ? "More places near \(areaName ?? "your plan")" : "More places", count: catalog.places.count)
                ForEach(catalog.places, id: \.selection.id) { stopRow($0) }
                Text("Place details from Google Places. Contact the place to confirm details.")
                    .font(.footnote).foregroundColor(NativeTheme.textSecondary)
            } else if catalog.placesUnavailable {
                Text("Couldn’t load more places right now.").font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                Button("Try again") { retryGeneration = UUID() }.frame(minHeight: 44)
            }
            if catalog.offerings.isEmpty && catalog.places.isEmpty && !catalog.placesUnavailable {
                if catalog.scope != .nearby || areaName == nil { Text("No matching places").font(.headline) }
                Text("Try another name, city or category.").font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                if !search.isEmpty || category != .all {
                    Button("Show all places") { search = ""; category = .all }.frame(minHeight: 44)
                } else {
                    Button("Refresh places") { retryGeneration = UUID() }.frame(minHeight: 44)
                }
            }
        }
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Text(count == 1 ? "1 place" : "\(count) places").font(.footnote).foregroundColor(NativeTheme.textSecondary)
        }
    }

    private func stopRow(_ offering: NativePlanBookableOffering) -> some View {
        NativePlanListedStopRow(offering: offering, miles: loadID.search.miles(to: offering), isFar: loadID.search.isFar(offering),
                                attached: existingSourceIDs.contains(offering.selection.id), selected: draft.contains(offering)) {
            if !draft.contains(offering) && draft.offerings.count >= NativePlanBookableDraft.limit {
                reviewExpanded = true; showLimit = true
            } else { draft.toggle(offering) }
        }
    }

    private func load(_ id: LoadID) async {
        guard !Task.isCancelled, id == loadID else { return }
        displayedLoad = id
        let generation = catalog.begin()
        guard id.userID != nil, let credential = sessionStore.token else { return }
        do {
            if !id.search.query.isEmpty { try await Task.sleep(nanoseconds: 240_000_000) }
            try Task.checkCancellation()
            let api = NativePlanAPI(client: BytspotAPIClient(tokenProvider: { credential }))
            let results = try await api.stopSearch(id.search)
            guard !Task.isCancelled, id == loadID, sessionStore.token == credential else { return }
            catalog.finish(results: results, generation: generation)
        } catch {
            guard !Task.isCancelled, id == loadID, sessionStore.token == credential else { return }
            catalog.finish(nil, generation: generation)
        }
    }

    private func close() { visible = false; dismiss() }

    private func done() {
        searchFocused = false
        guard let planID else { onSelected(draft); close(); return }
        guard !draft.selections.isEmpty else { close(); return }
        guard let userID = loadID.userID, let credential = sessionStore.token else { close(); return }
        let api = NativePlanAPI(client: BytspotAPIClient().pinned(to: credential))
        Task { @MainActor in
            let saved = await submission.save(planID: planID, userID: userID, selections: draft.selections, api: api) {
                visible && sessionStore.authenticatedUserID == userID && sessionStore.token == credential
            }
            if saved && visible && sessionStore.authenticatedUserID == userID && sessionStore.token == credential {
                onSelected(draft); close()
            }
        }
    }
}

private struct NativePlanListedStopRow: View {
    let offering: NativePlanBookableOffering
    let miles: Double?
    var isFar = false
    let attached: Bool
    let selected: Bool
    let toggle: () -> Void
    @Environment(\.sizeCategory) private var sizeCategory

    var body: some View {
        Group {
            if sizeCategory.isAccessibilityCategory {
                VStack(alignment: .leading, spacing: 8) { thumbnail; details; action }
            } else {
                HStack(spacing: 12) { thumbnail; details; Spacer(minLength: 0); action }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(NativePolish.glassSurface))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(attached || selected ? NativeTheme.cyan.opacity(0.65) : NativePolish.softBorder))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(offering.title).font(.headline)
            Text(offering.listedStopMetadata).font(.footnote).foregroundColor(NativeTheme.textSecondary)
            if let credit = offering.photoAttribution { Text("Photo: \(credit)").font(.caption) }
            if let address = offering.subtitle, !address.isEmpty {
                Text(address).font(.footnote).foregroundColor(NativeTheme.textSecondary)
            }
            if let miles {
                Text(miles < 0.1 ? "Within 0.1 mi of plan" : String(format: miles < 10 ? "%.1f mi from plan" : "%.0f mi from plan", miles))
                    .font(.footnote).foregroundColor(isFar ? NativeTheme.amber : NativeTheme.textSecondary)
                    .accessibilityValue(isFar ? "Far from your plan" : "")
            }
        }.accessibilityElement(children: .combine)
    }

    private var thumbnail: some View {
        NativeStopThumbnail(url: offering.thumbnailURL ?? offering.coverURL, category: offering.category, fallbackPlaceID: offering.googlePlaceId)
    }

    @ViewBuilder private var action: some View {
        if attached {
            Label("In plan", systemImage: "checkmark").font(.footnote.bold()).foregroundColor(NativeTheme.cyan)
                .accessibilityLabel("\(offering.title), already in plan")
        } else {
            Button(action: toggle) {
                Label(selected ? "In plan" : "Add", systemImage: selected ? "checkmark" : "plus")
                    .font(.footnote.bold()).fixedSize(horizontal: true, vertical: false)
                    .foregroundColor(NativeTheme.textPrimary).padding(.horizontal, 10).frame(minHeight: 36)
                    .background(Capsule().fill(NativeTheme.purple.opacity(0.22)))
                    .overlay(Capsule().stroke(NativePolish.strongBorder))
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityLabel(selected ? "Remove \(offering.title) from selections" : "Add \(offering.title) to plan")
            .accessibilityHint("Done keeps your changes.")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("native-plan-bookable-\(offering.selection.id)")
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
    private struct CreateDraft: Identifiable {
        let id = UUID()
        let template: NativePlanDisplay.PlanTemplate?
    }
    @State private var createDraft: CreateDraft?
    @State private var planToDelete: NativePlan?
    @State private var deletingPlanID: String?
    @State private var deletionError: String?
    /// Held until the create sheet has finished dismissing. Assigning
    /// `selectedPlanID` while that sheet is still on screen asks one host to
    /// present a second sheet mid-teardown, which UIKit drops rather than
    /// queues - the detail would never open, and the id would be left set so
    /// the row for that Plan could no longer be tapped.
    @State private var pendingCreatedPlan: (id: String, userID: String)?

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
        .onChange(of: sessionStore.authenticatedUserID) { _ in
            createDraft = nil; pendingCreatedPlan = nil; selectedPlanID = nil
        }
        .sheet(item: $createDraft, onDismiss: {
            // Drained after the create sheet is fully gone, so the detail
            // presents against a free host. A new Plan therefore opens
            // straight into its own detail and the attach paths are one tap
            // from the thing the caller just made.
            if let saved = pendingCreatedPlan, saved.userID == sessionStore.authenticatedUserID {
                selectedPlanID = saved.id
            }
            pendingCreatedPlan = nil
        }) { draft in
            NativePlanCreateSheet(sessionStore: sessionStore, template: draft.template,
                                  currentDraftID: { createDraft?.id == draft.id ? draft.id : nil }) { planID in
                guard let userID = sessionStore.authenticatedUserID else { return }
                pendingCreatedPlan = (planID, userID)
                Task { await reload() }
            }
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
        Button(action: { pendingCreatedPlan = nil; createDraft = CreateDraft(template: nil) }) {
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
                        Button(action: { pendingCreatedPlan = nil; createDraft = CreateDraft(template: template) }) {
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

/// What Add to Calendar prefills. The system editor saves nothing until the member taps Add.
struct NativePlanCalendarEvent: Identifiable, Equatable {
    /// Used when the Plan states no end. The editor lets the member change it.
    static let defaultLength: TimeInterval = 2 * 60 * 60
    let id: String
    let title: String
    let start: Date
    let end: Date
    let timeZone: TimeZone?
    let location: String?
    let notes: String
    let url: URL?

    init?(plan: NativePlan) {
        guard let start = plan.startsAt.flatMap({ ISO8601DateFormatter.partyControlDate(from: $0) }) else { return nil }
        let stated = plan.endsAt.flatMap { ISO8601DateFormatter.partyControlDate(from: $0) }
        id = plan.id
        title = plan.title
        self.start = start
        end = stated.flatMap { $0 > start ? $0 : nil } ?? start.addingTimeInterval(Self.defaultLength)
        timeZone = NativePlanTimeZone.zone(plan.timeZone)
        let area = plan.areaLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        location = area.isEmpty || area == NativePlanPlace.fallbackLabel ? nil : area
        // Token-less: a forwarded calendar entry must not seat anyone on the Plan.
        let link = NativePlanDisplay.inviteLink(planId: plan.id)
        url = link
        let stops = plan.items.filter { $0.status != "cancelled" }.map(\.title)
        var lines: [String] = stops.isEmpty ? [] : ["Stops:"]
        for (index, stop) in stops.enumerated() { lines.append("\(index + 1). \(stop)") }
        if let link { lines.append("Open in Bytspot: \(link.absoluteString)") }
        notes = lines.joined(separator: "\n")
    }
}

enum NativePlanCalendar {
    static let store = EKEventStore()

    /// iOS 17 shows the system editor with no calendar access at all; earlier versions need it first.
    static func canPresentEditor() async -> Bool {
        if #available(iOS 17, *) { return true }
        return (try? await store.requestAccess(to: .event)) ?? false
    }
}

/// The system's own event editor, prefilled from the Plan. Bytspot never writes to a calendar itself.
struct NativePlanCalendarEditor: UIViewControllerRepresentable {
    let event: NativePlanCalendarEvent
    let onDone: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let controller = EKEventEditViewController()
        controller.eventStore = NativePlanCalendar.store
        let item = EKEvent(eventStore: NativePlanCalendar.store)
        item.title = event.title
        item.startDate = event.start
        item.endDate = event.end
        if let zone = event.timeZone { item.timeZone = zone }
        item.location = event.location
        item.notes = event.notes
        item.url = event.url
        controller.event = item
        controller.editViewDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: EKEventEditViewController, context: Context) {}

    final class Coordinator: NSObject, EKEventEditViewDelegate {
        let onDone: () -> Void
        init(onDone: @escaping () -> Void) { self.onDone = onDone }
        func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) { onDone() }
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

extension NativePlanDisplay {
    struct ItineraryEntry: Identifiable {
        let item: NativePlan.Item
        let number: Int
        let timing: NativePlanItinerary.Stop?
        let details: NativePlanStopDetails.Stop?
        var id: String { item.id }
    }

    /// Timing and place facts are optional enrichments. Neither service gets to drop a Plan item.
    static func itineraryEntries(_ items: [NativePlan.Item], itinerary: NativePlanItinerary?, details: NativePlanStopDetails?) -> [ItineraryEntry] {
        let timing = Dictionary((itinerary?.stops ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let facts = details?.byItem ?? [:]
        return items.enumerated().map { index, item in
            ItineraryEntry(item: item, number: index + 1, timing: timing[item.id], details: facts[item.id])
        }
    }

    static func needsStopDetails(_ item: NativePlan.Item) -> Bool {
        if item.placeId?.isEmpty == false { return true }
        let prefix = "listedPlace:"
        guard let key = item.selectionKey, key.hasPrefix(prefix) else { return false }
        return !key.dropFirst(prefix.count).isEmpty
    }

    enum GapAction: Equatable {
        case flight, picker(category: String, title: String), explore, checklist
    }

    static func gapAction(_ need: String, canEdit: Bool, isLive: Bool) -> GapAction {
        guard isLive else { return .checklist }
        if NativePlanFlightDisplay.offersFlight(forNeed: need) { return .flight }
        if canEdit {
            switch need {
            case "stay": return .picker(category: need, title: "Find a stay")
            case "dining": return .picker(category: need, title: "Find dinner")
            case "coffee": return .picker(category: need, title: "Find coffee")
            case "nightlife": return .picker(category: need, title: "Find nightlife")
            default: break
            }
        }
        return needDestination(need) == nil ? .checklist : .explore
    }

    /// `inventory.types` owns the local business vocabulary. Flight is never a venue request.
    static func requestDomains(needs: [String], nearby: [NativeBookingType]) -> [String] {
        let offered = Set(nearby.filter { $0.count > 0 }.map(\.domain))
        return needs.filter { $0 != "flight" && offered.contains($0) }
    }

    /// The listing query is scoped to the Plan's coordinates and the gap's domain.
    /// A stale, sold-out, too-small or out-of-window slot is not an invitation to ask.
    struct WindowMatch: Identifiable {
        let listing: NativeWindowListing
        let partySize: Int?
        let slots: [NativeWindowSlot]
        var id: String { listing.windowId }

        init?(_ listing: NativeWindowListing, partySize: Int?, start: Date?, end: Date?, timeZone: TimeZone = .current, now: Date = Date()) {
            guard listing.takesAsks else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let slots = listing.slots.filter { slot in
                guard NativeWindowAskRules.problem(listing: listing, partySize: partySize ?? 1, slot: slot, note: "") == nil,
                      let date = NativePlanTimelineDisplay.date(slot.startsAt), date >= max(now, start ?? now) else { return false }
                if let end {
                    guard let minutes = listing.durationMins, minutes > 0 else { return false }
                    return date.addingTimeInterval(Double(minutes) * 60) <= end
                }
                return start.map { calendar.isDate(date, inSameDayAs: $0) } ?? true
            }
            guard !slots.isEmpty else { return nil }
            self.listing = listing
            self.partySize = partySize
            self.slots = slots
        }

        /// A sheet may stay open past the selected time. Never fall back to an unqualified slot.
        func slot(for id: String?, guests: Int, now: Date = Date()) -> NativeWindowSlot? {
            guard partySize == nil || partySize == guests, let slot = slots.first(where: { $0.id == id }),
                  let date = NativePlanTimelineDisplay.date(slot.startsAt), date >= now,
                  NativeWindowAskRules.problem(listing: listing, partySize: guests, slot: slot, note: "") == nil else { return nil }
            return slot
        }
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
    private struct PickerTarget: Identifiable { let category: String?; var id: String { category ?? "all" } }
    @State private var pickerTarget: PickerTarget?
    @State private var showInvite = false
    /// Shared by the invite picker and the People-list name book.
    @State private var connectionsState = NativePlanConnectionsState()
    private var connections: [NativePlanConnection] {
        connectionsState.rows(for: sessionStore.canAttachBearerToken ? sessionStore.authenticatedUserID : nil)
    }
    /// C3: Prime Path ranked candidates, loaded after the Plan to avoid
    /// blocking the initial render.
    @State private var primePathNeeds: [NativePrimePathNeed] = []
    @State private var requests: [NativePlanDemandAsk] = []
    @State private var windowsByNeed: [String: [NativePlanDisplay.WindowMatch]] = [:]
    @State private var requestingWindow: NativePlanDisplay.WindowMatch?
    @State private var travelLegs: [String: NativePlanTimelineLeg] = [:]
    /// Whether the Plan actually works. Nil until the answer arrives, and nil
    /// again if it cannot be fetched — an unanswered question shows nothing
    /// rather than a reassuring blank.
    @State private var feasibility: NativePlanFeasibility?
    @State private var checkedAt: Date?
    @State private var refreshFailed = false
    /// The suggested timeline. Cleared on reload like the Quick check.
    @State private var itinerary: NativePlanItinerary?
    /// Photo, hours at the stop's time and how to book each place. Info only.
    @State private var stopDetails: NativePlanStopDetails?
    /// The member's own flights, and friends' shared ones.
    @State private var flights: NativePlanFlights?
    @State private var showAddFlight = false
    @State private var showFindFlight = false
    /// Set when the member comes back from booking and wants it tracked.
    @State private var addFlightNext = false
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
    /// A ride or car line just added from Add a stop, asked about once the guest is back.
    @State private var pendingHandoffItemID: String?
    @State private var safetyAction: NativeSafetyAction?
    @State private var hiddenMembers = NativeSafetyHiddenSet()
    @State private var showEdit = false
    @State private var partyPass: NativePlanPartyPassTarget?
    @State private var changingRequest: NativePlanChangingRequest?
    @State private var cancellingBooking: NativePlan.Item?
    @State private var removingItem: NativePlan.Item?
    @State private var calendarEvent: NativePlanCalendarEvent?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var stopMarkSize: CGFloat = 30

    private var isCreator: Bool {
        guard let id = sessionStore.authenticatedUserID else { return false }
        return plan?.creatorUserId == id
    }

    private func canEdit(_ plan: NativePlan) -> Bool {
        NativePlanDisplay.canAddBookables(plan, userID: sessionStore.authenticatedUserID)
    }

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
            Button { dismiss() } label: {
                Label("Plans", systemImage: "chevron.left").frame(minHeight: 44)
            }
            Spacer()
            if let plan {
                let event = isLive ? NativePlanCalendarEvent(plan: plan) : nil
                if canEdit(plan) || event != nil {
                    Menu {
                        if canEdit(plan) {
                            Button("Edit dates, size, place & budget") { showEdit = true }
                                .accessibilityIdentifier("native-plan-edit")
                            Button("Share invite link") { inviteByText(for: plan) }
                                .disabled(plan.joinToken?.isEmpty != false)
                                .accessibilityIdentifier("native-plan-share-invite")
                            Button("Invite Bytspot connections") { showInvite = true }
                                .accessibilityIdentifier("native-plan-invite")
                        }
                        if let event {
                            Button { Task { await addToCalendar(event) } } label: {
                                Label("Add to Calendar", systemImage: "calendar.badge.plus")
                            }
                            .accessibilityIdentifier("native-plan-add-to-calendar")
                        }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Plan options")
                }
            }
        }
    }

    @MainActor private func addToCalendar(_ event: NativePlanCalendarEvent) async {
        if await NativePlanCalendar.canPresentEditor() {
            calendarEvent = event
        } else {
            errorMessage = "Allow Calendars for Bytspot in Settings to add this Plan."
        }
    }

    private var isLive: Bool {
        guard let plan else { return false }
        let terminal = ["cancelled", "expired", "completed"]
        return !terminal.contains(plan.lifecycle) && !terminal.contains(plan.state)
    }

    private func planCard(_ plan: NativePlan) -> some View {
        let when = NativePlanDisplay.whenLabel(startsAt: plan.startsAt, endsAt: plan.endsAt, timeZone: NativePlanTimeZone.zone(plan.timeZone))
        let party = plan.partySize.map { "\($0) \($0 == 1 ? "person" : "people")" }
        return VStack(alignment: .leading, spacing: 6) {
            Text(plan.title).font(.largeTitle.weight(.bold)).foregroundColor(NativeTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text([when, party, plan.areaLabel].compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline).foregroundColor(NativeTheme.textSecondary)
            if plan.state != "proposed" {
                Text(plan.state == "confirmed" ? "Itinerary finalized · \(NativePlanDisplay.readinessLabel(plan.readiness))" : NativePlanDisplay.rowSubtitle(state: plan.state, readiness: plan.readiness))
                    .font(.footnote).foregroundColor(NativeTheme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-plan-card")
    }

    private func budgetCard(_ plan: NativePlan) -> some View {
        let budget = NativePlanBudget(plan: plan)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionHeader("Plan Budget")
                Spacer()
                if canEdit(plan) {
                    Button("Edit") { showEdit = true }.frame(minHeight: 44).accessibilityLabel("Edit plan budget")
                }
            }
            Text(budget.summary(size: plan.partySize, items: plan.items).joined(separator: "\n"))
                .font(.subheadline).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            Text("Outside prices are estimates. Check them with the provider when dates change, and remove any costs now covered by accepted offers.")
                .font(.footnote).foregroundColor(NativeTheme.textSecondary)
            if refreshFailed {
                Text("Couldn’t refresh. Showing the last saved figures.").font(.footnote).foregroundColor(NativeTheme.orange)
            } else if let checkedAt {
                Text("Plan checked at \(checkedAt, style: .time)").font(.caption).foregroundColor(NativeTheme.textSecondary)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(NativePolish.glassSurface).clipShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityIdentifier("native-plan-budget")
    }

    @ViewBuilder private func stops(_ plan: NativePlan) -> some View {
        stack(alignment: .leading) {
            sectionHeader("Itinerary")
            if !dynamicTypeSize.isAccessibilitySize { Spacer() }
            if canEdit(plan) {
                Button { pickerTarget = PickerTarget(category: nil) } label: {
                    Label("Add a stop", systemImage: "plus").font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                }
                .accessibilityIdentifier("native-plan-add-bookables")
            }
        }
        if itinerary?.status == "needsStart" {
            Text("Add a start time to see when each stop happens.")
                .font(.footnote).foregroundColor(NativeTheme.textSecondary)
        } else if let note = NativePlanTimeZone.note(NativePlanTimeZone.zone(itinerary?.timeZone)) {
            Text(note).font(.footnote).foregroundColor(NativeTheme.textSecondary)
        }
        if plan.items.isEmpty {
            Text(NativePlanDisplay.emptyStopsLabel(canAddStop: canEdit(plan)))
                .font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("native-plan-stops-empty")
        } else {
            ForEach(NativePlanDisplay.itineraryEntries(plan.items, itinerary: itinerary, details: stopDetails)) { entry in
                stopRow(entry, plan: plan)
            }
            if let itinerary, let order = NativePlanTimelineDisplay.suggestedOrderLabel(itinerary) {
                Label("Shorter route: \(order)", systemImage: "arrow.triangle.swap")
                    .font(.footnote).foregroundColor(NativeTheme.textSecondary)
            }
        }
    }

    private func stopRow(_ entry: NativePlanDisplay.ItineraryEntry, plan: NativePlan) -> some View {
        let item = entry.item
        let zone = NativePlanTimeZone.zone(itinerary?.timeZone ?? plan.timeZone) ?? .current
        let range = entry.timing.flatMap { NativePlanTimelineDisplay.clockRange($0, timeZone: zone, plan: plan) }
        let skipped = itinerary?.skipped.contains { $0.itemId == item.id } == true
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(entry.number)").font(.subheadline.bold()).foregroundColor(NativeTheme.textPrimary)
                    .frame(width: stopMarkSize, height: stopMarkSize)
                    .background(Circle().fill(NativeTheme.purple.opacity(0.32)))
                    .accessibilityLabel("Stop \(entry.number)")
                if let range { Text(range).font(.headline) }
                else if skipped { Text("Not on timeline").font(.subheadline).foregroundColor(NativeTheme.textSecondary) }
                Spacer(minLength: 4)
                if let timing = entry.timing, range != nil, timing.time != "set" || timing.length != "stated" {
                    Text("Estimated").font(.caption).foregroundColor(NativeTheme.textSecondary)
                }
                itemChip(item, plan: plan, details: entry.details)
            }
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    let status = NativePlanDisplay.itemStatusLabel(item, isCreator: isCreator)
                    Text("\(NativePlanDisplay.needLabel(item.needKind)) · \(status)")
                        .font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                    if let price = item.offerPriceCents, item.status != "cancelled" {
                        Text("Offer: \(NativePlanBudget.money(price)) per person").font(.footnote)
                    }
                    if range == nil, let time = NativePlanDisplay.guestBookingTimeLabel(item, timeZone: zone) { Text(time).font(.footnote) }
                    if let facts = NativePlanDisplay.stopFacts(entry.details, timeZone: stopDetails?.timeZone ?? plan.timeZone) {
                        Text(facts).font(.footnote).accessibilityIdentifier("native-plan-stop-facts-\(item.id)")
                    }
                }
                Spacer(minLength: 0)
                NativeStopThumbnail(url: NativeVenueDetailsDTO.safeHTTPSURL(item.thumbnailURL ?? entry.details?.photoUrl),
                                    category: item.partyId == nil ? item.needKind : "party",
                                    fallbackPlaceID: stopDetails != nil && entry.details == nil && item.status != "cancelled" ? item.placeId : nil)
            }
            if let credit = entry.details?.photoAttribution { Text("Photo: \(credit)").font(.caption) }
            if let timing = entry.timing {
                let isFirst = itinerary?.stops.first?.id == item.id
                NativePlanStopTiming(stop: timing, apple: travelLegs[item.id], bestTime: bestTimeSummaries[item.id],
                                     fromPlanLocation: isFirst && plan.place != nil && travelLegs[item.id] != nil, isCreator: isCreator)
                if isFirst, canEdit(plan), item.destination != nil, plan.place == nil {
                    Button("Add location for travel time ›") { showEdit = true }
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                }
            }
            stopControls(item, plan: plan)
            if isLive, let booking = NativePlanDisplay.stopBooking(item, details: entry.details) {
                Button { openTableBooking(item) } label: {
                    Text(booking.isProvider ? "\(booking.title) ↗" : booking.title)
                        .font(.headline).foregroundColor(.white).frame(maxWidth: .infinity, minHeight: 46)
                        .background(RoundedRectangle(cornerRadius: 12).fill(NativeTheme.purple))
                }
                .buttonStyle(.plain).accessibilityHint("Opens outside Bytspot")
                .accessibilityIdentifier("native-plan-stop-book-\(item.id)")
                if let site = booking.site {
                    Text("You’ll finish on \(site).")
                        .font(.footnote).foregroundColor(NativeTheme.textSecondary).frame(maxWidth: .infinity)
                }
            }
        }
        .foregroundColor(NativeTheme.textPrimary)
        .padding(16).background(NativePolish.glassSurface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(NativePolish.softBorder))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-plan-stop-\(item.id)")
    }

    @ViewBuilder private func stopControls(_ item: NativePlan.Item, plan: NativePlan) -> some View {
        if let footnote = NativeCoffeeDisplay.itemFootnote(status: item.reservation?.status, holdExpiresAt: item.reservation?.holdExpiresAt) {
            Text(footnote).font(.footnote).foregroundColor(NativeTheme.textSecondary)
        }
        if canEdit(plan), let spot = NativePlanDisplay.coffeeRequestSpotID(item) {
            Button("Request a table") { suggestedCoffeeSpotID = spot; showCoffeeAttach = true }
                .frame(minHeight: 44).accessibilityIdentifier("native-plan-request-coffee-\(item.id)")
        }
        if let party = item.partyId, !party.isEmpty, item.status != "cancelled", item.capability != "details" {
            Button("View pass") { partyPass = NativePlanPartyPassTarget(partyID: party) }.frame(minHeight: 44)
        }
        if let stop = item.destination {
            Menu {
                Button("Apple Maps") { NativeAppleMapsHandoff.open(name: stop.name, latitude: stop.lat, longitude: stop.lng) }
                ForEach(NativePlanRideLink.Provider.allCases, id: \.self) { provider in
                    if let url = NativePlanRideLink.url(provider, to: stop, from: NativePlanRideLink.origin(for: item, in: plan.items)) {
                        Link(provider.title, destination: url).accessibilityIdentifier("native-plan-ride-\(provider.rawValue)-\(item.id)")
                    }
                }
            } label: { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond").frame(minHeight: 44) }
        }
    }

    @ViewBuilder private func cardActions(_ plan: NativePlan) -> some View {
        if !isCreator && isLive {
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
        .tint(NativeTheme.cyan)
        .interactiveDismissDisabled(busy)
        .disabled(busy)
        .accessibilityIdentifier("native-plan-detail-\(planID)")
        .refreshable { await reload() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            if checkedAt != nil { await checkForPlanChanges() }
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
                await checkForPlanChanges()
            }
        }
        .task(id: itinerary) {
            travelLegs = [:]
            guard isLive, let itinerary, let plan else { return }
            let origin = plan.place.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            let legs = await NativePlanTimelineETA.legs(for: itinerary, points: NativePlanDisplay.timelinePoints(plan.items), origin: origin)
            if !Task.isCancelled { travelLegs = legs }
        }
        .nativeSafetyActions($safetyAction, hidden: $hiddenMembers, sessionStore: sessionStore)
        .task { await reload() }
        // Do not wait for Plan/Prime Path requests before loading invite targets.
        .task(id: sessionStore.authenticatedUserID) { await loadConnections() }
        .onChange(of: sessionStore.authenticatedUserID) { _ in
            showInvite = false
            leftForTableBooking = nil; askDidBook = nil; recordingBooking = nil
        }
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
        .sheet(item: $pickerTarget, onDismiss: { Task { await reload() } }) { target in
            NativePlanBookablesPickerSheet(sessionStore: sessionStore, planID: planID,
                                          existingSourceIDs: NativePlanDisplay.selectedSourceIDs(in: plan?.items ?? []),
                                          plan: plan.map { NativeWindowAskPlanChoice(id: $0.id, title: $0.title) },
                                          planPlace: plan?.place, initialCategory: target.category,
                                          rideDropoff: plan.flatMap(NativePlanDisplay.rideDropoff),
                                          onHandoffAdded: { handoffAdded($0) }) { _ in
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
            NativePlanAddFlightSheet(planID: planID, plan: plan, api: NativePlanFlightsAPI(client: authorizedClient()))
        }
        .sheet(isPresented: $showFindFlight, onDismiss: {
            guard addFlightNext else { return }
            addFlightNext = false
            showAddFlight = true
        }) {
            if let plan {
                NativePlanFindFlightSheet(plan: plan, api: NativeFlightSearchAPI(client: authorizedClient()),
                                          onAddFlight: flights?.tracking == false ? nil : { addFlightNext = true })
            }
        }
        .sheet(isPresented: $showEdit) {
            if let plan {
                NativePlanEditSheet(plan: plan) { input in await saveEdit(input) }
            }
        }
        .sheet(item: $calendarEvent) { event in
            NativePlanCalendarEditor(event: event) { calendarEvent = nil }.ignoresSafeArea()
        }
        .sheet(item: $partyPass) { target in
            NativePartyPassPreview(route: target.route)
                .environmentObject(sessionStore)
        }
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            if pendingHandoffItemID != nil { Task { await askAboutHandoff() } }
            guard let item = leftForTableBooking else { return }
            leftForTableBooking = nil
            if let plan, canEdit(plan), plan.items.contains(item) { askDidBook = item }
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
            Text("Bytspot can't see bookings made on \(bookingSite(item)), so this only notes it on your Plan.")
        }
        .sheet(item: $recordingBooking) { item in
            NativePlanGuestBookingSheet(
                title: item.title,
                provider: bookingSite(item),
                suggested: plan?.startsAt.flatMap { ISO8601DateFormatter.partyControlDate(from: $0) } ?? Date()
            ) { bookedFor in
                recordingBooking = nil
                Task { await run { try await api().reportTableBooking(planID: planID, itemID: item.id, booked: true, bookedFor: bookedFor) } }
            }
        }
        .sheet(item: $requestingWindow, onDismiss: { onChanged(); Task { await reload() } }) { match in
            NativeWindowAskSheet(listing: match.listing, windows: NativeWindowAskAPI(client: authorizedClient()), demand: demandAPI(),
                                 fixedPlan: NativeWindowAskPlanChoice(id: planID, title: plan?.title ?? "this Plan"), planNeed: match)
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
                if !NativeWindowAskRules.isLive(request) || request.offers.isEmpty || request.booked != nil {
                    let hasBooking = request.state == "BOOKED" && request.booked != nil
                    let status = NativeWindowAskRules.isLive(request) || hasBooking ? request.status : request.state.capitalized
                    Text(status).font(.footnote).foregroundColor(NativeTheme.textSecondary)
                    if !request.offers.isEmpty {
                        DisclosureGroup("Offer history") {
                            ForEach(request.offers) { offer in
                                VStack(alignment: .leading) {
                                    Text(offer.where).font(.footnote.bold())
                                    Text("\(offer.when) · \(offer.durationMins) min · \(offer.price)")
                                    if let terms = offer.terms { Text(terms) }
                                }
                                .font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                } else {
                    Button(action: { showingOffers = request }) {
                        Text("\(request.status) · See").font(.footnote.weight(.bold)).foregroundColor(NativeTheme.cyan)
                    }
                    .buttonStyle(.plain).frame(minHeight: 32)
                    .accessibilityIdentifier("native-plan-request-offers-\(request.id)")
                }
            }
            Spacer()
            if NativeWindowAskRules.isLive(request), request.booked == nil {
                Menu {
                    if request.targetWindowId != nil {
                        Button { Task { await openChange(request) } } label: { Label("Change time, size or note", systemImage: "pencil") }
                    }
                    Button(role: .destructive) { Task { await withdrawRequest(request) } } label: { Label("Cancel request", systemImage: "xmark") }
                } label: { NativePlanItemChip(title: "Request", editable: true) }
                .disabled(busy)
                .accessibilityIdentifier("native-plan-request-menu-\(request.id)")
            }
        }
        .padding(10)
        .background(planRowBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private func itemChip(_ item: NativePlan.Item, plan: NativePlan, details: NativePlanStopDetails.Stop?) -> some View {
        let options = NativePlanDisplay.itemOptions(item, isCreator: isCreator, canEdit: canEdit(plan), details: details)
        if !options.isEmpty {
            Menu {
                ForEach(options, id: \.self) { option in
                    switch option {
                    case .clearReportedBooking:
                        Button("Not booked after all") {
                            Task { await run { try await api().reportTableBooking(planID: planID, itemID: item.id, booked: false, bookedFor: nil) } }
                        }
                    case .markBooked:
                        Button { recordingBooking = item } label: { Label("I booked it", systemImage: "checkmark") }
                    case .cancelBooking:
                        Button(role: .destructive) { cancellingBooking = item } label: { Label("Cancel booking", systemImage: "xmark.circle") }
                    case .remove:
                        Button(role: .destructive) { removingItem = item } label: { Label("Remove from Plan", systemImage: "trash") }
                    }
                }
            } label: {
                Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Options for \(item.title)")
            }
            .disabled(busy)
            .accessibilityIdentifier("native-plan-item-menu-\(item.id)")
        }
    }

    private func authorizedClient() -> BytspotAPIClient {
        BytspotAPIClient(tokenProvider: { [weak sessionStore] in sessionStore?.token })
    }

    private func handoffAdded(_ itemID: String) {
        onChanged()
        pendingHandoffItemID = itemID
        if scenePhase == .active { Task { await askAboutHandoff() } }
    }

    /// After a ride or car handoff, the fresh Plan names the line to ask about.
    private func askAboutHandoff() async {
        guard let itemID = pendingHandoffItemID else { return }
        pendingHandoffItemID = nil
        await reload()
        if let plan, canEdit(plan), let item = plan.items.first(where: { $0.id == itemID }), item.guestBooking == nil {
            askDidBook = item
        }
    }

    private func bookingSite(_ item: NativePlan.Item) -> String {
        NativePlanDisplay.stopBooking(item, details: stopDetails?.byItem[item.id])?.site ?? "the provider"
    }

    private func openTableBooking(_ item: NativePlan.Item) {
        guard let booking = NativePlanDisplay.stopBooking(item, details: stopDetails?.byItem[item.id]) else { return }
        if let plan, canEdit(plan), booking.isProvider { leftForTableBooking = item }
        if booking.isProvider, let placeID = item.placeId {
            let client = authorizedClient()
            Task { await NativeTableBookingTapAPI(client: client).record(placeID: placeID, surface: .plan) }
        }
        openURL(booking.url) { opened in
            if !opened {
                leftForTableBooking = nil
                errorMessage = "Couldn’t open \(booking.site ?? "that link")."
            }
        }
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
                gapLabel("Add your flight", icon: "airplane").opacity(tracking ? 1 : 0.55)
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
        budgetCard(plan)

        stops(plan)

        // Only a check that found a problem earns a separate section.
        if let feasibility, !NativePlanFeasibilityDisplay.problems(feasibility.checks).isEmpty {
            sectionHeader("Quick check")
            NativePlanFeasibilityView(feasibility: feasibility)
        }

        if !plan.openNeeds.isEmpty {
            sectionHeader("Still to plan")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(plan.openNeeds, id: \.self) { need in
                    if need != plan.openNeeds.first { Divider() }
                    openNeedRow(need, plan: plan)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 4)
            .background(NativePolish.glassSurface).clipShape(RoundedRectangle(cornerRadius: 16))
        }
        flightsSection
        if isCreator && !requests.isEmpty {
            DisclosureGroup("Requests (\(requests.count))") {
                VStack(alignment: .leading, spacing: 8) { ForEach(requests) { requestRow($0) } }
            }
            .font(.headline)
        }

        DisclosureGroup {
            people(plan)
        } label: {
            HStack { sectionHeader("People"); Spacer(); peopleStrip(plan) }
        }
        cardActions(plan)

        if !primePathNeeds.isEmpty { primePathSection }
        if let errorMessage { Text(errorMessage).font(.subheadline).foregroundColor(NativeTheme.orange) }
        if isLive {
            if let closes = NativePlanDisplay.closesLabel(plan, isCreator: isCreator) {
                Text(closes).font(.footnote).foregroundColor(NativeTheme.textSecondary)
                    .accessibilityIdentifier("native-plan-closes")
            }
            actions(for: plan)
        }
    }

    private func people(_ plan: NativePlan) -> some View {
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
    }

    @ViewBuilder private func openNeedRow(_ need: String, plan: NativePlan) -> some View {
        let action = NativePlanDisplay.gapAction(need, canEdit: canEdit(plan), isLive: isLive)
        switch action {
        case .flight:
            if flights?.search == true {
                Button { showFindFlight = true } label: { gapLabel("Find a flight", icon: "magnifyingglass") }
                    .buttonStyle(.plain).disabled(busy)
                    .accessibilityIdentifier("native-plan-need-find-flight")
            }
            addFlightButton(id: "native-plan-need-add-flight")
        case let .picker(category, title):
            Button { pickerTarget = PickerTarget(category: category) } label: {
                gapLabel(title, icon: NativeBookingType.symbols[category] ?? "mappin")
            }
            .accessibilityIdentifier("native-plan-need-\(need)")
        case .explore:
            if let onOpenNeed, let hint = NativePlanDisplay.needDestinationHint(need) {
                Button { dismiss(); onOpenNeed(need) } label: {
                    gapLabel("\(NativePlanDisplay.needLabel(need)) · \(hint)", icon: "map")
                }
            } else { checklistLabel(need) }
        case .checklist:
            checklistLabel(need)
        }
        if need != "flight", canEdit(plan) {
            let available = (windowsByNeed[need] ?? []).filter { match in
                !requests.contains { $0.targetWindowId == match.id && NativeWindowAskRules.isLive($0) }
            }
            ForEach(available) { match in
                Button { requestingWindow = match } label: {
                    gapLabel("Ask \(match.listing.sellerName) about \(match.listing.title)", icon: "bubble.left")
                }
                .accessibilityIdentifier("native-plan-ask-window-\(match.id)")
            }
        }
    }

    private func checklistLabel(_ need: String) -> some View {
        Text(NativePlanDisplay.needLabel(need)).foregroundColor(NativeTheme.textPrimary).frame(minHeight: 44)
    }

    private func gapLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundColor(NativeTheme.cyan).frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(NativeTheme.purple.opacity(0.22)))
            Text(title).font(.subheadline.weight(.semibold)).foregroundColor(NativeTheme.textPrimary)
            Spacer()
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundColor(NativeTheme.textSecondary)
        }
        .frame(minHeight: 48).contentShape(Rectangle())
    }

    // MARK: - Prime Path section (C3)

    private var primePathSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(primePathNeeds, id: \.needKind) { need in
                sectionHeader("\(NativePlanDisplay.needLabel(need.needKind)) — Prime Path")

                if let prime = need.prime {
                    primePathCard(prime, reason: need.reason, isPrime: true)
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
            Task { await reload() }
            return nil
        } catch {
            return NativePlanDisplay.actionFailureMessage(for: error)
        }
    }

    @ViewBuilder private func actions(for plan: NativePlan) -> some View {
        if isCreator {
            if plan.lifecycle == "proposed" {
                Button(action: { Task { await run { try await api().confirm(planID) } } }) {
                    ctaLabel(busy ? "Working…" : "Finalize itinerary", background: NativeTheme.purple, foreground: .white)
                }
                .buttonStyle(.plain).disabled(busy).accessibilityIdentifier("native-plan-confirm")
                Text("Finalizing the itinerary does not book any stops.")
                    .font(.footnote).foregroundColor(NativeTheme.textSecondary)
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
        Text(title).font(.title3.weight(.bold)).foregroundColor(NativeTheme.textPrimary).accessibilityAddTraits(.isHeader)
    }

    private func api() -> NativePlanAPI {
        NativePlanAPI(client: BytspotAPIClient(tokenProvider: { [weak sessionStore] in sessionStore?.token }))
    }

    private func demandAPI() -> NativePlanDemandAsking {
        NativePlanDemandAPI(client: BytspotAPIClient(tokenProvider: { [weak sessionStore] in sessionStore?.token }))
    }

    /// Only name businesses returned for this gap near the Plan. Missing location, inventory
    /// or availability leaves the primary Find action alone; Flight never queries businesses.
    private func loadWindows(_ generation: UUID) async {
        guard let plan, canEdit(plan), let place = plan.place else { return }
        let near = NativeLocationCoordinate(latitude: place.latitude, longitude: place.longitude, isFallback: false)
        guard plan.openNeeds.contains(where: { $0 != "flight" }) else { return }
        let client = authorizedClient()
        guard let types = try? await NativePlanBookingAPI(client: client).types(near: near) else { return }
        let api = NativeWindowAskAPI(client: client)
        for need in NativePlanDisplay.requestDomains(needs: plan.openNeeds, nearby: types) {
            guard !Task.isCancelled, generation == loadGeneration else { return }
            let listings = (try? await api.listings(near: near, domain: need)) ?? []
            guard !Task.isCancelled, generation == loadGeneration else { return }
            windowsByNeed[need] = listings.compactMap {
                NativePlanDisplay.WindowMatch($0, partySize: plan.partySize, start: NativePlanTimelineDisplay.date(plan.startsAt),
                                              end: NativePlanTimelineDisplay.date(plan.endsAt), timeZone: NativePlanTimeZone.zone(plan.timeZone) ?? .current)
            }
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
            if let refreshed = requests.first(where: { $0.id == ask.id }) {
                showingOffers = refreshed
            }
            return NativePlanDemandFailure.message(for: error)
        }
    }

    /// Asks survive closing the sheet, so they are read back with the Plan.
    private func loadAsks() async {
        guard isCreator, sessionStore.canAttachBearerToken, let plan else { requests = []; return }
        let generation = loadGeneration
        guard let mine = try? await demandAPI().mine(), generation == loadGeneration, isCreator else { return }
        requests = mine.filter { $0.planId == plan.id }
    }

    private func run(_ operation: @escaping () async throws -> Void) async {
        // Same auth guard as the outer panel: a session dropped mid-sheet
        // must never issue an authenticated tRPC call with a nil token.
        guard sessionStore.canAttachBearerToken else { errorMessage = "Sign in to update this Plan."; return }
        busy = true; defer { busy = false }
        do { try await operation(); errorMessage = nil; onChanged(); await reload() } catch { errorMessage = NativePlanDisplay.actionFailureMessage(for: error) }
    }

    private func checkForPlanChanges() async {
        guard isLive, !busy, !showEdit, sessionStore.canAttachBearerToken else { return }
        let generation = loadGeneration
        let userID = sessionStore.authenticatedUserID
        let fresh = try? await api().get(planID)
        guard !Task.isCancelled, generation == loadGeneration, !busy, !showEdit,
              userID == sessionStore.authenticatedUserID else { return }
        guard let fresh else { refreshFailed = true; feasibility = nil; return }
        if fresh != plan { await reload(); return }
        checkedAt = Date()
        refreshFailed = false
        async let checks: Void = loadFeasibility(generation)
        async let asks: Void = loadAsks()
        _ = await (checks, asks)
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
        windowsByNeed = [:]
        bestTimeSummaries = [:]
        do {
            let fetched = try await api().get(planID)
            guard loadGeneration == token else { return }
            plan = fetched; errorMessage = nil
            checkedAt = Date(); refreshFailed = false
        } catch {
            guard loadGeneration == token else { return }
            refreshFailed = true
            errorMessage = "Couldn't load this Plan."
            return
        }
        guard loadGeneration == token else { return }
        async let times: Void = loadItinerary(token)
        async let facts: Void = loadStopDetails(token)
        async let existing: Void = loadAsks()
        async let nearby: Void = loadWindows(token)
        async let flightList: Void = loadFlights(token)
        async let checks: Void = loadFeasibility(token)
        async let suggestions: Void = loadPrimePath(token)
        await times
        if loadGeneration == token { await loadBestTimeSummaries(token) }
        _ = await (facts, existing, nearby, flightList, checks, suggestions)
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
        // A completed Plan can still have stated times; its cards remain readable history.
        guard plan != nil else { return }
        let fetched = try? await api().itinerary(planID)
        guard loadGeneration == token else { return }
        itinerary = fetched
    }

    /// Kept from the last load until the new one answers, so photos do not
    /// flash out on every refresh. A failure keeps what was shown.
    private func loadStopDetails(_ token: UUID) async {
        guard sessionStore.canAttachBearerToken, let plan, plan.items.contains(where: NativePlanDisplay.needsStopDetails) else { stopDetails = nil; return }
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
        guard isLive, let plan, let itinerary else { bestTimeSummaries = [:]; return }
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
    private func loadPrimePath(_ generation: UUID) async {
        guard sessionStore.canAttachBearerToken else { return }
        guard let plan, plan.lifecycle != "cancelled", plan.state != "expired", plan.state != "completed" else { primePathNeeds = []; return }
        do {
            let response = try await api().primePath(planID)
            guard loadGeneration == generation else { return }
            // Attached candidates are already itinerary cards (including pass and coffee controls).
            let attached = Set(plan.items.compactMap(\.partyId).map { "discovered:\($0)" } + plan.items.map(\.id))
            primePathNeeds = response.needs.compactMap { need in
                guard need.needKind != "flight" else { return nil }
                let prime = need.prime.flatMap { attached.contains($0.id) ? nil : $0 }
                let alternates = need.alternates.filter { !attached.contains($0.id) }
                guard prime != nil || !alternates.isEmpty else { return nil }
                return NativePrimePathNeed(needKind: need.needKind, prime: prime, alternates: alternates, reason: need.reason)
            }
        } catch {
            guard loadGeneration == generation else { return }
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

private struct NativePlanBudgetFields: View {
    @Binding var budget: NativePlanBudget
    let size: Int?
    var items: [NativePlan.Item] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Plan Budget · USD").font(.headline)
            Text("Visible to the group. Estimate the whole trip, excluding accepted Bytspot offers. Shared costs count once.")
                .font(.footnote).foregroundColor(NativeTheme.textSecondary)
            amount("Group budget", $budget.limit, "limit")
            amount("Shared costs (hotel, car)", $budget.shared, "shared")
            amount("Other costs per person (flight, meals)", $budget.each, "each")
            Text(budget.summary(size: size, items: items).joined(separator: "\n"))
                .font(.subheadline).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("native-plan-budget-summary")
        }
        .foregroundColor(NativeTheme.textPrimary)
    }

    private func amount(_ title: String, _ value: Binding<String>, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.weight(.semibold))
            TextField("Optional", text: value).keyboardType(.decimalPad)
                .padding(.horizontal, 12).frame(minHeight: 44).background(NativePolish.screenBackground)
                .clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityLabel(title)
                .accessibilityIdentifier("native-plan-budget-\(id)")
        }
    }
}

struct NativePlanDateFields: View {
    @Binding var dates: NativePlanDates
    let prefix: String
    let proposed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Set dates & times", isOn: $dates.enabled)
                .accessibilityIdentifier("\(prefix)-sets-time")
            if dates.enabled {
                let now = NativePlanDates.minute(Date())
                DatePicker("Start", selection: Binding(get: { dates.start }, set: { value in
                    let start = NativePlanDates.minute(value)
                    if let end = dates.end, end <= start { dates.end = start.addingTimeInterval(3600) }
                    dates.start = start
                }), in: min(dates.start, now)...)
                .accessibilityIdentifier("\(prefix)-starts-at")
                Toggle("Add an end date & time", isOn: Binding(get: { dates.end != nil }, set: { enabled in
                    dates.end = enabled ? max(now, dates.start).addingTimeInterval(3600) : nil
                })).accessibilityIdentifier("\(prefix)-sets-end")
                if let end = dates.end {
                    DatePicker("End", selection: Binding(get: { dates.end ?? end }, set: { dates.end = NativePlanDates.minute($0) }),
                               in: min(end, max(dates.start, now).addingTimeInterval(60))...)
                        .accessibilityIdentifier("\(prefix)-ends-at")
                    Text("For a multi-day plan, pick the last day and time.").font(.footnote)
                }
                if let note = NativePlanTimeZone.note(dates.zone, at: dates.start) {
                    Text(note).font(.footnote)
                }
                if proposed { Text(NativePlanDisplay.timeShortensLifeFootnote).font(.footnote) }
            }
        }
        .datePickerStyle(.compact)
        .environment(\.timeZone, dates.zone ?? .current)
        .environment(\.colorScheme, .dark)
        .foregroundColor(NativeTheme.textPrimary)
    }
}

/// Time, size, budget and place after creation. Only what changed is sent.
private struct NativePlanEditSheet: View {
    let plan: NativePlan
    let onSave: ([String: Any]) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var dates: NativePlanDates
    @State private var budget: NativePlanBudget
    @State private var resolvingZone = false
    @State private var setsPartySize: Bool
    @State private var partySize: Int
    @State private var place: NativePlanPlace?
    @State private var placeQuery: String
    @State private var saving = false
    @State private var errorMessage: String?

    init(plan: NativePlan, onSave: @escaping ([String: Any]) async -> String?) {
        self.plan = plan
        self.onSave = onSave
        _dates = State(initialValue: NativePlanDates(plan: plan))
        _budget = State(initialValue: NativePlanBudget(plan: plan))
        _setsPartySize = State(initialValue: plan.partySize != nil)
        _partySize = State(initialValue: min(max(plan.partySize ?? 2, 1), 200))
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
                NativePlanDateFields(dates: $dates, prefix: "native-plan-edit", proposed: plan.lifecycle == "proposed")
                Toggle(isOn: $setsPartySize) {
                    Text("Set a size").font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textPrimary)
                }
                .accessibilityIdentifier("native-plan-edit-sets-size")
                if setsPartySize {
                    Stepper(value: $partySize, in: 1...200) {
                        Text("\(partySize) \(partySize == 1 ? "person" : "people")")
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(NativeTheme.textPrimary)
                    }
                    .accessibilityIdentifier("native-plan-edit-party-size")
                }
                NativePlanBudgetFields(budget: $budget, size: setsPartySize ? partySize : nil, items: plan.items)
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
                .buttonStyle(.plain).disabled(saving || resolvingZone)
                .accessibilityIdentifier("native-plan-edit-save")
            }
            .padding(20)
        }
        .background(NativeDeepSpaceGround())
        .interactiveDismissDisabled(saving)
        .accessibilityIdentifier("native-plan-edit-sheet")
        .task(id: place) {
            resolvingZone = true
            let zone = place == plan.place ? NativePlanTimeZone.zone(plan.timeZone) : await place?.timeZone()
            guard !Task.isCancelled else { return }
            dates.changeZone(to: zone)
            resolvingZone = false
        }
    }

    private func header(_ title: String) -> some View {
        Text(title.uppercased()).font(.system(size: 11, weight: .black)).foregroundColor(NativeTheme.textTertiary).tracking(1.2)
    }

    @MainActor private func save() async {
        if place == nil, !placeQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorMessage = "Pick a match for “\(placeQuery.trimmingCharacters(in: .whitespacesAndNewlines))”, or clear it."
            return
        }
        if let problem = dates.problem() ?? budget.problem { errorMessage = problem; return }
        let input = NativePlanContract.updateInput(
            planID: plan.id, original: plan,
            startsAt: dates.startsAt, partySize: setsPartySize ? partySize : nil, place: place,
            endsAt: dates.endsAt, budget: budget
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

    var heading: String {
        switch self {
        case .idea: return "What’s the idea?"
        case .details: return "Add the details"
        case .review: return "Review your plan"
        }
    }

    var instruction: String {
        switch self {
        case .idea: return "Choose a type to fill in a name and idea."
        case .details: return "Everything here is optional."
        case .review: return "Take a last look. You can still make changes."
        }
    }
}

struct NativePlanCreateSheet: View {
    /// Keep suggestions separate from edits: even a custom value that happens
    /// to match another template (or an explicitly emptied checklist) is owned by the guest.
    struct IdeaDraft {
        private(set) var tile: NativePlanRailTile
        private var suggestion: NativePlanDisplay.PlanTemplate
        private var customName: String?
        private var customIdea: String?
        private var customNeeds: Set<String>?

        init(template: NativePlanDisplay.PlanTemplate? = nil, tile: NativePlanRailTile? = nil) {
            let selected = tile ?? NativePlanRailTile.allCases.first { $0.template.id == template?.id }
                ?? (template?.id == "dayout" ? .explore : .eatDrink)
            self.tile = selected
            suggestion = template ?? selected.template
        }

        var name: String {
            get { customName ?? suggestion.title }
            set { customName = NativePlanDisplay.clamped(newValue, utf16Limit: 80) }
        }
        var idea: String {
            get { customIdea ?? suggestion.intent }
            set { customIdea = NativePlanDisplay.clamped(newValue, utf16Limit: 280) }
        }
        /// Only what the guest wrote. Emptying it brings the suggestion back.
        var typedName: String {
            get { customName ?? "" }
            set { if newValue.isEmpty { customName = nil } else { name = newValue } }
        }
        var typedIdea: String {
            get { customIdea ?? "" }
            set { if newValue.isEmpty { customIdea = nil } else { idea = newValue } }
        }
        var suggestedName: String { suggestion.title }
        var suggestedIdea: String { suggestion.intent }
        /// Leaving a field with only spaces in it is leaving it empty.
        mutating func dropBlankText() {
            if typedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { customName = nil }
            if typedIdea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { customIdea = nil }
        }
        var needs: Set<String> { customNeeds ?? Set(suggestion.needs) }
        /// What Details shows: the chosen needs, and Flight on Move to pick or leave.
        var offeredNeeds: [String] {
            NativePlanDisplay.normalizedNeeds(tile == .move ? needs.union(["flight"]) : needs)
        }
        var missingFieldsHint: String? {
            switch (name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            case (true, true): return "Add a plan name and a one-line idea to continue."
            case (true, false): return "Add a plan name to continue."
            case (false, true): return "Add a one-line idea to continue."
            case (false, false): return nil
            }
        }
        var featuredTiles: [NativePlanRailTile] {
            let featured = Array(NativePlanRailTile.allCases.prefix(3))
            return featured.contains(tile) ? featured : Array(featured.prefix(2)) + [tile]
        }
        mutating func choose(_ next: NativePlanRailTile) {
            guard next != tile else { return } // Keep a more specific Home handoff, e.g. coffee rather than dinner.
            tile = next
            suggestion = next.template
        }
        mutating func toggleNeed(_ need: String) {
            var updated = needs
            if updated.contains(need) { updated.remove(need) } else { updated.insert(need) }
            customNeeds = updated
        }
    }

    /// Deliver a suspended create only to the presentation and account that started it.
    struct SubmissionOwner: Equatable {
        let draftID: UUID
        let userID: String
        let credential: String

        @MainActor
        func create(_ request: NativePlanWriteRequest, api: NativeDiscoverPlanAdding, current: () -> Self?,
                    completion: (Result<String, Error>) -> Void) async {
            guard current() == self, !Task.isCancelled else { return }
            let result: Result<String, Error>
            do { result = .success(try await api.create(request)) }
            catch { result = .failure(error) }
            guard current() == self, !Task.isCancelled else { return }
            completion(result)
        }
    }

    private enum PickerSheet: String, Identifiable {
        case types, stops, needs
        var id: Self { self }
    }
    private enum DetailField { case when, whereTo, size, budget }
    private enum TextEntry { case name, idea }
    @ObservedObject var sessionStore: BytspotSessionStore
    let isEmbedded: Bool
    let currentDraftID: () -> UUID?
    let onCancel: (() -> Void)?
    let onSavingChanged: (Bool) -> Void
    /// Signing in from the form keeps the draft: the form stays where it is.
    let onSignIn: (() -> Void)?
    let onCreated: (String) -> Void

    init(sessionStore: BytspotSessionStore, template: NativePlanDisplay.PlanTemplate? = nil, railTile: NativePlanRailTile? = nil, trip: NativePlanTripDraft? = nil, isEmbedded: Bool = false, currentDraftID: @escaping () -> UUID?, onCancel: (() -> Void)? = nil, onSavingChanged: @escaping (Bool) -> Void = { _ in }, onSignIn: (() -> Void)? = nil, onCreated: @escaping (String) -> Void) {
        self.sessionStore = sessionStore
        self.isEmbedded = isEmbedded
        self.currentDraftID = currentDraftID
        self.onCancel = onCancel
        self.onSavingChanged = onSavingChanged
        self.onSignIn = onSignIn
        self.onCreated = onCreated
        _ideaDraft = State(initialValue: IdeaDraft(template: template, tile: railTile))
        if let trip {
            _dates = State(initialValue: trip.dates)
            _place = State(initialValue: trip.place)
            _setsPartySize = State(initialValue: true)
            _partySize = State(initialValue: trip.partySize)
            _suggestedDates = State(initialValue: trip.dates)
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = NativePlanCreationStep.idea
    @State private var submission = NativePlanWriteDraft()
    @State private var bookableDraft = NativePlanBookableDraft()
    @Environment(\.scenePhase) private var scenePhase
    /// A ride opened from Start plan, asked about once the guest is back.
    @State private var pendingDraftRide: UUID?
    @State private var askDraftRide: NativePlanDraftHandoff?
    @State private var recordingDraftRide: NativePlanDraftHandoff?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AccessibilityFocusState private var headingFocused: Bool
    @AccessibilityFocusState private var feedbackFocused: Bool
    @FocusState private var textEntry: TextEntry?
    @State private var ideaDraft: IdeaDraft
    @State private var pickerSheet: PickerSheet?
    @State private var expandedDetail: DetailField?
    private var hasSubmitted: Bool { !submission.allowsEdits }
    private var busy: Bool { submission.isSaving }
    @State private var dates = NativePlanDates()
    /// A flight search's dates, until the member changes them or their place's zone is known.
    @State private var suggestedDates: NativePlanDates?
    @State private var budget = NativePlanBudget()
    @State private var resolvingZone = false
    @State private var setsPartySize = false
    @State private var partySize = 2
    @State private var place: NativePlanPlace?
    @State private var placeQuery = ""
    @State private var errorMessage: String?
    /// One key for the whole form session, not one per tap. The client times
    /// out at 8s, so a create that commits slowly surfaces as a connection
    /// failure whose copy invites a retry - a fresh key each attempt would
    /// turn that retry into a second Plan instead of the router's idempotent
    /// re-read of the first.
    @State private var idempotencyKey = UUID().uuidString

    private var canSubmit: Bool { ideaDraft.missingFieldsHint == nil }
    private var secondaryInk: Color { contrast == .increased ? NativeTheme.textPrimary : NativeTheme.textSecondary }
    private var surface: Color { reduceTransparency ? NativePolish.screenBackground : NativePolish.elevatedSurface }
    private var outline: Color { contrast == .increased ? NativeTheme.textSecondary : NativeTheme.strongSurfaceStroke }
    private var sizeLabel: String { "\(partySize) \(partySize == 1 ? "person" : "people")" }
    private var selectedNeeds: [String] { NativePlanDisplay.normalizedNeeds(ideaDraft.needs) }
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header.id("plan-create-top")
                    progress
                    VStack(alignment: .leading, spacing: 6) {
                        Text(step.heading).font(.title.bold())
                            .accessibilityAddTraits(.isHeader).accessibilityFocused($headingFocused)
                        Text(hasSubmitted ? "Your selections are locked for this request." : step.instruction)
                            .font(.subheadline).foregroundColor(secondaryInk)
                    }
                    Group {
                        switch step {
                        case .idea:
                            railTiles
                            field("Plan name", text: $ideaDraft.typedName, suggestion: ideaDraft.suggestedName, entry: .name, identifier: "native-plan-create-title")
                            field("One-line idea", text: $ideaDraft.typedIdea, suggestion: ideaDraft.suggestedIdea, entry: .idea, identifier: "native-plan-create-intent")
                            Label(ideaDraft.missingFieldsHint ?? "Keep the suggestions, or tap to write your own.",
                                  systemImage: canSubmit ? "pencil" : "info.circle")
                                .font(.footnote).foregroundColor(secondaryInk)
                        case .details:
                            detailsCard
                            stopsSection
                            needsRow
                        case .review:
                            review
                        }
                    }
                    .disabled(busy || hasSubmitted)
                    if !sessionStore.canAttachBearerToken { signInBanner }
                    if step != .idea, let errorMessage { feedback(errorMessage) }
                }
                .padding(.horizontal, NativePolish.screenPadding)
                .padding(.top, 8).padding(.bottom, 20)
            }
            .onChange(of: step) { _ in
                proxy.scrollTo("plan-create-top", anchor: .top)
                headingFocused = true
            }
            .onChange(of: errorMessage) { message in
                if message != nil {
                    proxy.scrollTo("plan-create-feedback", anchor: .center)
                    feedbackFocused = true
                }
            }
        }
        .foregroundColor(NativeTheme.textPrimary)
        .accentColor(NativeTheme.cyan)
        .safeAreaInset(edge: .bottom, spacing: 0) { navigationControls }
        .background(NativeDeepSpaceGround().accessibilityHidden(true))
        // Keep a presented form in place while the write is in flight.
        .interactiveDismissDisabled(busy)
        .accessibilityIdentifier("native-plan-create")
        .sheet(item: $pickerSheet) { sheet in
            switch sheet {
            case .stops:
                // No planID: the picker edits its own copy; only Done returns it.
                NativePlanBookablesPickerSheet(sessionStore: sessionStore, initialDraft: bookableDraft, planPlace: place, planTitle: ideaDraft.name,
                                               initialCategory: ideaDraft.tile.stopCategory?.rawValue,
                                               rideDropoff: NativePlanDisplay.rideDropoff(stops: bookableDraft.offerings, place: place),
                                               onHandoffAdded: { pendingDraftRide = UUID(uuidString: $0) }) {
                    bookableDraft = $0
                }
            case .types, .needs:
                choicesSheet(sheet)
            }
        }
        .task(id: place) { await adoptPlaceTimeZone() }
        .onChange(of: textEntry) { _ in ideaDraft.dropBlankText() }
        .onChange(of: scenePhase) { phase in
            guard phase == .active, let id = pendingDraftRide else { return }
            pendingDraftRide = nil
            askDraftRide = bookableDraft.handoffs.first { $0.id == id && !$0.booked }
        }
        .confirmationDialog(
            askDraftRide.map { "Did you book \($0.title(area: place))?" } ?? "",
            isPresented: Binding(get: { askDraftRide != nil }, set: { if !$0 { askDraftRide = nil } }),
            titleVisibility: .visible,
            presenting: askDraftRide
        ) { line in
            Button("Yes, I booked it") { recordingDraftRide = line }
            Button("No", role: .cancel) {}
        } message: { line in
            Text("Bytspot can't see bookings made on \(line.providerName), so this only notes it on your Plan.")
        }
        .sheet(item: $recordingDraftRide) { line in
            NativePlanGuestBookingSheet(title: line.title(area: place), provider: line.providerName,
                                        suggested: dates.startsAt ?? Date()) { bookedFor in
                recordingDraftRide = nil
                guard let index = bookableDraft.handoffs.firstIndex(where: { $0.id == line.id }) else { return }
                bookableDraft.handoffs[index].booked = true
                bookableDraft.handoffs[index].bookedFor = bookedFor
            }
        }
    }

    /// A Plan's times are its place's clock times: 7 PM picked before choosing Los Angeles stays 7 PM there.
    @MainActor private func adoptPlaceTimeZone() async {
        resolvingZone = true
        let resolved = await place?.timeZone()
        guard !Task.isCancelled else { return }
        let untouched = dates == suggestedDates
        suggestedDates = nil
        dates.changeZone(to: resolved)
        // Noon today where they are can already be past where they're going.
        if untouched { dates.bringForward() }
        resolvingZone = false
    }

    private func feedback(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.circle").font(.subheadline)
            .accessibilityFocused($feedbackFocused).id("plan-create-feedback")
    }

    private var railTiles: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionAction("Plan type", "See all \(NativePlanRailTile.allCases.count)", id: "native-plan-create-all-types") { pickerSheet = .types }
            LazyVGrid(columns: columns(3), spacing: 8) {
                ForEach(ideaDraft.featuredTiles) { tile in typeButton(tile) }
            }
        }
    }

    private func columns(_ count: Int) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 1 : count)
    }

    private func choicesSheet(_ sheet: PickerSheet) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionHeader(sheet == .types ? "Plan types" : "Still to plan")
                Spacer()
                Button("Done") { pickerSheet = nil }.frame(minWidth: 44, minHeight: 44)
            }
            if sheet == .needs {
                Text("Choose what you still need to arrange.").font(.subheadline).foregroundColor(secondaryInk)
            }
            ScrollView {
                LazyVGrid(columns: columns(2), spacing: 10) {
                    if sheet == .types {
                        ForEach(NativePlanRailTile.allCases) { tile in typeButton(tile) }
                    } else {
                        ForEach(NativePlanDisplay.selectableNeeds, id: \.self) { need in needButton(need) }
                    }
                }.padding(2)
                if sheet == .needs {
                    Text(NativePlanDisplay.needsFootnote).font(.footnote).foregroundColor(secondaryInk)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                }
            }
        }
        .padding(NativePolish.screenPadding)
        .foregroundColor(NativeTheme.textPrimary).accentColor(NativeTheme.cyan)
        .background(NativeDeepSpaceGround().accessibilityHidden(true))
    }

    private func typeButton(_ tile: NativePlanRailTile) -> some View {
        Button {
            nativeImpactLight()
            ideaDraft.choose(tile)
            pickerSheet = nil
        } label: {
            photoCard(tile.label, image: tile.imageName, selected: ideaDraft.tile == tile, height: 132)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tile.label)
        .accessibilityAddTraits(ideaDraft.tile == tile ? .isSelected : [])
        .accessibilityIdentifier("native-plan-create-rail-\(tile.rawValue)")
    }

    private func photoCard(_ label: String, image: String?, selected: Bool, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill").font(.headline)
                        .symbolRenderingMode(.palette).foregroundStyle(NativeTheme.inverseText, NativeTheme.cyan)
                }
            }
            Spacer(minLength: 0)
            Text(label).font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
        }
        .padding(9).frame(maxWidth: .infinity, minHeight: height, alignment: .bottomLeading)
        .foregroundColor(.white)
        .background(photoBackground(image))
        .clipShape(shape).contentShape(shape)
        .overlay(shape.strokeBorder(selected ? NativeTheme.cyan : outline, lineWidth: selected ? 2 : 1))
    }

    private func photoBackground(_ image: String?) -> some View {
        GeometryReader { geo in
            ZStack {
                surface
                if let image { Image(image).resizable().scaledToFill() }
                LinearGradient(colors: [.black.opacity(0.08), .black.opacity(0.22), .black.opacity(0.92)],
                               startPoint: .top, endPoint: .bottom)
            }.frame(width: geo.size.width, height: geo.size.height).clipped()
        }.accessibilityHidden(true)
    }

    private var stopsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionAction("Stops", "Add a stop", id: "native-plan-create-add-bookables", icon: "plus") {
                if sessionStore.canAttachBearerToken { pickerSheet = .stops } else { onSignIn?() }
            }
            .disabled(!sessionStore.canAttachBearerToken && onSignIn == nil)
            stopRows(removable: true)
        }
    }

    @ViewBuilder private func stopRows(removable: Bool) -> some View {
        if bookableDraft.offerings.isEmpty && bookableDraft.handoffs.isEmpty {
            Text("No stops yet. You can add one later.").font(.subheadline).foregroundColor(secondaryInk)
        } else {
            handoffRows(removable: removable)
            ForEach(bookableDraft.offerings, id: \.selection.id) { stop in
                HStack(spacing: 12) {
                    Image(systemName: "mappin.and.ellipse").foregroundColor(NativeTheme.cyan).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(stop.title).font(.headline)
                        if let venue = stop.venueName, !venue.isEmpty, venue != stop.title {
                            Text(venue).font(.subheadline).foregroundColor(secondaryInk)
                        }
                        Text("\(NativePlanDisplay.needLabel(stop.category)) · \(NativePlanDisplay.unbookedLabel)")
                            .font(.footnote).foregroundColor(secondaryInk)
                        if let far = NativePlanDisplay.farStopNote(stop, from: place) {
                            Label(far, systemImage: "exclamationmark.triangle").font(.footnote).foregroundColor(NativeTheme.amber)
                        }
                    }.accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    if removable {
                        Button { bookableDraft.remove(stop.selection.id) } label: {
                            Image(systemName: "minus.circle").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Remove \(stop.title)")
                        .accessibilityIdentifier("native-plan-bookable-remove-\(stop.selection.id)")
                    }
                }.padding(12).background(cardBackground)
            }
        }
    }

    @ViewBuilder private func handoffRows(removable: Bool) -> some View {
        ForEach(bookableDraft.handoffs) { line in
            HStack(spacing: 12) {
                Image(systemName: line.kind == .ride ? "car.fill" : "car.side.fill").foregroundColor(NativeTheme.cyan).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(line.title(area: place)).font(.headline)
                    Text("\(NativePlanDisplay.needLabel("mobility")) · \(line.booked ? "Booked (by you)" : NativePlanDisplay.unbookedLabel)")
                        .font(.footnote).foregroundColor(secondaryInk)
                }.accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if removable {
                    Button { bookableDraft.handoffs.removeAll { $0.id == line.id } } label: {
                        Image(systemName: "minus.circle").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Remove \(line.title(area: place))")
                    .accessibilityIdentifier("native-plan-handoff-remove-\(line.provider)")
                }
            }.padding(12).background(cardBackground)
        }
    }

    private var signInBanner: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(step == .review ? "Sign in to create your plan. Your draft stays here." : "Sign in to add stops or create your plan. Your draft stays here.")
                .font(.footnote).foregroundColor(secondaryInk)
            if step != .review, let onSignIn {
                Button("Sign in", action: onSignIn).font(.subheadline.bold()).frame(minHeight: 44)
                    .accessibilityIdentifier("native-plan-create-sign-in")
            }
        }.accessibilityIdentifier("native-plan-create-signed-out")
    }

    private var detailsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            detailRow(.when, "When", dates.enabled ? dates.label : "Decide later", "calendar")
            if expandedDetail == .when {
                NativePlanDateFields(dates: $dates, prefix: "native-plan-create", proposed: true).padding(.bottom, 12)
            }
            Divider().background(outline)
            detailRow(.whereTo, "Where", place?.label ?? "Decide later", "mappin")
            if expandedDetail == .whereTo {
                NativePlanPlaceField(place: $place, query: $placeQuery)
                    .onChange(of: placeQuery) { _ in errorMessage = nil }
                    .onChange(of: place) { _ in errorMessage = nil }
                Text(NativePlanDisplay.placeFootnote).font(.footnote).foregroundColor(secondaryInk).padding(.vertical, 8)
            }
            Divider().background(outline)
            detailRow(.size, "Group size", setsPartySize ? sizeLabel : "Decide later", "person.2")
            if expandedDetail == .size { partySizeRow }
            Divider().background(outline)
            detailRow(.budget, "Plan Budget", NativePlanBudget.cents(budget.limit).map(NativePlanBudget.money) ?? (budget.isEmpty ? "Optional" : "Estimates"), "dollarsign.circle")
            if expandedDetail == .budget {
                NativePlanBudgetFields(budget: $budget, size: setsPartySize ? partySize : nil).padding(.bottom, 12)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 4).background(cardBackground)
    }

    private func detailRow(_ field: DetailField, _ label: String, _ value: String, _ symbol: String) -> some View {
        Button { expandedDetail = expandedDetail == field ? nil : field } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 28).foregroundColor(NativeTheme.cyan)
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading) { Text(label).bold(); Text(value).foregroundColor(secondaryInk) }
                    Spacer(minLength: 0)
                } else {
                    Text(label).bold()
                    Spacer(minLength: 4)
                    Text(value).multilineTextAlignment(.trailing).foregroundColor(secondaryInk)
                }
                Image(systemName: expandedDetail == field ? "chevron.up" : "chevron.down").font(.caption.bold())
            }
            .font(.subheadline).padding(.vertical, 5).frame(minHeight: NativePolish.controlSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label).accessibilityValue(value)
        .accessibilityHint(expandedDetail == field ? "Hide options" : "Show options")
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(surface)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(outline, lineWidth: 1))
    }

    private var header: some View {
        HStack(spacing: 4) {
            Group {
                if let previous = step.previous {
                    Button { changeStep(previous) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                            if !typeSize.isAccessibilitySize { Text("Back") }
                        }.font(.subheadline.bold()).frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("Back to \(previous.title)").accessibilityIdentifier("native-plan-create-back")
                        .disabled(busy || hasSubmitted)
                } else { Color.clear.frame(width: 44, height: 44).accessibilityHidden(true) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text("Start Plan").font(.headline).multilineTextAlignment(.center).layoutPriority(1)
            Button(action: { if isEmbedded { onCancel?() } else { dismiss() } }) {
                Image(systemName: "xmark").font(.subheadline.bold()).padding(8)
                    .background(Circle().fill(NativeTheme.selectedControlSurface)).frame(minWidth: 44, minHeight: 44)
            }
            .disabled(busy)
            .accessibilityLabel(hasSubmitted ? "Close plan creation" : "Cancel plan creation")
            .accessibilityIdentifier("native-plan-create-close")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .buttonStyle(.plain)
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 6) {
            if typeSize.isAccessibilitySize { Text("Step \(step.rawValue + 1) of 3 · \(step.title)").font(.footnote.bold()) }
            HStack(spacing: 8) {
                ForEach(NativePlanCreationStep.allCases, id: \.rawValue) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Capsule().fill(item == step ? NativeTheme.purple : item.rawValue < step.rawValue ? NativeTheme.cyan : outline).frame(height: 4)
                        if !typeSize.isAccessibilitySize {
                            HStack(spacing: 3) {
                                if item.rawValue < step.rawValue { Image(systemName: "checkmark") }
                                else { Text("\(item.rawValue + 1)") }
                                Text(item.title)
                            }
                            .font(.caption.weight(item == step ? .bold : .medium))
                            .foregroundColor(item == step ? NativeTheme.textPrimary : secondaryInk)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(step.rawValue + 1) of 3: \(step.title)")
        .accessibilityIdentifier("native-plan-step-\(step.rawValue)")
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Spacer()
                    Button("Edit idea") { changeStep(.idea) }
                        .font(.subheadline.bold()).padding(.horizontal, 12).frame(minHeight: 44)
                        .background(Capsule().fill(NativePolish.screenBackground)).buttonStyle(.plain)
                        .accessibilityIdentifier("native-plan-create-edit-idea")
                }
                Spacer(minLength: 8)
                Text(ideaDraft.tile.label.uppercased()).font(.caption.bold()).tracking(1)
                Text(ideaDraft.name.trimmingCharacters(in: .whitespacesAndNewlines)).font(.title2.bold())
            }
            .padding(14).frame(maxWidth: .infinity, minHeight: 142, alignment: .leading)
            .foregroundColor(.white).background(photoBackground(ideaDraft.tile.imageName))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(ideaDraft.idea.trimmingCharacters(in: .whitespacesAndNewlines)).foregroundColor(secondaryInk)
            VStack(alignment: .leading, spacing: 4) {
                sectionAction("Plan details", "Edit details", id: "native-plan-create-edit-details") { changeStep(.details) }
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "calendar").foregroundColor(NativeTheme.cyan).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(dates.enabled ? dates.label : "Time undecided").font(.headline)
                        Text("\(setsPartySize ? sizeLabel : "Group size undecided") · \(place?.label ?? "Location undecided")")
                            .font(.subheadline).foregroundColor(secondaryInk)
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(cardBackground)
            }
            if !budget.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    sectionHeader("Plan Budget")
                    Text(budget.summary(size: setsPartySize ? partySize : nil).joined(separator: "\n")).font(.subheadline)
                    Text("Estimates only. No stop is priced automatically until it has an accepted offer.").font(.footnote).foregroundColor(secondaryInk)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    sectionHeader("Itinerary")
                    Spacer()
                    let count = bookableDraft.offerings.count + bookableDraft.handoffs.count
                    Text("\(count) \(count == 1 ? "stop" : "stops")")
                        .font(.footnote).foregroundColor(secondaryInk)
                }
                stopRows(removable: false)
            }
            VStack(alignment: .leading, spacing: 6) {
                sectionHeader("Still to plan")
                if selectedNeeds.isEmpty {
                    Text("No needs selected.").font(.subheadline).foregroundColor(secondaryInk)
                } else {
                    LazyVGrid(columns: columns(2), alignment: .leading, spacing: 6) {
                        ForEach(selectedNeeds, id: \.self) { need in
                            Text(NativePlanDisplay.needLabel(need)).font(.subheadline.bold())
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Capsule().fill(surface))
                                .overlay(Capsule().strokeBorder(outline, lineWidth: 1))
                        }
                    }
                }
            }
            Label("Nothing is booked and no one is invited.", systemImage: "info.circle")
                .font(.footnote).foregroundColor(secondaryInk)
        }.accessibilityIdentifier("native-plan-create-review")
    }

    private var navigationControls: some View {
        Group {
            if let next = step.next {
                Button { advance(to: next) } label: {
                    primaryLabel(next == .details ? "Next: Details" : "Review plan", forward: true, enabled: canSubmit)
                }
                .disabled(!canSubmit || busy || resolvingZone)
                .accessibilityHint(ideaDraft.missingFieldsHint ?? "")
                .accessibilityIdentifier("native-plan-create-continue")
            } else { submitButton }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, NativePolish.screenPadding).padding(.vertical, 10)
        .background(reduceTransparency ? NativePolish.screenBackground : NativePolish.glassSurface)
    }

    private func primaryLabel(_ title: String, forward: Bool, enabled: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title).multilineTextAlignment(.center)
            if forward { Image(systemName: "arrow.right").accessibilityHidden(true) }
        }
        .font(.headline).padding(.horizontal, 12).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: NativePolish.controlSize)
        .foregroundColor(enabled ? NativeTheme.inverseText : secondaryInk)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(enabled ? NativeTheme.purple : NativeTheme.selectedControlSurface))
    }

    /// A typed place that was never matched is not a place: say so rather
    /// than drop it on the way to Review.
    private func advance(to next: NativePlanCreationStep) {
        if step == .details, place == nil, !placeQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            expandedDetail = .whereTo
            errorMessage = "Pick a match for “\(placeQuery.trimmingCharacters(in: .whitespacesAndNewlines))”, or clear it."
            return
        }
        if step == .details, let problem = dates.problem() ?? budget.problem {
            expandedDetail = dates.problem() != nil ? .when : .budget
            errorMessage = problem
            return
        }
        changeStep(next)
    }

    private func changeStep(_ next: NativePlanCreationStep) {
        guard !hasSubmitted, !busy else { return }
        errorMessage = nil
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 1)) {
            step = next
        }
    }

    /// The suggestion shows in grey until the guest taps the field, and is used when they leave it empty.
    private func field(_ label: String, text: Binding<String>, suggestion: String, entry: TextEntry, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.headline).accessibilityHidden(true)
            TextField("", text: text)
                .font(.body).textFieldStyle(.plain).focused($textEntry, equals: entry).submitLabel(.done)
                .overlay(alignment: .leading) {
                    if text.wrappedValue.isEmpty && textEntry != entry {
                        Text(suggestion).font(.body).foregroundColor(secondaryInk).lineLimit(1)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .padding(12)
                .frame(minHeight: NativePolish.controlSize).background(cardBackground)
                .contentShape(Rectangle())
                .onTapGesture { textEntry = entry }
                .accessibilityLabel(label)
                .accessibilityHint(text.wrappedValue.isEmpty ? "Uses “\(suggestion)” if you leave this empty." : "")
                .accessibilityIdentifier(identifier)
        }
    }

    private var partySizeRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Set a group size", isOn: $setsPartySize)
                .accessibilityIdentifier("native-plan-create-sets-size")
            if setsPartySize {
                // Twenty, not the router's 200: a Plan is a group going out
                // together, and every supply path Bytspot has today tops out
                // far below that. Raise this when a supply arrives that can
                // actually seat more.
                Stepper(sizeLabel, value: $partySize, in: 1...20)
                    .environment(\.colorScheme, .dark).accessibilityIdentifier("native-plan-create-party-size")
                // A coffee hold caps at eight, so a larger Plan would silently
                // ask for a smaller table. Say so here rather than let the
                // attach sheet quietly reduce the number.
                if let notice = NativePlanDisplay.partySizeExceedsCoffeeNotice(partySize) {
                    Text(notice).font(.footnote).foregroundColor(secondaryInk)
                }
            }
        }.padding(.bottom, 12)
    }

    private var needsRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionAction("Still to plan", "Edit needs", id: "native-plan-create-edit-needs") { pickerSheet = .needs }
            if ideaDraft.offeredNeeds.isEmpty {
                Text("No needs selected.").font(.subheadline).foregroundColor(secondaryInk)
            } else {
                LazyVGrid(columns: columns(2), spacing: 8) {
                    ForEach(ideaDraft.offeredNeeds, id: \.self) { need in needButton(need) }
                }
            }
        }
    }

    private func needButton(_ need: String) -> some View {
        let chosen = ideaDraft.needs.contains(need)
        return Button { ideaDraft.toggleNeed(need) } label: {
            photoCard(NativePlanDisplay.needLabel(need), image: NativePlanDisplay.needImage(need), selected: chosen, height: 84)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(NativePlanDisplay.needLabel(need))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("native-plan-create-need-\(need)")
    }

    private var submitButton: some View {
        Button {
            if !sessionStore.canAttachBearerToken, let onSignIn { onSignIn() }
            else { submit() }
        } label: {
            primaryLabel(busy ? "Creating…" : hasSubmitted ? "Retry creating plan" : "Create plan", forward: false, enabled: canSubmit && !busy)
        }
        .disabled(busy || !canSubmit)
        .accessibilityIdentifier("native-plan-create-submit")
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func sectionAction(_ title: String, _ actionTitle: String, id: String, icon: String? = nil, action: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            sectionHeader(title)
            Spacer(minLength: 0)
            Button(action: action) {
                HStack(spacing: 4) {
                    if let icon { Image(systemName: icon).accessibilityHidden(true) }
                    Text(actionTitle)
                }.font(.subheadline.bold()).frame(minHeight: 44)
            }
            .foregroundColor(NativeTheme.cyan).accessibilityIdentifier(id)
        }
    }

    private var submissionOwner: SubmissionOwner? {
        guard let draftID = currentDraftID(), sessionStore.canAttachBearerToken,
              let userID = sessionStore.authenticatedUserID, let credential = sessionStore.token else { return nil }
        return SubmissionOwner(draftID: draftID, userID: userID, credential: credential)
    }

    private func submit() {
        guard step == .review, canSubmit, !busy, !resolvingZone else { return }
        if !hasSubmitted, let problem = dates.problem() ?? budget.problem { errorMessage = problem; return }
        guard let owner = submissionOwner else { errorMessage = "Sign in to start a Plan."; return }
        guard let request = submission.begin(NativePlanContract.createRequest(
            idempotencyKey: idempotencyKey, title: ideaDraft.name, intent: ideaDraft.idea,
            startsAt: dates.startsAt, partySize: setsPartySize ? partySize : nil,
            needs: ideaDraft.needs, bookableSelections: bookableDraft.selections, place: place,
            handoffs: bookableDraft.handoffs, endsAt: dates.endsAt, budget: budget
        )) else { return }
        onSavingChanged(true)
        let api = NativePlanAPI(client: BytspotAPIClient().pinned(to: owner.credential))
        Task { @MainActor in
            defer {
                submission.finish()
                if currentDraftID() == owner.draftID { onSavingChanged(false) }
            }
            await owner.create(request, api: api, current: { submissionOwner }) { result in
                switch result {
                case .success(let planID):
                    errorMessage = nil
                    onCreated(planID)
                    if !isEmbedded { dismiss() }
                case .failure(let error):
                    if NativePlanDisplay.createFailureIsFinal(error) {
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
    static func closesLabel(_ plan: NativePlan, isCreator: Bool, now: Date = Date()) -> String? {
        guard let raw = plan.expiresAt, let closes = ISO8601DateFormatter.partyControlDate(from: raw), closes > now else { return nil }
        let when = closes.formatted(date: .abbreviated, time: .shortened)
        switch plan.lifecycle {
        case "proposed":
            return isCreator ? "Finalize the itinerary by \(when) or this Plan expires." : "This Plan expires \(when) unless the host finalizes the itinerary."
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


/// Bytspot's starfield behind a system form or list, which is otherwise plain white in light mode.
/// iOS 15 can't clear the system background, so it keeps the plain dark one.
private struct NativeStarfieldForm: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.scrollContentBackground(.hidden).background(NativeDeepSpaceGround().accessibilityHidden(true))
        } else {
            content
        }
    }
}

extension View {
    func nativeStarfieldForm() -> some View { modifier(NativeStarfieldForm()) }

    /// For the sheet around it: dark controls, Bytspot's accent, and its own sky.
    func nativeStarfieldSheet() -> some View {
        accentColor(NativeTheme.cyan).environment(\.nativeDeepSpaceGroundDrawn, false).preferredColorScheme(.dark)
    }
}

/// Fills in a trip and opens its live fares on Aviasales. Nothing is booked or saved here,
/// and the Plan Budget is not touched: a recent fare is not what the member will pay.
struct NativePlanFindFlightSheet: View {
    /// Nil when opened from Home or Discover: the member fills in the trip.
    let plan: NativePlan?
    let api: NativeFlightSearchAPI
    /// Nil while flight tracking is off, or without a Plan to add the flight to.
    let onAddFlight: (() -> Void)?
    /// Turns the trip into a Plan. Only offered when there isn't one yet.
    let onStartPlan: ((NativePlanTripDraft) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var from: NativeFlightPlace?
    @State private var to: NativeFlightPlace?
    @State private var departs: Date
    @State private var returns: Date
    @State private var roundTrip: Bool
    @State private var travelers: Int
    @State private var fares: NativeFlightFares?
    @State private var faresTrip: NativeFlightTrip?
    @State private var opening: Task<Void, Never>?
    @State private var opened = false
    @State private var message: String?

    init(plan: NativePlan?, api: NativeFlightSearchAPI, onAddFlight: (() -> Void)? = nil, onStartPlan: ((NativePlanTripDraft) -> Void)? = nil, now: Date = Date()) {
        self.plan = plan
        self.api = api
        self.onAddFlight = onAddFlight
        self.onStartPlan = onStartPlan
        let days = NativeFlightSearchDisplay.tripDays(startsAt: plan?.startsAt, endsAt: plan?.endsAt, zone: NativePlanTimeZone.zone(plan?.timeZone), now: now)
        _departs = State(initialValue: days.leave)
        _returns = State(initialValue: days.back)
        _roundTrip = State(initialValue: true)
        _travelers = State(initialValue: min(max(plan?.partySize ?? 1, 1), NativeFlightTrip.travelerRange.upperBound))
        _from = State(initialValue: NativeFlightSearchDisplay.savedOrigin())
    }

    private var trip: NativeFlightTrip? {
        guard let from, let to, from.code != to.code else { return nil }
        return NativeFlightTrip(from: from.code, to: to.code, departOn: NativePlanFlightDisplay.dayString(departs),
                                returnOn: roundTrip ? NativePlanFlightDisplay.dayString(max(departs, returns)) : nil, travelers: travelers)
    }

    var body: some View {
        let range = NativeFlightSearchDisplay.days(Date())
        NavigationView {
            Form {
                Group {
                    Section {
                        placeRow("From", place: $from, id: "from")
                        placeRow("To", place: $to, id: "to")
                        if let from, let to, from.code == to.code {
                            Text("Choose two different places.").foregroundColor(NativeTheme.orange)
                        }
                    }
                    Section {
                        DatePicker("Leave", selection: $departs, in: range, displayedComponents: .date)
                            .accessibilityIdentifier("native-find-flight-leave")
                        Toggle("Round trip", isOn: $roundTrip).tint(NativeTheme.cyan)
                            .accessibilityIdentifier("native-find-flight-round-trip")
                        if roundTrip {
                            DatePicker("Return", selection: $returns, in: min(departs, range.upperBound)...range.upperBound, displayedComponents: .date)
                                .accessibilityIdentifier("native-find-flight-return")
                        }
                        Stepper("Travelers: \(travelers)", value: $travelers, in: NativeFlightTrip.travelerRange)
                            .accessibilityIdentifier("native-find-flight-travelers")
                    }
                    Section(footer: Text(NativeFlightSearchDisplay.disclosure)) {
                        if let trip, faresTrip == trip, let hint = NativeFlightSearchDisplay.hint(fares?.hint, trip: trip) {
                            Text(hint).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("native-find-flight-hint")
                        }
                        Button { opening = Task { await openLiveFares() } } label: {
                            Text(opening != nil ? "Opening…" : "Check live fares").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .disabled(trip == nil || opening != nil)
                        .accessibilityHint("Opens Aviasales outside Bytspot.")
                        .accessibilityIdentifier("native-find-flight-open")
                        if let message {
                            Text(message).foregroundColor(NativeTheme.orange).accessibilityIdentifier("native-find-flight-error")
                        }
                    }
                    if opened, let onAddFlight {
                        Section(footer: Text("Bytspot tells you when to leave and about delays. To count the fare, enter what you paid in the Plan's budget.")) {
                            Button("Booked? Add your flight") { onAddFlight(); dismiss() }
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("native-find-flight-add")
                        }
                    }
                    if opened, let onStartPlan, let to, trip != nil {
                        Section(footer: Text("Keeps the city, dates and group together. Once you've booked, add your flight there for reminders and delay alerts.")) {
                            Button("Start a Plan for this trip") {
                                onStartPlan(NativePlanTripDraft(to: to, departs: departs, returns: roundTrip ? max(departs, returns) : nil, travelers: travelers))
                                dismiss()
                            }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("native-find-flight-start-plan")
                        }
                    }
                }
                .listRowBackground(NativePolish.elevatedSurface)
            }
            .nativeStarfieldForm()
            .navigationTitle("Find a flight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .nativeStarfieldSheet()
        .onChange(of: departs) { day in if returns < day { returns = day } }
        .onChange(of: from) { place in if let place { NativeFlightSearchDisplay.saveOrigin(place) } }
        // Closing the sheet must not leave a slow answer to open the browser later.
        .onDisappear { opening?.cancel() }
        .task { await fillDestination() }
        .task(id: trip) { await loadFares() }
    }

    private func placeRow(_ title: String, place: Binding<NativeFlightPlace?>, id: String) -> some View {
        NavigationLink {
            NativeFlightPlacePicker(title: title, selection: place, api: api)
        } label: {
            HStack {
                Text(title)
                Spacer(minLength: 12)
                Text(place.wrappedValue?.label ?? "City or airport").foregroundColor(.secondary).multilineTextAlignment(.trailing)
            }
        }
        .accessibilityIdentifier("native-find-flight-\(id)")
    }

    @MainActor private func fillDestination() async {
        guard to == nil, let plan, plan.latitude != nil else { return }
        for term in NativeFlightSearchDisplay.areaTerms(plan.areaLabel) {
            guard let found = try? await api.places(term), !Task.isCancelled else { return }
            if let place = NativeFlightSearchDisplay.destination(found, latitude: plan.latitude, longitude: plan.longitude) {
                // A Plan where the member already lives has nowhere to fly to yet.
                if to == nil, place.code != from?.code { to = place }
                return
            }
        }
    }

    /// The hint only. A failure stays quiet; tapping the button says what went wrong.
    @MainActor private func loadFares() async {
        message = nil
        guard let trip, faresTrip != trip else { return }
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard !Task.isCancelled, let found = try? await api.fares(trip), !Task.isCancelled else { return }
        fares = found
        faresTrip = trip
    }

    @MainActor private func openLiveFares() async {
        defer { opening = nil }
        guard let trip else { return }
        message = nil
        do {
            let found: NativeFlightFares
            if faresTrip == trip, let fares { found = fares } else { found = try await api.fares(trip) }
            guard !Task.isCancelled, trip == self.trip else { return }
            guard let link = found.link else {
                message = "Live fares aren't available right now. Try again."
                return
            }
            fares = found
            faresTrip = trip
            openURL(link) { didOpen in
                if didOpen { opened = true } else { message = "Couldn't open Aviasales. Try again." }
            }
        } catch {
            guard !Task.isCancelled else { return }
            message = NativePlanDemandFailure.message(for: error)
        }
    }
}

private struct NativeFlightPlacePicker: View {
    let title: String
    @Binding var selection: NativeFlightPlace?
    let api: NativeFlightSearchAPI
    @Environment(\.dismiss) private var dismiss
    @State private var term = ""
    @State private var places: [NativeFlightPlace] = []
    @State private var note: String?

    private var trimmed: String { String(term.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)) }

    var body: some View {
        List {
            Group {
                if let note { Text(note).foregroundColor(.secondary) }
                ForEach(places) { place in
                    Button { selection = place; dismiss() } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(place.label).foregroundColor(.primary)
                            Text(place.detail).font(.footnote).foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .accessibilityIdentifier("native-flight-place-\(place.code)")
                }
            }
            .listRowBackground(NativePolish.elevatedSurface)
        }
        .nativeStarfieldForm()
        .searchable(text: $term, placement: .navigationBarDrawer(displayMode: .always), prompt: "City or airport")
        .disableAutocorrection(true)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: trimmed) { await search() }
    }

    @MainActor private func search() async {
        guard trimmed.count >= 2 else { places = []; note = nil; return }
        let asked = trimmed
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        do {
            let found = try await api.places(asked)
            guard !Task.isCancelled else { return }
            places = found
            note = found.isEmpty ? "No city or airport matches “\(asked)”." : nil
        } catch {
            guard !Task.isCancelled else { return }
            places = []
            note = NativePlanDemandFailure.message(for: error)
        }
    }
}

/// Adds the member's own flight from the number and date on their ticket.
struct NativePlanAddFlightSheet: View {
    let planID: String
    let api: NativePlanFlightsAPI
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var day: Date
    @State private var share = false
    @State private var saving = false
    @State private var message: String?

    /// Starts on the Plan's first day: a flight found on the wrong day is the wrong flight.
    init(planID: String, plan: NativePlan?, api: NativePlanFlightsAPI, now: Date = Date()) {
        self.planID = planID
        self.api = api
        _day = State(initialValue: NativeFlightSearchDisplay.tripDays(startsAt: plan?.startsAt, endsAt: plan?.endsAt, zone: NativePlanTimeZone.zone(plan?.timeZone), now: now).leave)
    }

    private var trimmed: String { number.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationView {
            Form {
                Group {
                    if let message {
                        Text(message).foregroundColor(NativeTheme.orange).accessibilityIdentifier("native-plan-flight-error")
                    }
                    Section(footer: Text("Use the flight number on your ticket, not the confirmation code. Only the airline can look up a confirmation code.")) {
                        TextField("Flight number, e.g. DL 1234", text: $number)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                            .accessibilityIdentifier("native-plan-flight-number")
                    }
                    Section(header: Text("Departure date"), footer: Text("The day it leaves, where it leaves from. Bytspot follows it on FlightAware and tells you when to leave, about delays and about gate changes.")) {
                        DatePicker("Departure date", selection: $day, in: Calendar.current.startOfDay(for: Date())..., displayedComponents: .date)
                            .datePickerStyle(.graphical)
                            .accessibilityIdentifier("native-plan-flight-date")
                    }
                    Section(footer: Text("Off: only you see it and get its reminders. On: friends on this Plan see its times and delays, never your gate.")) {
                        Toggle("Share with the Plan", isOn: $share).tint(NativeTheme.cyan)
                            .accessibilityIdentifier("native-plan-flight-share")
                    }
                }
                .listRowBackground(NativePolish.elevatedSurface)
            }
            .nativeStarfieldForm()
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
        .nativeStarfieldSheet()
    }

    @MainActor private func save() async {
        saving = true
        message = nil
        defer { saving = false }
        do {
            _ = try await api.add(planID: planID, flight: trimmed, date: NativePlanFlightDisplay.dayString(day), share: share)
            dismiss()
        } catch {
            message = NativePlanDemandFailure.message(for: error)
        }
    }
}
