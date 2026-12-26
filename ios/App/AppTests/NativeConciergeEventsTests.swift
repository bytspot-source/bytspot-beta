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
}
