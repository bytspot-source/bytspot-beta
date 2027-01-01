import XCTest
@testable import App

@MainActor
final class NativeDiscoverFeedsTests: XCTestCase {
    private func place(_ id: String, primary: String?, types: [String] = [], rating: Double? = 4.6, count: Int? = 200, category: String = "venue") -> NativePlaceSearchResult {
        NativePlaceSearchResult(id: id, name: id, address: "1 Main St", category: category, latitude: 33.787, longitude: -84.383, rating: rating, photoUrl: nil,
                                provider: "google_places", facts: NativeDiscoverRankFacts(types: types, primaryType: primary, ratingCount: count))
    }
    private let midtown = NativeLocationCoordinate.verifiedMidtown

    private func pills(_ card: NativeDiscoverSummary) -> [String] {
        NativeDiscoverBookablePresentation.railTokens.filter {
            $0 != "explore" && NativeDiscoverBookablePresentation.matchesCategory(card.type, filter: $0, sourceCategory: card.categoryLabel)
        }
    }

    func testAGooglePlaceReachesThePillGoogleSaysItIs() throws {
        for (google, pill) in ["coffee_shop": "eat_drink", "thai_restaurant": "eat_drink", "night_club": "nightlife", "art_museum": "experience",
                               "park": "experience", "sauna": "wellness", "yoga_studio": "wellness", "book_store": "shop_style", "art_studio": "create_learn",
                               "hotel": "stay", "comedy_club": "events"] {
            let card = try XCTUnwrap(NativeTabContentStore.googleCard(place("p", primary: google), location: midtown), google)
            XCTAssertEqual(pills(card), [pill], google)
            XCTAssertTrue(NativeDiscoverBrowsePolicy.hasDiscoverCategory(type: card.type, sourceCategory: card.categoryLabel), google)
        }
    }

    /// The same list Admin offers, and the pill Admin says each lands on.
    func testAListedPlaceLandsOnThePillAdminNames() throws {
        let filed: [String: [String]] = [
            "eat_drink": ["restaurant", "cafe", "coffee", "market", "catering"], "nightlife": ["bar", "club"], "events": ["event", "music", "entertainment"],
            "experience": ["attraction", "museum", "tour", "park", "outdoor", "sports"], "wellness": ["spa", "gym", "fitness", "recovery"],
            "shop_style": ["retail", "fashion", "styling"], "create_learn": ["class", "workshop", "studio"], "social": ["community", "meetup"],
            "stay": ["hotel", "lodging", "cabin"], "move": ["transport", "parking", "automotive"], "celebrate": ["celebration", "wedding"], "services": ["service"],
        ]
        for (pill, categories) in filed {
            for category in categories {
                let venue = NativeVenueSummary(id: category, name: category, category: category, address: "1 Main St", distance: "0.4 mi", rating: nil, latitude: 33.787, longitude: -84.383,
                                               crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: ""), verifiedPatchId: nil, imageUrl: nil)
                let card = try XCTUnwrap(NativeTabContentStore.discoverCards(from: [venue]).first)
                XCTAssertEqual(pills(card), [pill], category)
            }
        }
        XCTAssertEqual(NativeDiscoverFiling.label(type: "museum", reading: { _ in "Nightlife" }), "Experience")
    }

    func testAnOfficeStaysOutAndASearchFilesItsOwnResults() throws {
        let office = try XCTUnwrap(NativeTabContentStore.googleCard(place("office", primary: "corporate_office", types: ["cafe"]), location: midtown))
        XCTAssertFalse(NativeDiscoverBrowsePolicy.hasDiscoverCategory(type: office.type, sourceCategory: office.categoryLabel))
        let pottery = try XCTUnwrap(NativeTabContentStore.googleCard(place("mud", primary: "educational_institution"), filedAs: "class", location: midtown))
        XCTAssertEqual(pills(pottery), ["create_learn"])
        for search in NativeDiscoverGoogle.searches {
            XCTAssertNotNil(NativeDiscoverBookablePresentation.rail(category: search.type) ?? NativeDiscoverBookablePresentation.referenceRail(type: search.type), search.query)
        }
    }

    func testOnlyWellRatedPlacesFromASearchGetACard() {
        XCTAssertTrue(NativeDiscoverGoogle.isWorthACard(place("good", primary: "spa")))
        XCTAssertFalse(NativeDiscoverGoogle.isWorthACard(place("low", primary: "spa", rating: 3.9)))
        XCTAssertFalse(NativeDiscoverGoogle.isWorthACard(place("few", primary: "spa", count: 8)))
        XCTAssertFalse(NativeDiscoverGoogle.isWorthACard(place("none", primary: "spa", rating: nil, count: nil)))
    }

    func testAGoogleCardKnowsItsGoogleID() {
        XCTAssertEqual(NativeDiscoverGoogle.placeID(cardID: "place-ChIJabc_1-2", badgeText: "GOOGLE PLACES"), "ChIJabc_1-2")
        XCTAssertNil(NativeDiscoverGoogle.placeID(cardID: "place-apple-bar", badgeText: "APPLE MAPS"))
        XCTAssertNil(NativeDiscoverGoogle.placeID(cardID: "venue-v1", badgeText: ""))
    }

    func testAThinPillIsHiddenUnlessItIsOpen() {
        let counts = ["eat_drink": 26, "nightlife": 5, "social": 4]
        XCTAssertEqual(NativeDiscoverPills.visible(counts: counts, selected: nil), ["explore", "eat_drink", "nightlife"])
        XCTAssertEqual(NativeDiscoverPills.visible(counts: counts, selected: "social"), ["explore", "eat_drink", "social", "nightlife"])
        XCTAssertEqual(NativeDiscoverPills.visible(counts: [:], selected: nil), ["explore"])
        XCTAssertEqual(NativeDiscoverPills.decode(NativeDiscoverPills.encode(counts)), counts)
        XCTAssertEqual(NativeDiscoverPills.decode("broken,stay:x"), [:])
    }

    func testAnAreaWithNoPlacesCountsAsLoadedButAFailureDoesNot() {
        func empty(error: String?) -> NativeTabContentSnapshot {
            NativeTabContentSnapshot(venues: [], discoverCards: [], events: [], source: .live, lastUpdated: Date(), errorMessage: error)
        }
        XCTAssertFalse(NativeTabContentSnapshot.unresolved.hasLoaded, "still loading keeps the last pills")
        XCTAssertTrue(empty(error: nil).hasLoaded, "nothing here clears them")
        XCTAssertFalse(empty(error: "offline").hasLoaded, "a failed load keeps them")
    }

    func testAnActivityIsUnderWhatIsOnAndWhereItIs() throws {
        func promo(_ kind: String, at category: String) -> NativeVenuePromo {
            NativeVenuePromo(id: kind, kind: kind, title: "T", details: nil, startsAt: "2027-01-16T03:00:00.000Z", endsAt: "2027-01-16T07:00:00.000Z", timeZone: "America/New_York",
                             photoUrl: nil, action: nil, venue: .init(id: "v", name: "V", slug: "v", address: "A", lat: 33.78, lng: -84.38, category: category, googlePlaceId: nil))
        }
        XCTAssertEqual(NativeDiscoverActivities.rails(for: promo("dj", at: "bar")), ["explore", "events", "nightlife"])
        XCTAssertEqual(NativeDiscoverActivities.rails(for: promo("food", at: "bar")), ["explore", "eat_drink", "nightlife"])
        XCTAssertEqual(NativeDiscoverActivities.rails(for: promo("event", at: "museum")), ["explore", "events", "experience"])
        let now = try XCTUnwrap(NativePromos.date("2027-01-16T04:00:00.000Z"))
        let all = [promo("dj", at: "bar"), promo("food", at: "restaurant")]
        XCTAssertEqual(NativeDiscoverActivities.shown(all, filter: nil, now: now, near: .midtown).count, 2)
        XCTAssertEqual(NativeDiscoverActivities.shown(all, filter: "eat_drink", now: now, near: .midtown).map(\.kind), ["food"])
        XCTAssertTrue(NativeDiscoverActivities.shown(all, filter: nil, now: now.addingTimeInterval(86_400), near: .midtown).isEmpty)
    }

    func testAPillIsOpenOnlyWhileDiscoverIs() {
        XCTAssertNil(NativeDiscoverTapCounter.openedPill(isTabActive: false, selected: "stay"))
        XCTAssertEqual(NativeDiscoverTapCounter.openedPill(isTabActive: true, selected: nil), "explore")
        XCTAssertEqual(NativeDiscoverTapCounter.openedPill(isTabActive: true, selected: "stay"), "stay")
    }

    func testATapNamesOnlyThePill() {
        XCTAssertEqual(NativeDiscoverTapCounter.input(.card, rail: "stay") as? [String: String], ["rail": "stay", "kind": "card"])
        XCTAssertEqual(NativeDiscoverTapCounter.input(.open, rail: nil) as? [String: String], ["rail": "explore", "kind": "open"])
    }
}
