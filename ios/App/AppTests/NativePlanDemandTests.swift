import XCTest
import CoreLocation
import UIKit
@testable import App

/// Asking venues to fill a gap in a Plan.
///
/// Most of what matters here is what the client refuses to invent: it does not
/// decide which needs can be asked about, and it does not translate a refusal
/// into a friendlier lie.
final class NativePlanDemandTests: XCTestCase {
    private func ask(
        id: String = "demand-1",
        state: String = "OPEN",
        category: String = "dining",
        planId: String? = "plan-1",
        offers: [NativePlanDemandOffer] = [],
    ) -> NativePlanDemandAsk {
        NativePlanDemandAsk(
            id: id,
            state: state,
            category: category,
            partySize: 4,
            planId: planId,
            expiresAt: "2026-09-20T02:00:00.000Z",
            offers: offers,
        )
    }

    private func offer(id: String = "offer-1") -> NativePlanDemandOffer {
        NativePlanDemandOffer(
            id: id,
            where: "Broni Home Taste",
            startsAt: "2026-09-19T23:00:00.000Z",
            durationMins: 90,
            priceCents: 5000,
            terms: nil,
            holdExpiresAt: "2026-09-19T22:00:00.000Z",
        )
    }

    // MARK: - What the guest is told while waiting

    func testWaitingNeverReadsAsProgressTowardABooking() {
        XCTAssertEqual(ask(state: "OPEN").status, "Waiting")
        // MATCHED means a venue that could answer has seen it. It does not mean
        // anyone intends to, and must not imply a table is coming.
        XCTAssertEqual(ask(state: "MATCHED").status, "Venues can see this")
    }

    func testOffersAreCountedPlainly() {
        XCTAssertEqual(ask(state: "OFFERED", offers: [offer()]).status, "1 offer")
        XCTAssertEqual(ask(state: "OFFERED", offers: [offer(), offer(id: "offer-2")]).status, "2 offers")
    }

    // MARK: - Reading asks back

    func testAnAskIsRecognisedAsBelongingToTheNeedThatRaisedIt() {
        var state = NativePlanDemandState()
        state.adopt([ask(category: "dining")], planID: "plan-1", needs: ["dining", "coffee"])
        XCTAssertEqual(state.asks["dining"]?.id, "demand-1")
        XCTAssertNil(state.asks["coffee"])
    }

    func testAsksRaisedByAnotherPlanAreNotShownOnThisOne() {
        var state = NativePlanDemandState()
        state.adopt([ask(planId: "plan-2")], planID: "plan-1", needs: ["dining"])
        XCTAssertTrue(state.asks.isEmpty)
    }

    func testAnUnrecognisedCategoryCostsAStatusLineAndNothingMore() {
        // A pair the client does not know must never be attached to the wrong
        // need: losing the status line is the safe failure.
        var state = NativePlanDemandState()
        state.adopt([ask(category: "parking")], planID: "plan-1", needs: ["dining"])
        XCTAssertTrue(state.asks.isEmpty)
    }

    func testEveryPairTheClientKnowsMatchesTheNeedItCameFrom() {
        for (need, category) in NativePlanDemandCategory.pairs {
            XCTAssertTrue(NativePlanDemandCategory.matches(need: need, category: category))
            XCTAssertFalse(NativePlanDemandCategory.matches(need: need, category: "parking"))
        }
    }

    // MARK: - Refusals

    func testTheServersRefusalIsShownAsSentBecauseItNamesWhatToFix() {
        let body = #"{"error":{"message":"Say how many people are coming first.","code":-32600}}"#
        let error = BytspotAPIClient.APIError.server(status: 400, body: body)
        XCTAssertEqual(NativePlanDemandFailure.message(for: error), "Say how many people are coming first.")
    }

    func testATransportFailureDoesNotBlameThePlan() {
        struct Offline: Error {}
        // "Add a time to the plan" would be a guess, and a wrong one.
        XCTAssertEqual(NativePlanDemandFailure.message(for: Offline()), "Couldn't reach Bytspot. Try again.")
    }

    func testAServerErrorWithNothingToSayStillSaysSomethingTrue() {
        let error = BytspotAPIClient.APIError.server(status: 500, body: "<html>oops</html>")
        XCTAssertEqual(NativePlanDemandFailure.message(for: error), "Couldn't ask right now. Try again.")
    }

    // MARK: - State transitions

    func testRecordingAnAskClearsTheRefusalItReplaces() {
        var state = NativePlanDemandState()
        state.asking = "dining"
        state.refuse("Add a time to the plan first.", for: "dining")
        XCTAssertNil(state.asking)
        XCTAssertEqual(state.refusal["dining"], "Add a time to the plan first.")

        state.asking = "dining"
        state.record(ask(), for: "dining")
        XCTAssertNil(state.refusal["dining"] ?? nil)
        XCTAssertNil(state.asking)
        XCTAssertEqual(state.asks["dining"]?.id, "demand-1")
    }

    func testARefusalOnOneNeedDoesNotMarkAnother() {
        var state = NativePlanDemandState()
        state.refuse("We cannot ask vendors for that yet.", for: "automotive")
        XCTAssertNil(state.refusal["dining"] ?? nil)
    }

    // MARK: - Request a booking

    func testARequestToOneBusinessShowsUnderRequestsUnlessANeedRowAlreadyShowsIt() {
        var targeted = ask(id: "to-tribe", category: "dining")
        targeted.targetWindowId = "window-1"
        var coffee = ask(id: "to-cafe", category: "coffee")
        coffee.targetWindowId = "window-2"
        var bookedAsk = ask(id: "booked", category: "fitness", offers: [NativePlanDemandOffer(
            id: "o", where: "Gym", startsAt: "2026-09-19T23:00:00.000Z", durationMins: 60, priceCents: 0,
            terms: nil, holdExpiresAt: "2026-09-19T22:00:00.000Z", accepted: true)])
        bookedAsk.targetWindowId = "window-3"
        var otherPlan = ask(id: "elsewhere", planId: "plan-2")
        otherPlan.targetWindowId = "window-4"
        var finished = ask(id: "withdrawn", state: "WITHDRAWN", category: "shopping")
        finished.targetWindowId = "window-5"

        var state = NativePlanDemandState()
        state.adopt([targeted, coffee, bookedAsk, otherPlan, finished], planID: "plan-1", needs: ["dining"])
        XCTAssertEqual(state.asks["dining"]?.id, "to-tribe", "the dining need row shows its ask")
        XCTAssertEqual(state.requests.map(\.id), ["to-cafe"], "only live, unbooked, unshown asks for this Plan")
    }

    func testAChangeOpensOnTheSlotTheRequestWasFor() {
        XCTAssertTrue(NativeWindowAskRules.sameInstant("2026-11-24T23:00:00.000Z", "2026-11-24T23:00:00Z"))
        XCTAssertFalse(NativeWindowAskRules.sameInstant("2026-11-24T23:00:00.000Z", "2026-11-24T23:30:00.000Z"))
        XCTAssertFalse(NativeWindowAskRules.sameInstant("2026-11-24T23:00:00.000Z", nil))
    }

    func testBookingTypesDecodeAndReadInPlainWords() throws {
        let data = Data(#"[{"domain":"dining","count":3},{"domain":"stay","count":1}]"#.utf8)
        let types = try JSONDecoder().decode([NativeBookingType].self, from: data)
        XCTAssertEqual(types.map(\.title), ["Dinner & restaurants", "Stays"])
        XCTAssertEqual(types.first?.symbol, "fork.knife")
        XCTAssertEqual(NativeBookingType(domain: "karaoke", count: 1).title, "Karaoke")
    }

    func testEachPlanItemOffersOnlyWhatItCanHonestlyDo() {
        let base = NativePlan.Item(id: "i1", needKind: "dining", title: "Lucian", partyId: nil, coffeeReservationId: nil,
                                   capability: "details", status: "available", reservation: nil)
        XCTAssertEqual(NativePlanDisplay.itemOptions(base, isCreator: true, canEdit: true), [.remove])
        XCTAssertEqual(NativePlanDisplay.itemOptions(base, isCreator: false, canEdit: true), [], "only the creator edits")
        XCTAssertEqual(NativePlanDisplay.itemOptions(base, isCreator: true, canEdit: false), [], "a closed Plan keeps its items")

        var outside = base
        outside.tableBooking = NativePlan.TableBooking(provider: "resy", label: "Resy", url: "https://resy.com/cities/atl/lucian")
        XCTAssertEqual(NativePlanDisplay.stopBooking(outside, details: nil)?.title, "Book on Resy")
        XCTAssertEqual(NativePlanDisplay.itemOptions(outside, isCreator: true, canEdit: true), [.markBooked, .remove])
        XCTAssertEqual(NativePlanDisplay.itemOptions(outside, isCreator: true, canEdit: false), [])
        outside.guestBooking = .init(reportedAt: "2026-12-11T19:00:00Z", bookedFor: nil)
        XCTAssertNil(NativePlanDisplay.stopBooking(outside, details: nil), "do not invite the host to book twice")
        XCTAssertEqual(NativePlanDisplay.itemStatusLabel(outside, isCreator: false), "Booked (reported by host)")
        XCTAssertEqual(NativePlanDisplay.itemOptions(outside, isCreator: true, canEdit: true), [.clearReportedBooking, .remove])
        XCTAssertTrue(NativePlanDisplay.itemOptions(outside, isCreator: false, canEdit: true).isEmpty)

        var bytspot = NativePlan.Item(id: "i2", needKind: "dining", title: "Tribe & Spice", partyId: nil, coffeeReservationId: nil,
                                      capability: "book", status: "booked", reservation: nil)
        bytspot.offerId = "offer-1"
        bytspot.booked = true
        bytspot.tableBooking = outside.tableBooking
        XCTAssertNil(NativePlanDisplay.stopBooking(bytspot, details: nil), "a real booking has a cancellation action, not another handoff")
        XCTAssertEqual(NativePlanDisplay.itemOptions(bytspot, isCreator: true, canEdit: true), [.cancelBooking],
                       "a booking is cancelled, never just removed")

        var cancelled = NativePlan.Item(id: "i3", needKind: "dining", title: "Tribe & Spice", partyId: nil, coffeeReservationId: nil,
                                        capability: "book", status: "cancelled", reservation: nil)
        cancelled.offerId = "offer-1"
        XCTAssertEqual(NativePlanDisplay.itemOptions(cancelled, isCreator: true, canEdit: true), [])

        var heldParty = base
        heldParty.booked = true
        XCTAssertEqual(NativePlanDisplay.itemOptions(heldParty, isCreator: true, canEdit: true), [], "booked outside the vendor rail stays")
    }

    func testEachPlaceOnAPlanShowsItsFactsAndAWayToBookThatIsReChecked() throws {
        let json = #"{"timeZone":"America/New_York","stops":[{"itemId":"i1","placeId":"ChIJ_a","photoUrl":"https://api.bytspot.app/places/photo?p=a","rating":4.6,"price":"$$","openAtStop":{"at":"2026-12-12T01:00:00.000Z","open":true},"booking":{"kind":"provider","provider":"resy","label":"Book on Resy","url":"https://resy.com/cities/atl/grill?seats=4&date=2026-12-11"}},{"itemId":"i2","placeId":"ChIJ_b","photoUrl":null,"rating":null,"price":null,"openAtStop":null,"booking":{"kind":"phone","label":"Call","url":"tel:+14045550100"}}]}"#
        let details = try JSONDecoder().decode(NativePlanStopDetails.self, from: Data(json.utf8))
        let item = NativePlan.Item(id: "i1", needKind: "dining", title: "Grill", partyId: nil, coffeeReservationId: nil,
                                   capability: "details", status: "available", reservation: nil)
        let grill = details.byItem["i1"]
        XCTAssertEqual(NativePlanDisplay.stopFacts(grill, timeZone: details.timeZone), "★ 4.6 · $$ · Open at 8:00 PM")
        XCTAssertEqual(NativePlanDisplay.stopBooking(item, details: grill),
                       NativePlanDisplay.StopBookingAction(url: URL(string: "https://resy.com/cities/atl/grill?seats=4&date=2026-12-11")!, site: "Resy"))
        XCTAssertEqual(NativePlanDisplay.itemOptions(item, isCreator: true, canEdit: true, details: grill), [.markBooked, .remove])

        let cafe = NativePlan.Item(id: "i2", needKind: "coffee", title: "Cafe", partyId: nil, coffeeReservationId: nil,
                                   capability: "details", status: "available", reservation: nil)
        XCTAssertNil(NativePlanDisplay.stopBooking(item, details: details.byItem["i2"]), "never hand off to a different stop")
        let call = NativePlanDisplay.stopBooking(cafe, details: details.byItem["i2"])
        XCTAssertEqual(call?.url.absoluteString, "tel:+14045550100")
        XCTAssertEqual(call?.isProvider, false)
        XCTAssertEqual(call?.title, "Call")
        XCTAssertEqual(NativePlanDisplay.itemOptions(cafe, isCreator: true, canEdit: true, details: details.byItem["i2"]), [.remove],
                       "a phone call cannot be marked booked")
        XCTAssertNil(NativePlanDisplay.stopFacts(details.byItem["i2"], timeZone: details.timeZone))

        // A link that is not on its provider's own host, or not https, never becomes a button.
        for (kind, provider, url) in [("provider", "resy", "https://resy.com.evil.example/x"), ("website", "", "http://grill.example"), ("phone", "", "tel:call-us"), ("phone", "", "123tel:4567890")] {
            let stop = NativePlanStopDetails.Stop(itemId: "i1", placeId: "p", photoUrl: nil, rating: nil, price: nil, openAtStop: nil,
                                                  booking: .init(kind: kind, label: "x", url: url, provider: provider.isEmpty ? nil : provider))
            XCTAssertNil(NativePlanDisplay.stopBooking(item, details: stop), url)
        }
        let cancelled = NativePlan.Item(id: "i1", needKind: "dining", title: "Grill", partyId: nil, coffeeReservationId: nil,
                                        capability: "details", status: "cancelled", reservation: nil)
        XCTAssertNil(NativePlanDisplay.stopBooking(cancelled, details: grill))
    }

    func testAFlightReadsInTheAirportsOwnTimeAndAFriendsShowsNoGate() throws {
        let json = #"{"tracking":true,"flights":[{"id":"f1","mine":true,"ownerName":null,"ident":"DL1234","airline":"Delta","origin":{"iata":"ATL","name":"Hartsfield","timeZone":"America/New_York"},"destination":{"iata":"LAX","name":"LAX","timeZone":"America/Los_Angeles"},"departsAt":"2026-12-12T21:40:00.000Z","arrivesAt":"2026-12-13T02:10:00.000Z","departureDelayMins":40,"arrivalDelayMins":35,"status":"Scheduled","cancelled":false,"landed":false,"gate":"B12","terminal":"S","leaveBy":"2026-12-12T18:55:00.000Z","sharedWithPlan":false,"checkedAt":"2026-12-12T15:00:00.000Z","landsAfterPlanStarts":null,"leavesBeforePlanEnds":null},{"id":"f2","mine":false,"ownerName":"Ama","ident":"UA88","airline":null,"origin":{"iata":"EWR","name":null,"timeZone":"America/New_York"},"destination":{"iata":"ATL","name":null,"timeZone":"America/New_York"},"departsAt":"2026-12-12T20:00:00.000Z","arrivesAt":"2026-12-12T23:30:00.000Z","departureDelayMins":0,"arrivalDelayMins":0,"status":null,"cancelled":false,"landed":false,"gate":null,"terminal":null,"leaveBy":null,"sharedWithPlan":true,"checkedAt":null,"landsAfterPlanStarts":{"reachAt":"2026-12-13T00:40:00.000Z"},"leavesBeforePlanEnds":null}]}"#
        let decoded = try JSONDecoder().decode(NativePlanFlights.self, from: Data(json.utf8))
        let mine = decoded.flights[0]
        XCTAssertEqual(NativePlanFlightDisplay.title(mine), "DL 1234 · ATL → LAX")
        XCTAssertEqual(NativePlanFlightDisplay.times(mine), "Leaves Sat 4:40 PM · Lands Sat 6:10 PM", "each end at its own airport's clock")
        XCTAssertEqual(NativePlanFlightDisplay.status(mine), "Delayed 40 min")
        XCTAssertEqual(NativePlanFlightDisplay.ownerLines(mine), ["Leave for ATL by Sat 1:55 PM", "Gate B12 · Terminal S"])

        let friend = decoded.flights[1]
        XCTAssertEqual(NativePlanFlightDisplay.title(friend), "Ama's flight · UA 88 · EWR → ATL")
        XCTAssertEqual(NativePlanFlightDisplay.status(friend), "Scheduled", "not yet checked live")
        XCTAssertEqual(NativePlanFlightDisplay.ownerLines(friend), [], "no leave-by or gate for someone else's flight")
        XCTAssertEqual(NativePlanFlightDisplay.warning(friend), "Ama would reach the Plan around Sat 7:40 PM, after it starts.")
        XCTAssertNil(NativePlanFlightDisplay.warning(mine))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        XCTAssertEqual(NativePlanFlightDisplay.dayString(ISO8601DateFormatter().date(from: "2026-12-13T05:00:00Z")!, calendar: calendar), "2026-12-12",
                       "the date the member picked on their own calendar")
    }

    func testFindAFlightStaysHiddenOnAnOlderServerAndOnlyOpensThePartnerLink() throws {
        func flights(_ json: String) throws -> NativePlanFlights { try JSONDecoder().decode(NativePlanFlights.self, from: Data(json.utf8)) }
        XCTAssertNil(try flights(#"{"tracking":true,"flights":[]}"#).search)
        XCTAssertEqual(try flights(#"{"tracking":true,"search":true,"flights":[]}"#).search, true)

        func link(_ url: String) -> URL? { NativeFlightFares(url: url, hint: nil).link }
        XCTAssertNotNil(link("https://tp.media/r?marker=827993.plan&p=4114&u=https%3A%2F%2Fwww.aviasales.com%2Fsearch%2FATL1501MIA18012"))
        for url in ["http://tp.media/r", "https://tp.media.evil.com/r", "https://tp.media@evil.com/r", "https://user@tp.media/r", "javascript:alert(1)", ""] {
            XCTAssertNil(link(url), url)
        }
        let trip = NativeFlightTrip(from: "ATL", to: "MIA", departOn: "2027-01-15", returnOn: nil, travelers: 2)
        XCTAssertNil(trip.input["returnOn"])
        XCTAssertEqual(trip.input["travelers"] as? Int, 2)
    }

    func testAFlightSearchBecomesAPlanForTheSameTrip() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        func at(_ iso: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: iso)) }
        let now = try at("2026-12-23T15:00:00Z")
        let airport = NativeFlightPlace(code: "JFK", kind: "airport", name: "John F. Kennedy International Airport", country: "United States", lat: 40.64, lng: -73.79, city: "New York")
        let leave = try at("2027-01-15T05:00:00Z"), back = try at("2027-01-18T05:00:00Z")

        let trip = NativePlanTripDraft(to: airport, departs: leave, returns: back, travelers: 3, now: now, calendar: calendar)
        XCTAssertEqual(trip.template.title, "Trip to New York", "the city, not the airport")
        XCTAssertEqual(trip.place?.label, "New York")
        XCTAssertEqual(trip.startsAt, try at("2027-01-15T17:00:00Z"), "noon in Atlanta")
        XCTAssertEqual(trip.endsAt, try at("2027-01-18T23:00:00Z"), "6 PM on the last day")
        XCTAssertEqual(trip.partySize, 3)
        XCTAssertEqual(trip.dates.startsAt, trip.startsAt)
        XCTAssertEqual(trip.dates.endsAt, trip.endsAt)
        XCTAssertTrue(trip.template.needs.contains("flight"), "so the Plan offers Add your flight")
        XCTAssertTrue(Set(trip.template.needs).isSubset(of: NativePlanDisplay.selectableNeeds))
        XCTAssertEqual(NativePlanHandoff(tile: .move, trip: trip).template, trip.template)
        XCTAssertEqual(NativePlanHandoff(tile: .move).template, NativePlanRailTile.move.template)

        let oneWay = NativePlanTripDraft(to: airport, departs: leave, returns: nil, travelers: 1, now: now, calendar: calendar)
        XCTAssertNil(oneWay.endsAt)
        let tonight = try at("2026-12-23T22:30:00Z")
        let today = NativePlanTripDraft(to: airport, departs: try at("2026-12-23T05:00:00Z"), returns: try at("2026-12-23T05:00:00Z"), travelers: 1, now: tonight, calendar: calendar)
        XCTAssertGreaterThan(today.startsAt, tonight, "a trip today never starts in the past")
        XCTAssertGreaterThan(try XCTUnwrap(today.endsAt), today.startsAt)
        let morning = try at("2026-12-23T15:00:00Z"), london = TimeZone(identifier: "Europe/London")
        let sameDay = NativePlanTripDraft(to: airport, departs: try at("2026-12-23T05:00:00Z"), returns: try at("2026-12-23T05:00:00Z"), travelers: 1, now: morning, calendar: calendar)
        var moved = sameDay.dates
        moved.start = NativePlanTimeZone.sameWallTime(moved.start, from: calendar.timeZone, to: try XCTUnwrap(london))
        moved.end = moved.end.map { NativePlanTimeZone.sameWallTime($0, from: calendar.timeZone, to: london!) }
        XCTAssertNotNil(moved.problem(now: morning), "noon in London has passed at 10 AM in Atlanta")
        moved.bringForward(now: morning)
        XCTAssertNil(moved.problem(now: morning))
        XCTAssertEqual(moved.start, try at("2026-12-23T16:00:00Z"))
        var later = trip.dates
        later.bringForward(now: morning)
        XCTAssertEqual(later, trip.dates, "a later trip keeps its times")
        let nowhere = NativeFlightPlace(code: "XXX", kind: "city", name: "Somewhere", country: nil, lat: nil, lng: nil)
        XCTAssertNil(NativePlanTripDraft(to: nowhere, departs: leave, returns: nil, travelers: 1, now: now, calendar: calendar).place)

        let older = #"{"code":"MIA","kind":"city","name":"Miami","country":"United States","lat":25.8,"lng":-80.2}"#
        XCTAssertNil(try JSONDecoder().decode(NativeFlightPlace.self, from: Data(older.utf8)).city, "a city saved by the last version still opens")
    }

    func testARecentFareIsNeverPresentedAsTheTripsPrice() {
        func trip(_ back: String?) -> NativeFlightTrip { .init(from: "ATL", to: "MIA", departOn: "2027-01-15", returnOn: back, travelers: 2) }
        func hint(_ scope: String, _ usd: Int, _ back: String?) -> String? {
            NativeFlightSearchDisplay.hint(.init(scope: scope, fromUsd: usd), trip: trip(back))
        }
        XCTAssertEqual(hint("dates", 209, "2027-01-18"), "Recently seen for your dates: from $209 per person. Live prices may differ, and bags may cost extra.")
        XCTAssertEqual(hint("month", 46, "2027-01-18"), "Recent January round trips: from $46 per person. Your dates may cost more, and bags may cost extra.")
        XCTAssertEqual(hint("month", 27, nil), "Recent January one-way fares: from $27 per person. Your dates may cost more, and bags may cost extra.")
        XCTAssertEqual(hint("month", 90, "2027-02-02"), "Recent January–February round trips: from $90 per person. Your dates may cost more, and bags may cost extra.")
        XCTAssertNil(hint("month", 0, nil))
        XCTAssertNil(hint("other", 90, nil))
        XCTAssertNil(NativeFlightSearchDisplay.hint(nil, trip: trip(nil)))
    }

    func testFindAFlightStartsFromThePlansPlaceAndDays() throws {
        func place(_ code: String, _ lat: Double?, _ lng: Double?) -> NativeFlightPlace {
            .init(code: code, kind: "city", name: code, country: nil, lat: lat, lng: lng)
        }
        let miami = place("MIA", 25.77, -80.19)
        let found = NativeFlightSearchDisplay.destination([place("MIO", 36.87, -94.87), place("XXX", nil, nil), miami], latitude: 25.79, longitude: -80.13)
        XCTAssertEqual(found, miami, "another Miami is never filled in")
        XCTAssertNil(NativeFlightSearchDisplay.destination([miami], latitude: nil, longitude: nil))
        XCTAssertEqual(NativeFlightSearchDisplay.areaTerms("Midtown, Atlanta, GA"), ["Midtown", "Atlanta"])
        XCTAssertEqual(NativeFlightSearchDisplay.areaTerms(NativePlanPlace.fallbackLabel), [])
        XCTAssertEqual(NativeFlightSearchDisplay.areaTerms(nil), [])

        var atlanta = Calendar(identifier: .gregorian)
        atlanta.timeZone = TimeZone(identifier: "America/New_York")!
        let day = try XCTUnwrap(NativeFlightSearchDisplay.day("2027-01-16T07:00:00.000Z", zone: TimeZone(identifier: "America/Los_Angeles"), calendar: atlanta))
        XCTAssertEqual(NativePlanFlightDisplay.dayString(day, calendar: atlanta), "2027-01-15", "11 PM on the 15th in Los Angeles")
        XCTAssertNil(NativeFlightSearchDisplay.day(nil, zone: nil))
        for identifier in [Calendar.Identifier.buddhist, .japanese, .islamicUmmAlQura] {
            var other = Calendar(identifier: identifier)
            other.timeZone = atlanta.timeZone
            let same = try XCTUnwrap(NativeFlightSearchDisplay.day("2027-01-16T07:00:00.000Z", zone: TimeZone(identifier: "America/Los_Angeles"), calendar: other))
            XCTAssertEqual(NativePlanFlightDisplay.dayString(same, calendar: other), "2027-01-15", "the iPhone's calendar never changes the date sent")
        }

        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-23T15:00:00Z"))
        func trip(_ start: String?, _ end: String?) -> [String] {
            let days = NativeFlightSearchDisplay.tripDays(startsAt: start, endsAt: end, zone: nil, now: now, calendar: atlanta)
            return [days.leave, days.back].map { NativePlanFlightDisplay.dayString($0, calendar: atlanta) }
        }
        XCTAssertEqual(trip("2027-01-15T20:00:00.000Z", "2027-01-18T20:00:00.000Z"), ["2027-01-15", "2027-01-18"])
        XCTAssertEqual(trip("2027-01-15T20:00:00.000Z", nil), ["2027-01-15", "2027-01-17"])
        XCTAssertEqual(trip(nil, nil), ["2026-12-23", "2026-12-25"])
        XCTAssertEqual(trip("2026-12-20T20:00:00.000Z", "2026-12-21T20:00:00.000Z"), ["2026-12-23", "2026-12-23"], "a past Plan starts today")
        XCTAssertEqual(trip("2028-01-01T20:00:00.000Z", nil), ["2027-11-17", "2027-11-17"], "never past the last day fares can be searched")

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "find-a-flight-test"))
        defer { defaults.removePersistentDomain(forName: "find-a-flight-test") }
        XCTAssertNil(NativeFlightSearchDisplay.savedOrigin(defaults))
        NativeFlightSearchDisplay.saveOrigin(miami, defaults)
        XCTAssertEqual(NativeFlightSearchDisplay.savedOrigin(defaults), miami)
        XCTAssertEqual(miami.detail, "All airports")
    }

    func testAFlightIsAddedOnlyFromTheFlightNeed() {
        XCTAssertTrue(NativePlanFlightDisplay.offersFlight(forNeed: "flight"))
        for need in ["coffee", "dining", "nightlife", "stay", "parking", "mobility"] { XCTAssertFalse(NativePlanFlightDisplay.offersFlight(forNeed: need), need) }
        XCTAssertNil(NativePlanDemandCategory.pairs["flight"], "no venue is asked for a flight")
    }

    func testEveryNeedChipHasAStockPhotoInTheApp() {
        for need in NativePlanDisplay.selectableNeeds {
            let name = try? XCTUnwrap(NativePlanDisplay.needImage(need), need)
            XCTAssertNotNil(name.flatMap { UIImage(named: $0) }, "\(need) has no photo in Assets.xcassets")
        }
    }

    func testGapActionsRespectWhoCanAddAStopAndNeverSendFlightToBusinesses() {
        for host in [true, false] {
            XCTAssertEqual(NativePlanDisplay.gapAction("flight", canEdit: host, isLive: true), .flight)
            XCTAssertEqual(NativePlanDisplay.gapAction("flight", canEdit: host, isLive: false), .checklist)
        }
        XCTAssertEqual(NativePlanDisplay.gapAction("stay", canEdit: true, isLive: true), .picker(category: "stay", title: "Find a stay"))
        XCTAssertEqual(NativePlanDisplay.gapAction("stay", canEdit: false, isLive: true), .checklist)
        XCTAssertEqual(NativePlanDisplay.gapAction("parking", canEdit: true, isLive: true), .explore)
        let needs = ["flight", "dining", "stay", "coffee", "new-domain"]
        let nearby: [NativeBookingType] = [.init(domain: "flight", count: 1), .init(domain: "stay", count: 2),
                                           .init(domain: "dining", count: 0), .init(domain: "new-domain", count: 1)]
        XCTAssertEqual(NativePlanDisplay.requestDomains(needs: needs, nearby: nearby), ["stay", "new-domain"])
        XCTAssertTrue(NativePlanDisplay.requestDomains(needs: needs, nearby: []).isEmpty)
    }

    func testItineraryJoinsByItemIDAndIncludesUntimedHistoryAndManualListedPlaces() throws {
        let details = try JSONDecoder().decode(NativePlanStopDetails.self, from: Data(#"{"stops":[{"itemId":"s","placeId":null,"booking":{"kind":"website","label":"Book here","url":"https://inn.example"}},{"itemId":"old"}]}"#.utf8))
        let itinerary = try JSONDecoder().decode(NativePlanItinerary.self, from: Data(#"{"status":"timed","stops":[{"itemId":"s","title":"Inn"}],"skipped":[{"itemId":"old","title":"Cancelled dinner"}]}"#.utf8))
        let old = NativePlan.Item(id: "old", needKind: "dining", title: "Cancelled dinner", partyId: nil, coffeeReservationId: nil,
                                  capability: "details", status: "cancelled", reservation: nil)
        var inn = NativePlan.Item(id: "s", needKind: "stay", title: "Inn", partyId: nil, coffeeReservationId: nil,
                                  capability: "details", status: "available", reservation: nil)
        inn.selectionKey = "listedPlace:venue-9"
        XCTAssertTrue(NativePlanDisplay.needsStopDetails(inn))
        XCTAssertFalse(NativePlanDisplay.needsStopDetails(old))
        let entries = NativePlanDisplay.itineraryEntries([old, inn], itinerary: itinerary, details: details)
        XCTAssertEqual(entries.map(\.id), ["old", "s"])
        XCTAssertEqual(entries.map(\.number), [1, 2])
        XCTAssertEqual(entries.map { $0.timing?.itemId }, [nil, "s"])
        XCTAssertEqual(entries.map { $0.details?.itemId }, ["old", "s"])
        XCTAssertEqual(NativePlanDisplay.stopBooking(inn, details: entries[1].details)?.title, "Visit website")
        inn.tableBooking = .init(provider: "bookingcom", label: "From the server", url: "https://www.booking.com/hotel/us/inn.html")
        XCTAssertEqual(NativePlanDisplay.stopBooking(inn, details: entries[1].details)?.title, "Book on Booking.com",
                       "a validated provider wins over the website fallback and supplies its own name")
        inn.selectionKey = "listedPlace:"
        XCTAssertFalse(NativePlanDisplay.needsStopDetails(inn))
        inn.placeId = "google-place"
        XCTAssertTrue(NativePlanDisplay.needsStopDetails(inn))
        XCTAssertEqual(NativePlanDisplay.itineraryEntries([old, inn], itinerary: nil, details: nil).count, 2)
    }
}

// MARK: - Offers

/// An offer is a held table with a price and a deadline. Everything below is
/// about not overstating any of those three.
final class NativePlanOfferTests: XCTestCase {
    private func offer(
        id: String = "offer-1",
        priceCents: Int = 5000,
        holdExpiresAt: String,
        accepted: Bool = false
    ) -> NativePlanDemandOffer {
        NativePlanDemandOffer(
            id: id, where: "Broni Home Taste", startsAt: "2026-09-20T23:30:00.000Z", durationMins: 90,
            priceCents: priceCents, terms: nil, holdExpiresAt: holdExpiresAt, accepted: accepted
        )
    }

    private let now = ISO8601DateFormatter().date(from: "2026-09-19T20:00:00Z")!

    func testAHoldThatHasLapsedIsNotLiveAndSaysSo() {
        let lapsed = offer(holdExpiresAt: "2026-09-19T19:59:00.000Z")
        XCTAssertFalse(lapsed.isLive(now: now), "an expired hold must not present an Accept button")
        XCTAssertEqual(lapsed.hold(now: now), "Hold expired")

        // Exactly at the boundary is gone, not nearly gone: the server would
        // refuse it, so the button must not be offered.
        let boundary = offer(holdExpiresAt: "2026-09-19T20:00:00.000Z")
        XCTAssertFalse(boundary.isLive(now: now))
    }

    func testHoldCountsInTheUnitTheGuestNeeds() {
        XCTAssertEqual(offer(holdExpiresAt: "2026-09-19T20:25:00.000Z").hold(now: now), "Held for 25 min")
        XCTAssertEqual(offer(holdExpiresAt: "2026-09-19T21:00:00.000Z").hold(now: now), "Held for 1 hr")
        XCTAssertEqual(offer(holdExpiresAt: "2026-09-19T23:00:00.000Z").hold(now: now), "Held for 3 hrs")
        // Never a countdown that keeps ticking below a minute.
        XCTAssertEqual(offer(holdExpiresAt: "2026-09-19T20:00:30.000Z").hold(now: now), "Held for under a minute")
    }

    func testPriceReadsAsAPriceNotAForm() {
        XCTAssertEqual(offer(priceCents: 5000, holdExpiresAt: "2026-09-19T21:00:00.000Z").price, "$50")
        XCTAssertEqual(offer(priceCents: 4250, holdExpiresAt: "2026-09-19T21:00:00.000Z").price, "$42.50")
        XCTAssertEqual(offer(priceCents: 0, holdExpiresAt: "2026-09-19T21:00:00.000Z").price, "$0")
    }

    func testAnUnreadableTimeIsAdmittedRatherThanInvented() {
        let broken = NativePlanDemandOffer(
            id: "x", where: "Somewhere", startsAt: "not a date", durationMins: 60,
            priceCents: 1000, terms: nil, holdExpiresAt: "also not a date"
        )
        XCTAssertEqual(broken.when, "Time to confirm")
        XCTAssertEqual(broken.hold(now: now), "Hold time unknown")
        // A hold that cannot be read is not treated as valid.
        XCTAssertFalse(broken.isLive(now: now))
    }

    private func ask(offers: [NativePlanDemandOffer], state: String = "OFFERED") -> NativePlanDemandAsk {
        NativePlanDemandAsk(id: "demand-1", state: state, category: "dining", partySize: 2,
                            planId: "plan-1", expiresAt: "2026-09-20T00:00:00.000Z", offers: offers)
    }

    func testTakenTableReadsAsBookedRatherThanAsAnotherOffer() {
        let waiting = ask(offers: [offer(holdExpiresAt: "2026-09-19T21:00:00.000Z")])
        XCTAssertEqual(waiting.status, "1 offer")
        XCTAssertNil(waiting.booked)

        let held = ask(offers: [offer(holdExpiresAt: "2026-09-19T21:00:00.000Z", accepted: true)], state: "BOOKED")
        XCTAssertNotNil(held.booked, "the offer the guest took must be identifiable")
        XCTAssertTrue(held.status.hasPrefix("Booked"), "a held table must not read as an offer still to weigh")
    }

    func testVenuesSeeingAnAskIsNotProgressTowardABooking() {
        // MATCHED means a venue could answer, not that anyone intends to.
        XCTAssertEqual(ask(offers: [], state: "MATCHED").status, "Venues can see this")
        XCTAssertEqual(ask(offers: [], state: "OPEN").status, "Waiting")
    }
}

/// Decoding against a server that has not shipped the field yet.
final class NativePlanOfferDecodingTests: XCTestCase {
    /// The iOS app and the API deploy separately, so the client must read a
    /// response written before `accepted` existed. A property default does not
    /// do this: the synthesized decoder would throw, and `mine()` reads through
    /// `try?`, so the guest would lose every ask without being told why.
    func testAnOfferFromAServerWithoutTheAcceptedFieldStillDecodes() throws {
        let json = """
        {"id":"offer-1","where":"Broni Home Taste","startsAt":"2026-09-20T23:30:00.000Z",
         "durationMins":90,"priceCents":5000,"holdExpiresAt":"2026-09-19T21:00:00.000Z"}
        """.data(using: .utf8)!

        let offer = try JSONDecoder().decode(NativePlanDemandOffer.self, from: json)
        XCTAssertEqual(offer.id, "offer-1")
        XCTAssertNil(offer.terms)
        // Absent must mean not accepted: showing a table as choosable is
        // recoverable, claiming one is held is not.
        XCTAssertFalse(offer.accepted)
    }

    func testAWholeAskDecodesWhenNoOfferCarriesTheField() throws {
        let json = """
        {"id":"demand-1","state":"OFFERED","category":"dining","partySize":2,"planId":"plan-1",
         "expiresAt":"2026-09-20T00:00:00.000Z",
         "offers":[{"id":"o1","where":"A","startsAt":"2026-09-20T23:30:00.000Z","durationMins":60,
                    "priceCents":1000,"holdExpiresAt":"2026-09-19T21:00:00.000Z"}]}
        """.data(using: .utf8)!

        let ask = try JSONDecoder().decode(NativePlanDemandAsk.self, from: json)
        XCTAssertEqual(ask.offers.count, 1)
        XCTAssertNil(ask.booked, "nothing is booked when the server never said so")
        XCTAssertEqual(ask.status, "1 offer")
    }

    func testAcceptedIsReadWhenTheServerSendsIt() throws {
        let json = """
        {"id":"o1","where":"A","startsAt":"2026-09-20T23:30:00.000Z","durationMins":60,
         "priceCents":1000,"holdExpiresAt":"2026-09-19T21:00:00.000Z","accepted":true}
        """.data(using: .utf8)!
        XCTAssertTrue(try JSONDecoder().decode(NativePlanDemandOffer.self, from: json).accepted)
    }
}

/// Does this Plan work?
///
/// The server answers in three values and the third one, `unknown`, is the
/// one a UI is tempted to lose. These tests exist to stop it being quietly
/// rounded into a pass.
final class NativePlanFeasibilityTests: XCTestCase {
    private func check(
        _ name: String,
        _ verdict: NativePlanFeasibilityVerdict,
        detail: String = "Detail.",
        itemIds: [String] = []
    ) -> NativePlanFeasibilityCheck {
        NativePlanFeasibilityCheck(check: name, verdict: verdict, detail: detail, itemIds: itemIds)
    }

    private func decode(_ json: String) throws -> NativePlanFeasibility {
        try JSONDecoder().decode(NativePlanFeasibility.self, from: Data(json.utf8))
    }

    func testUnknownIsNeverDrawnAsAPass() {
        // The whole point. If these ever collapse, the guest is told their
        // evening works when nothing has been established.
        XCTAssertNotEqual(
            NativePlanFeasibilityDisplay.tint(for: .unknown),
            NativePlanFeasibilityDisplay.tint(for: .fits)
        )
        XCTAssertNotEqual(
            NativePlanFeasibilityDisplay.symbol(for: .unknown),
            NativePlanFeasibilityDisplay.symbol(for: .fits)
        )
        XCTAssertNotEqual(
            NativePlanFeasibilityDisplay.headline(for: .unknown),
            NativePlanFeasibilityDisplay.headline(for: .fits)
        )
    }

    func testUnknownEarnsNoColourAndIsTheOnlyOutlinedState() {
        // Colour is earned by a check that could actually be run.
        XCTAssertEqual(NativePlanFeasibilityDisplay.tint(for: .unknown), NativeTheme.neutral)
        XCTAssertTrue(NativePlanFeasibilityDisplay.isOutlined(.unknown))
        XCTAssertFalse(NativePlanFeasibilityDisplay.isOutlined(.fits))
        XCTAssertFalse(NativePlanFeasibilityDisplay.isOutlined(.breaks))
    }

    func testUnknownReadsAsUnknownWithoutColour() {
        // Anyone who cannot use colour still has to be able to tell the three
        // apart, so the symbol carries the difference on its own.
        let symbols = Set([
            NativePlanFeasibilityDisplay.symbol(for: .fits),
            NativePlanFeasibilityDisplay.symbol(for: .breaks),
            NativePlanFeasibilityDisplay.symbol(for: .unknown),
        ])
        XCTAssertEqual(symbols.count, 3)
        // Filled means settled; the unanswered one must not be filled.
        XCTAssertFalse(NativePlanFeasibilityDisplay.symbol(for: .unknown).hasSuffix(".fill"))
        XCTAssertTrue(NativePlanFeasibilityDisplay.symbol(for: .fits).hasSuffix(".fill"))
    }

    func testTheHeadlineForUnknownDoesNotHedgeTowardFine() {
        let headline = NativePlanFeasibilityDisplay.headline(for: .unknown)
        XCTAssertEqual(headline, "Nothing to check yet")
        for reassurance in ["works", "fine", "good", "ready"] {
            XCTAssertFalse(headline.lowercased().contains(reassurance), "headline hedges toward a pass: \(headline)")
        }
    }

    func testProblemsComeFirstThenTheUnansweredThenTheSettled() {
        let ordered = NativePlanFeasibilityDisplay.ordered([
            check("window", .fits),
            check("budget", .unknown),
            check("capacity", .breaks),
            check("travel", .fits),
            check("overlap", .unknown),
        ])
        XCTAssertEqual(ordered.map(\.check), ["capacity", "budget", "overlap", "window", "travel"])
    }

    func testRowsDoNotShuffleBetweenRefreshes() {
        // Equal verdicts keep the server's order, which is the contract's.
        let checks = [check("window", .unknown), check("overlap", .unknown), check("travel", .unknown)]
        XCTAssertEqual(NativePlanFeasibilityDisplay.ordered(checks).map(\.check), ["window", "overlap", "travel"])
    }

    func testAnUnknownCheckIsSpokenAsNotChecked() {
        let label = NativePlanFeasibilityDisplay.accessibilityLabel(
            for: check("budget", .unknown, detail: "No budget was set for this Plan.")
        )
        XCTAssertEqual(label, "Cost, not checked. No budget was set for this Plan.")
    }

    func testASettledCheckIsNotSpokenAsUnchecked() {
        let label = NativePlanFeasibilityDisplay.accessibilityLabel(for: check("capacity", .fits, detail: "Everything here can take 4."))
        XCTAssertEqual(label, "Group size, checked and fine. Everything here can take 4.")
    }

    func testTheServersSentenceIsShownAsSentBecauseItNamesWhatIsMissing() throws {
        // The client must not rewrite the detail into something vaguer; the
        // server's wording is what tells the guest which fact to go supply.
        let decoded = try decode("""
        {"verdict":"unknown","checks":[
          {"check":"budget","verdict":"unknown","detail":"No party size was set, so a per-person price cannot be totalled.","itemIds":[]}
        ]}
        """)
        XCTAssertEqual(decoded.checks[0].detail, "No party size was set, so a per-person price cannot be totalled.")
    }

    func testAVerdictThisClientHasNotBeenTaughtReadsAsUnknown() throws {
        // An older app meeting a newer server must not treat a word it does
        // not recognise as a pass.
        let decoded = try decode("""
        {"verdict":"probably-fine","checks":[
          {"check":"window","verdict":"someday","detail":"x","itemIds":[]}
        ]}
        """)
        XCTAssertEqual(decoded.verdict, .unknown)
        XCTAssertEqual(decoded.checks[0].verdict, .unknown)
    }

    func testTheWireShapeTheServerSendsDecodes() throws {
        let decoded = try decode("""
        {"verdict":"breaks","checks":[
          {"check":"capacity","verdict":"breaks","detail":"Tiny bar (1 left) cannot take 4.","itemIds":["item-1"]},
          {"check":"budget","verdict":"fits","detail":"$40.00 for 4 is within the $400.00 you set.","itemIds":["item-1"]}
        ]}
        """)
        XCTAssertEqual(decoded.verdict, .breaks)
        XCTAssertEqual(decoded.checks.count, 2)
        XCTAssertEqual(decoded.checks[0].itemIds, ["item-1"])
        XCTAssertEqual(NativePlanFeasibilityDisplay.title(for: "capacity"), "Group size")
    }

    func testOnlyProblemsAreShownAndNothingWhenThereAreNone() {
        let checks = [
            check("window", .unknown),
            check("travel", .breaks),
            check("budget", .fits),
            check("overlap", .breaks),
        ]
        XCTAssertEqual(NativePlanFeasibilityDisplay.problems(checks).map(\.check), ["travel", "overlap"])
        XCTAssertTrue(NativePlanFeasibilityDisplay.problems([check("window", .unknown), check("travel", .fits)]).isEmpty)
        XCTAssertTrue(NativePlanFeasibilityDisplay.problems([]).isEmpty)
    }

    func testAnUnnamedCheckStillGetsATitleRatherThanBlank() {
        // A check added server-side before this client knows it must still
        // render, because its detail sentence is the useful part.
        XCTAssertEqual(NativePlanFeasibilityDisplay.title(for: "weather"), "Weather")
    }

    func testAPassWithNothingBehindItIsNotAPass() throws {
        // The one malformed shape that decodes cleanly and still overstates:
        // a green headline with no checks under it. A pass asserts the checks
        // were run, so with none to show it is downgraded rather than trusted.
        let decoded = try decode(#"{"verdict":"fits","checks":[]}"#)
        XCTAssertEqual(decoded.verdict, .unknown)
        XCTAssertTrue(decoded.checks.isEmpty)
    }

    func testAProblemWithNoChecksIsStillAProblem() throws {
        // The downgrade runs one way only. Refusing to believe a reported
        // failure would be the same mistake pointed the other direction.
        let decoded = try decode(#"{"verdict":"breaks","checks":[]}"#)
        XCTAssertEqual(decoded.verdict, .breaks)
    }

    func testAVerdictThatNeverArrivedIsNotReadAsAPass() throws {
        // Absent, null, and the wrong type all mean the same thing: nobody
        // told this client the answer.
        XCTAssertEqual(try decode(#"{"checks":[]}"#).verdict, .unknown)
        XCTAssertEqual(try decode(#"{"verdict":null,"checks":[]}"#).verdict, .unknown)
        XCTAssertEqual(try decode(#"{"verdict":7,"checks":[]}"#).verdict, .unknown)
    }

    func testAMissingChecksArrayDecodesRatherThanThrowingTheSectionAway() throws {
        let decoded = try decode(#"{"verdict":"breaks"}"#)
        XCTAssertEqual(decoded.verdict, .breaks)
        XCTAssertTrue(decoded.checks.isEmpty)
    }

    func testACheckThatLostItsVerdictIsNotCountedAsSettled() throws {
        // Previously any malformed member threw and took the whole section
        // with it. It now survives, and the member that lost its verdict is
        // unknown rather than quietly sorted in with the passes.
        let decoded = try decode(#"""
        {"verdict":"unknown","checks":[
          {"check":"budget"},
          {"check":"travel","verdict":"fits","detail":"Fine.","itemIds":[]}
        ]}
        """#)
        XCTAssertEqual(decoded.checks.count, 2)
        XCTAssertEqual(decoded.checks[0].verdict, .unknown)
        XCTAssertEqual(decoded.checks[0].detail, "")
        XCTAssertEqual(decoded.checks[1].verdict, .fits)
        // And it sorts as unanswered, ahead of the settled one.
        XCTAssertEqual(NativePlanFeasibilityDisplay.ordered(decoded.checks).map(\.check), ["budget", "travel"])
    }
}

/// Asking one vendor window from Discover, and finding the answer again.
final class NativeWindowAskTests: XCTestCase {
    private func listing(maxGuests: Int = 4, upcoming: [[String: Any]]? = nil, intent: String = "request", extra: [String: Any] = [:]) throws -> NativeWindowListing {
        var json: [String: Any] = [
            "windowId": "win_1", "sellerId": "seller_1", "sellerName": "Peach Table Co", "skuTemplateId": "dining.table",
            "title": "Chef counter", "domain": "dining", "category": "Dining", "discoverType": "dining",
            "priceCents": 4500, "maxGuests": maxGuests, "durationMins": 90, "intent": intent,
            "place": ["label": "Midtown", "address": NSNull(), "lat": 33.78, "lng": -84.38, "phone": "+14045550123", "website": "javascript:alert(1)"],
            "distanceMiles": 1.24, "coverUrl": "https://api.test/media/vendor/cov_1", "galleryUrls": [],
            "nextSlot": ["startsAt": "2026-09-24T23:00:00.000Z", "remaining": 3],
        ]
        if let upcoming { json["upcomingSlots"] = upcoming }
        json.merge(extra) { _, new in new }
        return try JSONDecoder().decode(NativeWindowListing.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testAListResultDecodesWhetherOrNotItIsStillWrapped() {
        XCTAssertEqual(NativeTRPCList.rows(["data": [1, 2]]) as? [Int], [1, 2])
        XCTAssertEqual(NativeTRPCList.rows([3]) as? [Int], [3])
        XCTAssertNotNil(NativeTRPCList.rows(["data": ["id": "x"]]) as? [String: Any])
    }

    func testAWindowCardDecodesWithItsTimesAndOnlyADialableLink() throws {
        let card = try listing(upcoming: [["startsAt": "2026-09-24T23:00:00.000Z", "remaining": 3], ["startsAt": "2026-09-24T23:30:00.000Z", "remaining": 1]])
        XCTAssertTrue(card.takesAsks)
        XCTAssertEqual(card.slots.count, 2)
        XCTAssertEqual(card.callURL?.absoluteString, "tel:+14045550123")
        XCTAssertNil(card.websiteURL, "a non-web link is never opened")
        XCTAssertEqual(card.price, "$45")
    }

    func testABookablesOwnWebsiteWinsOverThePlaces() throws {
        let own = try listing(extra: ["website": "https://shop.example/item"])
        XCTAssertEqual(own.websiteURL?.absoluteString, "https://shop.example/item")
        let fallback = try listing(extra: ["place": ["label": "Midtown", "website": "https://place.example/"]])
        XCTAssertEqual(fallback.websiteURL?.absoluteString, "https://place.example/")
        XCTAssertNil(try listing().videoURL, "an older server sends no video")
    }

    func testAVideoPlaysOnlyFromTheAPIsOwnMediaRoute() throws {
        XCTAssertEqual(try listing(extra: ["videoUrl": "https://api.test/media/vendor/vid_1"]).videoURL?.absoluteString, "https://api.test/media/vendor/vid_1")
        XCTAssertNotNil(try listing(extra: ["videoUrl": "http://localhost:4000/media/vendor/vid_1"]).videoURL)
        XCTAssertNil(try listing(extra: ["videoUrl": "https://evil.test/x.mp4"]).videoURL)
        XCTAssertNil(try listing(extra: ["videoUrl": "http://api.test/media/vendor/vid_1"]).videoURL)
        XCTAssertNil(try listing(extra: ["videoUrl": "https://api.test/media/vendor/vid_1?x=1"]).videoURL)
        XCTAssertNil(try listing(extra: ["videoUrl": NSNull()]).videoURL)
    }

    func testAScannedPatchListsOnlyTheServicesThatTakeRequests() throws {
        func card(_ id: String, intent: String) -> [String: Any] {
            ["windowId": id, "sellerName": "Peach Table", "title": "Chef's counter", "priceCents": 4500, "maxGuests": 4,
             "durationMins": 90, "intent": intent, "distanceMiles": 0, "coverUrl": NSNull(), "galleryUrls": [], "menus": [],
             "place": ["label": "Midtown", "address": NSNull(), "lat": 33.78, "lng": -84.38, "phone": NSNull(), "website": NSNull()],
             "nextSlot": ["startsAt": "2026-09-24T23:00:00.000Z", "remaining": 3], "upcomingSlots": []]
        }
        let json: [String: Any] = ["code": "K7M2QX9P", "sellerName": "Peach Table",
                                   "place": ["label": "Midtown", "address": "1 Peachtree St", "lat": 33.78, "lng": -84.38],
                                   "cards": [card("w1", intent: "request"), card("w2", intent: "none")]]
        let opened = try JSONDecoder().decode(NativeOpenedPatch.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(opened.place.address, "1 Peachtree St")
        XCTAssertEqual(opened.cards.count, 2)
        XCTAssertEqual(opened.askable.map(\.windowId), ["w1"])
    }

    func testAnAskFromAScannedPatchCarriesItsCode() {
        let input = NativeWindowAskAPI.askInput(windowID: "w1", partySize: 2, startsAt: "2026-09-24T23:00:00.000Z", note: " ", planID: nil, viaPatch: "K7M2QX9P")
        XCTAssertEqual(input["viaPatch"] as? String, "K7M2QX9P")
        XCTAssertNil(input["note"], "a blank note is not sent")
        XCTAssertNil(NativeWindowAskAPI.askInput(windowID: "w1", partySize: 2, startsAt: "x", note: "", planID: "p1", viaPatch: nil)["viaPatch"])
    }

    func testARetiredPatchCodeIsToldApartFromANetworkFailure() {
        XCTAssertEqual(NativeVendorPatchOutcome.failure(for: BytspotAPIClient.APIError.server(status: 404, body: "")), .notInUse)
        XCTAssertEqual(NativeVendorPatchOutcome.failure(for: BytspotAPIClient.APIError.server(status: 429, body: "")), .failed)
        XCTAssertEqual(NativeVendorPatchOutcome.failure(for: URLError(.notConnectedToInternet)), .failed)
    }

    func testAnOlderServerWithoutUpcomingSlotsStillOffersTheNextOne() throws {
        let card = try listing()
        XCTAssertEqual(card.slots.map(\.startsAt), ["2026-09-24T23:00:00.000Z"])
        XCTAssertFalse(try listing(intent: "none").takesAsks)
    }

    func testOnlyARealFittingLocalSlotEarnsAPlanRequestAction() throws {
        let slot = try XCTUnwrap(NativePlanTimelineDisplay.date("2026-09-24T23:00:00Z"))
        let now = slot.addingTimeInterval(-3600)
        let end = slot.addingTimeInterval(90 * 60)
        let card = try listing()
        func eligible(_ card: NativeWindowListing, size: Int = 2, start: Date? = nil, until: Date? = nil, at date: Date? = nil) -> Bool {
            NativePlanDisplay.WindowMatch(card, partySize: size, start: start, end: until, now: date ?? now) != nil
        }
        XCTAssertTrue(eligible(card, size: 3, start: now, until: end))
        XCTAssertFalse(eligible(try listing(intent: "none")))
        XCTAssertFalse(eligible(card, size: 4), "three seats left in this slot")
        XCTAssertFalse(eligible(card, start: slot.addingTimeInterval(1)))
        XCTAssertFalse(eligible(card, until: end.addingTimeInterval(-1)))
        XCTAssertFalse(eligible(card, at: end), "this slot has already started")
        XCTAssertFalse(eligible(card, start: slot.addingTimeInterval(-86400)), "a future slot on a different Plan day does not qualify")
    }

    func testPlanNeedCarriesOnlyQualifyingTimesAndRechecksTheSelectedTimeForItsWholeGroup() throws {
        let early = "2026-09-24T17:00:00Z", small = "2026-09-24T18:00:00Z", fits = "2026-09-24T18:30:00Z"
        let card = try listing(upcoming: [["startsAt": early, "remaining": 4], ["startsAt": small, "remaining": 2],
                                         ["startsAt": fits, "remaining": 4], ["startsAt": "2026-09-24T19:00:00Z", "remaining": 4]])
        let start = try XCTUnwrap(NativePlanTimelineDisplay.date(small))
        let match = try XCTUnwrap(NativePlanDisplay.WindowMatch(card, partySize: 4, start: start, end: start.addingTimeInterval(7200), now: start))
        XCTAssertEqual(match.partySize, 4)
        XCTAssertEqual(match.slots.map(\.id), [fits])
        XCTAssertNil(match.slot(for: early, guests: 4, now: start))
        XCTAssertNil(match.slot(for: small, guests: 2, now: start))
        XCTAssertNil(match.slot(for: fits, guests: 2, now: start))
        XCTAssertEqual(match.slot(for: fits, guests: 4, now: start)?.id, fits)
        XCTAssertNil(match.slot(for: fits, guests: 4, now: start.addingTimeInterval(1801)))
        XCTAssertEqual(card.slots.count, 4, "Ordinary asks still get the whole listing")
    }

    func testAnAskIsCheckedAgainstTheCardBeforeItIsSent() throws {
        let card = try listing(maxGuests: 4)
        let slot = card.slots[0]
        XCTAssertNil(NativeWindowAskRules.problem(listing: card, partySize: 2, slot: slot, note: ""))
        XCTAssertEqual(NativeWindowAskRules.problem(listing: card, partySize: 5, slot: slot, note: ""), "This takes up to 4 guests")
        XCTAssertEqual(NativeWindowAskRules.problem(listing: card, partySize: 4, slot: slot, note: ""), "Not enough room at that time")
        XCTAssertEqual(NativeWindowAskRules.problem(listing: card, partySize: 2, slot: nil, note: ""), "Pick a time")
        XCTAssertEqual(NativeWindowAskRules.problem(listing: card, partySize: 0, slot: slot, note: ""), "How many are coming?")
    }

    func testReopeningACardResumesItsLiveAskRatherThanAskingTwice() {
        func ask(_ id: String, _ state: String, _ window: String?) -> NativePlanDemandAsk {
            NativePlanDemandAsk(id: id, state: state, category: "dining", partySize: 2, planId: nil,
                                expiresAt: "2026-09-24T23:30:00.000Z", offers: [], targetWindowId: window)
        }
        let mine = [ask("d0", "EXPIRED", "win_1"), ask("d1", "OFFERED", "win_1"), ask("d2", "OPEN", "win_2"), ask("d3", "OPEN", nil)]
        XCTAssertEqual(NativeWindowAskRules.liveAsk(in: mine, windowID: "win_1")?.id, "d1")
        XCTAssertNil(NativeWindowAskRules.liveAsk(in: mine, windowID: "win_9"))
    }

    func testARequestIsNamedForWhoItWentToBeforeAnyoneAnswers() throws {
        let json: [String: Any] = [
            "id": "d1", "state": "OPEN", "category": "dining", "partySize": 2, "expiresAt": "2026-09-24T23:30:00.000Z",
            "earliest": "2026-09-24T23:00:00.000Z", "targetWindowId": "win_1",
            "askedOf": ["sellerName": "Peach Table Co", "place": "Midtown"], "offers": [],
        ]
        let row = try JSONDecoder().decode(NativePlanDemandAsk.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(NativeWindowAskRules.name(of: row), "Peach Table Co")
        XCTAssertTrue(NativeWindowAskRules.detail(of: row).hasPrefix("2 guests · "))
        XCTAssertTrue(NativeWindowAskRules.detail(of: row).hasSuffix(" · Midtown"))

        // A Plan ask from a server that predates these fields still decodes.
        let plan: [String: Any] = ["id": "d2", "state": "OPEN", "category": "dining", "partySize": 4, "planId": "plan-1", "expiresAt": "2026-09-24T23:30:00.000Z", "offers": []]
        let older = try JSONDecoder().decode(NativePlanDemandAsk.self, from: JSONSerialization.data(withJSONObject: plan))
        XCTAssertNil(older.targetWindowId)
        XCTAssertEqual(NativeWindowAskRules.name(of: older), "Your request")
    }

    @MainActor
    func testAnOfferPushOpensMyRequests() throws {
        let coordinator = NativeNavigationCoordinator()
        XCTAssertTrue(coordinator.handle(url: try XCTUnwrap(URL(string: "https://bytspot.app/requests"))))
        XCTAssertTrue(coordinator.requestsRequested)
        coordinator.requestsRequested = false
        XCTAssertTrue(coordinator.handle(url: try XCTUnwrap(URL(string: "bytspot://requests"))))
        XCTAssertTrue(coordinator.requestsRequested)
        XCTAssertNotNil(NativePushURLPolicy.routeURL(from: ["url": "https://bytspot.app/requests"]))
        XCTAssertNotNil(NativePushURLPolicy.routeURL(from: ["deepLink": "bytspot://requests"]))
    }

    private func offer(_ extra: [String: Any] = [:]) throws -> NativePlanDemandOffer {
        var json: [String: Any] = [
            "id": "off_1", "where": "Midtown", "startsAt": "2026-09-24T23:00:00.000Z", "durationMins": 90,
            "priceCents": 4500, "terms": NSNull(), "holdExpiresAt": "2026-09-24T22:15:00.000Z", "accepted": false,
        ]
        json.merge(extra) { $1 }
        return try JSONDecoder().decode(NativePlanDemandOffer.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testAnOfferStillDecodesWhenAnOlderServerSendsPaymentFields() throws {
        let legacy = try offer(["payAt": "bytspot", "payment": ["state": "paying"]])
        XCTAssertEqual(legacy.id, try offer().id)
        XCTAssertFalse(legacy.accepted)

        let ask = NativePlanDemandAsk(
            id: "d1", state: "OFFERED", category: "dining", partySize: 2, planId: nil,
            expiresAt: "2026-09-24T23:30:00.000Z", offers: [legacy],
        )
        XCTAssertEqual(ask.status, "1 offer", "A legacy checkout state never reads as a payment in progress.")
    }
}

@MainActor
final class NativePlanTimelineTests: XCTestCase {
    private let atlanta = TimeZone(identifier: "America/New_York")!

    private func decode(_ json: String) throws -> NativePlanItinerary {
        try JSONDecoder().decode(NativePlanItinerary.self, from: Data(json.utf8))
    }

    private let sample = """
    {"status":"timed","skipped":[{"itemId":"g","title":"Garage"}],
     "suggestedOrder":{"itemIds":["a","c","b"],"savesMeters":2414},
     "stops":[
      {"itemId":"a","title":"Dinner","needKind":"dining","arriveAt":"2026-10-02T22:00:00.000Z","leaveAt":"2026-10-02T23:30:00.000Z",
       "time":"estimated","timeSource":null,"lengthMins":90,"length":"estimated","travel":null,"waitMins":0,"hours":"unknown","issues":[]},
      {"itemId":"b","title":"Show","needKind":"events","arriveAt":"2026-10-03T00:00:00.000Z","leaveAt":"2026-10-03T01:00:00.000Z",
       "time":"set","timeSource":"party","lengthMins":60,"length":"stated","travel":{"meters":6000,"atLeastMins":5},"waitMins":15,"hours":"unknown",
       "issues":["Closes at 9:00 PM."]},
      {"itemId":"c","title":"Bar","needKind":"nightlife","arriveAt":null,"leaveAt":null,
       "time":null,"lengthMins":120,"length":"guess","travel":{"meters":300,"atLeastMins":1},"waitMins":0,"hours":"known"}
     ]}
    """

    func testDecodesAndNeverUpgradesAnUnknownLengthToStated() throws {
        let itinerary = try decode(sample)
        XCTAssertEqual(itinerary.stops.count, 3)
        XCTAssertEqual(itinerary.stops[2].length, "estimated")
        XCTAssertEqual(itinerary.stops[2].issues, [])
        XCTAssertEqual(itinerary.skipped.map(\.title), ["Garage"])
        XCTAssertEqual(try decode("{}").status, "empty")
    }

    func testEstimatedTimesSayAboutAndSetTimesSayWhoSetThem() throws {
        let stops = try decode(sample).stops
        XCTAssertEqual(NativePlanTimelineDisplay.timeLabel(stops[0], timeZone: atlanta), "About 6:00 PM – 7:30 PM")
        XCTAssertEqual(NativePlanTimelineDisplay.timeLabel(stops[1], timeZone: atlanta), "8:00 PM – 9:00 PM")
        XCTAssertNil(NativePlanTimelineDisplay.timeLabel(stops[2], timeZone: atlanta))
        XCTAssertNil(NativePlanTimelineDisplay.timeSourceLabel(stops[0]))
        XCTAssertEqual(NativePlanTimelineDisplay.timeSourceLabel(stops[1]), "Party start time")
        XCTAssertEqual(NativePlanTimelineDisplay.lengthLabel(stops[0]), "About 1 hr 30 min (estimated)")
        XCTAssertEqual(NativePlanTimelineDisplay.lengthLabel(stops[1]), "1 hr")
        XCTAssertEqual(NativePlanTimelineDisplay.waitLabel(stops[1]), "15 min wait before this")
        XCTAssertNil(NativePlanTimelineDisplay.waitLabel(stops[0]))
    }

    func testTravelPrefersAppleMapsAndWarnsOnlyWhenItNeedsMoreThanTheGap() {
        let travel = NativePlanItinerary.Travel(meters: 6000, atLeastMins: 5)
        XCTAssertEqual(NativePlanTimelineDisplay.travelLabel(travel, apple: nil), "3.7 mi · at least 5 min")
        let quick = NativePlanTimelineLeg(minutes: 14, mode: .driving)
        XCTAssertEqual(NativePlanTimelineDisplay.travelLabel(travel, apple: quick), "14 min drive · Apple Maps")
        XCTAssertNil(NativePlanTimelineDisplay.travelWarning(travel, apple: quick), "5 + 10 buffer covers 14")
        let slow = NativePlanTimelineLeg(minutes: 25, mode: .driving)
        XCTAssertEqual(NativePlanTimelineDisplay.travelWarning(travel, apple: slow),
                       "Apple Maps expects 25 min, about 10 min more than this timeline allows.")
        XCTAssertNil(NativePlanTimelineDisplay.travelLabel(nil, apple: nil))
    }

    func testSuggestedOrderNamesTheStopsAndTheSaving() throws {
        XCTAssertEqual(NativePlanTimelineDisplay.suggestedOrderLabel(try decode(sample)),
                       "Dinner → Bar → Show saves about 1.5 mi.")
        XCTAssertEqual(NativePlanTimelineDisplay.skippedLabel(try decode(sample)), "Not on the timeline: Garage.")
    }

    func testAppleMapsIsAskedOnlyForLegsWithBothPlacesAndWalksShortOnes() async throws {
        let itinerary = try decode(sample)
        let points: [String: CLLocationCoordinate2D] = [
            "a": CLLocationCoordinate2D(latitude: 33.781, longitude: -84.386),
            "b": CLLocationCoordinate2D(latitude: 33.835, longitude: -84.38),
            // "c" has no place.
        ]
        var asked: [(NativePlanTimelineLeg.Mode, Date?)] = []
        let now = ISO8601DateFormatter().date(from: "2026-10-02T12:00:00Z")!
        let legs = await NativePlanTimelineETA.legs(for: itinerary, points: points, now: now) { _, _, mode, departure in
            asked.append((mode, departure))
            return 13 * 60 + 5
        }
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?.0, .driving)
        XCTAssertEqual(asked.first?.1, ISO8601DateFormatter().date(from: "2026-10-02T23:30:00Z"), "leaves when dinner ends")
        XCTAssertEqual(legs["b"], NativePlanTimelineLeg(minutes: 14, mode: .driving))
        XCTAssertNil(legs["c"])
        XCTAssertEqual(NativePlanTimelineDisplay.mode(forMeters: 300), .walking)
    }

    func testPlanOriginTimesOnlyTheFirstStopNotALegWhosePreviousPlaceIsHidden() async throws {
        let itinerary = try decode(sample)
        let origin = CLLocationCoordinate2D(latitude: 33.78, longitude: -84.38)
        let points = ["a": CLLocationCoordinate2D(latitude: 33.79, longitude: -84.38), "c": origin]
        var calls = 0
        let legs = await NativePlanTimelineETA.legs(for: itinerary, points: points, origin: origin) { source, _, _, _ in
            XCTAssertEqual(source.latitude, origin.latitude)
            calls += 1
            return 300
        }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(legs.keys.sorted(), ["a"])
    }

    func testTimelinePointsComeOnlyFromSharedDestinations() throws {
        let items = try JSONDecoder().decode([NativePlan.Item].self, from: Data("""
        [{"id":"a","needKind":"dining","title":"Dinner","capability":"details","status":"available","reservation":null,"partyId":null,"coffeeReservationId":null,
          "destination":{"name":"Dinner","address":null,"lat":33.78,"lng":-84.38}},
         {"id":"b","needKind":"nightlife","title":"Room","capability":"details","status":"available","reservation":null,"partyId":null,"coffeeReservationId":null}]
        """.utf8))
        let points = NativePlanDisplay.timelinePoints(items)
        XCTAssertEqual(points.keys.sorted(), ["a"])
        XCTAssertEqual(points["a"]?.latitude, 33.78)
    }

    func testARideOrCarLineBooksOnlyOnItsOwnProvider() {
        var ride = NativePlan.Item(id: "r1", needKind: "mobility", title: "Ride to Lucian · Lyft", partyId: nil, coffeeReservationId: nil,
                                   capability: "details", status: "available", reservation: nil)
        ride.handoff = .init(kind: "ride", provider: "lyft", label: "Lyft", url: "https://ride.lyft.com/u?id=lyft&destination%5Blatitude%5D=33.78")
        XCTAssertEqual(NativePlanDisplay.stopBooking(ride, details: nil)?.title, "Book on Lyft")
        XCTAssertEqual(NativePlanDisplay.itemOptions(ride, isCreator: true, canEdit: true), [.markBooked, .remove])

        ride.guestBooking = .init(reportedAt: "2026-12-16T19:00:00Z", bookedFor: "2026-12-20T00:30:00Z")
        XCTAssertNil(NativePlanDisplay.stopBooking(ride, details: nil), "a reported ride is not offered again")
        XCTAssertEqual(NativePlanDisplay.itemStatusLabel(ride, isCreator: true), "Booked (by you)")

        var spoofed = ride
        spoofed.guestBooking = nil
        spoofed.handoff = .init(kind: "ride", provider: "lyft", label: "Lyft", url: "https://evil.example/u")
        XCTAssertNil(NativePlanDisplay.stopBooking(spoofed, details: nil), "a link off the provider's host is never a button")
        spoofed.handoff = .init(kind: "car", provider: "turo", label: "Turo", url: "http://turo.com/us/en/search")
        XCTAssertNil(NativePlanDisplay.stopBooking(spoofed, details: nil), "only HTTPS")
        spoofed.handoff = .init(kind: "car", provider: "empower", label: "Empower", url: "https://turo.com/us/en/search")
        XCTAssertNil(NativePlanDisplay.stopBooking(spoofed, details: nil), "an unknown provider has no host")
    }

    func testARideStartsAtThePlansFirstPlaceThenItsArea() throws {
        let stop = NativePlan.Item(id: "s1", needKind: "dining", title: "Lucian", partyId: nil, coffeeReservationId: nil,
                                   capability: "details", status: "available", reservation: nil,
                                   destination: .init(name: "Lucian", address: "1 Peachtree", lat: 33.78, lng: -84.38))
        var plan = NativePlan(id: "p1", title: "Friday", intent: "Out", creatorUserId: "u1", startsAt: nil, endsAt: nil, areaLabel: "Midtown",
                              partySize: nil, needs: [], lifecycle: "proposed", state: "proposed",
                              readiness: .init(going: 1, maybe: 0, pending: 0, declined: 0, total: 1),
                              openNeeds: [], participants: [], items: [stop], joinToken: nil, latitude: 33.77, longitude: -84.39)
        XCTAssertEqual(try XCTUnwrap(NativePlanDisplay.rideDropoff(plan)).name, "Lucian")

        plan = NativePlan(id: "p1", title: "Friday", intent: "Out", creatorUserId: "u1", startsAt: nil, endsAt: nil, areaLabel: "Midtown",
                          partySize: nil, needs: [], lifecycle: "proposed", state: "proposed",
                          readiness: .init(going: 1, maybe: 0, pending: 0, declined: 0, total: 1),
                          openNeeds: [], participants: [], items: [], joinToken: nil, latitude: 33.77, longitude: -84.39)
        let area = try XCTUnwrap(NativePlanDisplay.rideDropoff(plan))
        XCTAssertEqual([area.name, String(area.latitude)], ["Midtown", "33.77"])
    }

    func testStartPlanSendsItsRidesAndCarsWithTheCreate() throws {
        let midtown = try XCTUnwrap(NativePlanPlace(label: "Midtown", latitude: 33.78, longitude: -84.38))
        var ride = NativePlanDraftHandoff(kind: .ride, provider: "uber", dropoff: NativeValetPlace(name: "Lucian", subtitle: "", latitude: 33.77, longitude: -84.39))
        let car = NativePlanDraftHandoff(kind: .car, provider: "turo", dropoff: nil)
        XCTAssertEqual(ride.title(area: midtown), "Ride to Lucian · Uber")
        XCTAssertEqual(car.title(area: midtown), "Car near Midtown · Turo")
        XCTAssertEqual(car.title(area: nil), "Car pickup · Turo")

        let plain = NativePlanContract.createRequest(idempotencyKey: "k", title: "T", intent: "I", startsAt: nil, partySize: nil, needs: [], bookableSelections: [])
        XCTAssertEqual(plain.path, "/trpc/plans.create", "a plan with nothing chosen keeps the plain create")
        XCTAssertNil(plain.input["handoffs"])

        ride.booked = true
        ride.bookedFor = Date(timeIntervalSince1970: 1_766_190_600)
        let request = NativePlanContract.createRequest(idempotencyKey: "k", title: "T", intent: "I", startsAt: nil, partySize: nil, needs: [],
                                                       bookableSelections: [], place: midtown, handoffs: [ride, car])
        XCTAssertEqual(request.path, "/trpc/plans.createWithBookables", "lines are created with the plan in one write")
        XCTAssertEqual((request.input["bookableSelections"] as? [Any])?.count, 0)
        let lines = try XCTUnwrap(request.input["handoffs"] as? [[String: Any]])
        XCTAssertEqual(lines.map { $0["provider"] as? String }, ["uber", "turo"])
        XCTAssertEqual(lines[0]["kind"] as? String, "ride")
        XCTAssertEqual((lines[0]["dropoff"] as? [String: Any])?["label"] as? String, "Lucian")
        XCTAssertEqual(lines[0]["booked"] as? Bool, true)
        XCTAssertEqual(lines[0]["bookedFor"] as? String, "2025-12-20T00:30:00Z")
        XCTAssertNil(lines[1]["dropoff"], "a car names no drop-off")
        XCTAssertNil(lines[1]["booked"])
    }
}
