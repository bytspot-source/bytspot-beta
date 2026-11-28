import XCTest
@testable import App

final class NativeBestTimeToGoTests: XCTestCase {
    private let summary = "Typically quieter before 5:00 PM (estimate)"
    private let recordedAt = "2026-11-06T21:00:00-05:00"

    private func payload(
        driveMinutes: Any? = NSNull(),
        preferredLeaveBy: Any? = NSNull(),
        rightNow: Any? = NSNull(),
        slots: Any? = nil,
        source: Any? = "typical",
        summary: Any? = "Typically quieter before 5:00 PM (estimate)"
    ) -> [String: Any] {
        var value: [String: Any] = [
            "slotMinutes": 30,
            "window": ["startsAt": "2026-11-06T16:00:00-05:00", "endsAt": "2026-11-06T23:00:00-05:00"],
            "preferredArrivalAt": "2026-11-06T16:00:00-05:00",
            "slots": slots ?? [[
                "arrivalAt": "2026-11-06T17:00:00-05:00", "level": 2, "label": "Active", "waitMins": 5
            ], [
                "arrivalAt": "2026-11-06T16:00:00-05:00", "level": 1, "label": "Chill", "waitMins": 0
            ]]
        ]
        if let source { value["source"] = source }
        if let summary { value["summary"] = summary }
        if let driveMinutes { value["driveMinutes"] = driveMinutes }
        if let preferredLeaveBy { value["preferredLeaveBy"] = preferredLeaveBy }
        if let rightNow { value["rightNow"] = rightNow }
        return value
    }

    private var freshNow: Date {
        ISO8601DateFormatter.partyControlDate(from: recordedAt)!.addingTimeInterval(4 * 60)
    }

    private func rightNowObject(source: String = "user_report", recordedAt: String? = nil, line: String = "Right now it's packed.") -> [String: Any] {
        var value: [String: Any] = [
            "level": 4, "label": "Packed", "source": source, "line": line
        ]
        value["recordedAt"] = recordedAt ?? self.recordedAt
        return value
    }

    func testDecodesAPresentTypicalEstimate() {
        let estimate = NativeBestTimeToGo.decode(payload())
        XCTAssertEqual(estimate?.source, "typical")
        XCTAssertEqual(estimate?.slotMinutes, 30)
        XCTAssertEqual(estimate?.summary, summary)
        XCTAssertEqual(estimate?.slots.map(\.label), ["Active", "Chill"])
        XCTAssertEqual(estimate?.chronologicalSlots.map(\.label), ["Chill", "Active"])
        XCTAssertEqual(estimate?.window?.startsAt, "2026-11-06T16:00:00-05:00")
        XCTAssertNil(estimate?.liveLine)
        XCTAssertNil(estimate?.leaveByLabel)
    }

    func testAbsentFieldDecodesToNil() {
        XCTAssertNil(NativeBestTimeToGo.decode(nil))
        XCTAssertNil(NativeBestTimeToGo.decode(NSNull()))
        XCTAssertNil(NativeBestTimeToGo.decode("Typically quieter"))
        XCTAssertNil(NativeBestTimeToGo.decode(payload(source: NSNull())))
        XCTAssertNil(NativeBestTimeToGo.decode(payload(source: "live")))
        XCTAssertNil(NativeBestTimeToGo.decode(payload(summary: "  ")))
        XCTAssertNil(NativeBestTimeToGo.decode(payload(summary: NSNull())))
    }

    func testRightNowNullStaysHidden() {
        let estimate = NativeBestTimeToGo.decode(payload(rightNow: NSNull()), now: freshNow)
        XCTAssertNil(estimate?.rightNow)
        XCTAssertNil(estimate?.liveLine)
    }

    func testRightNowPresentShowsItsLineWhenFresh() {
        let estimate = NativeBestTimeToGo.decode(payload(rightNow: rightNowObject()), now: freshNow)
        XCTAssertEqual(estimate?.rightNow?.source, "user_report")
        XCTAssertEqual(estimate?.rightNow?.level, 4)
        XCTAssertEqual(estimate?.liveLine, "Right now it's packed.")
    }

    func testRightNowHidesAStaleFutureOrNonLiveReading() {
        let stale = ISO8601DateFormatter.partyControlDate(from: recordedAt)!.addingTimeInterval(31 * 60)
        XCTAssertNil(NativeBestTimeToGo.decode(payload(rightNow: rightNowObject()), now: stale)?.rightNow)
        let future = ISO8601DateFormatter.partyControlDate(from: recordedAt)!.addingTimeInterval(-60)
        XCTAssertNil(NativeBestTimeToGo.decode(payload(rightNow: rightNowObject()), now: future)?.rightNow)
        XCTAssertNil(NativeBestTimeToGo.decode(payload(rightNow: rightNowObject(source: "typical")), now: freshNow)?.rightNow)
        XCTAssertNil(NativeBestTimeToGo.decode(payload(rightNow: rightNowObject(source: "simulation")), now: freshNow)?.rightNow)
        var missingStamp = rightNowObject()
        missingStamp.removeValue(forKey: "recordedAt")
        XCTAssertNil(NativeBestTimeToGo.decode(payload(rightNow: missingStamp), now: freshNow)?.rightNow)
    }

    func testDriveNullOmitsLeaveBy() {
        let estimate = NativeBestTimeToGo.decode(payload(driveMinutes: NSNull(), preferredLeaveBy: NSNull()))
        XCTAssertNil(estimate?.driveMinutes)
        XCTAssertNil(estimate?.preferredLeaveBy)
        XCTAssertNil(estimate?.leaveByLabel)
        let stray = NativeBestTimeToGo.decode(payload(driveMinutes: NSNull(), preferredLeaveBy: "2026-11-06T15:40:00-05:00"))
        XCTAssertNil(stray?.leaveByLabel)
        XCTAssertNil(NativeBestTimeToGo.decode(payload(driveMinutes: 181, preferredLeaveBy: "2026-11-06T15:40:00-05:00"))?.leaveByLabel)
    }

    func testKnownDriveShowsLeaveByInAtlantaTime() {
        let estimate = NativeBestTimeToGo.decode(payload(driveMinutes: 20, preferredLeaveBy: "2026-11-06T15:40:00-05:00"))
        XCTAssertEqual(estimate?.driveMinutes, 20)
        XCTAssertEqual(estimate?.leaveByLabel, "Leave by 3:40 PM")
        XCTAssertEqual(NativeBestTimeToGo.driveMinutes(fromTravel: 20 * 60), 20)
        XCTAssertNil(NativeBestTimeToGo.driveMinutes(fromTravel: 181 * 60))
    }

    func testQueryOmitsDriveAndOriginWhenUnknown() {
        let bare = NativeBestTimeToGo.queryInput(slug: "colony-square", driveMinutes: nil, originLat: nil, originLng: nil)
        XCTAssertEqual(bare?["slug"] as? String, "colony-square")
        XCTAssertNil(bare?["driveMinutes"])
        XCTAssertNil(bare?["originLat"])
        let driven = NativeBestTimeToGo.queryInput(slug: "colony-square", driveMinutes: 18, originLat: 33.7866, originLng: -84.3833)
        XCTAssertEqual(driven?["driveMinutes"] as? Int, 18)
        XCTAssertEqual(driven?["originLat"] as? Double, 33.7866)
        XCTAssertNil(NativeBestTimeToGo.queryInput(slug: " ", driveMinutes: 10, originLat: nil, originLng: nil))
        XCTAssertNil(NativeBestTimeToGo.queryInput(slug: "colony-square", driveMinutes: 200, originLat: nil, originLng: nil)?["driveMinutes"])
    }

    @MainActor
    func testVenuePayloadKeepsTheEstimateOnlyWhenPresent() {
        var present: [String: Any] = [
            "id": "venue-1", "slug": "colony-square", "name": "Colony Square",
            "lat": 33.7866, "lng": -84.3833, "category": "dining", "bestTimeToGo": payload()
        ]
        let venue = NativeTabContentStore.venue(from: present)
        XCTAssertEqual(venue?.slug, "colony-square")
        XCTAssertEqual(venue?.bestTimeToGo?.summary, summary)
        present.removeValue(forKey: "bestTimeToGo")
        let absent = NativeTabContentStore.venue(from: present)
        XCTAssertEqual(absent?.slug, "colony-square")
        XCTAssertNil(absent?.bestTimeToGo)
        present["bestTimeToGo"] = NSNull()
        XCTAssertNil(NativeTabContentStore.venue(from: present)?.bestTimeToGo)
    }

    func testPlanArrivalSummaryFollowsStopsThatAlreadyNameAVenue() throws {
        let withSlug = try stop(id: "stop-1", arriveAt: "2026-11-06T16:00:00-05:00", venueSlug: "colony-square")
        let fromItem = try stop(id: "stop-2", arriveAt: "2026-11-06T18:00:00-05:00", venueSlug: nil)
        let noArrival = try stop(id: "stop-3", arriveAt: nil, venueSlug: "other-spot")
        let items = [
            item(id: "stop-2", venueSlug: "midtown-kitchen"),
            item(id: "stop-3", venueSlug: "other-spot")
        ]
        let arrivals = NativeBestTimePlan.arrivalSlugs(stops: [withSlug, fromItem, noArrival], items: items)
        XCTAssertEqual(arrivals.map(\.itemId), ["stop-1", "stop-2"])
        XCTAssertEqual(arrivals.map(\.slug), ["colony-square", "midtown-kitchen"])
    }

    private func stop(id: String, arriveAt: String?, venueSlug: String?) throws -> NativePlanItinerary.Stop {
        var row: [String: Any] = [
            "itemId": id, "title": "Dinner", "needKind": "dining",
            "lengthMins": 90, "length": "estimated", "waitMins": 0, "hours": "unknown", "issues": []
        ]
        if let arriveAt { row["arriveAt"] = arriveAt }
        if let venueSlug { row["venueSlug"] = venueSlug }
        return try JSONDecoder().decode(NativePlanItinerary.Stop.self, from: JSONSerialization.data(withJSONObject: row))
    }

    private func item(id: String, venueSlug: String) -> NativePlan.Item {
        let row: [String: Any] = [
            "id": id, "needKind": "dining", "title": "Dinner", "capability": "details", "status": "open",
            "venueSlug": venueSlug
        ]
        let data = try! JSONSerialization.data(withJSONObject: row)
        return try! JSONDecoder().decode(NativePlan.Item.self, from: data)
    }
}
