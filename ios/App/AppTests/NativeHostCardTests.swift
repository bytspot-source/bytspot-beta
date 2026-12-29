import CoreImage
import UIKit
import XCTest
@testable import App

@MainActor
final class NativeHostCardTests: XCTestCase {
    private func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private let pageJSON = #"{"locationId":"loc_1","url":"https://api.bytspot.app/welcome/ABCD2345EFGH","title":"Peach House","welcome":"Hi","checkIn":"After 3","houseRules":"","checkOut":"","phone":"","favorites":[{"name":"Cafe","note":""}],"published":true,"views":1}"#

    // MARK: Wi-Fi

    func testAWifiCodeIsWhatAPhoneCameraExpects() {
        XCTAssertEqual(NativeWifiDetails(name: "Peach", password: "sweetpeach").code, "WIFI:T:WPA;S:Peach;P:sweetpeach;;")
        XCTAssertEqual(NativeWifiDetails(name: "A;B", password: "p:a,s\"s\\1").code, "WIFI:T:WPA;S:A\\;B;P:p\\:a\\,s\\\"s\\\\1;;")
        XCTAssertEqual(NativeWifiDetails(name: "Open").code, "WIFI:T:nopass;S:Open;;")
        XCTAssertNil(NativeWifiDetails(name: " ", password: "sweetpeach").code)
        XCTAssertNil(NativeWifiDetails(name: "Peach", password: "short").code)
        XCTAssertNil(NativeWifiDetails().problem, "nothing typed is not a mistake")
        XCTAssertNotNil(NativeWifiDetails(password: "sweetpeach").problem)
    }

    func testTheCardCarriesBothCodesOrOnlyThePage() throws {
        let link = try XCTUnwrap(URL(string: "https://api.bytspot.app/welcome/ABCD2345EFGH"))
        let both = NativeWelcomeCardImage.codes(wifi: NativeWifiDetails(name: "Peach", password: "sweetpeach"), link: link)
        XCTAssertEqual(both.map(\.value), ["WIFI:T:WPA;S:Peach;P:sweetpeach;;", link.absoluteString])
        XCTAssertEqual(NativeWelcomeCardImage.codes(wifi: NativeWifiDetails(), link: link).map(\.value), [link.absoluteString])

        let image = NativeWelcomeCardImage.render(title: "Peach House", wifi: NativeWifiDetails(name: "Peach", password: "sweetpeach"), link: link)
        XCTAssertEqual(image.size, NativeWelcomeCardImage.size)
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let read = detector.features(in: try XCTUnwrap(CIImage(image: image))).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        XCTAssertEqual(Set(read), Set(both.map(\.value)), "both printed codes scan")
    }

    // MARK: Page

    func testAPageDraftSendsOnlyThePage() throws {
        let place = NativeHostProfile.Place(id: "loc_1", label: "Peach House", phone: "4045550123")
        var draft = NativeWelcomeDraft(place: place)
        XCTAssertEqual([draft.title, draft.phone], ["Peach House", "4045550123"])
        draft.title = " Peach House "
        draft.favorites = [NativeWelcomeFavorite(name: " Cafe ", note: "Good"), NativeWelcomeFavorite()]
        XCTAssertNil(draft.problem)
        let body = draft.jsonObject()
        XCTAssertEqual(Set(body.keys), ["locationId", "title", "welcome", "checkIn", "houseRules", "checkOut", "phone", "favorites", "published"])
        XCTAssertEqual(body["title"] as? String, "Peach House")
        XCTAssertEqual(body["favorites"] as? [[String: String]], [["name": "Cafe", "note": "Good"]])
        draft.favorites = [NativeWelcomeFavorite(name: "", note: "Good")]
        XCTAssertNotNil(draft.problem)
        draft.title = " "
        XCTAssertEqual(draft.problem, "Give the page a name.")
    }

    func testAPlaceSaysWhetherGuestsCanOpenItsPage() throws {
        let page = try decode(NativeWelcomePage.self, pageJSON)
        XCTAssertEqual(NativeWelcomeDraft(page: page).favorites.map(\.name), ["Cafe"])
        XCTAssertEqual(page.viewsLine, "Opened 1 time")
        XCTAssertNotNil(page.link)
        XCTAssertNil(try decode(NativeWelcomePage.self, pageJSON.replacingOccurrences(of: "api.bytspot.app", with: "evil.example")).link)
        XCTAssertEqual(NativeWelcomePages(pages: [page], approved: true).statusLine(for: "loc_1"), "On")
        XCTAssertEqual(NativeWelcomePages(pages: [page], approved: false).statusLine(for: "loc_1"), "Waiting for Bytspot's approval")
        XCTAssertEqual(NativeWelcomePages(pages: [page], approved: true).statusLine(for: "loc_2"), "No page yet")
        let off = try decode(NativeWelcomePage.self, pageJSON.replacingOccurrences(of: #""published":true"#, with: #""published":false"#))
        XCTAssertEqual(NativeWelcomePages(pages: [off], approved: true).statusLine(for: "loc_1"), "Off")
    }

    // MARK: Card

    func testOnlyAPlaceToStayGetsTheCard() throws {
        func profile(_ kind: String, _ payout: String = "") throws -> NativeHostProfile {
            try decode(NativeHostProfile.self, #"{"state":"PENDING","extraBookableTypes":[],"locations":[{"id":"loc_1","label":"Peach","kind":"fixed","lat":33.7,"lng":-84.3}]\#(kind)\#(payout)}"#)
        }
        XCTAssertTrue(try profile("").showsHostCard)
        XCTAssertTrue(try profile(#","businessKind":"hotel""#).showsHostCard)
        XCTAssertFalse(try profile(#","businessKind":"restaurant""#).showsHostCard)
        XCTAssertEqual(try profile("").payoutAction, "Set up payouts")
        XCTAssertEqual(try profile("", #","payout":{"reference":"r","status":"pending"}"#).payoutAction, "Continue on Stripe")
        let on = try profile("", #","payout":{"reference":"r","status":"active","last4":"4242"}"#)
        XCTAssertNil(on.payoutAction)
        XCTAssertEqual(on.payoutLine, "Payouts are on, to the account ending 4242.")
    }

    func testAnItemIsReadyOnceItIsOnAndSecured() {
        func item(_ state: String, _ secured: Bool) -> NativeBusinessBand {
            NativeBusinessBand(id: state + "\(secured)", serial: "BYT424-0301", form: "epoxy", state: state, place: nil, secured: secured)
        }
        XCTAssertEqual(NativeBusinessBand.countLine([item("assigned", false), item("active", false), item("active", true), item("lost", true)]), "3 assigned · 1 ready")
        XCTAssertEqual(NativeBusinessBand.countLine([item("lost", true)]), "Bytspot hasn't assigned you any yet.")
        let tag = NativeVendorAPI.activation(band: "L", form: .tag, placeID: "loc_1")
        XCTAssertEqual(tag as? [String: String], ["band": "L", "form": "epoxy", "locationId": "loc_1"])
        XCTAssertEqual(NativeVendorAPI.activation(band: "L", form: .band, placeID: "loc_1")["tier"] as? String, "green")
    }

    // MARK: Tap

    func testOnlyATappedChipAsksForAWelcomePage() throws {
        func url(_ raw: String) throws -> URL { try XCTUnwrap(URL(string: raw)) }
        XCTAssertTrue(NativeTagWelcome.isTap(try url("https://bytspot.app/BYT424-0301?picc_data=AA&cmac=BB")))
        XCTAssertFalse(NativeTagWelcome.isTap(try url("https://bytspot.app/BYT424-0301")))
        XCTAssertFalse(NativeTagWelcome.isTap(try url("https://bytspot.app/BYT424-0301?picc_data=AA")))
        let good = Data(#"{"title":"Peach House","url":"https://api.bytspot.app/welcome/A"}"#.utf8)
        XCTAssertEqual(NativeTagWelcome.parse(status: 200, data: good)?.title, "Peach House")
        XCTAssertNil(NativeTagWelcome.parse(status: 404, data: good))
        XCTAssertNil(NativeTagWelcome.parse(status: 200, data: Data(#"{"title":"P","url":"https://evil.example/A"}"#.utf8)))
    }

    func testStripeReturnsToTheBusinessPanel() throws {
        let coordinator = NativeNavigationCoordinator()
        XCTAssertTrue(coordinator.handle(url: try XCTUnwrap(URL(string: "bytspot://payouts/business"))))
        XCTAssertEqual(coordinator.requestedProfilePanel, .business)
    }

    // MARK: Sign-in

    private func signedInStore() -> NativeVendorSignInStore {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HostCardURLProtocol.self]
        let store = NativeVendorSignInStore()
        store.api = NativeVendorAPI(client: BytspotAPIClient(urlSession: URLSession(configuration: configuration)))
        store.phase = .signedIn(VendorBusiness(accessToken: "old", seller: VendorSeller(id: "sel_1", legalName: "Peach", state: "PENDING"), sendsSellerHeader: true))
        return store
    }

    func testALapsedTokenIsRenewedOnceAndTheRequestGoesThrough() async throws {
        let answer = pageJSON
        HostCardURLProtocol.reset { path, token in
            if path == NativeVendorAPI.refreshPath { return (200, #"{"accessToken":"new","expiresInSecs":900}"#) }
            return token == "Bearer new" ? (200, #"{"approved":true,"pages":[\#(answer)]}"#) : (401, "{}")
        }
        let store = signedInStore()
        async let first = store.call { try await $0.welcomePages() }
        async let second = store.call { try await $0.welcomePages() }
        let pages = try await [first, second]
        XCTAssertEqual(pages.map(\.pages.count), [1, 1])
        XCTAssertEqual(HostCardURLProtocol.count(NativeVendorAPI.refreshPath), 1, "a second use of the cookie would end the sign-in")
        XCTAssertTrue(store.isSignedIn)
    }

    func testAnEndedSignInKeepsWhatTheHostTyped() async {
        HostCardURLProtocol.reset { _, _ in (401, "{}") }
        let store = signedInStore()
        store.drafts["loc_1"] = NativeWelcomeDraft(place: .init(id: "loc_1", label: "Peach", phone: nil))
        do {
            _ = try await store.call { try await $0.welcomePages() }
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? SecureBandError, .signedOut)
        }
        XCTAssertFalse(store.isSignedIn)
        XCTAssertNotNil(store.drafts["loc_1"])
    }

    func testARefusalShowsTheServersWordsAndADropAsksToRetry() {
        XCTAssertThrowsError(try NativeVendorAPI.accepted(status: 409, data: Data(#"{"blockers":["That phone number does not look right"]}"#.utf8))) {
            XCTAssertEqual(NativeHostCardCopy.message(for: $0), "That phone number does not look right")
        }
        XCTAssertThrowsError(try NativeVendorAPI.accepted(status: 500, data: Data())) { XCTAssertEqual(NativeHostCardCopy.message(for: $0), NativeHostCardCopy.offline) }
        XCTAssertEqual(NativeHostCardCopy.message(for: URLError(.notConnectedToInternet)), NativeHostCardCopy.offline)
    }
}

private final class HostCardURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var answer: (String, String?) -> (Int, String) = { _, _ in (500, "") }
    private static var paths: [String] = []

    static func reset(_ answer: @escaping (String, String?) -> (Int, String)) {
        lock.lock(); defer { lock.unlock() }
        self.answer = answer
        paths = []
    }

    static func count(_ path: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return paths.filter { $0 == path }.count
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.lock()
        Self.paths.append(url.path)
        let (status, body) = Self.answer(url.path, request.value(forHTTPHeaderField: "Authorization"))
        Self.lock.unlock()
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
