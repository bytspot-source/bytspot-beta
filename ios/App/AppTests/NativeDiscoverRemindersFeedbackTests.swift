import XCTest
import UserNotifications
@testable import App

final class NativeDiscoverRemindersFeedbackTests: XCTestCase {
    private let openRow: [String: Any] = [
        "id": "open-party", "title": "Open room", "venueName": "Host's room", "startsAt": "2099-09-28T20:00:00Z",
        "accessMode": "free-rsvp", "capability": "details", "door": "open", "locationHidden": false,
        "hostCategory": "sports", "hostType": "watch-party", "requiredMembershipTier": "green",
        "latitude": 40.7128, "longitude": -74.0060, "distanceMiles": 0.2, "spacesRemaining": 12,
        "coverURL": "https://cdn.bytspot.app/open.jpg"
    ]
    private let approvalRow: [String: Any] = [
        "id": "approval-party", "title": "House night", "venueName": NSNull(), "startsAt": "2099-09-28T20:00:00Z",
        "accessMode": "private-approval", "capability": "request", "door": "approval", "locationHidden": true,
        "hostCategory": "party", "hostType": "house", "requiredMembershipTier": "green",
        "latitude": NSNull(), "longitude": NSNull(), "distanceMiles": NSNull(), "spacesRemaining": 8,
        "coverURL": "https://cdn.bytspot.app/house.jpg"
    ]

    // MARK: Discover wire decoding

    @MainActor
    func testOpenDoorRowKeepsTodaysLabelsAndAddsHostTags() throws {
        let card = try XCTUnwrap(NativeTabContentStore.partyDiscoverCard(from: openRow))
        XCTAssertEqual(card.subtitle, "Host's room")
        XCTAssertEqual(card.distance, "0.2 mi")
        XCTAssertEqual(card.latitude, 40.7128)
        XCTAssertEqual(card.imageUrl?.absoluteString, "https://cdn.bytspot.app/open.jpg")
        XCTAssertNotEqual(card.badgeText, "REQUEST")
        let party = try XCTUnwrap(card.nearbyParty)
        XCTAssertFalse(party.requiresApproval)
        XCTAssertEqual(party.hostCategory, .sports)
        XCTAssertEqual(party.hostType, "watch-party")
        XCTAssertEqual(party.discoverRail, "experience")
    }

    @MainActor
    func testApprovalRowShowsRequestLabelsWithoutPlaceDistanceOrPin() throws {
        let card = try XCTUnwrap(NativeTabContentStore.partyDiscoverCard(from: approvalRow))
        XCTAssertEqual(card.badgeText, "REQUEST")
        XCTAssertEqual(card.categoryLabel, "Host approves guests")
        XCTAssertEqual(card.cta, "Request to join")
        XCTAssertEqual(card.subtitle, "Location after approval")
        XCTAssertEqual(card.distance, "")
        XCTAssertNil(card.latitude)
        XCTAssertNil(card.longitude)
        XCTAssertFalse(card.hasKnownCoordinates)
        XCTAssertEqual(card.imageUrl?.absoluteString, "https://cdn.bytspot.app/house.jpg")
        let party = try XCTUnwrap(card.nearbyParty)
        XCTAssertTrue(party.requiresApproval)
        XCTAssertTrue(party.locationHidden)
        XCTAssertEqual(party.discoverRail, "celebrate")
        let line = NativeDiscoverBrowsePolicy.availabilityLine(offering: nil, nearbyParty: party)
        XCTAssertTrue(line.contains("Host approves guests"))
        XCTAssertFalse(line.contains("mi"))
    }

    @MainActor
    func testApprovalRowSurvivesLocationFilteringWithoutAcquiringCoordinates() throws {
        let card = try XCTUnwrap(NativeTabContentStore.partyDiscoverCard(from: approvalRow))
        let local = NativeLocationCoordinate(latitude: 40.7128, longitude: -74.0060, isFallback: false)
        let kept = NativeTabContentStore.locationAwareCards([card], sourceVenues: [], location: local)
        XCTAssertEqual(kept, [card])
        XCTAssertNil(kept.first?.latitude)
        XCTAssertTrue(NativeTabContentStore.locationAwareCards([card], sourceVenues: [], location: .midtown).isEmpty)
    }

    @MainActor
    func testContradictoryRowsAreRejected() {
        var cases: [(String, [String: Any])] = []
        for (key, value) in [("venueName", "Secret flat" as Any), ("latitude", 40.7 as Any), ("longitude", -74.0 as Any), ("distanceMiles", 0.4 as Any)] {
            var row = approvalRow; row[key] = value; cases.append(("approval+\(key)", row))
        }
        var notHidden = approvalRow; notHidden["locationHidden"] = false; cases.append(("approval visible", notHidden))
        var openHidden = openRow; openHidden["locationHidden"] = true; cases.append(("open hidden", openHidden))
        var unknownDoor = openRow; unknownDoor["door"] = "side"; cases.append(("unknown door", unknownDoor))
        var openApprovalMode = openRow; openApprovalMode["accessMode"] = "private-approval"; cases.append(("open private mode", openApprovalMode))
        var approvalTicket = approvalRow; approvalTicket["accessMode"] = "paid-ticket"; cases.append(("approval ticket", approvalTicket))
        for (label, row) in cases {
            XCTAssertNil(NativeTabContentStore.partyDiscoverCard(from: row), label)
        }
    }

    // MARK: Rail mapping

    @MainActor
    func testEveryHostTypeJoinsAllEventsAndItsCategoryRail() throws {
        let expected: [NativeHostCategory: String] = [
            .nightlife: "nightlife", .music: "events", .sports: "experience", .culture: "experience",
            .outdoor: "experience", .food: "eat_drink", .social: "social", .community: "social",
            .cars: "move", .party: "celebrate"
        ]
        XCTAssertEqual(Set(expected.keys), Set(NativeHostCategory.allCases))
        XCTAssertFalse(NativeHostType.catalog.isEmpty)
        for type in NativeHostType.catalog {
            var row = openRow
            row["id"] = "p-\(type.id)"
            row.removeValue(forKey: "hostCategory")
            row["hostType"] = type.id
            let card = try XCTUnwrap(NativeTabContentStore.partyDiscoverCard(from: row), type.id)
            let rail = try XCTUnwrap(expected[type.category])
            XCTAssertEqual(card.nearbyParty?.discoverRail, rail, type.id)
            XCTAssertTrue(NativeDiscoverBrowsePolicy.matchesInvitation(card, filter: nil), type.id)
            XCTAssertTrue(NativeDiscoverBrowsePolicy.matchesInvitation(card, filter: "events"), type.id)
            XCTAssertTrue(NativeDiscoverBrowsePolicy.matchesInvitation(card, filter: rail), type.id)
            let unrelated = rail == "move" ? "stay" : "move"
            XCTAssertFalse(NativeDiscoverBrowsePolicy.matchesInvitation(card, filter: unrelated), type.id)
        }
    }

    // MARK: Invitation detail with a withheld venue

    func testInviteWithheldVenueOnApprovalDoorReadsAsAfterApproval() throws {
        let row: [String: Any] = [
            "source": "host-studio-party", "id": "approval-party", "title": "House night",
            "scheduledDate": "2099-09-28T20:00:00Z", "accessMode": "private-approval", "tier": "green",
            "locationDisclosure": "public", "locationLabel": NSNull(), "latitude": NSNull(), "longitude": NSNull()
        ]
        let record = try XCTUnwrap(NativePartyPassAPI.record(from: row))
        XCTAssertTrue(record.isLocationWithheld)
        XCTAssertEqual(NativePartyInvitationPresentation(party: record).locationLabel, "Location shared after approval")
        var openDoor = row
        openDoor["accessMode"] = "free-rsvp"
        XCTAssertNil(NativePartyPassAPI.record(from: openDoor), "An open door with no public place stays unavailable")
    }

    // MARK: Push routing

    @MainActor
    private func route(_ payload: [AnyHashable: Any]) throws -> NativeNavigationCoordinator {
        let url = try XCTUnwrap(NativePushURLPolicy.routeURL(from: payload), "\(payload)")
        let navigation = NativeNavigationCoordinator()
        XCTAssertTrue(navigation.handle(url: url), url.absoluteString)
        return navigation
    }

    @MainActor
    func testEveryPushTypeRoutesToItsScreen() throws {
        let partyTypes = ["reminder.party", "party.rsvp", "party.decision.approved", "party.decision.declined", "party.arrival", "party.recap"]
        for type in partyTypes {
            let navigation = try route(["type": type, "url": "https://bytspot.app/party/p_123"])
            guard case .party(let party)? = navigation.requestedDestination else { return XCTFail(type) }
            XCTAssertEqual(party.partyID, "p_123", type)
        }
        let arrival = try route(["type": "reminder.party", "url": "https://bytspot.app/party/p_123?intent=arrival"])
        guard case .party(let arrivalRoute)? = arrival.requestedDestination else { return XCTFail("arrival") }
        XCTAssertEqual(arrivalRoute.intent, "arrival")
        XCTAssertNil(NativePartyPassRoute(url: URL(string: "https://bytspot.app/party/p_1?intent=pay")!)?.intent)

        for type in ["reminder.plan", "plan.item_added"] {
            let navigation = try route(["type": type, "url": "https://bytspot.app/plan/plan_9"])
            XCTAssertEqual(navigation.requestedTab, .plan, type)
            XCTAssertEqual(navigation.requestedDestination, .plan(planId: "plan_9", token: nil), type)
        }

        for kind in NativeFeedbackTargetKind.allCases {
            let navigation = try route(["type": "feedback.request", "url": "https://bytspot.app/feedback?kind=\(kind.rawValue)&id=t_1"])
            XCTAssertEqual(navigation.requestedFeedback?.kind, kind)
            XCTAssertEqual(navigation.requestedFeedback?.targetID, "t_1")
            XCTAssertEqual(navigation.requestedTab, .home)
        }

        for type in ["offer.accepted", "offer-refunded"] {
            XCTAssertTrue(try route(["type": type, "url": "https://bytspot.app/requests"]).requestsRequested, type)
        }
        for type in ["ticket.purchased", "ticket-refunded"] {
            XCTAssertEqual(try route(["type": type, "url": "https://bytspot.app/access"]).requestedDestination, .accessWallet, type)
        }
        XCTAssertNotNil(NativePushURLPolicy.routeURL(from: ["url": "bytspot://feedback?kind=plan&id=t_2"]))
        XCTAssertNotNil(NativePushURLPolicy.routeURL(from: ["url": "bytspot://plan/plan_9"]))
        XCTAssertNil(NativePushURLPolicy.routeURL(from: ["url": "https://evil.example/feedback?kind=party&id=x"]))
    }

    func testFeedbackRouteRejectsMalformedLinks() {
        for raw in ["https://bytspot.app/feedback?kind=venue&id=x", "https://bytspot.app/feedback?kind=party",
                    "https://bytspot.app/feedback?kind=party&id=", "https://bytspot.app/feedback/extra?kind=party&id=x",
                    "https://other.app/feedback?kind=party&id=x"] {
            XCTAssertNil(NativeFeedbackRoute(url: URL(string: raw)!), raw)
        }
        XCTAssertEqual(NativeFeedbackRoute(url: URL(string: "bytspot://feedback?kind=PARTY&id=p1")!)?.target.kind, .party)
    }

    // MARK: Feedback

    func testFeedbackDraftRequiresARatingAndCapsTheNote() throws {
        let target = try XCTUnwrap(NativeFeedbackTarget(kind: "party", targetID: "p1"))
        var draft = NativeFeedbackDraft()
        XCTAssertFalse(draft.canSubmit)
        XCTAssertNil(draft.input(for: target))
        draft.rating = 6
        XCTAssertFalse(draft.canSubmit)
        draft.rating = 4
        draft.tags = ["Safety", "Music"]
        draft.note = "  great host  "
        let input = try XCTUnwrap(draft.input(for: target))
        XCTAssertEqual(input["targetKind"] as? String, "party")
        XCTAssertEqual(input["targetId"] as? String, "p1")
        XCTAssertEqual(input["rating"] as? Int, 4)
        XCTAssertEqual(input["tags"] as? [String], ["Music", "Safety"])
        XCTAssertEqual(input["note"] as? String, "great host")
        draft.note = String(repeating: "a", count: 501)
        XCTAssertFalse(draft.canSubmit)
        draft.note = ""
        draft.tags = ["Invented"]
        XCTAssertFalse(draft.canSubmit)
        draft.tags = []
        XCTAssertNil(try XCTUnwrap(draft.input(for: target))["note"])
    }

    func testPendingListKeepsServerOrderAndDropsUntrustedRows() {
        let payload: [String: Any] = ["pending": [
            ["targetKind": "plan", "targetId": "pl1", "title": "Saturday plan", "coverURL": NSNull(), "endedAt": "2026-10-17T03:00:00Z"],
            ["targetKind": "party", "targetId": "p1", "title": "House night", "coverURL": "https://cdn.bytspot.app/c.jpg", "endedAt": "2026-10-16T03:00:00Z"],
            ["targetKind": "party", "targetId": "p2", "title": "Insecure cover", "coverURL": "http://cdn.bytspot.app/c.jpg", "endedAt": "2026-10-15T03:00:00Z"],
            ["targetKind": "venue", "targetId": "v1", "title": "Unknown kind"],
            ["targetKind": "party", "targetId": "p1", "title": "Duplicate"],
            ["targetKind": "party", "targetId": "p3", "title": " "]
        ]]
        let items = NativeFeedbackPendingItem.list(from: payload)
        XCTAssertEqual(items.map(\.target.targetID), ["pl1", "p1", "p2"])
        XCTAssertNil(items[0].coverURL)
        XCTAssertEqual(items[1].coverURL?.absoluteString, "https://cdn.bytspot.app/c.jpg")
        XCTAssertNil(items[2].coverURL)
        XCTAssertEqual(NativeFeedbackSheet.title(for: items[1], kind: .party), "How was House night?")
        XCTAssertEqual(NativeFeedbackSheet.title(for: nil, kind: .plan), "How was the plan?")
        XCTAssertTrue(NativeFeedbackPendingItem.list(from: ["unexpected": true]).isEmpty)
    }

    func testFeedbackAggregateLabel() {
        XCTAssertEqual(NativePartyFeedbackAggregate(count: 12, average: 4.6).label, "4.6 ★ from 12 guests")
        XCTAssertEqual(NativePartyFeedbackAggregate(count: 1, average: 5).label, "5.0 ★ from 1 guest")
        XCTAssertNil(NativePartyFeedbackAggregate(count: 0, average: nil).label)
        XCTAssertNil(NativePartyFeedbackAggregate(count: 3, average: nil).label)
    }

    func testShowOnDiscoverDefaultsOnOnlyForPartyCategory() {
        XCTAssertTrue(NativeShowOnDiscoverToggle.defaultValue(category: .party))
        XCTAssertFalse(NativeShowOnDiscoverToggle.defaultValue(category: .cars))
    }

    // MARK: Reminder permission throttle

    func testReminderPromptNeedsASignedInUndecidedDeviceAndHonoursTheSevenDayCooldown() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        XCTAssertTrue(NativeReminderPermissionPolicy.shouldOffer(status: .notDetermined, signedIn: true, declinedAt: nil, now: now))
        XCTAssertFalse(NativeReminderPermissionPolicy.shouldOffer(status: .notDetermined, signedIn: false, declinedAt: nil, now: now))
        for status in [NativePushSystemAlertStatus.enabled, .denied, .restricted] {
            XCTAssertFalse(NativeReminderPermissionPolicy.shouldOffer(status: status, signedIn: true, declinedAt: nil, now: now))
        }
        let sixDays = now.addingTimeInterval(-6 * 24 * 3600)
        let sevenDays = now.addingTimeInterval(-7 * 24 * 3600)
        XCTAssertFalse(NativeReminderPermissionPolicy.shouldOffer(status: .notDetermined, signedIn: true, declinedAt: sixDays, now: now))
        XCTAssertTrue(NativeReminderPermissionPolicy.shouldOffer(status: .notDetermined, signedIn: true, declinedAt: sevenDays, now: now))

        let defaults = UserDefaults(suiteName: "reminder-throttle-\(UUID().uuidString)")!
        XCTAssertNil(NativeReminderPermissionPolicy.declinedAt(in: defaults))
        NativeReminderPermissionPolicy.recordDecline(at: sixDays, in: defaults)
        XCTAssertEqual(NativeReminderPermissionPolicy.declinedAt(in: defaults), sixDays)
    }

    func testSignInCardIsOfferedOncePerDeviceWhileOtherMomentsKeepTheCooldownOnly() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let sixDays = now.addingTimeInterval(-6 * 24 * 3600)
        XCTAssertTrue(NativeReminderPermissionPolicy.shouldOffer(.signIn, status: .notDetermined, signedIn: true, declinedAt: nil, signInOffered: false, now: now))
        XCTAssertFalse(NativeReminderPermissionPolicy.shouldOffer(.signIn, status: .notDetermined, signedIn: true, declinedAt: nil, signInOffered: true, now: now))
        XCTAssertFalse(NativeReminderPermissionPolicy.shouldOffer(.signIn, status: .notDetermined, signedIn: false, declinedAt: nil, signInOffered: false, now: now))
        for moment in [NativeReminderPromptMoment.commitment, .hostPublished, .checkIn] {
            XCTAssertTrue(NativeReminderPermissionPolicy.shouldOffer(moment, status: .notDetermined, signedIn: true, declinedAt: nil, signInOffered: true, now: now))
            XCTAssertFalse(NativeReminderPermissionPolicy.shouldOffer(moment, status: .notDetermined, signedIn: true, declinedAt: sixDays, signInOffered: false, now: now))
            XCTAssertFalse(NativeReminderPermissionPolicy.shouldOffer(moment, status: .denied, signedIn: true, declinedAt: nil, signInOffered: false, now: now))
        }

        let defaults = UserDefaults(suiteName: "reminder-sign-in-\(UUID().uuidString)")!
        XCTAssertFalse(NativeReminderPermissionPolicy.signInOffered(in: defaults))
        NativeReminderPermissionPolicy.recordSignInOffered(in: defaults)
        XCTAssertTrue(NativeReminderPermissionPolicy.signInOffered(in: defaults))
    }

    func testEachMomentSaysWhatTheAlertsAreFor() {
        XCTAssertEqual(NativeReminderPromptMoment.commitment.title, "Get a reminder before it starts?")
        XCTAssertEqual(NativeReminderPromptMoment.hostPublished.title, "Get told when guests RSVP or request?")
        XCTAssertEqual(NativeReminderPromptMoment.checkIn.title, "Hear when your saved spots get packed or open up?")
        XCTAssertEqual(NativeReminderPromptMoment.signIn.title, "Turn on alerts for your Plans and Parties?")
    }

    // MARK: - Arrival reminders and action buttons

    private func stop(_ id: String, name: String, lat: Double = 33.78, lng: Double = -84.38,
                      partyId: String? = nil, status: String = "planned") -> NativePlan.Item {
        NativePlan.Item(id: id, needKind: "dining", title: name, partyId: partyId, coffeeReservationId: nil,
                        capability: "reference", status: status, reservation: nil,
                        destination: .init(name: name, address: nil, lat: lat, lng: lng))
    }

    private func arrivalPlan(_ id: String, startsAt: String?, endsAt: String? = nil, lifecycle: String = "confirmed",
                             state: String = "booked", items: [NativePlan.Item]) -> NativePlan {
        NativePlan(id: id, title: "Friday out", intent: "Together", creatorUserId: "creator", startsAt: startsAt,
                   endsAt: endsAt, areaLabel: nil, partySize: nil, needs: [], lifecycle: lifecycle, state: state,
                   readiness: .init(going: 1, maybe: 0, pending: 0, declined: 0, total: 1), openNeeds: [],
                   participants: [], items: items, joinToken: nil)
    }

    func testArrivalRemindersCoverOnlyStopsOfPlansHappeningNowOrSoon() {
        let now = ISO8601DateFormatter().date(from: "2026-11-07T20:00:00Z")!
        let plans = [
            arrivalPlan("later", startsAt: "2026-11-08T10:00:00Z", items: [stop("a", name: "Too far out")]),
            arrivalPlan("over", startsAt: "2026-11-07T10:00:00Z", items: [stop("b", name: "Already over")]),
            arrivalPlan("off", startsAt: "2026-11-07T21:00:00Z", lifecycle: "cancelled", items: [stop("c", name: "Cancelled")]),
            arrivalPlan("tonight", startsAt: "2026-11-07T23:00:00.000Z", items: [
                stop("d", name: "Ponce City Market"),
                stop("e", name: "Dropped", status: "cancelled"),
                stop("f", name: "Nowhere", lat: 0, lng: 0),
                stop("g", name: "Rooftop", partyId: "party 1")
            ]),
            arrivalPlan("now", startsAt: "2026-11-07T19:00:00Z", endsAt: "2026-11-07T22:00:00Z", items: [stop("h", name: "The Optimist")])
        ]
        let arrivals = NativeArrivalNotificationPolicy.arrivals(plans: plans, now: now)
        XCTAssertEqual(arrivals.map(\.identifier), ["arrival.now.h", "arrival.tonight.d", "arrival.tonight.g"])
        XCTAssertEqual(arrivals[1].title, "You're at Ponce City Market")
        XCTAssertEqual(arrivals[1].body, "Friday out: open it for what's next.")
        XCTAssertEqual(arrivals[1].url, "https://bytspot.app/plan/tonight")
        XCTAssertEqual(arrivals[2].url, "https://bytspot.app/party/party%201")
        XCTAssertEqual(arrivals[2].body, "Your pass for Rooftop is in Bytspot.")
        XCTAssertEqual(arrivals[2].threadIdentifier, "plan:tonight")
        for arrival in arrivals { XCTAssertNotNil(NativePushURLPolicy.allowedURL(arrival.url)) }
    }

    func testArrivalRemindersStayWithinTheRegionsIOSWatches() {
        let now = ISO8601DateFormatter().date(from: "2026-11-07T20:00:00Z")!
        let items = (0..<15).map { stop("s\($0)", name: "Stop \($0)") }
        let arrivals = NativeArrivalNotificationPolicy.arrivals(plans: [arrivalPlan("p", startsAt: "2026-11-07T21:00:00Z", items: items)], now: now)
        XCTAssertEqual(arrivals.count, NativeArrivalNotificationPolicy.limit)
    }

    func testActionButtonsOpenTheirOwnRouteAndFallBackToTheTap() {
        let payload: [AnyHashable: Any] = [
            "url": "https://bytspot.app/party/p1",
            "actions": ["directions": "https://bytspot.app/party/p1?intent=arrival", "pass": "https://evil.example/p1"]
        ]
        XCTAssertEqual(NativePushActions.routeURL(from: payload, actionIdentifier: NativePushActions.directions)?.absoluteString,
                       "https://bytspot.app/party/p1?intent=arrival")
        XCTAssertEqual(NativePushActions.routeURL(from: payload, actionIdentifier: NativePushActions.pass)?.absoluteString,
                       "https://bytspot.app/party/p1")
        XCTAssertEqual(NativePushActions.routeURL(from: payload, actionIdentifier: UNNotificationDefaultActionIdentifier)?.absoluteString,
                       "https://bytspot.app/party/p1")
        let category = NativePushActions.categories.first { $0.identifier == NativePushActions.partyReminder }
        XCTAssertEqual(category?.actions.map(\.identifier), [NativePushActions.directions, NativePushActions.pass])
        XCTAssertTrue(NativePushService.authorizationOptions.contains(.providesAppNotificationSettings))
    }

    @MainActor
    private func openVibeMatch(_ payload: [AnyHashable: Any]) throws -> NativeNavigationCoordinator {
        let url = try XCTUnwrap(NativePushActions.routeURL(from: payload, actionIdentifier: UNNotificationDefaultActionIdentifier), "\(payload)")
        let navigation = NativeNavigationCoordinator()
        XCTAssertTrue(navigation.handle(url: url), url.absoluteString)
        return navigation
    }

    @MainActor
    func testVibeMatchTapOpensThePlaceOrDiscoverAndHasNoActions() throws {
        XCTAssertEqual(NativeNotificationCopy.vibeMatchesTitle, "Vibe matches")
        XCTAssertEqual(NativeNotificationCopy.vibeMatchesSubtitle, "A heads-up when a new spot or party fits your vibes. Max 1 a day.")
        XCTAssertFalse(NativeNotificationCopy.vibeMatchesTitle.lowercased().contains("live"))
        XCTAssertFalse(NativeNotificationCopy.vibeMatchesSubtitle.lowercased().contains("live"))
        XCTAssertEqual(NativePushActions.foregroundPresentation, [.banner, .list, .sound])
        XCTAssertEqual(Set(NativePushActions.categories.map(\.identifier)), [NativePushActions.partyReminder])

        let party = try openVibeMatch(["type": "vibe.match", "url": "https://bytspot.app/party/p_123"])
        guard case .party(let partyRoute)? = party.requestedDestination else { return XCTFail("party") }
        XCTAssertEqual(partyRoute.partyID, "p_123")

        let venueNavigation = try openVibeMatch(["type": "vibe.match", "url": "https://bytspot.app/venue/daylight"])
        XCTAssertEqual(venueNavigation.requestedTab, .discover)
        XCTAssertEqual(venueNavigation.requestedDestination, .venue(slug: "daylight"))
        XCTAssertTrue(BytspotNativeShellView.destinationBypassesLaunchSuppression(.venue(slug: "daylight")))
        XCTAssertTrue(NativeAuthLaunchContract.bypassesLaunchFlow(for: .venue(slug: "daylight")))

        let fromID = try XCTUnwrap(NativePushActions.routeURL(from: ["type": "Vibe.Match", "partyId": "party-1"], actionIdentifier: UNNotificationDefaultActionIdentifier))
        XCTAssertEqual(NativePartyPassRoute(url: fromID)?.partyID, "party-1")
        let fromThread = try XCTUnwrap(NativePushActions.routeURL(from: ["type": "vibe.match", "aps": ["thread-id": "venue:the-optimist"]], actionIdentifier: UNNotificationDefaultActionIdentifier))
        XCTAssertEqual(NativeVenueLinkRoute(url: fromThread)?.slug, "the-optimist")

        let discover = try openVibeMatch(["type": "vibe.match"])
        XCTAssertEqual(discover.requestedTab, .discover)
        XCTAssertNil(discover.requestedDestination)
        let foreign = try openVibeMatch(["type": "vibe.match", "url": "https://evil.example/venue/x", "id": "not-a-kind"])
        XCTAssertEqual(foreign.requestedTab, .discover)
        XCTAssertNil(foreign.requestedDestination)

        let withActions: [AnyHashable: Any] = [
            "type": "vibe.match",
            "url": "https://bytspot.app/party/p_1",
            "actions": ["directions": "https://bytspot.app/party/p_1?intent=arrival"]
        ]
        XCTAssertNil(NativePushActions.routeURL(from: withActions, actionIdentifier: NativePushActions.directions))
        XCTAssertEqual(NativePushActions.routeURL(from: withActions, actionIdentifier: UNNotificationDefaultActionIdentifier)?.absoluteString,
                       "https://bytspot.app/party/p_1")

        let blank = NativeNavigationCoordinator()
        XCTAssertTrue(blank.handle(url: try XCTUnwrap(URL(string: "https://bytspot.app/venue/%20"))))
        XCTAssertEqual(blank.requestedTab, .discover)
        XCTAssertNil(blank.requestedDestination)

        let summary = NativeVenueSummary.BySlug.summary(from: [
            "id": "venue-1", "name": "Daylight", "slug": "daylight", "address": "Midtown",
            "lat": 33.781, "lng": -84.3833, "category": "brunch",
            "crowd": ["current": ["level": 2, "label": "Busy", "source": "typical"], "history": []],
            "parking": []
        ])
        XCTAssertEqual(summary?.slug, "daylight")
        XCTAssertEqual(summary?.checkInVenueID, "venue-1")
        XCTAssertEqual(summary?.name, "Daylight")
        XCTAssertEqual(summary?.crowd?.label, "Busy")
        XCTAssertNil(NativeVenueSummary.BySlug.summary(from: ["id": "venue-1", "name": "Daylight", "slug": "daylight"]))
        XCTAssertNil(NativeVenueSummary.BySlug.input(slug: " "))
        XCTAssertEqual(NativeVenueSummary.BySlug.input(slug: "daylight")?["slug"] as? String, "daylight")
        XCTAssertEqual(NativeVenueSummary.BySlug.path, "/trpc/venues.getBySlug")
    }

    @MainActor
    func testNotificationSettingsLinkOpensProfileNotifications() {
        let navigation = NativeNavigationCoordinator()
        XCTAssertTrue(navigation.handle(url: NativePushActions.settingsURL))
        XCTAssertEqual(navigation.requestedProfilePanel, .notifications)
    }
}
