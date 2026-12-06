import XCTest
@testable import App

final class NativeDiscoverBookablePolicyTests: XCTestCase {
    private func offering(_ capability: String, kind: NativePlanBookableSelection.SourceKind = .party,
                          sourceID: String = "party-1", category: String = "events") -> NativePlanBookableOffering {
        .init(id: "catalog-1", sourceKind: kind, sourceId: sourceID, category: category,
              title: "Premium Live Confirmed", subtitle: nil, capability: capability)
    }

    func testCatalogPartyCardDrawsTheHostCoverFromTheServerRow() throws {
        func decode(_ cover: String?) throws -> NativePlanBookableOffering {
            var row: [String: Any] = ["id": "party:p1", "sourceKind": "party", "sourceId": "p1", "category": "dining",
                                      "title": "Sunday Brunch", "capability": "book"]
            if let cover { row["coverURL"] = cover }
            return try JSONDecoder().decode(NativePlanBookableOffering.self, from: JSONSerialization.data(withJSONObject: row))
        }
        let covered = try decode("https://api.bytspot.app/media/parties/media-cover-1")
        XCTAssertEqual(NativeDiscoverBrowsePolicy.coverURL(offering: covered)?.absoluteString,
                       "https://api.bytspot.app/media/parties/media-cover-1")
        XCTAssertNil(NativeDiscoverBrowsePolicy.coverURL(offering: try decode(nil)), "an older API without covers still decodes")
        XCTAssertNil(NativeDiscoverBrowsePolicy.coverURL(offering: try decode("http://api.bytspot.app/media/parties/x")))
    }

    func testCapabilityIsSupplyDrivenNotCategoryOrMarketing() {
        for category in NativeDiscoverBookablePresentation.railTokens {
            let card = NativeDiscoverBookablePresentation(offering: offering("details", category: category))
            XCTAssertEqual(card.capability, .details)
            XCTAssertEqual(card.statusLabel, "Listed")
            XCTAssertNil(card.actionHex)
            XCTAssertNil(card.primaryActionTitle)
        }
        let party = NativeDiscoverBookablePresentation(offering: offering("book"))
        XCTAssertEqual(party.capability, .details)
        XCTAssertNil(party.primaryActionTitle)
        XCTAssertEqual(party.statusLabel, "Listed")
        XCTAssertEqual(party.ringStyle, .dot)
        XCTAssertNil(party.actionHex)
        XCTAssertFalse(party.availabilityLine.contains("Confirmed"))
        let coffee = NativeDiscoverBookablePresentation(offering: offering("request", kind: .coffeeSpot))
        XCTAssertEqual(coffee.capability, .request)
        XCTAssertEqual(coffee.ringStyle, .dashed)
        XCTAssertEqual(coffee.primaryActionTitle, "Request")
        XCTAssertEqual(coffee.availabilityLine, "Subject to host acceptance")
    }

    func testInvalidOrUnsupportedSupplyFailsClosed() {
        for capability in ["", "BOOK", "unknown", "redirect"] {
            XCTAssertEqual(NativeDiscoverBookablePresentation(offering: offering(capability)).capability, .details)
        }
        XCTAssertEqual(NativeDiscoverBookablePresentation(offering: offering("book", kind: .coffeeSpot)).capability, .details)
        for id in ["", " ", "a/b", "a?b", "a\nb"] {
            XCTAssertEqual(NativeDiscoverBookablePresentation(offering: offering("book", sourceID: id)).capability, .details)
        }
        XCTAssertEqual(NativeDiscoverBookablePresentation().statusLabel, "Listed")
    }

    func testNamedHTTPSHandoffRemainsNeutralAndExternal() throws {
        let url = try XCTUnwrap(URL(string: "https://tickets.example.com/event/1"))
        let card = NativeDiscoverBookablePresentation(externalURL: url, externalProvider: "Example Tickets")
        XCTAssertEqual(card.capability, .redirect)
        XCTAssertEqual(card.primaryActionTitle, "Open Example Tickets ↗")
        XCTAssertEqual(card.externalURL, url)
        XCTAssertEqual(card.statusLabel, "External")
        XCTAssertEqual(card.ringStyle, .dot)
        XCTAssertNil(card.actionHex)
    }

    func testUnsafeOrUnnamedHandoffsDoNotEarnAnAction() throws {
        for value in ["http://example.com", "javascript:alert(1)", "https://localhost", "https://example.com:8080"] {
            let url = try XCTUnwrap(URL(string: value))
            let card = NativeDiscoverBookablePresentation(externalURL: url, externalProvider: "Provider")
            XCTAssertEqual(card.capability, .details)
            XCTAssertNil(card.externalURL)
            XCTAssertNil(card.primaryActionTitle)
        }
        let url = try XCTUnwrap(URL(string: "https://example.com"))
        for provider in ["", " ", "Provider\nBook"] {
            XCTAssertEqual(NativeDiscoverBookablePresentation(externalURL: url, externalProvider: provider).capability, .details)
        }
    }

    func testM6SurfaceStaysAchromaticAndDark() {
        let hex = NativeDiscoverBookablePresentation.surfaceHex
        XCTAssertEqual((hex >> 16) & 255, (hex >> 8) & 255)
        XCTAssertEqual((hex >> 8) & 255, hex & 255)
        XCTAssertLessThan(hex & 255, 32)
    }
}

final class NativeDiscoverServerRankTests: XCTestCase {
    private let here = NativeLocationCoordinate(latitude: 33.7816, longitude: -84.3831, isFallback: false)

    func testServerOrderLeadsUnseenCardsFollowInLocalOrderAndHiddenCardsGo() {
        let ranking = NativeDiscoverServerRanking(order: ["c", "a"], hidden: ["b"])
        let ordered = NativeDiscoverBrowsePolicy.ordered(["a", "b", "c", "e", "d"], ranking: ranking, id: { $0 }, localPrecedes: <)
        XCTAssertEqual(ordered, ["c", "a", "d", "e"])
        XCTAssertEqual(NativeDiscoverBrowsePolicy.ordered(["b", "a"], ranking: nil, id: { $0 }, localPrecedes: <), ["a", "b"],
                       "no answer keeps the local order and hides nothing")
    }

    func testLocalOrderScoresEachCardOnceAndKeepsTheComparatorOrder() {
        let ids = (0..<90).reversed().map { String(format: "card-%02d", $0) }
        var calls = 0
        let key: (String) -> NativeDiscoverBrowsePolicy.LocalOrderKey = { id in
            calls += 1
            let number = Int(id.suffix(2)) ?? 0
            return NativeDiscoverBrowsePolicy.LocalOrderKey(isParty: number % 30 == 0, supported: number % 3 == 0, relevance: number % 7, id: id)
        }
        let keyed = NativeDiscoverBrowsePolicy.ordered(ids, ranking: nil, key: key)
        XCTAssertEqual(calls, 90, "one score per card, not two per comparison")
        let compared = NativeDiscoverBrowsePolicy.ordered(ids, ranking: nil, id: { $0 }, localPrecedes: { key($0).precedes(key($1)) })
        XCTAssertEqual(keyed, compared, "the same order the comparator gave")

        let ranking = NativeDiscoverServerRanking(order: ["card-05", "card-80"], hidden: ["card-00"])
        let ranked = NativeDiscoverBrowsePolicy.ordered(ids, ranking: ranking, key: key)
        XCTAssertEqual(Array(ranked.prefix(2)), ["card-05", "card-80"])
        XCTAssertEqual(ranked.count, 89)
        XCTAssertFalse(ranked.contains("card-00"))
        XCTAssertEqual(Array(ranked.dropFirst(2)), keyed.filter { !["card-05", "card-80", "card-00"].contains($0) }, "unranked cards follow in local order")
    }

    func testADeckTooBigForTheURLIsRankedByPost() throws {
        let facts = NativeDiscoverRankFacts(types: ["italian_restaurant", "restaurant", "food", "point_of_interest", "establishment"],
                                            primaryType: "italian_restaurant", priceLevel: "PRICE_LEVEL_MODERATE", ratingCount: 812, isOpen: true)
        func input(_ count: Int) throws -> [String: Any] {
            let deck = (0..<count).map {
                NativeDiscoverRankCandidate(id: "reference:place-ChIJk9TolFEI9YgRG28dZaKe\($0)", kind: .place, rail: "dining",
                                            rating: 4.5, latitude: 33.78, longitude: -84.38, facts: facts)
            }
            return try XCTUnwrap(NativeDiscoverRankAPI.input(candidates: deck, location: here, vibe: "", walk: "", crew: "", hour: 19, preferences: .empty))
        }
        let small = try NativeDiscoverRankAPI.request(input: try input(5))
        XCTAssertEqual(small.method, "GET")
        XCTAssertNil(small.body)
        XCTAssertTrue(small.path.hasPrefix(NativeDiscoverRankAPI.route + "?input="))

        // 48 listed places and 31 Google places near Midtown: the API answered HTTP 431 to this as a URL.
        let full = try input(79)
        XCTAssertGreaterThan(try BytspotAPIClient.trpcQueryPath(NativeDiscoverRankAPI.route, input: full).utf8.count, 16_000)
        let big = try NativeDiscoverRankAPI.request(input: full)
        XCTAssertEqual(big.method, "POST")
        XCTAssertEqual(big.path, NativeDiscoverRankAPI.route)
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(big.body)) as? [String: Any])
        XCTAssertEqual((sent["candidates"] as? [[String: Any]])?.count, 79)
    }

    func testCandidateKindAndFactsComeFromTheCard() {
        let facts = NativeDiscoverRankFacts(types: ["cafe"], primaryType: "cafe", priceLevel: "PRICE_LEVEL_INEXPENSIVE", ratingCount: 120, isOpen: true)
        let place = NativeDiscoverBrowsePolicy.rankCandidate(browseID: "reference:place-abc", cardID: "place-abc", isParty: false, isOffering: false,
            rail: "coffee", rating: "4.6", latitude: 33.78, longitude: -84.38, actionable: false, facts: facts)
        XCTAssertEqual(place.kind, .place)
        let row = place.input
        XCTAssertEqual(row["id"] as? String, "reference:place-abc")
        XCTAssertEqual(row["kind"] as? String, "place")
        XCTAssertEqual(row["rail"] as? String, "coffee")
        XCTAssertEqual(row["rating"] as? Double, 4.6)
        XCTAssertEqual(row["types"] as? [String], ["cafe"])
        XCTAssertEqual(row["priceLevel"] as? String, "PRICE_LEVEL_INEXPENSIVE")
        XCTAssertEqual(row["ratingCount"] as? Int, 120)
        XCTAssertEqual(row["isOpen"] as? Bool, true)
        XCTAssertNil(row["actionable"])

        let unrated = NativeDiscoverBrowsePolicy.rankCandidate(browseID: "reference:venue-1", cardID: "venue-1", isParty: false, isOffering: false,
            rail: "dining", rating: "Nearby", latitude: nil, longitude: nil, actionable: false, facts: nil)
        XCTAssertEqual(unrated.kind, .venue)
        XCTAssertNil(unrated.input["rating"], "a label is not a rating")
        XCTAssertNil(unrated.input["lat"])

        let party = NativeDiscoverBrowsePolicy.rankCandidate(browseID: "invitation:p1", cardID: "party-p1", isParty: true, isOffering: false,
            rail: "event", rating: "", latitude: nil, longitude: nil, actionable: true, facts: nil)
        XCTAssertEqual(party.kind, .party)
        XCTAssertEqual(party.input["actionable"] as? Bool, true)
    }

    func testInputCarriesAnswersAndPreferencesAndNeedsARealFix() {
        let candidate = NativeDiscoverRankCandidate(id: "reference:place-a", kind: .place, rail: "dining")
        let filter = NativePreferenceFilter(avoid: ["bars"], priceCeiling: 2)
        let input = NativeDiscoverRankAPI.input(candidates: [candidate], location: here, vibe: "food", walk: "", crew: "date_night", hour: 30, preferences: filter)
        XCTAssertEqual(input?["vibe"] as? String, "food")
        XCTAssertNil(input?["walk"])
        XCTAssertEqual(input?["group"] as? String, "date_night")
        XCTAssertEqual(input?["hour"] as? Int, 23)
        XCTAssertEqual((input?["candidates"] as? [[String: Any]])?.count, 1)
        XCTAssertNotNil(input?["preferences"])
        let fallback = NativeLocationCoordinate(latitude: 33.7816, longitude: -84.3831, isFallback: true)
        XCTAssertNil(NativeDiscoverRankAPI.input(candidates: [candidate], location: fallback, vibe: "", walk: "", crew: "", hour: 12, preferences: .empty))
        XCTAssertNil(NativeDiscoverRankAPI.input(candidates: [], location: here, vibe: "", walk: "", crew: "", hour: 12, preferences: .empty))
    }

    func testDecodesTheServerAnswer() {
        let ranking = NativeDiscoverServerRanking.decode(from: ["order": ["a", "b"], "hidden": [["id": "c", "hiddenBy": "bars"]]] as [String: Any])
        XCTAssertEqual(ranking, NativeDiscoverServerRanking(order: ["a", "b"], hidden: ["c"]))
        XCTAssertEqual(ranking?.positions["b"], 1)
        XCTAssertNil(NativeDiscoverServerRanking.decode(from: ["hidden": [Any]()] as [String: Any]))
    }

    func testGoogleFactsAreDecodedFromNearbySearchRows() {
        let row: [Any] = [["placeId": "abc", "name": "Cafe", "address": "1 Main", "lat": 33.78, "lng": -84.38, "rating": 4.5,
                           "ratingCount": 88, "priceLevel": "PRICE_LEVEL_MODERATE", "types": ["cafe", "coffee_shop"], "primaryType": "cafe", "isOpen": false] as [String: Any]]
        let place = row.enumerated().compactMap(NativeLiveDiscoveryAPI.placeResult).first
        XCTAssertEqual(place?.facts, NativeDiscoverRankFacts(types: ["cafe", "coffee_shop"], primaryType: "cafe", priceLevel: "PRICE_LEVEL_MODERATE", ratingCount: 88, isOpen: false))
    }
}
