import XCTest
@testable import App

@MainActor
final class NativeDiscoverAddToPlanTests: XCTestCase {
    private func offering(capability: String = "request", sourceKind: NativePlanBookableSelection.SourceKind = .coffeeSpot) -> NativePlanBookableOffering {
        .init(id: "display-only-id", sourceKind: sourceKind, sourceId: "canonical-source",
              category: "events", title: "An offering", subtitle: nil, capability: capability)
    }

    private func plan(id: String = "plan", creator: String = "member", lifecycle: String = "proposed",
                      state: String = "proposed", items: [NativePlan.Item] = [], canDelete: Bool? = nil) -> NativePlan {
        .init(id: id, title: "A Plan", intent: "Explore", creatorUserId: creator, startsAt: nil,
              endsAt: nil, areaLabel: nil, partySize: nil, needs: ["events"], lifecycle: lifecycle,
              state: state, readiness: .init(going: 1, maybe: 0, pending: 0, declined: 0, total: 1),
              openNeeds: ["events"], participants: [], items: items, canDelete: canDelete, joinToken: nil)
    }

    private func model(offering: NativePlanBookableOffering? = nil) -> NativeDiscoverAddToPlanModel {
        let model = NativeDiscoverAddToPlanModel(selection: .init(title: "A place", needKind: "events", offering: offering))
        model.bind(userID: "member")
        return model
    }

    func testReferencePayloadHasOnlyTheActualAttachFields() {
        let selection = NativeDiscoverPlanSelection(title: "  A place  ", needKind: " events ")
        let request = selection.addRequest(planID: "plan")
        XCTAssertEqual(request.path, "/trpc/plans.attach")
        XCTAssertEqual(request.input as? [String: String], ["planId": "plan", "title": "A place", "needKind": "events"])
        XCTAssertNil(request.input["supplyRef"])
        XCTAssertNil(request.input["capability"])
        XCTAssertNil(request.input["metadata"])
        XCTAssertNil(request.input["idempotencyKey"])
        XCTAssertTrue(selection.isValid)
    }

    func testEveryKnownOfferingCapabilityUsesCanonicalSourceIdentity() {
        for capability in ["details", "book", "request", "redirect"] {
            for sourceKind in [NativePlanBookableSelection.SourceKind.party, .coffeeSpot] {
                let selection = NativeDiscoverPlanSelection(title: "A card", needKind: "events",
                                                           offering: offering(capability: capability, sourceKind: sourceKind))
                let request = selection.addRequest(planID: "plan")
                XCTAssertEqual(request.path, "/trpc/plans.addBookables")
                XCTAssertEqual(Set(request.input.keys), ["planId", "bookableSelections"])
                XCTAssertEqual(request.input["bookableSelections"] as? [[String: String]],
                               [["sourceKind": sourceKind.rawValue, "sourceId": "canonical-source"]])
            }
        }
    }

    func testListedCatalogDecodesAlongsideLegacyBookablesAndWritesOnlySourceIDs() throws {
        let payload = Data(#"{"offerings":[{"id":"listedPlace:v","sourceKind":"listedPlace","sourceId":"v","category":"stay","title":"The Inn","subtitle":"Market Street","bookingProviderLabel":"Booking.com","coverURL":"https://example.com/inn.jpg","capability":"details"},{"id":"party:v","sourceKind":"party","sourceId":"v","category":"events","title":"Gathering","capability":"book"}]}"#.utf8)
        let rows = try JSONDecoder().decode(NativePlanBookables.self, from: payload).offerings
        XCTAssertEqual(rows.map(\.selection.id), ["listedPlace:v", "party:v"])
        XCTAssertEqual(rows[0].listedStopMetadata, "Stay · Booking.com")
        XCTAssertEqual(rows[0].subtitle, "Market Street")
        XCTAssertEqual(rows[0].coverURL?.host, "example.com")
        XCTAssertNil(rows[1].bookingProviderLabel)
        let parent = NativePlanBookableDraft()
        var staged = parent
        staged.toggle(rows[0])
        XCTAssertTrue(parent.selections.isEmpty)
        let create = NativePlanContract.createRequest(idempotencyKey: "create", title: "Trip", intent: "Explore",
                                                      startsAt: nil, partySize: nil, needs: [], bookableSelections: staged.selections)
        XCTAssertEqual(create.path, "/trpc/plans.createWithBookables")
        let expected = [["sourceKind": "listedPlace", "sourceId": "v"]]
        XCTAssertEqual(create.input["bookableSelections"] as? [[String: String]], expected)
        XCTAssertEqual(NativePlanContract.addRequest(planID: "p", selections: staged.selections).input["bookableSelections"] as? [[String: String]], expected)
    }

    func testListedBrowseHasNoInventedOriginAndSortsOnlyMeasuredDistances() throws {
        let all = NativePlanListedStopQuery(query: "  ", category: .all, origin: nil)
        XCTAssertEqual(all.input["category"] as? String, "all")
        XCTAssertEqual(all.input["includePlaces"] as? Bool, true, "1.1.29 asks for Google places; older apps never do")
        XCTAssertEqual(Set(all.input.keys), ["category", "includePlaces"])
        XCTAssertEqual(Set(NativePlanListedCategory.allCases.map(\.rawValue)), ["all", "dining", "stay", "coffee", "parking", "nightlife"])
        let origin = try XCTUnwrap(NativePlanPlace(label: "Plan", latitude: 42, longitude: -83))
        let near = NativePlanListedStopQuery(query: "  Market Street\n", category: .stay, origin: origin)
        XCTAssertEqual(near.input["latitude"] as? Double, 42)
        XCTAssertEqual(near.input["longitude"] as? Double, -83)
        XCTAssertEqual(near.input["query"] as? String, "Market Street")
        XCTAssertEqual(near.input["category"] as? String, "stay")
        func row(_ id: String, _ lat: Double?, _ lng: Double?) -> NativePlanBookableOffering {
            .init(id: "listedPlace:\(id)", sourceKind: .listedPlace, sourceId: id, category: "stay", title: "Inn", subtitle: nil,
                  capability: "details", latitude: lat, longitude: lng)
        }
        let rows = [row("no-longitude", 42, nil), row("far", 37, -122), row("here", 42, -83), row("invalid", 0, 0)]
        XCTAssertNil(all.miles(to: rows[2]))
        XCTAssertEqual(all.ordered(rows), rows)
        XCTAssertNil(near.miles(to: rows[0])); XCTAssertNil(near.miles(to: rows[3]))
        XCTAssertEqual(near.ordered(rows).map(\.sourceId), ["here", "far", "no-longitude", "invalid"])
        XCTAssertTrue(near.isFar(rows[1]), "California is not near a Michigan Plan, even for a stay")
        XCTAssertFalse(near.isFar(rows[2]))
        XCTAssertFalse(near.isFar(rows[0]), "an unmeasured place is never called far")
        XCTAssertFalse(all.isFar(rows[1]), "without a Plan location nothing is far")
        XCTAssertEqual(NativePlanListedStopQuery.radiusMiles(for: .stay), 50)
        XCTAssertEqual(NativePlanListedStopQuery.radiusMiles(for: .coffee), 25)
    }

    func testGooglePlaceStopsUseTheirPlaceIDAndFarStopsSaySo() throws {
        var discovered = NativePlan.Item(id: "d", needKind: "dining", title: "Lucian", partyId: nil, coffeeReservationId: nil,
                                         capability: "details", status: "available", reservation: nil)
        discovered.placeId = "ChIJ_new"
        XCTAssertEqual(NativePlanDisplay.selectedSourceIDs(in: [discovered]), ["googlePlace:ChIJ_new"],
                       "a place added from Discover reads as already in the plan")
        let place = NativePlanBookableOffering(id: "googlePlace:ChIJ_new", sourceKind: .googlePlace, sourceId: "ChIJ_new", category: "dining",
                                               title: "Lucian", subtitle: "Columbus, OH", capability: "details", latitude: 39.96, longitude: -83)
        XCTAssertEqual(place.listedStopMetadata, "Dinner")
        XCTAssertEqual(NativePlanContract.addRequest(planID: "p", selections: [place.selection]).input["bookableSelections"] as? [[String: String]],
                       [["sourceKind": "googlePlace", "sourceId": "ChIJ_new"]])
        let columbus = try XCTUnwrap(NativePlanPlace(label: "Columbus, OH", latitude: 39.96, longitude: -83))
        let atlanta = NativePlanBookableOffering(id: "listedPlace:v", sourceKind: .listedPlace, sourceId: "v", category: "dining",
                                                 title: "Atlanta Grill", subtitle: nil, capability: "details", latitude: 33.7866, longitude: -84.3833)
        XCTAssertEqual(NativePlanDisplay.farStopNote(atlanta, from: columbus), "About 433 mi from Columbus, OH")
        XCTAssertNil(NativePlanDisplay.farStopNote(place, from: columbus))
        XCTAssertNil(NativePlanDisplay.farStopNote(atlanta, from: nil))
        let nearMe = try XCTUnwrap(NativePlanPlace(label: "", latitude: 39.96, longitude: -83))
        XCTAssertEqual(NativePlanDisplay.farStopNote(atlanta, from: nearMe), "About 433 mi from your plan’s location")
        XCTAssertEqual(NativePlanRailTile.eatDrink.stopCategory, .dining)
        XCTAssertEqual(NativePlanRailTile.stay.stopCategory, .stay)
        XCTAssertEqual(NativePlanRailTile.move.stopCategory, .parking)
        XCTAssertNil(NativePlanRailTile.wellness.stopCategory)
    }

    func testStopSearchShowsAPlaceOnceAndKeepsAGoogleOutageApartFromEmpty() {
        func row(_ kind: NativePlanBookableSelection.SourceKind, _ id: String) -> NativePlanBookableOffering {
            .init(id: "\(kind.rawValue):\(id)", sourceKind: kind, sourceId: id, category: "dining", title: id, subtitle: nil, capability: "details")
        }
        var load = NativePlanBookableLoadState()
        let stale = load.begin()
        let current = load.begin()
        load.finish(results: .init(listed: [row(.listedPlace, "old")]), generation: stale)
        XCTAssertTrue(load.isLoading)
        load.finish(results: .init(listed: [row(.listedPlace, "v")], places: [row(.googlePlace, "g"), row(.googlePlace, "g")],
                                   scope: .nearby, radiusMiles: 25), generation: current)
        XCTAssertEqual(load.offerings.map(\.sourceId), ["v"])
        XCTAssertEqual(load.places.map(\.sourceId), ["g"])
        XCTAssertEqual(load.scope, .nearby)
        XCTAssertFalse(load.placesUnavailable)
        let next = load.begin()
        XCTAssertTrue(load.places.isEmpty)
        load.finish(results: .init(scope: .nearby, placesUnavailable: true), generation: next)
        XCTAssertTrue(load.placesUnavailable)
        XCTAssertFalse(load.failed, "Google being down is not the listing failing")
    }

    func testListedStopsGetsTheCatalogAndDoesNotTurnMalformedDataIntoEmptySupply() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ListedStopsProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let base = try XCTUnwrap(URL(string: "https://example.test"))
        let api = NativePlanAPI(client: BytspotAPIClient(baseURL: base, urlSession: session))
        let found = try await api.stopSearch(.init(query: "Old Town", category: .dining, origin: nil))
        XCTAssertEqual(found.listed.map(\.selection.id), ["listedPlace:v"])
        XCTAssertNil(found.listed.first?.bookingProviderLabel)
        XCTAssertEqual(found.scope, .search)
        XCTAssertNil(found.radiusMiles, "a typed search is not limited by distance")
        let empty = try await api.stopSearch(.init(query: "empty", category: .dining, origin: nil))
        XCTAssertTrue(empty.listed.isEmpty)
        XCTAssertEqual(empty.scope, .search, "an older server's answer claims nothing about nearness")
        let more = try await api.stopSearch(.init(query: "with places", category: .dining, origin: nil))
        XCTAssertEqual(more.places.map(\.selection.id), ["googlePlace:ChIJ_new"])
        XCTAssertEqual(more.places.first?.subtitle, "Columbus, OH")
        let down = try await api.stopSearch(.init(query: "places down", category: .dining, origin: nil))
        XCTAssertTrue(down.placesUnavailable)
        XCTAssertEqual(down.listed.count, 1)
        let columbus = try XCTUnwrap(NativePlanPlace(label: "Columbus, OH", latitude: 39.96, longitude: -83))
        let near = try await api.stopSearch(.init(query: "", category: .dining, origin: columbus))
        XCTAssertEqual(near.scope, .nearby)
        XCTAssertEqual(near.radiusMiles, 25)
        XCTAssertTrue(near.listed.isEmpty)
        XCTAssertEqual(near.places.count, 1)
        for query in ["bad envelope", "wrong identity", "listing as place"] {
            do {
                _ = try await api.stopSearch(.init(query: query, category: .dining, origin: nil))
                XCTFail("Malformed data should offer Retry, not an empty or selectable row")
            } catch { /* Expected. */ }
        }
    }

    func testSavedStopLostReplyReconcilesEveryFrozenSourceBeforeRetrying() async throws {
        let api = DiscoverPlanAPIStub()
        api.currentPlan = plan()
        let model = NativePlanStopSubmission()
        let selections = ["one", "two"].map { NativePlanBookableSelection(sourceKind: .listedPlace, sourceId: $0) }
        api.failAdd = true
        let first = await model.save(planID: "plan", userID: "member", selections: selections, api: api) { true }
        XCTAssertFalse(first); XCTAssertFalse(model.allowsEdits)
        XCTAssertEqual(api.writes.map(\.path), ["/trpc/plans.addBookables"])
        let wrongAccount = await model.save(planID: "plan", userID: "other", selections: [], api: api) { true }
        XCTAssertFalse(wrongAccount); XCTAssertEqual(api.getCount, 2)
        let attached = selections.map { selection in
            NativePlan.Item(id: selection.sourceId, needKind: "stay", title: "Inn", partyId: nil, coffeeReservationId: nil,
                            selectionKey: selection.id, capability: "details", status: "available", reservation: nil)
        }
        // One stop present is not success; a replay must keep both original IDs.
        api.currentPlan = plan(items: [attached[0]])
        let partial = await model.save(planID: "plan", userID: "member", selections: [], api: api) { true }
        XCTAssertFalse(partial)
        XCTAssertEqual(api.writes.count, 2)
        XCTAssertEqual(try canonical(api.writes[0]), try canonical(api.writes[1]))
        api.currentPlan = plan(items: attached)
        let complete = await model.save(planID: "plan", userID: "member", selections: [], api: api) { true }
        XCTAssertTrue(complete); XCTAssertEqual(api.writes.count, 2)
    }

    func testSavedStopAcknowledgementIsNotProofOfTheRequestedActiveSources() async {
        let selection = NativePlanBookableSelection(sourceKind: .listedPlace, sourceId: "inn")
        func item(_ id: String, _ key: String?, _ status: String) -> NativePlan.Item {
            .init(id: id, needKind: "stay", title: "Inn", partyId: nil, coffeeReservationId: nil,
                  selectionKey: key, capability: "details", status: status, reservation: nil)
        }
        let cancelled = item("item", selection.id, "cancelled")
        let active = item("live", selection.id, "available")
        // Even the exact returned item ID is not proof if its source or status is wrong.
        for notConfirmed in [[cancelled], [item("item", nil, "available")], [active, active], []] {
            let api = DiscoverPlanAPIStub()
            let model = NativePlanStopSubmission()
            api.currentPlan = plan()
            api.onAdd = { api.currentPlan = self.plan(items: notConfirmed) }
            let first = await model.save(planID: "plan", userID: "member", selections: [selection], api: api) { true }
            XCTAssertFalse(first); XCTAssertFalse(model.allowsEdits); XCTAssertNotNil(model.message)
            XCTAssertEqual(api.getCount, 2)
            // A delayed read now shows exactly one active source. No second write is needed.
            api.currentPlan = plan(items: [cancelled, active])
            let verified = await model.save(planID: "plan", userID: "member", selections: [], api: api) { true }
            XCTAssertTrue(verified); XCTAssertEqual(api.writes.count, 1)
        }
    }

    func testLostReplyCanBeConfirmedByTheImmediateReadButAReadRefusalNeverUnfreezes() async {
        let selection = NativePlanBookableSelection(sourceKind: .listedPlace, sourceId: "inn")
        let active = NativePlan.Item(id: "item", needKind: "stay", title: "Inn", partyId: nil, coffeeReservationId: nil,
                                     selectionKey: selection.id, capability: "details", status: "available", reservation: nil)
        for readFails in [false, true] {
            let api = DiscoverPlanAPIStub()
            let model = NativePlanStopSubmission()
            api.currentPlan = plan()
            api.failAdd = true
            api.onAdd = {
                api.currentPlan = self.plan(items: [active])
                if readFails { api.getError = BytspotAPIClient.APIError.server(status: 404, body: "") }
            }
            let saved = await model.save(planID: "plan", userID: "member", selections: [selection], api: api) { true }
            XCTAssertEqual(saved, !readFails); XCTAssertEqual(model.allowsEdits, !readFails)
            api.getError = nil
            let checked = await model.save(planID: "plan", userID: "member", selections: [selection], api: api) { true }
            XCTAssertTrue(checked); XCTAssertEqual(api.writes.count, 1)
        }
    }

    func testExplicitRefusalAllowsEditingOnlyBeforeAnyLostReply() async {
        let selection = NativePlanBookableSelection(sourceKind: .listedPlace, sourceId: "removed")
        let api = DiscoverPlanAPIStub()
        api.currentPlan = plan()
        let model = NativePlanStopSubmission()
        api.addError = BytspotAPIClient.APIError.server(status: 404, body: "")
        let refused = await model.save(planID: "plan", userID: "member", selections: [selection], api: api) { true }
        XCTAssertFalse(refused); XCTAssertTrue(model.allowsEdits)
        api.addError = URLError(.timedOut)
        let unknown = await model.save(planID: "plan", userID: "member", selections: [selection], api: api) { true }
        XCTAssertFalse(unknown); XCTAssertFalse(model.allowsEdits)
        api.addError = BytspotAPIClient.APIError.server(status: 404, body: "")
        let replay = await model.save(planID: "plan", userID: "member", selections: [], api: api) { true }
        XCTAssertFalse(replay); XCTAssertFalse(model.allowsEdits)
    }

    func testSavedStopDeclinesStaleOrConflictingPreflightWithoutSending() async {
        let api = DiscoverPlanAPIStub()
        let model = NativePlanStopSubmission()
        let selection = NativePlanBookableSelection(sourceKind: .listedPlace, sourceId: "one")
        api.currentPlan = plan()
        var current = true
        api.onGet = { current = false }
        let stale = await model.save(planID: "plan", userID: "member", selections: [selection], api: api) { current }
        XCTAssertFalse(stale); XCTAssertTrue(model.allowsEdits)
        api.onGet = nil
        let item = NativePlan.Item(id: "history", needKind: "stay", title: "Inn", partyId: nil, coffeeReservationId: nil,
                                   selectionKey: selection.id, capability: "details", status: "cancelled", reservation: nil)
        api.currentPlan = plan(items: [item])
        let conflict = await model.save(planID: "plan", userID: "member", selections: [selection], api: api) { true }
        XCTAssertFalse(conflict); XCTAssertTrue(model.allowsEdits)
        XCTAssertTrue(api.writes.isEmpty)
    }

    func testSelectionPresentationIdentityNeverTravelsToTheAPI() {
        let selection = NativeDiscoverPlanSelection(title: "Museum", needKind: "culture")
        XCTAssertEqual(selection.id, selection.id)
        XCTAssertNotEqual(selection.id, NativeDiscoverPlanSelection(title: "Museum", needKind: "culture").id)
        XCTAssertNil(selection.addRequest(planID: "plan").input["id"])
        XCTAssertNil(selection.offering)
    }

    func testCreatePreservesDiscoverNeedAndOmitsInventedScheduling() {
        let selection = NativeDiscoverPlanSelection(title: "Museum", needKind: "culture")
        let request = selection.createRequest(idempotencyKey: "create-key")
        XCTAssertEqual(request.path, "/trpc/plans.create")
        XCTAssertEqual(request.input["needs"] as? [String], ["culture"])
        XCTAssertEqual(request.input["idempotencyKey"] as? String, "create-key")
        XCTAssertEqual(request.input["title"] as? String, "Museum")
        XCTAssertEqual(Set(request.input.keys), ["title", "intent", "needs", "idempotencyKey"])
        let bookable = NativeDiscoverPlanSelection(title: "An offering", needKind: "events", offering: offering())
        XCTAssertEqual(bookable.createRequest(idempotencyKey: "key").path, "/trpc/plans.createWithBookables")
    }

    func testInputLimitsUseUTF16AndDoNotInventFallbackCategories() {
        XCTAssertFalse(NativeDiscoverPlanSelection(title: " ", needKind: "events").isValid)
        XCTAssertFalse(NativeDiscoverPlanSelection(title: "Place", needKind: " ").isValid)
        XCTAssertFalse(NativeDiscoverPlanSelection(title: "Place", needKind: String(repeating: "x", count: 41)).isValid)
        XCTAssertFalse(NativeDiscoverPlanSelection(title: String(repeating: "😀", count: 61), needKind: "events").isValid)
        let selection = NativeDiscoverPlanSelection(title: String(repeating: "😀", count: 60), needKind: "events")
        XCTAssertTrue(selection.isValid)
        XCTAssertEqual((selection.createRequest(idempotencyKey: "key").input["title"] as? String)?.utf16.count, 80)
    }

    func testOpenSelectCancelAndLoadNeverWrite() async {
        let api = DiscoverPlanAPIStub()
        api.rows = [plan()]
        let model = model()
        await model.load(api: api, userID: "member", isCurrent: { true })
        model.destination = .existing(id: "plan", title: "A Plan")
        model.invalidate()
        XCTAssertEqual(api.writes.count, 0)
        XCTAssertEqual(api.getCount, 0)
    }

    func testListOnlyIncludesCreatorOwnedEditablePlansAndFailsClosedForUnknownLifecycle() async {
        let api = DiscoverPlanAPIStub()
        api.rows = [plan(), plan(id: "guest", creator: "someone-else"),
                    plan(id: "expired", state: "expired"), plan(id: "cancelled", lifecycle: "cancelled"),
                    plan(id: "completed", lifecycle: "confirmed", state: "completed"),
                    plan(id: "unknown", lifecycle: "future"),
                    plan(id: "active", lifecycle: "confirmed", state: "active")]
        let model = model()
        await model.load(api: api, userID: "member", isCurrent: { true })
        XCTAssertEqual(model.plans.map(\.id), ["plan", "active"])
        XCTAssertFalse(NativeDiscoverAddToPlanModel.isEditable(plan(), userID: nil))
    }

    func testLoadFailureCanRetryWithoutWriting() async {
        let api = DiscoverPlanAPIStub()
        api.failList = true
        let model = model()
        await model.load(api: api, userID: "member", isCurrent: { true })
        XCTAssertTrue(model.loadFailed)
        api.failList = false
        api.rows = [plan()]
        await model.load(api: api, userID: "member", isCurrent: { true })
        XCTAssertFalse(model.loadFailed)
        XCTAssertEqual(model.plans.count, 1)
        XCTAssertTrue(api.writes.isEmpty)
    }

    func testGuestOrStaleUserCannotWriteEvenWithSelectedDestination() async {
        let api = DiscoverPlanAPIStub()
        let model = model()
        model.destination = .newPlan
        let staleResult = await model.save(api: api, userID: "member", isCurrent: { false })
        let otherResult = await model.save(api: api, userID: "other-member", isCurrent: { true })
        XCTAssertNil(staleResult)
        XCTAssertNil(otherResult)
        XCTAssertTrue(api.writes.isEmpty)
    }

    func testOwnershipIsRevalidatedBeforeAttach() async {
        let api = DiscoverPlanAPIStub()
        api.currentPlan = plan(creator: "other-member")
        let model = model()
        model.destination = .existing(id: "plan", title: "A Plan")
        let result = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertNil(result)
        XCTAssertTrue(api.writes.isEmpty)
        XCTAssertNotNil(model.errorMessage)
    }

    func testUserChangeDuringPreflightPreventsAnyAttachment() async {
        let api = DiscoverPlanAPIStub()
        api.currentPlan = plan()
        let model = model()
        model.destination = .existing(id: "plan", title: "A Plan")
        api.onGet = { model.bind(userID: "other-member") }
        let result = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertNil(result)
        XCTAssertTrue(api.writes.isEmpty)
        XCTAssertNil(model.destination)
        XCTAssertNil(model.errorMessage)
    }

    func testStaleListResponseCannotReplaceNewUsersPlans() async {
        let api = DiscoverPlanAPIStub()
        api.rows = [plan()]
        let model = model()
        api.onList = { model.bind(userID: "other-member") }
        await model.load(api: api, userID: "member", isCurrent: { true })
        XCTAssertTrue(model.plans.isEmpty)
    }

    func testAmbiguousReferenceAttachIsNeverRepeated() async {
        let api = DiscoverPlanAPIStub()
        api.currentPlan = plan()
        api.failAttach = true
        let model = model()
        model.destination = .existing(id: "plan", title: "A Plan")
        let first = await model.save(api: api, userID: "member", isCurrent: { true })
        let second = await model.save(api: api, userID: "member", isCurrent: { true })
        model.invalidate() // Credential refresh must not reset the at-most-once latch.
        let third = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertNil(first); XCTAssertNil(second); XCTAssertNil(third)
        XCTAssertEqual(api.writes.map(\.path), ["/trpc/plans.attach"])
        XCTAssertTrue(model.referenceAttachStarted)
        XCTAssertFalse(model.canSubmit)
        XCTAssertTrue(model.errorMessage?.contains("may have been added") == true)
    }

    func testFailedPreflightCanRetryBecauseReferenceWasNotSent() async {
        let api = DiscoverPlanAPIStub()
        api.failGet = true
        let model = model()
        model.destination = .existing(id: "plan", title: "A Plan")
        let first = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertNil(first)
        XCTAssertTrue(model.canSubmit)
        XCTAssertFalse(model.referenceAttachStarted)
        api.failGet = false
        api.currentPlan = plan()
        let second = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertEqual(second, "plan")
        XCTAssertEqual(api.writes.map(\.path), ["/trpc/plans.attach"])
    }

    func testBookableRetryKeepsTheFrozenDestinationAndSourcePayload() async throws {
        let api = DiscoverPlanAPIStub()
        api.currentPlan = plan()
        api.failAdd = true
        let model = model(offering: offering())
        model.destination = .existing(id: "plan", title: "A Plan")
        let first = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertNil(first)
        XCTAssertTrue(model.canSubmit)
        model.destination = .newPlan // The UI disables this; freeze also protects the model.
        api.failAdd = false
        let second = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertEqual(second, "plan")
        XCTAssertEqual(api.writes.map(\.path), ["/trpc/plans.addBookables", "/trpc/plans.addBookables"])
        XCTAssertEqual(try canonical(api.writes[0]), try canonical(api.writes[1]))
    }

    func testCreateWithBookableIsAtomicAndRetriesTheSameKey() async throws {
        let api = DiscoverPlanAPIStub()
        api.failCreate = true
        let model = model(offering: offering())
        model.destination = .newPlan
        let first = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertNil(first)
        api.failCreate = false
        let second = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertEqual(second, "created-plan")
        XCTAssertEqual(api.writes.map(\.path), ["/trpc/plans.createWithBookables", "/trpc/plans.createWithBookables"])
        XCTAssertEqual(try canonical(api.writes[0]), try canonical(api.writes[1]))
        XCTAssertEqual(api.getCount, 0)
    }

    func testReferenceCreateKeepsCreatedPlanWhenPreflightMustBeRetried() async {
        let api = DiscoverPlanAPIStub()
        api.failGet = true
        let model = model()
        model.destination = .newPlan
        let first = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertNil(first)
        XCTAssertTrue(model.errorMessage?.contains("Plan was created") == true)
        api.failGet = false
        api.currentPlan = plan(id: "created-plan")
        let second = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertEqual(second, "created-plan")
        XCTAssertEqual(api.writes.map(\.path), ["/trpc/plans.create", "/trpc/plans.attach"])
        XCTAssertEqual(api.writes.last?.input["planId"] as? String, "created-plan")
    }

    func testReferenceCreateThenAmbiguousAttachCannotCreateOrAttachAgain() async {
        let api = DiscoverPlanAPIStub()
        api.currentPlan = plan(id: "created-plan")
        api.failAttach = true
        let model = model()
        model.destination = .newPlan
        let first = await model.save(api: api, userID: "member", isCurrent: { true })
        let second = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertNil(first); XCTAssertNil(second)
        XCTAssertEqual(api.writes.map(\.path), ["/trpc/plans.create", "/trpc/plans.attach"])
    }

    func testComposerDeliversSuccessOrFailureOnlyToItsSubmittingDraftAndAccount() async {
        typealias Owner = NativePlanCreateSheet.SubmissionOwner
        let owner = Owner(draftID: UUID(), userID: "member", credential: UUID().uuidString)
        let replacements: [Owner?] = [nil, owner,
            Owner(draftID: UUID(), userID: owner.userID, credential: owner.credential),
            Owner(draftID: owner.draftID, userID: "other", credential: owner.credential),
            Owner(draftID: owner.draftID, userID: owner.userID, credential: UUID().uuidString)]
        let request = NativeDiscoverPlanSelection(title: "Coffee", needKind: "coffee").createRequest(idempotencyKey: "draft")
        for replacement in replacements {
            for fail in [false, true] {
                var current: Owner? = owner
                let api = DiscoverPlanAPIStub()
                api.failCreate = fail
                api.onCreate = { current = replacement }
                var delivered = false
                await owner.create(request, api: api, current: { current }) { result in
                    delivered = true
                    switch result {
                    case .success(let id): XCTAssertFalse(fail); XCTAssertEqual(id, "created-plan")
                    case .failure: XCTAssertTrue(fail)
                    }
                }
                XCTAssertEqual(api.writes.count, 1)
                XCTAssertEqual(delivered, replacement == owner)
            }
        }
    }

    func testStaleCreateCompletionDoesNotStartReferenceAttachment() async {
        let api = DiscoverPlanAPIStub()
        let model = model()
        model.destination = .newPlan
        api.onCreate = { model.bind(userID: "other-member") }
        let result = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertNil(result)
        XCTAssertEqual(api.writes.map(\.path), ["/trpc/plans.create"])
        XCTAssertEqual(api.getCount, 0)
    }

    func testBusyRejectsDoubleSubmit() async {
        let api = DiscoverPlanAPIStub()
        api.currentPlan = plan()
        let model = model()
        model.destination = .existing(id: "plan", title: "A Plan")
        api.onGet = {
            XCTAssertTrue(model.isSaving)
            XCTAssertFalse(model.canSubmit)
            let duplicate = await model.save(api: api, userID: "member", isCurrent: { true })
            XCTAssertNil(duplicate)
        }
        let result = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertEqual(result, "plan")
        XCTAssertEqual(api.writes.count, 1)
    }

    func testCancelledBookableHistoryIsNotRestored() async {
        let api = DiscoverPlanAPIStub()
        let item = NativePlan.Item(id: "item", needKind: "coffee", title: "Coffee", partyId: nil,
                                   coffeeReservationId: nil, coffeeSpotId: "canonical-source",
                                   capability: "request", status: "cancelled", reservation: nil)
        api.currentPlan = plan(items: [item])
        let model = model(offering: offering())
        model.destination = .existing(id: "plan", title: "A Plan")
        let result = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertNil(result)
        XCTAssertTrue(api.writes.isEmpty)
        XCTAssertTrue(model.errorMessage?.contains("cancelled history") == true)
    }

    func testExistingCanonicalSelectionReconcilesWithoutAnotherWrite() async {
        let api = DiscoverPlanAPIStub()
        let item = NativePlan.Item(id: "item", needKind: "coffee", title: "Coffee", partyId: nil,
                                   coffeeReservationId: nil, coffeeSpotId: "canonical-source",
                                   capability: "request", status: "available", reservation: nil)
        api.currentPlan = plan(items: [item])
        let model = model(offering: offering())
        model.destination = .existing(id: "plan", title: "A Plan")
        let result = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertEqual(result, "plan")
        XCTAssertTrue(api.writes.isEmpty)
    }

    func testDuplicateCanonicalItemsCannotBypassServerConflict() async {
        let api = DiscoverPlanAPIStub()
        let item = NativePlan.Item(id: "item", needKind: "coffee", title: "Coffee", partyId: nil,
                                   coffeeReservationId: nil, coffeeSpotId: "canonical-source",
                                   capability: "request", status: "available", reservation: nil)
        api.currentPlan = plan(items: [item, item])
        let model = model(offering: offering())
        model.destination = .existing(id: "plan", title: "A Plan")
        let result = await model.save(api: api, userID: "member", isCurrent: { true })
        XCTAssertNil(result)
        XCTAssertTrue(api.writes.isEmpty)
        XCTAssertTrue(model.errorMessage?.contains("multiple existing items") == true)
    }

    func testDeletionStillRequiresExplicitServerPermissionAndOwnership() {
        XCTAssertFalse(NativePlanDisplay.canDelete(plan(), userID: "member"))
        XCTAssertFalse(NativePlanDisplay.canDelete(plan(canDelete: false), userID: "member"))
        XCTAssertFalse(NativePlanDisplay.canDelete(plan(canDelete: true), userID: "other-member"))
        XCTAssertTrue(NativePlanDisplay.canDelete(plan(canDelete: true), userID: "member"))
    }

    private func canonical(_ request: NativePlanWriteRequest) throws -> Data {
        try JSONSerialization.data(withJSONObject: request.input, options: [.sortedKeys])
    }
}

/// Reject any route, verb or input shape other than the protected catalog query.
private final class ListedStopsProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { }
    override func startLoading() {
        guard let url = request.url, request.httpMethod == "GET", url.path == "/trpc/plans.listedStops",
              let input = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "input" })?.value,
              let fields = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any],
              fields["category"] as? String == "dining", fields["includePlaces"] as? Bool == true,
              (fields["latitude"] == nil) == (fields["longitude"] == nil),
              Set(fields.keys).isSubset(of: ["category", "includePlaces", "query", "latitude", "longitude"]),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        let query = fields["query"] as? String
        var row = ["id": "listedPlace:v", "sourceKind": "listedPlace", "sourceId": "v", "title": "Inn", "category": "dining", "capability": "details"]
        if query == "wrong identity" { row["id"] = "v" }
        let place = ["id": "googlePlace:ChIJ_new", "sourceKind": "googlePlace", "sourceId": "ChIJ_new", "title": "Lucian",
                     "subtitle": "Columbus, OH", "category": "dining", "capability": "details"]
        let payload: [String: Any]
        switch query {
        case nil: payload = ["offerings": [], "places": [place], "scope": "nearby", "radiusMiles": 25, "placesSource": "google"]
        case "bad envelope": payload = [:]
        case "empty": payload = ["offerings": []]
        case "with places": payload = ["offerings": [], "places": [place], "scope": "search", "placesSource": "google"]
        case "places down": payload = ["offerings": [row], "places": [], "scope": "search", "placesSource": "unavailable"]
        case "listing as place": payload = ["offerings": [], "places": [row], "scope": "search"]
        default: payload = ["offerings": [row], "scope": "search", "radiusMiles": 25]
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: ["result": ["data": payload]])
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

@MainActor
private final class DiscoverPlanAPIStub: NativeDiscoverPlanAdding {
    var rows: [NativePlan] = []
    var currentPlan: NativePlan?
    var writes: [NativePlanWriteRequest] = []
    var getCount = 0
    var failList = false
    var failGet = false
    var failCreate = false
    var failAdd = false
    var addError: Error?
    var getError: Error?
    var onAdd: (() -> Void)?
    var failAttach = false
    var onList: (() async -> Void)?
    var onGet: (() async -> Void)?
    var onCreate: (() async -> Void)?

    func list() async throws -> [NativePlan] {
        await onList?()
        if failList { throw URLError(.timedOut) }
        return rows
    }
    func get(_ planID: String) async throws -> NativePlan {
        getCount += 1
        await onGet?()
        if let getError { throw getError }
        if failGet { throw URLError(.timedOut) }
        guard let currentPlan else { throw URLError(.badServerResponse) }
        return currentPlan
    }
    func create(_ request: NativePlanWriteRequest) async throws -> String {
        writes.append(request)
        await onCreate?()
        if failCreate { throw URLError(.timedOut) }
        return "created-plan"
    }
    func addBookables(_ request: NativePlanWriteRequest) async throws -> [String] {
        writes.append(request)
        onAdd?()
        onAdd = nil
        if let addError { throw addError }
        if failAdd { throw URLError(.timedOut) }
        return ["item"]
    }
    func attachReference(_ request: NativePlanWriteRequest) async throws {
        writes.append(request)
        if failAttach { throw URLError(.timedOut) }
    }
}
