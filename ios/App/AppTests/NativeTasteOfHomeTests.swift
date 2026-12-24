import XCTest
@testable import App

final class NativeTasteOfHomeTests: XCTestCase {
    private func seller(_ id: String, culture: String, name: String = "Ama's Kitchen", foods: [String] = ["Chin chin"]) -> NativeFoodSeller {
        NativeFoodSeller(id: id, name: name, culture: .init(id: culture.lowercased(), name: culture),
                         items: foods.map { .init(name: $0, priceCents: 800) }, orderDays: [5, 6], noticeHours: 24,
                         area: "West End, Atlanta", photoUrl: nil, notice: nil)
    }

    private var sellers: [NativeFoodSeller] {
        [seller("gh", culture: "Ghanaian", foods: ["Shito", "Chin chin"]),
         seller("jm", culture: "Jamaican", name: "Island Bakes", foods: ["Bun and cheese", "Rum cake"])]
    }

    func testListDecodesWithoutAPhoneNumber() throws {
        let json = """
        {"id":"gh","name":"Ama","culture":{"id":"ghanaian","name":"Ghanaian"},"kind":"home","items":[{"name":"Shito","priceCents":null}],
         "orderDays":[1],"noticeHours":0,"area":"West End","photoUrl":null,"notice":"May contain allergens."}
        """
        let decoded = try JSONDecoder().decode(NativeFoodSeller.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.notice, "May contain allergens.")
        XCTAssertNil(NativeTasteOfHome.price(decoded.items[0]))
        XCTAssertFalse(Mirror(reflecting: decoded).children.contains { $0.label == "phone" })
    }

    func testSearchFindsACultureOrADish() {
        XCTAssertEqual(NativeTasteOfHome.matches("Ghanaian food near me", in: sellers).map(\.id), ["gh"])
        XCTAssertEqual(NativeTasteOfHome.matches("jamaica", in: sellers).map(\.id), ["jm"])
        XCTAssertEqual(NativeTasteOfHome.matches("rum cake", in: sellers).map(\.id), ["jm"])
        XCTAssertEqual(NativeTasteOfHome.matches("Taste of Home", in: sellers).count, 2)
    }

    func testSearchStaysQuietWhenNothingIsNamed() {
        for query in ["", "food", "food near me", "ch", "Ghanaian pizza", "parking"] {
            XCTAssertTrue(NativeTasteOfHome.matches(query, in: sellers).isEmpty, query)
        }
    }

    func testCulturesAreListedOnceByName() {
        let list = sellers + [seller("gh2", culture: "Ghanaian")]
        XCTAssertEqual(NativeTasteOfHome.cultures(in: list).map(\.name), ["Ghanaian", "Jamaican"])
    }

    func testDiscoverShowsSellersUnderFoodAndServicesOnly() {
        XCTAssertTrue(NativeTasteOfHome.showsInDiscover(rail: "eat_drink", focus: nil, sellers: sellers))
        XCTAssertTrue(NativeTasteOfHome.showsInDiscover(rail: "services", focus: nil, sellers: sellers))
        XCTAssertFalse(NativeTasteOfHome.showsInDiscover(rail: "eat_drink", focus: .coffee, sellers: sellers))
        XCTAssertFalse(NativeTasteOfHome.showsInDiscover(rail: "nightlife", focus: nil, sellers: sellers))
        XCTAssertFalse(NativeTasteOfHome.showsInDiscover(rail: nil, focus: nil, sellers: sellers))
        XCTAssertFalse(NativeTasteOfHome.showsInDiscover(rail: "eat_drink", focus: nil, sellers: []))
    }

    func testFactsReadPlainly() {
        XCTAssertEqual(NativeTasteOfHome.price(.init(name: "x", priceCents: 800)), "from $8")
        XCTAssertEqual(NativeTasteOfHome.price(.init(name: "x", priceCents: 1205)), "from $12.05")
        XCTAssertEqual(NativeTasteOfHome.orderDays([6, 5]), "Fri, Sat")
        XCTAssertEqual(NativeTasteOfHome.orderDays(Array(1...7)), "Every day")
        XCTAssertEqual(NativeTasteOfHome.noticeNeeded(hours: 0), "No notice needed")
        XCTAssertEqual(NativeTasteOfHome.noticeNeeded(hours: 1), "1 hour ahead")
        XCTAssertEqual(NativeTasteOfHome.noticeNeeded(hours: 24), "24 hours ahead")
        XCTAssertEqual(NativeTasteOfHome.noticeNeeded(hours: 72), "3 days ahead")
    }

    func testCallUsesTheCountedRouteAndDialsTheNumber() {
        XCTAssertEqual(NativeFoodAPI.callPath, "/trpc/food.callToOrder")
        XCTAssertEqual(NativeFoodAPI.callInput(sellerID: "gh", surface: .search) as? [String: String], ["listingId": "gh", "surface": "search"])
        XCTAssertEqual(NativeTasteOfHome.dialURL("+14045550142")?.absoluteString, "tel:+14045550142")
        XCTAssertNil(NativeTasteOfHome.dialURL(""))
        XCTAssertEqual(NativeTasteOfHome.readablePhone("+14045550142"), "(404) 555-0142")
        XCTAssertEqual(NativeTasteOfHome.readablePhone("+233201234567"), "+233201234567")
    }
}
