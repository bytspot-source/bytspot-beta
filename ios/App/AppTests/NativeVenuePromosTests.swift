import XCTest
@testable import App

@MainActor
final class NativeVenuePromosTests: XCTestCase {
    private func promo(_ id: String = "p1", start: String = "2027-01-16T03:00:00.000Z", end: String = "2027-01-16T07:00:00.000Z",
                       lat: Double = 33.78, lng: Double = -84.38, action: NativeVenuePromo.Action? = nil) -> NativeVenuePromo {
        NativeVenuePromo(id: id, kind: "dj", title: "DJ Kay", details: nil, startsAt: start, endsAt: end, timeZone: "America/New_York",
                         photoUrl: nil, action: action,
                         venue: .init(id: "v1", name: "Bar One", slug: "bar-one", address: "1 Main St", lat: lat, lng: lng, category: "bar", googlePlaceId: nil))
    }

    private func at(_ iso: String) throws -> Date { try XCTUnwrap(NativePromos.date(iso)) }
    private let atlanta = NativeLocationCoordinate(latitude: 33.78, longitude: -84.38, isFallback: false)

    func testDecodesTheServerReply() throws {
        let json = """
        {"id":"p1","kind":"live_music","title":"Jazz","details":null,"startsAt":"2027-01-16T00:30:00.000Z","endsAt":"2027-01-16T03:00:00.000Z",
         "timeZone":"America/New_York","photoUrl":null,"action":{"kind":"tickets","label":"Get tickets","url":"https://tix.example/1"},
         "venue":{"id":"v1","name":"Bar One","slug":"bar-one","address":"1 Main St","lat":33.7,"lng":-84.3,"category":"bar","googlePlaceId":"g1"}}
        """
        let decoded = try JSONDecoder().decode(NativeVenuePromo.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.action?.label, "Get tickets")
        XCTAssertEqual(decoded.venueSummary.checkInVenueID, "v1")
        XCTAssertEqual(NativePromos.badge(decoded, now: try at("2027-01-15T20:00:00Z")), "Live music 7:30 PM")
    }

    func testTimesReadAtTheVenue() throws {
        XCTAssertEqual(NativePromos.when(promo(), now: try at("2027-01-15T20:00:00Z")), "Today · 10 PM–2 AM")
        XCTAssertEqual(NativePromos.when(promo(), now: try at("2027-01-16T04:00:00Z")), "On now · 10 PM–2 AM")
        XCTAssertEqual(NativePromos.when(promo(), now: try at("2027-01-10T20:00:00Z")), "Fri, Jan 15 · 10 PM–2 AM")
        XCTAssertEqual(NativePromos.badge(promo(), now: try at("2027-01-16T04:00:00Z")), "DJ now")
    }

    func testATypeAddedLaterStillReads() {
        XCTAssertEqual(NativePromos.kindLabel("event"), "Event")
        XCTAssertEqual(NativePromos.kindLabel("something_new"), "Tonight")
    }

    func testEndedAndFarPromosAreLeftOut() throws {
        let list = [promo("on"), promo("ended", end: "2027-01-16T03:30:00.000Z"), promo("far", lat: 40.7, lng: -74.0), promo("bad", end: "soon")]
        let now = try at("2027-01-16T04:00:00Z")
        XCTAssertEqual(NativePromos.current(list, now: now, near: atlanta).map(\.id), ["on"])
        let unknown = NativeLocationCoordinate(latitude: 33.78, longitude: -84.38, isFallback: true)
        XCTAssertEqual(NativePromos.current(list, now: now, near: unknown).map(\.id), ["on", "far"])
    }

    func testButtonOpensOnlyHTTPSAndKeepsPartiesInTheApp() {
        XCTAssertEqual(NativePromos.actionURL(.init(label: "x", url: "https://tix.example/1"))?.absoluteString, "https://tix.example/1")
        XCTAssertEqual(NativePromos.actionURL(.init(label: "x", url: "https://bytspot.app/party/abc"))?.absoluteString, "bytspot://party/abc")
        XCTAssertNil(NativePromos.actionURL(.init(label: "x", url: "http://tix.example/1")))
        XCTAssertNil(NativePromos.actionURL(.init(label: "x", url: "javascript:alert(1)")))
    }

    func testPromoLinksOpenThePromo() throws {
        for raw in ["bytspot://promo/cm5_a-1", "https://bytspot.app/promo/cm5_a-1?s=tv"] {
            let coordinator = NativeNavigationCoordinator()
            XCTAssertTrue(coordinator.handle(url: try XCTUnwrap(URL(string: raw))), raw)
            XCTAssertEqual(coordinator.requestedDestination, .promo(id: "cm5_a-1"), raw)
        }
        for raw in ["bytspot://promo", "https://evil.example/promo/a", "https://bytspot.app/promo/a/b", "https://bytspot.app/promo/a.b"] {
            XCTAssertNil(NativePromoRoute(url: try XCTUnwrap(URL(string: raw))), raw)
        }
        XCTAssertTrue(BytspotNativeShellView.destinationBypassesLaunchSuppression(.promo(id: "a")))
        XCTAssertTrue(NativeAuthLaunchContract.bypassesLaunchFlow(for: .promo(id: "a")))
    }

    func testAMapPinCarriesItsBadge() throws {
        let pin = try XCTUnwrap(NativeMapAnnotationPayload(id: "v1", title: "Bar One", caption: "1 Main St", latitude: 33.78, longitude: -84.38, selectedID: nil, badge: "DJ 10 PM"))
        XCTAssertEqual(pin.badge, "DJ 10 PM")
        XCTAssertEqual(pin.caption, "1 Main St")
    }

    func testAnEventNamesOnlyThePromo() throws {
        let input = NativePromos.noteInput(promoID: "p1", event: .open, surface: .map)
        XCTAssertEqual(Set(input.keys), ["events"])
        XCTAssertEqual((input["events"] as? [[String: String]]), [["promoId": "p1", "event": "open", "surface": "map"]])
    }
}
