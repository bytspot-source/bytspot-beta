import Foundation
import Testing
@testable import App

/// Home-screen widget and Live Activity copy. The widget opens a plan or
/// Discover through the routes the shell already handles. Generated lines
/// say typical or estimated, and never live.
@MainActor
struct BytspotPlanSurfaceTests {
    @Test func composerSwitchesSuggestionsButPreservesCustomTextAndAnEmptiedChecklist() throws {
        let coffee = try #require(NativePlanDisplay.planTemplate(id: "coffee"))
        var draft = NativePlanCreateSheet.IdeaDraft(template: coffee, tile: .eatDrink)
        draft.choose(.eatDrink)
        #expect(draft.name == coffee.title)
        #expect(draft.needs == ["coffee"])
        // A custom name can even match a later suggestion; that does not make it replaceable.
        draft.name = NativePlanRailTile.stay.template.title
        draft.toggleNeed("coffee")
        draft.choose(.stay)
        #expect(draft.idea == NativePlanRailTile.stay.template.intent)
        #expect(draft.featuredTiles == [.explore, .eatDrink, .stay])
        draft.idea = "Meet after the show."
        draft.choose(.celebrate)
        #expect(draft.name == NativePlanRailTile.stay.template.title)
        #expect(draft.idea == "Meet after the show.")
        #expect(draft.needs.isEmpty)
    }

    @Test func composerSuggestionsGiveWayToTypingAndReturnWhenLeftEmpty() {
        let move = NativePlanRailTile.move.template
        var draft = NativePlanCreateSheet.IdeaDraft(tile: .move)
        #expect(draft.typedName.isEmpty && draft.typedIdea.isEmpty, "the field itself is empty, so there is nothing to backspace")
        #expect(draft.name == move.title && draft.idea == move.intent)
        #expect(draft.missingFieldsHint == nil, "keeping the suggestions is enough to continue")
        draft.typedName = "Airport run"
        draft.dropBlankText()
        #expect(draft.name == "Airport run", "leaving the field keeps what was typed")
        draft.choose(.stay)
        #expect(draft.name == "Airport run" && draft.suggestedIdea == NativePlanRailTile.stay.template.intent)
        draft.typedName = ""
        #expect(draft.name == NativePlanRailTile.stay.template.title)
        draft.typedIdea = "   "
        draft.dropBlankText()
        #expect(draft.idea == NativePlanRailTile.stay.template.intent)
    }

    @Test func moveOffersAFlightWithoutChoosingIt() {
        var draft = NativePlanCreateSheet.IdeaDraft(tile: .move)
        #expect(Set(draft.offeredNeeds) == ["mobility", "parking", "flight"])
        #expect(draft.needs == ["mobility", "parking"], "Flight is saved only when picked")
        draft.toggleNeed("flight")
        #expect(draft.needs == ["mobility", "parking", "flight"])
        draft.toggleNeed("flight")
        #expect(draft.offeredNeeds.contains("flight") && !draft.needs.contains("flight"))
        draft = NativePlanCreateSheet.IdeaDraft(tile: .eatDrink)
        #expect(!draft.offeredNeeds.contains("flight"))
    }

    @Test func liveFaresAreLabelledAsAPaidLink() {
        #expect(NativeFlightSearchDisplay.disclosure.hasPrefix("Paid link."))
        #expect(!NativeFlightSearchDisplay.disclosure.localizedCaseInsensitiveContains("commission"))
    }

    @Test func composerOnlyKeepsAnAnonymousDraftAcrossItsOwnSignIn() {
        var draft = NativePlanTabView.DraftSession()
        let guestID = draft.id
        draft.beginSignIn(from: nil)
        draft.accountChanged(to: "member")
        #expect(draft.id == guestID)
        draft.accountChanged(to: "another-member")
        #expect(draft.id != guestID)
        let memberID = draft.id
        draft.accountChanged(to: nil)
        #expect(draft.id != memberID)
        let cancelledID = draft.id
        draft.beginSignIn(from: nil)
        draft.cancelSignIn()
        draft.accountChanged(to: "member")
        #expect(draft.id != cancelledID)
    }

    @Test func composerExplainsMissingFieldsAndClampsTypedTextToTheWireLimits() {
        var draft = NativePlanCreateSheet.IdeaDraft()
        draft.name = " "
        #expect(draft.missingFieldsHint == "Add a plan name to continue.")
        draft.idea = "\n"
        #expect(draft.missingFieldsHint == "Add a plan name and a one-line idea to continue.")
        let emoji = String(repeating: "🎨", count: 200)
        draft.name = emoji
        #expect(draft.missingFieldsHint == "Add a one-line idea to continue.")
        draft.idea = emoji
        #expect(draft.name.utf16.count == 80)
        #expect(draft.idea.utf16.count == 280)
        #expect(draft.missingFieldsHint == nil)
    }

    @Test func planLinkOpensThePlanAndDiscoverOpensDiscover() throws {
        let planURL = try #require(BytspotSurfaceLink.plan(id: "plan-1"))
        #expect(!planURL.absoluteString.contains("t="))
        #expect(NativePlanRoute(url: planURL)?.planID == "plan-1")
        #expect(NativePlanRoute(url: planURL)?.token == nil)
        #expect(NativePushURLPolicy.allowedURL(planURL.absoluteString) != nil)
        let coordinator = NativeNavigationCoordinator()
        #expect(coordinator.handle(url: planURL))
        #expect(coordinator.requestedTab == .plan)
        #expect(coordinator.requestedDestination == .plan(planId: "plan-1", token: nil))

        #expect(BytspotSurfaceLink.plan(id: "bad/id") == nil)
        #expect(BytspotSurfaceLink.plan(id: "") == nil)
        #expect(coordinator.handle(url: BytspotSurfaceLink.discover))
        #expect(coordinator.requestedTab == .discover)
        #expect(BytspotHomeWidgetStore.suiteName == "group.com.bytspot.app")
        #expect(BytspotNextPlanWidgetKind.kind == "BytspotNextPlan")
    }

    @Test func generatedLinesAreTypicalOrEstimatedAndNeverLive() {
        let phrases = [
            BytspotSurfaceCopy.findSpotTitle,
            BytspotSurfaceCopy.findSpotDetail,
            BytspotSurfaceCopy.findSpotEyebrow,
            BytspotSurfaceCopy.nextPlanEyebrow,
            BytspotSurfaceCopy.happeningEyebrow,
            BytspotSurfaceCopy.upNextEyebrow,
            BytspotSurfaceCopy.openPlan,
            BytspotSurfaceCopy.noStops,
            BytspotSurfaceCopy.timeTBD,
            BytspotSurfaceCopy.friendsLabel(0),
            BytspotSurfaceCopy.friendsLabel(1),
            BytspotSurfaceCopy.friendsLabel(4),
            BytspotSurfaceCopy.timingLabel(minutes: 12, fromMaps: true),
            BytspotSurfaceCopy.timingLabel(minutes: 12, fromMaps: false),
            BytspotSurfaceCopy.timingLabel(minutes: 90, fromMaps: true),
            BytspotSurfaceCopy.compactTiming(minutes: 12, fromMaps: true),
            BytspotSurfaceCopy.compactTiming(minutes: 12, fromMaps: false),
            BytspotSurfaceCopy.compactTiming(minutes: 90, fromMaps: false),
        ]
        for phrase in phrases {
            #expect(BytspotSurfaceCopy.isHonestGeneratedCopy(phrase))
        }
        #expect(BytspotSurfaceCopy.findSpotTitle == "Find a spot")
        #expect(BytspotSurfaceCopy.friendsLabel(0) == "Just you")
        #expect(BytspotSurfaceCopy.friendsLabel(1) == "1 friend in")
        #expect(BytspotSurfaceCopy.friendsLabel(4) == "4 friends in")
        #expect(BytspotSurfaceCopy.timingLabel(minutes: 12, fromMaps: true) == "12 min drive")
        #expect(BytspotSurfaceCopy.timingLabel(minutes: 90, fromMaps: true) == "1 hr 30 min drive")
        #expect(BytspotSurfaceCopy.timingLabel(minutes: 12, fromMaps: false) == "About 12 min · estimated")
        #expect(BytspotSurfaceCopy.compactTiming(minutes: 12, fromMaps: true) == "12m")
        #expect(BytspotSurfaceCopy.compactTiming(minutes: 12, fromMaps: false) == "≈12m")
        #expect(BytspotSurfaceCopy.busynessLine("Packed", typical: true) == "Typical: Packed")
        #expect(BytspotSurfaceCopy.busynessLine("Packed", typical: false) == "Estimated: Packed")
        #expect(BytspotSurfaceCopy.busynessLine("It's live tonight", typical: true) == "Typical: It's tonight")
        #expect(BytspotSurfaceCopy.busynessLine("live", typical: true) == nil)
        #expect(BytspotSurfaceCopy.busynessLine("Only 2 spots left", typical: true) == nil)
        let estimated = BytspotSurfaceCopy.busynessLine("It's live tonight", typical: false)
        #expect(estimated == "Estimated: It's tonight")
        #expect(estimated.map(BytspotSurfaceCopy.containsLiveClaim) == false)
    }

    @Test func widgetShowsTheNextPlanAndFindASpotWhenThereIsntOne() throws {
        let now = try date("2026-11-28T19:00:00Z")
        let empty = BytspotHomeWidgetModel.content(snapshot: .empty, now: now)
        #expect(empty.isFindSpot)
        #expect(empty.title == "Find a spot")
        #expect(empty.detail == "Open Discover")
        #expect(empty.url == BytspotSurfaceLink.discover)
        #expect(BytspotSurfaceCopy.isHonestGeneratedCopy(empty.accessibilityLabel))

        let underway = plan("now", title: "Friday out", startsAt: "2026-11-28T18:00:00Z", endsAt: "2026-11-28T21:00:00Z",
                            items: [stop("gone", name: "Dropped", status: "cancelled"), stop("first", name: "Ponce City Market")])
        let later = plan("later", title: "Saturday", startsAt: "2026-11-28T23:00:00Z", endsAt: "2026-11-29T01:00:00Z",
                         items: [stop("dinner", name: "Dinner")])
        let cancelled = plan("off", startsAt: "2026-11-28T19:30:00Z", lifecycle: "cancelled", items: [stop("x", name: "Nope")])
        let unnamed = plan("blank", title: "  ", startsAt: "2026-11-28T22:00:00Z", endsAt: "2026-11-28T23:00:00Z", items: [
            NativePlan.Item(id: "place", needKind: "dining", title: "  ", partyId: nil, coffeeReservationId: nil,
                            capability: "reference", status: "planned", reservation: nil,
                            destination: .init(name: "The Optimist", address: nil, lat: 33.78, lng: -84.38))
        ])
        let snapshot = BytspotPlanSurfacePolicy.widgetSnapshot(
            plans: [later, cancelled, underway, unnamed, plan("bad/id", startsAt: "2026-11-28T19:10:00Z")], now: now)
        #expect(snapshot.plans.map(\.id) == ["now", "blank", "later"])
        let content = BytspotHomeWidgetModel.content(snapshot: snapshot, now: now)
        #expect(content.eyebrow == BytspotSurfaceCopy.happeningEyebrow)
        #expect(content.title == "Friday out")
        #expect(content.detail == "Ponce City Market")
        let expectedStart = BytspotSurfaceCopy.startTimeLabel(startsAt: try date("2026-11-28T18:00:00Z"), timeZoneID: "UTC")
        #expect(content.footnote == expectedStart)
        #expect(expectedStart.contains("6:00"))
        #expect(expectedStart.contains("PM"))
        #expect(content.url.absoluteString == "bytspot://plan/now")
        #expect(!content.isFindSpot)

        let after = BytspotHomeWidgetModel.content(snapshot: snapshot, now: try date("2026-11-28T21:00:00Z"))
        #expect(after.title == "Plan")
        #expect(after.detail == "The Optimist")
        #expect(after.eyebrow == BytspotSurfaceCopy.nextPlanEyebrow)

        let namedLive = plan("band", title: "Live Music", startsAt: "2026-11-28T18:00:00Z", endsAt: "2026-11-28T21:00:00Z",
                             items: [stop("club", name: "The Club")])
        let kept = BytspotHomeWidgetModel.content(
            snapshot: BytspotPlanSurfacePolicy.widgetSnapshot(plans: [namedLive], now: now), now: now)
        #expect(kept.title == "Live Music")
        #expect(BytspotSurfaceCopy.isHonestGeneratedCopy(kept.eyebrow))

        let defaults = UserDefaults(suiteName: "bytspot-widget-\(UUID().uuidString)")!
        BytspotHomeWidgetStore.save(snapshot, defaults: defaults)
        let loaded = BytspotHomeWidgetStore.load(defaults: defaults)
        #expect(loaded.plans.map(\.id) == snapshot.plans.map(\.id))
        let stored = try #require(defaults.data(forKey: BytspotHomeWidgetStore.key))
        #expect(!String(decoding: stored, as: UTF8.self).contains("super-secret-token"))
        defaults.set(Data("nope".utf8), forKey: BytspotHomeWidgetStore.key)
        #expect(BytspotHomeWidgetStore.load(defaults: defaults).plans.isEmpty)

        let moments = BytspotHomeWidgetModel.moments(snapshot: snapshot, now: now)
        #expect(moments.first?.content.title == "Friday out")
        #expect(moments.contains { $0.content.isFindSpot })
    }

    @Test func widgetAndActivityFollowThePlanThatIsUnderway() throws {
        let now = try date("2026-11-28T19:00:00Z")
        let earlier = plan("early", title: "Early", startsAt: "2026-11-28T17:00:00Z", endsAt: "2026-11-28T20:00:00Z",
                           items: [stop("a", name: "Coffee")])
        let recent = plan("recent", title: "Recent", startsAt: "2026-11-28T18:30:00Z", endsAt: "2026-11-28T21:00:00Z",
                          items: [stop("b", name: "Dinner")])
        let future = plan("future", title: "Future", startsAt: "2026-11-28T22:00:00Z", endsAt: "2026-11-28T23:00:00Z",
                          items: [stop("c", name: "Last")])
        let plans = [future, earlier, recent]
        #expect(BytspotPlanSurfacePolicy.inProgressPlan(plans, now: now)?.id == "recent")
        let shown = BytspotHomeWidgetModel.content(
            snapshot: BytspotPlanSurfacePolicy.widgetSnapshot(plans: plans, now: now), now: now)
        #expect(shown.title == "Recent")
        let earlyEnd = try date("2026-11-28T20:00:00Z")
        #expect(BytspotPlanSurfacePolicy.nextBoundary(plans: plans, now: now) == Optional(earlyEnd))
        let over = [plan("done", startsAt: "2026-11-28T16:00:00Z", endsAt: "2026-11-28T18:00:00Z")]
        #expect(BytspotPlanSurfacePolicy.nextBoundary(plans: over, now: now) == nil)
        #expect(BytspotPlanSurfacePolicy.inProgressPlan(over, now: now) == nil)

        let activeEarly = plan("server", title: "Already going",
                               startsAt: "2026-11-28T21:00:00Z", endsAt: "2026-11-28T23:00:00Z",
                               state: "active", items: [stop("d", name: "Rooftop")])
        let earlyContent = BytspotHomeWidgetModel.content(
            snapshot: BytspotPlanSurfacePolicy.widgetSnapshot(plans: [activeEarly], now: now), now: now)
        #expect(earlyContent.eyebrow == BytspotSurfaceCopy.happeningEyebrow)
        #expect(earlyContent.title == "Already going")
    }

    @Test func liveActivityUsesTheCurrentOrNextStopAndADriveTheAppAlreadyHas() throws {
        guard #available(iOS 16.2, *) else { return }
        let now = try date("2026-11-28T19:00:00Z")
        let people = [
            NativePlan.Participant(userId: "me", role: "creator", status: "accepted"),
            NativePlan.Participant(userId: "sam", role: "guest", status: "accepted"),
            NativePlan.Participant(userId: "pat", role: "guest", status: "invited"),
            NativePlan.Participant(userId: "no", role: "guest", status: "declined"),
        ]
        let row = plan("now", title: "Friday out", startsAt: "2026-11-28T18:00:00Z", endsAt: "2026-11-28T22:00:00Z",
                       items: [stop("coffee", name: "Coffee"), stop("dinner", name: "Dinner")], participants: people)
        let before = plan("wait", startsAt: "2026-11-28T21:00:00Z", endsAt: "2026-11-28T23:00:00Z")
        #expect(BytspotPlanSurfacePolicy.activity(plan: before, itinerary: nil, drives: [:], now: now, selfUserID: "me") == nil)
        let cancelled = plan("off", startsAt: "2026-11-28T18:00:00Z", endsAt: "2026-11-28T22:00:00Z", lifecycle: "cancelled")
        #expect(BytspotPlanSurfacePolicy.activity(plan: cancelled, itinerary: nil, drives: [:], now: now, selfUserID: "me") == nil)

        let inside = try itinerary(stops: [
            timedStop("coffee", "Coffee", arrive: "2026-11-28T18:30:00Z", leave: "2026-11-28T19:30:00Z", atLeast: 8),
            timedStop("dinner", "Dinner", arrive: "2026-11-28T20:00:00Z", leave: "2026-11-28T21:30:00Z", atLeast: 12),
        ])
        let here = try #require(BytspotPlanSurfacePolicy.activity(
            plan: row, itinerary: inside, drives: ["coffee": BytspotKnownDrive(minutes: 8, fromMaps: true)],
            now: now, selfUserID: "me", busynessSummary: "Packed", busynessIsTypical: true))
        #expect(here.state.phase == "Now")
        #expect(here.state.stopTitle == "Coffee")
        #expect(here.state.schedule == "Then Dinner, about 8:00 PM")
        #expect(here.state.timing == nil)
        #expect(here.state.friendsLabel == "1 friend in")
        #expect(here.state.friendsCount == 1)
        #expect(here.state.busyness == "Typical: Packed")
        let ends = try date("2026-11-28T22:00:00Z")
        #expect(here.staleAt == Optional(ends))
        #expect(here.planID == "now")
        let encoded = try JSONEncoder().encode(here.state)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("super-secret-token"))

        let approaching = try #require(BytspotPlanSurfacePolicy.activity(
            plan: row, itinerary: inside,
            drives: ["dinner": BytspotKnownDrive(minutes: 18, fromMaps: true)],
            now: try date("2026-11-28T19:40:00Z"), selfUserID: "me",
            busynessSummary: "It's live tonight", busynessIsTypical: false))
        #expect(approaching.state.phase == "Next")
        #expect(approaching.state.stopTitle == "Dinner")
        #expect(approaching.state.timing == "18 min drive")
        #expect(approaching.state.schedule == "About 8:00 PM")
        #expect(approaching.state.compactTiming == "18m")
        #expect(approaching.state.busyness == "Estimated: It's tonight")
        #expect(BytspotSurfaceCopy.containsLiveClaim(approaching.state.timing ?? "") == false)
        #expect(BytspotSurfaceCopy.containsLiveClaim(approaching.state.busyness ?? "") == false)

        let floor = try #require(BytspotPlanSurfacePolicy.activity(
            plan: row, itinerary: inside,
            drives: BytspotPlanSurfacePolicy.drives(itinerary: inside, legs: [:]),
            now: try date("2026-11-28T19:40:00Z"), selfUserID: "me"))
        #expect(floor.state.timing == "About 12 min · estimated")
        #expect(floor.state.compactTiming == "≈12m")

        let mapsWins = BytspotPlanSurfacePolicy.drives(
            itinerary: inside, legs: ["dinner": NativePlanTimelineLeg(minutes: 18, mode: .driving)])
        #expect(mapsWins["dinner"] == BytspotKnownDrive(minutes: 18, fromMaps: true))
        #expect(mapsWins["coffee"] == BytspotKnownDrive(minutes: 8, fromMaps: false))

        let noItinerary = try #require(BytspotPlanSurfacePolicy.activity(
            plan: row, itinerary: nil, drives: [:], now: now, selfUserID: "me",
            busynessSummary: "Only 2 spots left"))
        #expect(noItinerary.state.phase == "Next")
        #expect(noItinerary.state.stopTitle == "Coffee")
        #expect(noItinerary.state.timing == nil)
        #expect(noItinerary.state.schedule == "Until 10:00 PM")
        #expect(noItinerary.state.busyness == nil)
        #expect(BytspotPlanSurfacePolicy.friendsIn(row, selfUserID: nil) == 1)
    }

    @Test func activityNamesThePlaceAndTheTimeWithoutGuessing() throws {
        guard #available(iOS 16.2, *) else { return }
        let now = try date("2026-11-28T19:00:00Z")
        func item(_ title: String, place: String) -> NativePlan.Item {
            NativePlan.Item(id: "s", needKind: "activity", title: title, partyId: nil, coffeeReservationId: nil,
                            capability: "reference", status: "planned", reservation: nil,
                            destination: .init(name: place, address: nil, lat: 33.78, lng: -84.38))
        }
        func shown(_ item: NativePlan.Item, endsAt: String?) throws -> BytspotPlanActivityAttributes.ContentState {
            try #require(BytspotPlanSurfacePolicy.activity(
                plan: plan("now", startsAt: "2026-11-28T18:00:00Z", endsAt: endsAt, items: [item]),
                itinerary: nil, drives: [:], now: now, selfUserID: "me")).state
        }
        let named = try shown(item("2464 Fontaine Cir", place: "Fontaine House"), endsAt: "2026-11-30T03:00:00Z")
        #expect(named.stopTitle == "Fontaine House")
        #expect(named.schedule == "Until Mon 3:00 AM")
        let address = try shown(item("2464 Fontaine Cir", place: "2464 Fontaine Cir"), endsAt: "2026-11-29T02:00:00Z")
        #expect(address.stopTitle == "2464 Fontaine Cir")
        #expect(address.schedule == "Until 2:00 AM")
        #expect(try shown(item("Dinner", place: "The Optimist"), endsAt: nil).schedule == nil)
        #expect(BytspotSurfaceCopy.activityEyebrow(phase: "Now") == "HAPPENING NOW")
        #expect(BytspotSurfaceCopy.activityEyebrow(phase: "Next") == "UP NEXT")

        // An activity started by an older version has no schedule and still opens.
        let old = #"{"planName":"A","phase":"Now","stopTitle":"B","friendsLabel":"Just you","friendsCount":0}"#
        #expect(try JSONDecoder().decode(BytspotPlanActivityAttributes.ContentState.self, from: Data(old.utf8)).schedule == nil)
    }

    private func date(_ raw: String) throws -> Date {
        try #require(ISO8601DateFormatter.partyControlDate(from: raw))
    }

    private func stop(_ id: String, name: String, status: String = "planned") -> NativePlan.Item {
        NativePlan.Item(id: id, needKind: "dining", title: name, partyId: nil, coffeeReservationId: nil,
                        capability: "reference", status: status, reservation: nil,
                        destination: .init(name: name, address: nil, lat: 33.78, lng: -84.38))
    }

    private func plan(
        _ id: String,
        title: String = "Friday out",
        startsAt: String? = nil,
        endsAt: String? = nil,
        lifecycle: String = "confirmed",
        state: String = "booked",
        items: [NativePlan.Item] = [],
        participants: [NativePlan.Participant] = []
    ) -> NativePlan {
        NativePlan(id: id, title: title, intent: "Together", creatorUserId: "creator", startsAt: startsAt,
                   endsAt: endsAt, areaLabel: nil, partySize: nil, needs: [], lifecycle: lifecycle, state: state,
                   readiness: .init(going: 1, maybe: 0, pending: 0, declined: 0, total: 1), openNeeds: [],
                   participants: participants, items: items, joinToken: "super-secret-token", timeZone: "UTC")
    }

    private func itinerary(stops: [[String: Any]]) throws -> NativePlanItinerary {
        let payload: [String: Any] = ["status": "ready", "stops": stops, "skipped": []]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(NativePlanItinerary.self, from: data)
    }

    private func timedStop(_ id: String, _ title: String, arrive: String, leave: String, atLeast: Int? = nil) -> [String: Any] {
        var stop: [String: Any] = [
            "itemId": id, "title": title, "arriveAt": arrive, "leaveAt": leave, "lengthMins": 60,
        ]
        if let atLeast {
            stop["travel"] = ["meters": 3000.0, "atLeastMins": atLeast]
        }
        return stop
    }
}
