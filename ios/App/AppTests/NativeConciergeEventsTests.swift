import XCTest
@testable import App

@MainActor
final class NativeConciergeEventsTests: XCTestCase {
    private func event(_ changes: [String: Any] = [:]) -> [String: Any] {
        var value: [String: Any] = [
            "id": "tm:1", "source": "ticketmaster", "title": "The Nutcracker", "venueName": "Cobb Energy Centre", "address": NSNull(),
            "lat": 33.88, "lng": -84.45, "startsAt": "2026-12-26T19:00:00.000Z", "when": "Sat, Dec 26 · 2 PM", "moreDates": 2,
            "price": NSNull(), "distance": "7.2 mi", "imageUrl": NSNull(), "url": "https://www.ticketmaster.com/event/1",
        ]
        value.merge(changes) { _, new in new }
        return value
    }

    private func decode(events: Any?, status: String = "ready") throws -> NativeConciergeResponse {
        var value: [String: Any] = ["version": 1, "reply": "Here are the next events.", "status": status, "cards": [], "refinements": []]
        if let events { value["events"] = events }
        return try JSONDecoder().decode(NativeConciergeResponse.self, from: JSONSerialization.data(withJSONObject: value))
    }

    func testEventsAloneAreAnAnswer() throws {
        let response = try decode(events: [event()])
        XCTAssertEqual(response.events.map(\.title), ["The Nutcracker"])
        XCTAssertEqual(response.events[0].whenLine, "Sat, Dec 26 · 2 PM · 2 more dates")
        XCTAssertEqual(response.events[0].place, "Cobb Energy Centre · 7.2 mi")
        XCTAssertTrue(response.events[0].hasDirections)
        XCTAssertEqual(NativeConciergeModel.announcement(for: .results, cardCount: 0, eventCount: 1, notice: nil), "1 event found.")
        XCTAssertEqual(NativeConciergeModel.announcement(for: .results, cardCount: 2, eventCount: 3, notice: nil), "3 events and 2 places found.")
    }

    func testAReadyAnswerWithNothingToShowIsStillRefused() throws {
        XCTAssertThrowsError(try decode(events: []))
        XCTAssertThrowsError(try decode(events: nil))
        XCTAssertEqual(try decode(events: nil, status: "empty").events, [])
    }

    func testABadRowIsDroppedWithoutLosingTheRest() throws {
        let response = try decode(events: [
            event(["id": "tm:2", "url": "javascript:alert(1)"]), event(["id": "tm:3", "source": "somewhere"]), event(["id": "tm:4", "title": 5]),
            event(), event(),
        ])
        XCTAssertEqual(response.events.map(\.id), ["tm:1"])
    }

    func testBytspotEventsOpenInTheAppAndAHiddenPlaceStaysHidden() throws {
        let party = try XCTUnwrap(decode(events: [event(["id": "cmparty1", "source": "bytspot_party", "url": NSNull(), "venueName": NSNull(), "lat": NSNull(), "lng": NSNull(), "distance": NSNull()])]).events.first)
        XCTAssertEqual(party.primaryURL?.absoluteString, "bytspot://party/cmparty1")
        XCTAssertEqual(party.place, "Place shared by the host")
        XCTAssertFalse(party.hasDirections)
        let promo = try XCTUnwrap(decode(events: [event(["id": "cmpromo1", "source": "bytspot_promo", "url": NSNull()])]).events.first)
        XCTAssertEqual(promo.primaryURL?.absoluteString, "bytspot://promo/cmpromo1")
    }

    private func listed(_ id: String, _ date: String?, _ time: String = "19:00") throws -> NativeEventSummary {
        var row: [String: Any] = ["id": id, "title": "Show \(id)", "venue": "Fox Theatre", "time": time, "price": "See link",
                                  "lat": 33.7714, "lng": -84.3774, "url": "https://www.ticketmaster.com/event/\(id)"]
        if let date { row["date"] = date }
        return try XCTUnwrap(NativeTabContentStore.event(from: row))
    }

    func testAListedEventKeepsItsDateAndTicketPage() throws {
        let event = try listed("a", "2026-12-31", "21:30")
        XCTAssertEqual(event.time, "Thu, Dec 31 · 9:30 PM")
        XCTAssertEqual(event.ticketURL?.absoluteString, "https://www.ticketmaster.com/event/a")
        XCTAssertEqual(try listed("b", "2026-12-31", "TBD").time, "Thu, Dec 31")
        XCTAssertEqual(try listed("c", "TBD").time, "Date to be announced")
        XCTAssertNil(try listed("c", "TBD").day)
        XCTAssertNil(NativeEventTiming.ticketURL("javascript:alert(1)"))
        XCTAssertNil(NativeEventTiming.ticketURL("http://www.ticketmaster.com/event/1"))
        let bare = try XCTUnwrap(NativeTabContentStore.event(from: ["id": "x", "title": "Show"]))
        XCTAssertEqual(bare.price, "See link", "an unknown price is not free")
        XCTAssertEqual(bare.time, "", "an unknown day is not tonight")
    }

    func testOnlyTonightIsCalledTonight() throws {
        let evening = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-28T23:30:00Z"))
        let events = [try listed("past", "2026-12-27"), try listed("tonight", "2026-12-28"), try listed("nye", "2026-12-31", "21:00"), try listed("undated", "TBD")]
        let shown = NativeEventTiming.upcoming(events, now: evening, limit: 6)
        XCTAssertEqual(shown.map(\.id), ["tonight", "nye"])
        XCTAssertEqual(shown.map { NativeEventTiming.when($0, now: evening) }, ["Tonight · 7 PM", "Thu, Dec 31 · 9 PM"])
        // 1:30 AM in Atlanta is still the same night.
        XCTAssertTrue(NativeEventTiming.isTonight(shown[0], now: evening.addingTimeInterval(7 * 3600)))

        func title(_ list: [NativeEventSummary], promos: Bool = false, music: Bool = false) -> String {
            NativeEventTiming.homeTitle(events: list, hasPromos: promos, hasMusicTonight: music, now: evening)
        }
        XCTAssertEqual(title(shown), "Tonight and coming up")
        XCTAssertEqual(title([shown[0]]), "Tonight")
        XCTAssertEqual(title([shown[1]]), "Coming up")
        XCTAssertEqual(title([shown[1]], promos: true), "Tonight and coming up")
        XCTAssertEqual(title([]), "This weekend")
        XCTAssertEqual(title([], music: true), "Tonight")
    }

    func testDiscoverEventCardsFindTheirEventAndNameTheSeller() throws {
        let events = [try listed("1", "2026-12-28"), try listed("11", "2026-12-28")]
        XCTAssertEqual(NativeEventTiming.event(forCardID: "event-11", in: events)?.id, "11")
        XCTAssertEqual(NativeEventTiming.event(forCardID: "nightlife-event-1", in: events)?.id, "1")
        XCTAssertNil(NativeEventTiming.event(forCardID: "venue-1", in: events))
        XCTAssertEqual(NativeEventTiming.seller(URL(string: "https://www.ticketmaster.com/event/1")), "Ticketmaster")
        XCTAssertEqual(NativeEventTiming.seller(URL(string: "https://www.ticketweb.com/event/1")), "TicketWeb")
        XCTAssertEqual(NativeEventTiming.seller(URL(string: "https://notticketmaster.com/event/1")), "the ticket site")
    }
}
