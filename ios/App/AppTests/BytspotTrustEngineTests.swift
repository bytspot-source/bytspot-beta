import XCTest
import CoreLocation
import MapKit
import UIKit
import SwiftUI
import Combine
import Contacts
import CryptoKit
@testable import App

/// IDs of the retired sample partner cards; none may reach a guest deck.
private let retiredSampleCardIDs: Set<String> = ["service-valet-ride", "group-transport", "broni-home-taste", "gh-akwaaba-pass"]

final class NativeMapOpenLifecycleTests: XCTestCase {
    /// A fresh reader on each mount, with no child-owned acknowledgement.
    /// This exercises the production value through the same Binding lifetime;
    /// the full Home → Map SwiftUI presentation still needs a simulator check.
    private struct MapMount {
        @Binding var openState: NativeMapOpenState
        func consumePlainOpen() -> Bool { openState.consumePlainOpen() }
    }

    func testConsumedPlainOpenDoesNotReplayWhenMapRemountsForExplicitEntry() {
        var shellState = NativeMapOpenState()
        let binding = Binding(get: { shellState }, set: { shellState = $0 })
        shellState.requestPlainOpen()
        XCTAssertTrue(MapMount(openState: binding).consumePlainOpen())
        XCTAssertEqual(shellState.consumedPlainOpenGeneration, 1)
        // Back destroys Map, not the shell. Find stages an explicit entry.
        shellState.acknowledgeExplicitEntry()
        let remountedMap = MapMount(openState: binding)
        XCTAssertFalse(remountedMap.openState.hasUnconsumedPlainOpen)
        XCTAssertFalse(remountedMap.consumePlainOpen())
        XCTAssertEqual(shellState.plainOpenGeneration, 1)
    }

    func testExplicitEntrySupersedesAnUnconsumedOldPlainOpen() {
        var shellState = NativeMapOpenState(initialPlainOpen: true)
        let binding = Binding(get: { shellState }, set: { shellState = $0 })
        XCTAssertTrue(shellState.hasUnconsumedPlainOpen)
        shellState.acknowledgeExplicitEntry()
        XCTAssertFalse(MapMount(openState: binding).consumePlainOpen())
        XCTAssertFalse(shellState.hasUnconsumedPlainOpen)
        XCTAssertEqual(shellState.plainOpenGeneration, shellState.consumedPlainOpenGeneration)
    }

    func testRepeatedPlainBackFindEntriesShareAcknowledgementAcrossMounts() {
        var shellState = NativeMapOpenState()
        let binding = Binding(get: { shellState }, set: { shellState = $0 })
        for generation in 1...5 {
            shellState.requestPlainOpen()
            XCTAssertTrue(MapMount(openState: binding).consumePlainOpen())
            shellState.acknowledgeExplicitEntry()
            XCTAssertFalse(MapMount(openState: binding).consumePlainOpen())
            XCTAssertFalse(shellState.hasUnconsumedPlainOpen, "Old reset must not hide the explicit card")
            XCTAssertEqual(shellState.plainOpenGeneration, generation)
            XCTAssertEqual(shellState.consumedPlainOpenGeneration, generation)
        }
    }

    func testGenuineFreshPlainOpenResetsOnceEvenOnRetainedMap() {
        var shellState = NativeMapOpenState()
        let binding = Binding(get: { shellState }, set: { shellState = $0 })
        let retainedMap = MapMount(openState: binding)
        XCTAssertFalse(retainedMap.consumePlainOpen())
        shellState.acknowledgeExplicitEntry()
        for generation in 1...3 {
            shellState.requestPlainOpen()
            XCTAssertTrue(retainedMap.openState.hasUnconsumedPlainOpen)
            XCTAssertTrue(retainedMap.consumePlainOpen())
            XCTAssertFalse(retainedMap.consumePlainOpen())
            XCTAssertFalse(MapMount(openState: binding).consumePlainOpen())
            XCTAssertEqual(shellState.consumedPlainOpenGeneration, generation)
        }
    }

    func testFreshRouteRemainsPendingImmediatelyAfterDeliberateOpenAndAcrossRemount() throws {
        let suiteName = "NativeMapOpenLifecycleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let venue = NativeVenueSummary(id: "find-place", name: "Selected Find Place", category: "coffee",
            address: "1 Pike St", distance: "Selected", rating: nil, latitude: 47.61, longitude: -122.33,
            crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "—"), verifiedPatchId: nil, imageUrl: nil)
        var shellState = NativeMapOpenState()
        let binding = Binding(get: { shellState }, set: { shellState = $0 })
        for consumeBeforeFind in [true, false, true] {
            shellState.requestPlainOpen()
            if consumeBeforeFind { XCTAssertTrue(MapMount(openState: binding).consumePlainOpen()) }
            // No sleep/clock advance: a fresh destination must work even in the
            // former 250 ms suppression window, or before an old Map appeared.
            NativeMapFocusHandoff.store(venue: venue, modeOverride: "Route", defaults: defaults)
            let requestID = try XCTUnwrap(defaults.string(forKey: NativeMapFocusHandoff.requestIDKey))
            XCTAssertFalse(requestID.isEmpty)
            shellState.acknowledgeExplicitEntry()
            let remountedMap = MapMount(openState: binding)
            XCTAssertFalse(remountedMap.consumePlainOpen())
            XCTAssertFalse(remountedMap.openState.hasUnconsumedPlainOpen)
            XCTAssertTrue(NativeMapFocusHandoff.hasPendingFocus(in: defaults))
            XCTAssertEqual(defaults.string(forKey: NativeMapFocusHandoff.requestIDKey), requestID)
            XCTAssertEqual(defaults.string(forKey: NativeMapFocusHandoff.idKey), venue.id)
            XCTAssertEqual(defaults.string(forKey: NativeMapFocusHandoff.titleKey), venue.name)
            XCTAssertEqual(defaults.double(forKey: NativeMapFocusHandoff.latitudeKey), venue.latitude)
            XCTAssertEqual(defaults.double(forKey: NativeMapFocusHandoff.longitudeKey), venue.longitude)
            XCTAssertEqual(defaults.string(forKey: NativeMapFocusHandoff.modeKey), "Route")
            XCTAssertEqual(defaults.string(forKey: NativeMapFocusHandoff.sourceKey), NativeMapFocusHandoff.explicitSource)
            XCTAssertTrue(NativeMapFocusHandoff.canConsume(at: .midtown, defaults: defaults))
            XCTAssertTrue(NativeMapFocusHandoff.canConsume(at: .verifiedMidtown, defaults: defaults))
        }
    }

    func testProductionWiresShellLifetimeAndExplicitEntryBeforeTabCommit() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/NativeShellView.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        func section(_ start: String, _ end: String) throws -> String {
            let first = try XCTUnwrap(source.range(of: start))
            let last = try XCTUnwrap(source.range(of: end, range: first.upperBound..<source.endIndex))
            return String(source[first.lowerBound..<last.lowerBound])
        }
        let shell = try section("struct BytspotNativeShellView: View {", "private struct BytspotNativeBottomTabBar:")
        XCTAssertTrue(shell.contains("@State private var mapOpenState = NativeMapOpenState(initialPlainOpen: Self.previewInitialTab == .map)"))
        XCTAssertEqual(shell.components(separatedBy: "NativeMapExploreView(").count - 1, 1)
        XCTAssertTrue(shell.contains("mapOpenState: $mapOpenState"))
        for entry in [try section("    private func selectNativeTab(", "    /// Map is a full-screen destination"),
                      try section("    private func applyRequestedTab(", "    private var hasExplicitMapHandoff:"),
                      try section("        case .mapPicks:", "        case .savePicks:")] {
            let acknowledge = try XCTUnwrap(entry.range(of: "mapOpenState.acknowledgeExplicitEntry()"))
            let commit = try XCTUnwrap(entry.range(of: "commitSelectedTab("))
            XCTAssertLessThan(acknowledge.lowerBound, commit.lowerBound)
        }
        let explicit = try section("    private var hasExplicitMapHandoff:", "    private func openDiscoverFilter(")
        for signal in ["saleMeetStore.card != nil", "directMapRouteStore.hasPendingRoute", "NativeOnboardingMapHandoff.hasFreshDestination",
                       "NativeMapFocusHandoff.hasPendingFocus", "navigation.requestedMapCenter != nil"] {
            XCTAssertTrue(explicit.contains(signal), signal)
        }
        let plain = try section("    private func preparePlainMapOpen()", "    private func openNativeProfile()")
        XCTAssertTrue(plain.contains("mapOpenState.requestPlainOpen()"))
        XCTAssertTrue(plain.contains("NativeOnboardingMapHandoff.clear()"))
        XCTAssertTrue(plain.contains("NativeMapFocusHandoff.clear()"))
        let find = try section("    private func handleFindSelection(", "    private func handleHomeSearchSuggestion(")
        let store = try XCTUnwrap(find.range(of: "NativeMapFocusHandoff.store(venue: venue, modeOverride: \"Route\")"))
        let open = try XCTUnwrap(find.range(of: "openNativeTab(.map)"))
        XCTAssertLessThan(store.lowerBound, open.lowerBound)

        let map = String(source[try XCTUnwrap(source.range(of: "private struct NativeMapExploreView: View {")).lowerBound...])
        XCTAssertTrue(map.contains("@Binding var mapOpenState: NativeMapOpenState"))
        XCTAssertFalse(map.contains("@State private var consumedPlainOpenGeneration"))
        XCTAssertTrue(map.contains(".onChange(of: mapOpenState.plainOpenGeneration) { _ in consumePlainMapOpenIfNeeded() }"))
        let visibility = try section("    private var shouldShowSpatialSheet:", "    private var isPlainMapOpen:")
        XCTAssertTrue(visibility.contains("if hasUnconsumedPlainMapOpen { return false }"))
        XCTAssertTrue(visibility.contains("mapOpenState.hasUnconsumedPlainOpen"))
        let consume = try section("    private func consumePlainMapOpenIfNeeded()", "    private func resetPlainMapState()")
        XCTAssertTrue(consume.contains("mapOpenState.consumePlainOpen()"))
        XCTAssertTrue(consume.contains("resetPlainMapState()"))
        XCTAssertFalse(consume.contains("permitsStartupReset"))
        XCTAssertFalse(consume.contains("asyncAfter"))
        XCTAssertFalse(source.contains("suppressPlainOpenHandoffs"))
        for accepted in [try section("    private func applyOnboardingMapHandoffIfRequested()", "    @discardableResult\n    private func applyDirectMapRouteIfRequested()"),
                         try section("    private func applyDirectMapRouteIfRequested()", "    private func applyNativeMapFocusHandoffIfRequested()"),
                         try section("    private func applyNativeMapFocusHandoffIfRequested()", "    private func rejectPendingNativeMapFocusHandoff()"),
                         try section("    private func consumeHandoffMapCenterIfNeeded()", "    @discardableResult\n    private func consumePlainMapOpenIfNeeded()")] {
            XCTAssertTrue(accepted.contains("mapOpenState.acknowledgeExplicitEntry()"))
        }
        let focus = try section("    private func applyNativeMapFocusHandoffIfRequested()", "    private func rejectPendingNativeMapFocusHandoff()")
        XCTAssertTrue(focus.contains("hasMatchingRequestID(requestID, storedRequestID: NativeMapFocusHandoff.requestID())"))
        XCTAssertTrue(focus.contains("NativeMapFocusHandoff.canConsume(at: locationStore.coordinate)"))
        XCTAssertTrue(focus.contains("focusedHandoffPin = focused"))
        XCTAssertTrue(focus.contains("selectedPin = focused"))
        XCTAssertTrue(focus.contains("routeFocusedPinID = resolvedMode == \"Route\" ? focused.id : nil"))
        XCTAssertTrue(focus.contains("activeRoutePinID = resolvedMode == \"Route\" ? focused.id : nil"))
        XCTAssertFalse(focus.contains("asyncAfter"))
        XCTAssertFalse(focus.contains("startTurnByTurn"))
        let location = try section("    private func handleMapLocationChange()", "    private func autoOpenTrafficIntelIfRequested()")
        XCTAssertTrue(location.contains("focusedHandoffIsLocationScoped"))
        XCTAssertTrue(location.contains("focusedHandoffPin?.id != selectedPin.id"))
    }

    func testRouteCardStartIsTheOnlyAppleMapsHandoff() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/NativeShellView.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(source.components(separatedBy: "startTurnByTurn(to: pin)").count - 1, 1)
        let panel = try XCTUnwrap(source.range(of: "    private func routeActivationPanel(for pin: NativeMapPin) -> some View {"))
        let call = try XCTUnwrap(source.range(of: "startTurnByTurn(to: pin)"))
        let panelEnd = try XCTUnwrap(source.range(of: "native-map-route-active-panel", range: panel.upperBound..<source.endIndex))
        XCTAssertTrue(panel.upperBound < call.lowerBound && call.upperBound < panelEnd.lowerBound)
        let start = try XCTUnwrap(source.range(of: "    private func startTurnByTurn(to pin: NativeMapPin) {"))
        let startBody = source[start.upperBound...].prefix(400)
        XCTAssertTrue(startBody.contains("NativeAppleMapsHandoff.open(name: pin.title"))
        let peek = try XCTUnwrap(source.range(of: "    private func nonPartnerPeekCard(for pin: NativeMapPin) -> some View {"))
        let navigate = try XCTUnwrap(source.range(of: "Button(action: { handleNonPartnerPrimary(pin) })", range: peek.upperBound..<source.endIndex))
        XCTAssertTrue(source[peek.upperBound..<navigate.lowerBound].contains("if !isRouteCardShowing(for: pin) {"))
    }

    func testPrivateSalesScreensAlwaysDrawTheirOwnNightSky() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/NativePrivateSales.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(source.contains(".background(NativeDeepSpaceGround())"))
        XCTAssertEqual(source.components(separatedBy: ".background(NativeDeepSpaceGround().environment(\\.nativeDeepSpaceGroundDrawn, false))").count - 1, 4)
        for screen in ["native-private-sale-create", "native-private-sale-manage", "native-private-sale-buyer"] {
            XCTAssertTrue(source.contains(".preferredColorScheme(.dark)\n        .accessibilityIdentifier(\"\(screen)\")"), screen)
        }
        XCTAssertTrue(source.contains(".navigationBarHidden(!embedded)\n        .preferredColorScheme(.dark)"))
    }
}

final class NativeDiscoverM6BrowseTests: XCTestCase {
    private func offering(_ sourceID: String = "spot-a", kind: NativePlanBookableSelection.SourceKind = .coffeeSpot,
                          category: String = "coffee", capability: String = "request", title: String = "Same title",
                          startsAt: String? = nil, spacesRemaining: Int? = nil) -> NativePlanBookableOffering {
        NativePlanBookableOffering(id: "catalog-\(sourceID)", sourceKind: kind, sourceId: sourceID,
                                  category: category, title: title, subtitle: nil, capability: capability,
                                  startsAt: startsAt, spacesRemaining: spacesRemaining)
    }

    /// availabilityLine is the only line on the browse card that speaks for
    /// the offering, so it is the line that must carry the time and the seats.
    func testPartyBrowseLineStatesTimeAndSeatsAndStillNamesTheDoor() throws {
        let soon = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let line = NativeDiscoverBrowsePolicy.availabilityLine(
            offering: offering("party-1", kind: .party, category: "events", capability: "book",
                               startsAt: soon, spacesRemaining: 12))
        XCTAssertTrue(line.contains("12 left"), line)
        XCTAssertTrue(line.contains("Party admission is separate"), "the door is never dropped for the seat count")

        // The hour is stated, and stated first. Asserting only the seats and
        // the door would stay green if the time silently vanished or the
        // parts came out reversed, which is the half a guest reads first.
        let hour = NativeTabContentStore.partyTimeLabel(try XCTUnwrap(NativeAccountDeletionFormat.date(fromISO: soon)))
        XCTAssertTrue(line.hasPrefix(hour), "expected the line to lead with \(hour): \(line)")
        let seats = try XCTUnwrap(line.range(of: "12 left"))
        let door = try XCTUnwrap(line.range(of: "Party admission is separate"))
        XCTAssertTrue(seats.lowerBound < door.lowerBound, "seats precede the admission note: \(line)")

        // Full is a fact about the room, not a reason to hide it.
        XCTAssertTrue(NativeDiscoverBrowsePolicy.availabilityLine(
            offering: offering("party-2", kind: .party, startsAt: soon, spacesRemaining: 0)).contains("Full"))

        // Unsupplied says nothing rather than implying room or a time, and
        // leaves no dangling separator behind.
        let bare = NativeDiscoverBrowsePolicy.availabilityLine(offering: offering("party-3", kind: .party))
        XCTAssertEqual(bare, "Party admission is separate · open party details for access information")

        // Nothing here changes what non-party supply says.
        XCTAssertFalse(NativeDiscoverBrowsePolicy.availabilityLine(offering: offering()).contains("Party admission"))
    }

    func testDiscoverKeepsExactlyThirteenEmojiFreePillsWithoutHost() {
        XCTAssertEqual(NativeDiscoverBookablePresentation.railLabels, [
            "Explore", "Eat & Drink", "Shop & Style", "Experience", "Social", "Events",
            "Wellness", "Create & Learn", "Nightlife", "Stay", "Move", "Celebrate", "Services"
        ])
        XCTAssertEqual(NativeDiscoverBookablePresentation.railTokens, [
            "explore", "eat_drink", "shop_style", "experience", "social", "events",
            "wellness", "create_learn", "nightlife", "stay", "move", "celebrate", "services"
        ])
        XCTAssertEqual(Set(NativeDiscoverBookablePresentation.railTokens).count, 13)
        XCTAssertNil(NativeDiscoverBookablePresentation.rail(category: "host"))
        XCTAssertFalse(NativeDiscoverBookablePresentation.railLabels.contains("Host"))
        for (rail, label) in zip(NativeDiscoverBookablePresentation.railTokens, NativeDiscoverBookablePresentation.railLabels) {
            XCTAssertEqual(NativeDiscoverBrowsePolicy.categoryLabel(rail), label)
            XCTAssertEqual(NativeDiscoverBookablePresentation.rail(category: label), rail)
        }
        // Removing a browse pill must not remove or move the actual Host tab.
        XCTAssertEqual(BytspotNativeTab.barTabs, [.home, .host, .plan, .discover, .concierge])
        XCTAssertTrue(BytspotNativeTab.host.requiresAuthentication)
    }

    func testCatalogAndLegacyCategoriesActuallyFilterIntoTheNewPills() {
        let groups: [(String, [String])] = [
            ("eat_drink", ["dining", "coffee"]), ("shop_style", ["shopping"]),
            ("experience", ["culture", "outdoor", "sports"]), ("social", ["social", "community"]),
            ("events", ["events", "entertainment"]), ("wellness", ["wellness", "fitness"]),
            ("create_learn", ["class", "workshop", "tutoring"]), ("nightlife", ["nightlife"]),
            ("stay", ["stay", "boutique_apartment"]),
            ("move", ["mobility", "automotive", "transport", "parking", "stall"]),
            ("celebrate", ["party", "private-party", "celebration"]), ("services", ["service", "green"])
        ]
        for (expected, categories) in groups {
            for category in categories {
                let row = offering(kind: .party, category: category, capability: "book")
                XCTAssertEqual(NativeDiscoverBookablePresentation.rail(category: category), expected)
                for selected in NativeDiscoverBookablePresentation.railTokens {
                    let matches = selected == "explore" || selected == expected
                    XCTAssertEqual(NativeDiscoverBrowsePolicy.matchesCategory(row, filter: selected), matches, "\(category) → \(selected)")
                    XCTAssertEqual(NativeDiscoverBookablePresentation.matchesCategory(category, filter: selected), matches)
                }
                XCTAssertTrue(NativeDiscoverBrowsePolicy.matchesCategory(row, filter: nil))
                XCTAssertTrue(NativeDiscoverBrowsePolicy.matchesCategory(row, filter: "all"))
                XCTAssertTrue(NativeDiscoverBrowsePolicy.matchesCategory(row, filter: category), "Legacy handoffs must select the grouped rail")
                XCTAssertEqual(NativeDiscoverBrowsePolicy.presentation(offering: row).capability, .details)
                XCTAssertNil(NativeDiscoverBrowsePolicy.executableActionTitle(offering: row))
            }
        }
        XCTAssertFalse(NativeDiscoverBrowsePolicy.matchesCategory(offering(category: "unknown-domain"), filter: "eat_drink"))
        XCTAssertFalse(NativeDiscoverBrowsePolicy.matchesCategory(offering(), filter: "host"))
        XCTAssertTrue(NativeDiscoverBookablePresentation.matchesCategory("unknown-domain", filter: "explore"))
    }

    func testSuppliedCategoriesRefineReferencesWithoutInventingSupply() {
        XCTAssertTrue(NativeDiscoverBookablePresentation.matchesCategory("service", filter: "wellness", sourceCategory: "Spa"))
        XCTAssertTrue(NativeDiscoverBookablePresentation.matchesCategory("service", filter: "eat_drink", sourceCategory: "Catering"))
        XCTAssertTrue(NativeDiscoverBookablePresentation.matchesCategory("venue", filter: "create_learn", sourceCategory: "Workshop"))
        XCTAssertTrue(NativeDiscoverBookablePresentation.matchesCategory("service", filter: "services", sourceCategory: "Unspecified"))
        XCTAssertTrue(NativeDiscoverBookablePresentation.matchesCategory("service", filter: "events", sourceCategory: "Event Pass"))
        XCTAssertTrue(NativeDiscoverBookablePresentation.matchesCategory("dining", filter: "eat_drink", sourceCategory: "Services"), "A specific source type wins over a generic label")
        XCTAssertNil(NativeDiscoverBookablePresentation.referenceRail(type: "venue", sourceCategory: "Book now"))
        for rail in NativeDiscoverBookablePresentation.railTokens {
            let coffee = offering(category: rail)
            XCTAssertEqual(NativeDiscoverBrowsePolicy.presentation(offering: coffee).capability, .request)
            XCTAssertEqual(NativeDiscoverBrowsePolicy.presentation(offering: offering(category: rail, capability: "book")).capability, .details)
        }
    }

    @MainActor
    func testRetainedServiceCardsUseTheirSuppliedCategoriesNotTheirTitles() throws {
        let kitchen = NativeDiscoverSummary(id: "partner-kitchen", type: "service", title: "Partner Kitchen", subtitle: "", distance: "Service", rating: "New", icon: "fork.knife", verified: false, entryType: "free", cta: "Plan Dining", imageUrl: nil, categoryLabel: "Dining", badgeText: "", metadataLine: "", features: [], vibeScore: 6, availability: "", membershipRequired: false)
        XCTAssertTrue(NativeDiscoverBookablePresentation.matchesCategory(kitchen.type, filter: "eat_drink", sourceCategory: kitchen.categoryLabel))
        XCTAssertFalse(NativeDiscoverBookablePresentation.matchesCategory(kitchen.type, filter: "services", sourceCategory: kitchen.categoryLabel))
        XCTAssertEqual(NativeDiscoverBrowsePolicy.referencePresentation(for: kitchen).capability, .details)
        for card in [NativeTabContentStore.rideHandoffCard] {
            XCTAssertTrue(NativeDiscoverBookablePresentation.matchesCategory(card.type, filter: "move", sourceCategory: card.categoryLabel))
            XCTAssertEqual(NativeDiscoverBrowsePolicy.referencePresentation(for: card).capability, .details)
        }
    }

    func testReferencesNeverClaimSupportedActionOrAvailability() {
        let reference = NativeDiscoverBrowsePolicy.presentation(offering: nil)
        XCTAssertEqual(reference.capability, .details)
        XCTAssertEqual(reference.statusLabel, "Listed")
        XCTAssertNil(reference.primaryActionTitle)
        XCTAssertNil(reference.actionHex)
        XCTAssertEqual(reference.ringStyle, .dot)
        XCTAssertEqual(NativeDiscoverBrowsePolicy.availabilityLine(offering: nil), "Place discovery · Bytspot does not control availability")
        for subtitle in ["Live venue from bytspot-api", "Here", "Confirmed", "Limited seats", "Premium", "Available now", "Verified place"] {
            XCTAssertNil(NativeDiscoverBrowsePolicy.referenceSubtitle(subtitle))
        }
        XCTAssertEqual(NativeDiscoverBrowsePolicy.referenceSubtitle("  10 Main Street  "), "10 Main Street")
        XCTAssertNil(NativeDiscoverBrowsePolicy.referenceSubtitle("  "))
    }

    @MainActor
    func testLegacySummaryControlAndVerificationNeverPromoteReferenceCTA() {
        let verifiedVendorShaped = NativeDiscoverSummary(id: "vendor-shaped", type: "service", title: "Vendor Shaped", subtitle: "", distance: "Pass", rating: "4.9", icon: "ticket.fill", verified: true, entryType: "paid", cta: "View Pass", imageUrl: nil, categoryLabel: "Event Pass", badgeText: "", metadataLine: "", features: [], vibeScore: 9, availability: "Available", membershipRequired: true, control: NativeDiscoverCardControl.vendor)
        let references = [NativeTabContentStore.rideHandoffCard, verifiedVendorShaped]
        for card in references {
            let presentation = NativeDiscoverBrowsePolicy.referencePresentation(for: card)
            XCTAssertEqual(presentation.capability, .details)
            XCTAssertEqual(presentation.statusLabel, "Listed")
            XCTAssertNil(presentation.primaryActionTitle)
            XCTAssertNil(presentation.actionHex)
        }
    }

    func testDiscoverSourceKeepsActionsSeparateAndRemovesObsoleteBrowseControls() throws {
        let sourceURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/NativeShellView.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private struct NativeDiscoverView: View {"))
        let end = try XCTUnwrap(source.range(of: "private struct NativeSpecialDiscoverCard: View {"))
        let browse = String(source[start.lowerBound..<end.lowerBound])
        for forbidden in ["entryFilter", "sortBy", "savedOnly", "savedCardIDs", "skippedCardIDs", "NativeDiscoverIntroCard", "liveSourceStrip", "Prime Path", "toggleFavorite", "skipCard", "heroContrastWash", "cardFulfillment", ".gesture(DragGesture", "LinearGradient", "RadialGradient", "NativeTheme.purple", "NativeTheme.cyan", "NativeRemoteImage"] {
            XCTAssertFalse(browse.contains(forbidden), "Discover reintroduced obsolete browse behavior: \(forbidden)")
        }
        // The only tap gesture is the More nearby row's, which must not fire after a sideways drag.
        let row = try XCTUnwrap(browse.range(of: "private func discoverMoreNearbyRow("))
        let rowEnd = try XCTUnwrap(browse.range(of: "private func discoverFeatureCard(", range: row.upperBound..<browse.endIndex))
        XCTAssertEqual(browse.components(separatedBy: ".onTapGesture").count - 1, 1)
        XCTAssertTrue(browse[row.lowerBound..<rowEnd.lowerBound].contains(".onTapGesture(perform: open)"))
        XCTAssertTrue(browse.contains("Button(action: openDetails)"))
        XCTAssertTrue(browse.contains("Button(action: primaryAction)"))
        XCTAssertTrue(browse.contains("Button(action: addToPlan)"))
        XCTAssertTrue(browse.contains(".sheet(item: $planSelection, onDismiss: finishPlanDismissal)"))
        XCTAssertTrue(browse.contains("suggestedSpotID: request.spotID"))
        XCTAssertTrue(browse.contains("api.bookables(category: \"coffee\")"))
        XCTAssertTrue(browse.contains("api.bookables(category: \"events\")"))
        XCTAssertTrue(browse.contains(".background(NativeDeepSpaceGround())"))
        XCTAssertTrue(browse.contains("static let filterRowCount = 1"))
        XCTAssertTrue(browse.contains("NativeDiscoverBookablePresentation.matchesCategory($0.type, filter: filter, sourceCategory: $0.categoryLabel)"))
        XCTAssertTrue(browse.contains("browseCards(matching: selectedFilter)"))
        XCTAssertTrue(browse.contains("NativeLocationAwareUIContent.discoverCards(in: regionalSnapshot, matching: nil)"))
        XCTAssertTrue(browse.contains("NativeVendorExperience.isDiscoveryReference(id: $0.id)"))
        XCTAssertTrue(browse.contains(".background(NativeVendorSurface())"))
        XCTAssertFalse(browse.contains("capabilitySummary"))
        XCTAssertFalse(browse.contains("vendorReview"))
        XCTAssertFalse(browse.contains(".frame(height: Self.cardHeight)"))
        XCTAssertFalse(browse.contains(".frame(height: Self.bodyHeight"))
    }

    func testOnlyExecutableCoffeeRequestGetsBlueAction() {
        let request = NativeDiscoverBrowsePolicy.presentation(offering: offering())
        XCTAssertEqual(request.primaryActionTitle, "Request")
        XCTAssertEqual(request.actionHex, 0x00BFFF)
        XCTAssertEqual(request.ringStyle, .dashed)
        XCTAssertEqual(request.availabilityLine, "Subject to host acceptance")
        for capability in ["book", "redirect", "details", "unknown"] {
            let card = NativeDiscoverBrowsePolicy.presentation(offering: offering(capability: capability))
            XCTAssertNil(card.primaryActionTitle)
            XCTAssertNil(card.actionHex)
        }
        XCTAssertNil(NativeDiscoverBrowsePolicy.presentation(offering: offering("invalid/id")).primaryActionTitle)
    }

    func testReadOnlyPartyPreviewCannotAdvertiseBookOrRequest() {
        for capability in ["book", "request", "redirect", "details"] {
            let party = offering("party-a", kind: .party, category: "dining", capability: capability)
            XCTAssertNil(NativeDiscoverBrowsePolicy.executableActionTitle(offering: party))
            XCTAssertEqual(NativeDiscoverBrowsePolicy.presentation(offering: party).capability, .details,
                           "Party admission is separate from place booking, even when Plan projection uses book internally.")
            XCTAssertEqual(NativeDiscoverBrowsePolicy.partyRoute(offering: party)?.partyID, "party-a")
            XCTAssertTrue(NativeDiscoverBrowsePolicy.availabilityLine(offering: party).contains("Party admission"))
            let selection = NativeDiscoverPlanSelection(title: party.title, needKind: party.category, offering: party)
            XCTAssertEqual(selection.offering?.selection, party.selection)
            XCTAssertEqual(selection.addRequest(planID: "plan-a").path, "/trpc/plans.addBookables")
        }
        XCTAssertNil(NativeDiscoverBrowsePolicy.partyRoute(offering: offering()))
        XCTAssertNil(NativeDiscoverBrowsePolicy.partyRoute(offering: offering("party-a?other=id", kind: .party)))
    }

    private func invitationFixture(id: String = "party-a", accessMode: String = "free-rsvp",
                                   disclosure: String = "public", capacity: Int = 40,
                                   tier: String = "green", scheduledDate: String = "2026-09-24T20:00:00Z") -> NativePartyPassRecord {
        NativePartyPassRecord(id: id, title: "An evening together", tagline: nil, hostName: "Host",
                              scheduledDate: scheduledDate, locationLabel: "Private studio address",
                              locationDisclosure: disclosure, accessMode: accessMode, capacity: capacity,
                              requiredTier: tier, coverURL: nil, hostDestinations: [], hostHandle: nil,
                              endsAt: nil, runOfShow: [], recapAvailable: false, recapPhotoCount: 0, sessions: [])
    }

    func testInvitationEntryDescribesRequirementsNotAdmission() {
        let rsvp = NativePartyInvitationPresentation(party: invitationFixture())
        XCTAssertEqual(rsvp.entryTitle, "RSVP required")
        XCTAssertTrue(rsvp.entryNote.contains("does not reserve"))
        let approval = NativePartyInvitationPresentation(party: invitationFixture(accessMode: "private-approval"))
        XCTAssertEqual(approval.entryTitle, "Host approval required")
        XCTAssertTrue(approval.entryNote.contains("until the host approves"))
        let paid = NativePartyInvitationPresentation(party: invitationFixture(accessMode: "paid-ticket"))
        XCTAssertEqual(paid.entryTitle, "Ticket required")
        XCTAssertTrue(paid.entryNote.contains("separate purchases"))
        XCTAssertEqual(NativePartyInvitationPresentation(party: invitationFixture(accessMode: "unknown")).entryTitle,
                       "Entry details unavailable")
    }

    func testInvitationCapacityIsNotRemainingInventoryAndBaselineIsNotPremium() {
        let presentation = NativePartyInvitationPresentation(party: invitationFixture())
        XCTAssertEqual(presentation.capacityLabel, "40 guests maximum")
        XCTAssertNil(presentation.membershipLabel)
        XCTAssertEqual(NativePartyInvitationPresentation(party: invitationFixture(capacity: 0)).capacityLabel,
                       "Capacity not supplied")
        XCTAssertEqual(NativePartyInvitationPresentation(party: invitationFixture(tier: "black")).membershipLabel,
                       "Black membership required")
        XCTAssertEqual(NativePartyInvitationPresentation(party: invitationFixture(tier: "platinum")).membershipLabel,
                       "Platinum membership required")
    }

    func testInvitationNeverPromotesPrivateLocationLabels() {
        for disclosure in ["after-approval", "withheld", "unknown"] {
            let presentation = NativePartyInvitationPresentation(party: invitationFixture(disclosure: disclosure))
            XCTAssertFalse(presentation.locationLabel.contains("Private studio address"))
        }
        XCTAssertEqual(NativePartyInvitationPresentation(party: invitationFixture()).locationLabel,
                       "Private studio address")
    }

    func testInvitationDatesUseLocalFormattingAndPreserveLegacyLabels() throws {
        let date = try XCTUnwrap(NativeAccountDeletionFormat.date(fromISO: "2026-09-24T20:00:00Z"))
        XCTAssertEqual(NativePartyInvitationPresentation(party: invitationFixture()).scheduledDateLabel,
                       date.formatted(date: .abbreviated, time: .shortened))
        XCTAssertEqual(NativePartyInvitationPresentation(party: invitationFixture(scheduledDate: "Friday evening")).scheduledDateLabel,
                       "Friday evening")
    }

    func testInvitationStateRejectsOldAccountsAndRetries() {
        var state = NativePartyInvitationState()
        let first = state.begin(partyID: "party-a", userID: "user-a")
        state.finish(invitationFixture(), generation: first)
        XCTAssertNotNil(state.record(partyID: "party-a", userID: "user-a"))
        XCTAssertNil(state.record(partyID: "party-a", userID: "user-b"))
        XCTAssertNil(state.record(partyID: "party-b", userID: "user-a"))
        let second = state.begin(partyID: "party-a", userID: "user-b")
        state.finish(invitationFixture(), generation: first)
        XCTAssertNil(state.party)
        state.finish(invitationFixture(), generation: second)
        XCTAssertNotNil(state.record(partyID: "party-a", userID: "user-b"))
        state.invalidate()
        state.finish(invitationFixture(), generation: second)
        XCTAssertNil(state.party)
    }

    func testInvitationStateFailsClosedOnMissingOrMismatchedParty() {
        var state = NativePartyInvitationState()
        let first = state.begin(partyID: "party-a", userID: nil)
        state.finish(invitationFixture(id: "party-b"), generation: first)
        XCTAssertTrue(state.failed)
        XCTAssertNil(state.party)
        let retry = state.begin(partyID: "party-a", userID: nil)
        XCTAssertFalse(state.failed)
        state.finish(nil, generation: retry)
        XCTAssertTrue(state.failed)
    }

    func testCatalogDeduplicatesExactSourceNotTitleOrOfferingID() {
        let coffee = offering()
        let party = offering("spot-a", kind: .party, category: "events", capability: "book")
        let another = offering("spot-b")
        var state = NativeDiscoverCatalogState()
        let generation = state.begin(userID: "user-a")
        state.finish([party, coffee, coffee, another], generation: generation, userID: "user-a")
        XCTAssertEqual(state.rows(for: "user-a").map(\.selection.id), ["coffeeSpot:spot-a", "coffeeSpot:spot-b", "party:spot-a"])
        XCTAssertTrue(state.rows(for: "user-a").allSatisfy { $0.title == "Same title" })
        XCTAssertTrue(state.rows(for: "user-b").isEmpty)
        XCTAssertTrue(state.rows(for: nil).isEmpty)
    }

    func testConflictingDuplicateCapabilitiesFailClosed() {
        var state = NativeDiscoverCatalogState()
        let generation = state.begin(userID: "user-a")
        state.finish([offering(), offering(capability: "details")], generation: generation, userID: "user-a")
        XCTAssertTrue(state.offerings.isEmpty)
    }

    func testCatalogRefreshFailureClearsStaleOfferingsAndRetryRecovers() {
        var state = NativeDiscoverCatalogState()
        let first = state.begin(userID: "user-a")
        state.finish([offering()], generation: first, userID: "user-a")
        XCTAssertEqual(state.offerings.count, 1)
        let retry = state.begin(userID: "user-a")
        XCTAssertTrue(state.offerings.isEmpty)
        XCTAssertTrue(state.isLoading)
        state.finish(nil, generation: retry, userID: "user-a")
        XCTAssertTrue(state.failed)
        XCTAssertFalse(state.isLoading)
        state.finish([offering()], generation: first, userID: "user-a")
        XCTAssertTrue(state.offerings.isEmpty)
        let recovered = state.begin(userID: "user-a")
        state.finish([offering()], generation: recovered, userID: "user-a")
        XCTAssertFalse(state.failed)
        XCTAssertEqual(state.offerings.count, 1)
    }

    func testCatalogRejectsSignOutAndAccountABAResponses() {
        var state = NativeDiscoverCatalogState()
        let firstA = state.begin(userID: "user-a")
        let b = state.begin(userID: "user-b")
        let nextA = state.begin(userID: "user-a")
        state.finish([offering()], generation: firstA, userID: "user-a")
        state.finish([offering()], generation: b, userID: "user-b")
        XCTAssertTrue(state.offerings.isEmpty)
        state.finish([offering()], generation: nextA, userID: "user-a")
        XCTAssertEqual(state.offerings.count, 1)
        _ = state.begin(userID: nil)
        state.finish([offering()], generation: nextA, userID: "user-a")
        XCTAssertTrue(state.offerings.isEmpty)
        XCTAssertFalse(state.isLoading)
        XCTAssertFalse(state.failed)
    }

    @MainActor
    private func nearbyCard(_ id: String = "nearby-party", accessMode: String = "free-rsvp") throws -> NativeDiscoverSummary {
        try XCTUnwrap(NativeTabContentStore.partyDiscoverCard(from: [
            "id": id, "title": "Same title", "venueName": "Host's room",
            "startsAt": "2099-09-28T20:00:00Z", "accessMode": accessMode,
            "capability": "book", "requiredMembershipTier": "green",
            "latitude": 40.7128, "longitude": -74.0060, "distanceMiles": 0.2,
            "spacesRemaining": 12
        ]))
    }

    private func nearbySnapshot(_ cards: [NativeDiscoverSummary], source: NativeTabContentSnapshot.Source = .live,
                                error: String? = nil) -> NativeTabContentSnapshot {
        .init(venues: [], discoverCards: cards, events: [], source: source, lastUpdated: nil, errorMessage: error)
    }

    @MainActor
    func testHomePreservesAuthoritativeNearbyPartyOnlyInventory() throws {
        let card = try nearbyCard()
        let snapshot = nearbySnapshot([card])
        XCTAssertFalse(snapshot.hasTrustworthyLiveVenueInventory)
        XCTAssertFalse(snapshot.hasTrustworthyLiveEventInventory)
        let home = NativeHomeRegionPresentation.homeSafeSnapshot(snapshot)
        XCTAssertEqual(home.discoverCards, [card])
        XCTAssertEqual(home.trustworthyNearbyPartyCards, [card])
        XCTAssertTrue(NativeHomeRegionPresentation.hasTrustedLocalRecommendations(in: home))
        XCTAssertFalse(NativeHomeRegionPresentation.shouldShowLocalEmptyState(in: home,
            launchPicksCompleted: false, launchPickCount: 0))
        XCTAssertFalse(NativeHomeRegionPresentation.canPresentLaunchPicks(in: home), "An invitation is not a venue")
        XCTAssertEqual(NativeHomeRegionPresentation.homeSafeSnapshot(home), home)
    }

    @MainActor
    func testNearbyPartySurvivesNonAtlantaLocalizationButNotUnresolvedOrRemoteLocation() throws {
        let card = try nearbyCard()
        let local = NativeLocationCoordinate(latitude: 40.7128, longitude: -74.0060, isFallback: false)
        XCTAssertEqual(NativeTabContentStore.locationAwareCards([card], sourceVenues: [], location: local), [card])
        XCTAssertTrue(NativeTabContentStore.locationAwareCards([card], sourceVenues: [], location: .midtown).isEmpty)
        XCTAssertTrue(NativeTabContentStore.locationAwareCards([card], sourceVenues: [], location: .verifiedMidtown).isEmpty)
        let moved = NativeTabContentStore.locationSafeSnapshot(nearbySnapshot([card]), origin: local,
            bestValueOrigin: nil, current: .verifiedMidtown)
        XCTAssertTrue(moved.trustworthyNearbyPartyCards.isEmpty)
    }

    @MainActor
    func testNearbyDedupeUsesActualCatalogPartyIdentityNotTitlesOrPrefixes() throws {
        let card = try nearbyCard()
        let snapshot = nearbySnapshot([card, card])
        let matching = offering("nearby-party", kind: .party, category: "events")
        XCTAssertTrue(NativeDiscoverBrowsePolicy.nearbyInvitations(in: snapshot, catalog: [matching]).isEmpty)
        for unrelated in [offering("different-party", kind: .party), offering("nearby-party", kind: .coffeeSpot)] {
            XCTAssertEqual(NativeDiscoverBrowsePolicy.nearbyInvitations(in: snapshot, catalog: [unrelated]), [card])
        }
        let other = try nearbyCard("different-party")
        let local = NativeLocationCoordinate(latitude: 40.7128, longitude: -74.0060, isFallback: false)
        let deck = NativeTabContentStore.liveDiscoverCards(apiCards: [], venues: [], parties: [card, other], location: local)
        XCTAssertEqual(deck.compactMap { $0.nearbyParty?.partyID }, ["nearby-party", "different-party"],
            "Different parties may share a title")
    }

    @MainActor
    func testCircleAndCatalogGapInvitationsSurviveEmptyFailedAndPartialCatalog() throws {
        // The nearby DTO deliberately omits audience IDs: the authenticated
        // server gate, not client-created bookable facts, authorizes this row.
        let card = try nearbyCard("eligible-circle-party")
        let snapshot = nearbySnapshot([card])
        var catalog = NativeDiscoverCatalogState()
        let generation = catalog.begin(userID: "viewer")
        XCTAssertEqual(NativeDiscoverBrowsePolicy.nearbyInvitations(in: snapshot, catalog: catalog.rows(for: "viewer")), [card])
        catalog.finish(nil, generation: generation, userID: "viewer")
        XCTAssertTrue(catalog.failed)
        XCTAssertEqual(NativeDiscoverBrowsePolicy.nearbyInvitations(in: snapshot, catalog: catalog.rows(for: "viewer")), [card])
        let retry = catalog.begin(userID: "viewer")
        catalog.finish([offering("outside-nearby-page", kind: .party)], generation: retry, userID: "viewer")
        XCTAssertEqual(NativeDiscoverBrowsePolicy.nearbyInvitations(in: snapshot, catalog: catalog.rows(for: "viewer")), [card])
        XCTAssertEqual(card.nearbyParty?.partyID, "eligible-circle-party")
        let line = NativeDiscoverBrowsePolicy.availabilityLine(offering: nil, nearbyParty: card.nearbyParty)
        XCTAssertTrue(line.contains("12 left"))
        XCTAssertTrue(line.contains("Party admission is separate"))
        XCTAssertFalse(NativeVendorExperience.isDiscoveryReference(id: card.id), "Never relax the venue-route guard")
        let presentation = NativeDiscoverBrowsePolicy.referencePresentation(for: card)
        XCTAssertEqual(presentation.capability, .details, "Nearby's legacy book label is not catalog authority")
        XCTAssertNil(presentation.primaryActionTitle)
    }

    @MainActor
    func testFullPaidInvitationSurvivesHomeAndDiscoverWithoutBookingPromise() throws {
        let card = try XCTUnwrap(NativeTabContentStore.partyDiscoverCard(from: [
            "id": "full-paid-party", "title": "Full gathering", "startsAt": "2099-09-28T20:00:00Z",
            "accessMode": "paid-ticket", "spacesRemaining": 0,
            "latitude": 40.7128, "longitude": -74.0060
        ]))
        let home = NativeHomeRegionPresentation.homeSafeSnapshot(nearbySnapshot([card]))
        XCTAssertEqual(home.trustworthyNearbyPartyCards, [card])
        XCTAssertEqual(NativeDiscoverBrowsePolicy.nearbyInvitations(in: home, catalog: []), [card])
        XCTAssertEqual(card.entryType, "paid")
        XCTAssertTrue(NativeDiscoverBrowsePolicy.availabilityLine(offering: nil, nearbyParty: card.nearbyParty).contains("Full"))
        XCTAssertEqual(NativeDiscoverBrowsePolicy.referencePresentation(for: card).capability, .details)
    }

    @MainActor
    func testPrivateMalformedAndUnprovenancePartyCardsStayExcluded() throws {
        let card = try nearbyCard()
        // All the same display claims, but no nearby decoder provenance.
        let unproven = NativeDiscoverSummary(id: card.id, type: card.type, title: card.title,
            subtitle: card.subtitle, distance: card.distance, rating: card.rating, icon: card.icon,
            verified: true, entryType: card.entryType, cta: "View party", imageUrl: nil,
            categoryLabel: card.categoryLabel, badgeText: "LIVE API", metadataLine: card.metadataLine,
            features: card.features, vibeScore: 10, availability: card.availability, membershipRequired: true)
        XCTAssertNil(unproven.nearbyParty)
        XCTAssertTrue(NativeHomeRegionPresentation.homeSafeSnapshot(nearbySnapshot([unproven])).discoverCards.isEmpty)
        XCTAssertFalse(NativeHomeRegionPresentation.hasTrustedLocalRecommendations(in: nearbySnapshot([unproven])))
        XCTAssertTrue(NativeDiscoverBrowsePolicy.nearbyInvitations(in: nearbySnapshot([unproven]), catalog: []).isEmpty)
        for snapshot in [nearbySnapshot([card], source: .fallback), nearbySnapshot([card], error: "Unavailable")] {
            XCTAssertTrue(snapshot.trustworthyNearbyPartyCards.isEmpty)
            XCTAssertFalse(NativeHomeRegionPresentation.hasTrustedLocalRecommendations(in: snapshot))
        }
        let valid: [String: Any] = ["id": "party", "title": "Party", "startsAt": "2099-09-28T20:00:00Z", "accessMode": "free-rsvp"]
        for (key, value) in [("accessMode", "private-approval"), ("accessMode", "unknown"),
                             ("locationDisclosure", "withheld"), ("locationDisclosure", "after-approval"),
                             ("templateId", "private-party"), ("status", "draft"), ("id", "bad/id")] {
            var invalid = valid
            invalid[key] = value
            XCTAssertNil(NativeTabContentStore.partyDiscoverCard(from: invalid), "\(key)=\(value)")
        }
        var missingAccess = valid
        missingAccess.removeValue(forKey: "accessMode")
        XCTAssertNil(NativeTabContentStore.partyDiscoverCard(from: missingAccess))
    }

    func testPerishablePartyLeadsEvenSupportedCoffee() {
        XCTAssertTrue(NativeDiscoverBrowsePolicy.precedes(supported: false, relevance: 0, id: "z",
            otherSupported: true, otherRelevance: 999, otherID: "a", isParty: true, otherIsParty: false))
        XCTAssertFalse(NativeDiscoverBrowsePolicy.precedes(supported: true, relevance: 999, id: "a",
            otherSupported: false, otherRelevance: 0, otherID: "z", isParty: false, otherIsParty: true))
    }

    func testSupportedThenRelevanceThenStableIdentityOrdering() {
        XCTAssertTrue(NativeDiscoverBrowsePolicy.precedes(supported: true, relevance: 0, id: "z", otherSupported: false, otherRelevance: 999, otherID: "a"))
        XCTAssertTrue(NativeDiscoverBrowsePolicy.precedes(supported: false, relevance: 20, id: "z", otherSupported: false, otherRelevance: 10, otherID: "a"))
        XCTAssertTrue(NativeDiscoverBrowsePolicy.precedes(supported: false, relevance: 10, id: "a", otherSupported: false, otherRelevance: 10, otherID: "z"))
        XCTAssertFalse(NativeDiscoverBrowsePolicy.precedes(supported: false, relevance: 10, id: "a", otherSupported: false, otherRelevance: 10, otherID: "a"))
    }

    func testAddToPlanNeverContinuesToCoffeeHold() {
        let selection = NativeDiscoverPlanSelection(title: "Coffee", needKind: "coffee", offering: offering())
        var intent = NativeDiscoverPlanIntent()
        intent.begin(selection: selection, userID: "user-a", requestCoffee: false)
        XCTAssertTrue(intent.acceptAdded(planID: "plan-a", selectionID: selection.id, userID: "user-a"))
        XCTAssertNil(intent.takeCoffeeRequest(userID: "user-a"))
        let reference = NativeDiscoverPlanSelection(title: "Coffee", needKind: "coffee")
        XCTAssertNil(reference.offering)
        XCTAssertEqual(reference.addRequest(planID: "plan-a").path, "/trpc/plans.attach")
    }

    func testCoffeeRequestWaitsForPlanSuccessThenContinuesOnceWithExactSpot() throws {
        let selection = NativeDiscoverPlanSelection(title: "Coffee", needKind: "coffee", offering: offering("exact-spot"))
        var intent = NativeDiscoverPlanIntent()
        intent.begin(selection: selection, userID: "user-a", requestCoffee: true)
        XCTAssertNil(intent.takeCoffeeRequest(userID: "user-a"), "Cancelling or failing the Plan add cannot request coffee")
        intent.begin(selection: selection, userID: "user-a", requestCoffee: true)
        XCTAssertTrue(intent.acceptAdded(planID: "exact-plan", selectionID: selection.id, userID: "user-a"))
        let request = try XCTUnwrap(intent.takeCoffeeRequest(userID: "user-a"))
        XCTAssertEqual(request.planID, "exact-plan")
        XCTAssertEqual(request.spotID, "exact-spot")
        XCTAssertEqual(request.userID, "user-a")
        XCTAssertNil(intent.takeCoffeeRequest(userID: "user-a"))
    }

    func testCoffeeContinuationRejectsStaleSelectionAndAccountChanges() {
        let selection = NativeDiscoverPlanSelection(title: "Coffee", needKind: "coffee", offering: offering())
        var intent = NativeDiscoverPlanIntent()
        intent.begin(selection: selection, userID: "user-a", requestCoffee: true)
        XCTAssertFalse(intent.acceptAdded(planID: "plan-a", selectionID: UUID(), userID: "user-a"))
        XCTAssertFalse(intent.acceptAdded(planID: "plan-a", selectionID: selection.id, userID: "user-b"))
        XCTAssertFalse(intent.acceptAdded(planID: "plan-a", selectionID: selection.id, userID: nil))
        XCTAssertTrue(intent.acceptAdded(planID: "plan-a", selectionID: selection.id, userID: "user-a"))
        XCTAssertNil(intent.takeCoffeeRequest(userID: "user-b"))
        XCTAssertNil(intent.takeCoffeeRequest(userID: "user-a"))
    }
}

private final class NativePartyURLProtocolStub: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    static func bodyData(for request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 1_024)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data.isEmpty ? nil : data
    }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "party.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.badServerResponse) }
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

private enum NativePartyPendingImageTestSupport {
    /// Mirrors what PHPicker hands back: `size` in points, with the device
    /// scale carrying the real pixel count. A points-only reading of this
    /// image understates its true resolution by `scale`.
    @MainActor
    static func image(pixelWidth: Int, pixelHeight: Int, scale: CGFloat) -> UIImage {
        let points = CGSize(width: CGFloat(pixelWidth) / scale, height: CGFloat(pixelHeight) / scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        return UIGraphicsImageRenderer(size: points, format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: points))
        }
    }

    /// Per-pixel random colour at 1x, which JPEG cannot compress well.
    static func noiseImage(pixelWidth: Int, pixelHeight: Int) -> UIImage {
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 255, count: pixelWidth * pixelHeight * 4)
        for index in stride(from: 0, to: bytes.count, by: 4) {
            bytes[index] = UInt8.random(in: 0...255, using: &generator)
            bytes[index + 1] = UInt8.random(in: 0...255, using: &generator)
            bytes[index + 2] = UInt8.random(in: 0...255, using: &generator)
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let cgImage = CGImage(width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pixelWidth * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
    }
}

/// CI-runnable promotion of the launch-time `NativeMapParitySelfTests` pure-function
/// suites for the L2/L3 trust engine. These exercise the same locked, pure API the
/// `precondition` self-tests do (so drift is caught on every PR, not only when the
/// opt-in `BYT_NATIVE_ROOT=1` simulator root boots) — the engine, the descent rings,
/// and the irreversibility invariant. Mirrors contracts/native-trust-contract.json.
final class BytspotTrustEngineTests: XCTestCase {
    private let arm = NativeProximityGate.radiusMeters
    private let exit = NativeProximityGate.exitMeters
    private let floor = NativeProximityGate.accuracyFloorMeters
    private let preStage = NativeProximityGate.preStageMeters
    private let discovery = NativeProximityGate.discoveryMeters

    @MainActor
    func testLocationPermissionRequestPolicyPromptsOnlyWhenUndecided() {
        XCTAssertEqual(NativeLocationStore.requestAction(locationServicesEnabled: true, authorizationState: .notDetermined), .requestWhenInUse)
        XCTAssertEqual(NativeLocationStore.requestAction(locationServicesEnabled: true, authorizationState: .allowed), .requestLocation)
        XCTAssertEqual(NativeLocationStore.requestAction(locationServicesEnabled: true, authorizationState: .denied), .none)
        XCTAssertEqual(NativeLocationStore.requestAction(locationServicesEnabled: true, authorizationState: .restricted), .none)
        XCTAssertEqual(NativeLocationStore.requestAction(locationServicesEnabled: false, authorizationState: .notDetermined), .none)
    }

    func testRecentSystemLocationSeedsNearbyContentButNotCheckIn() {
        let now = Date()
        func fix(age: TimeInterval, accuracy: CLLocationAccuracy) -> CLLocation {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: 33.7816, longitude: -84.3830), altitude: 0,
                       horizontalAccuracy: accuracy, verticalAccuracy: 10, timestamp: now.addingTimeInterval(-age))
        }
        let twoMinutesOld = fix(age: 120, accuracy: 65)
        XCTAssertEqual(NativeLocationStore.recentSystemLocation(twoMinutesOld, now: now), twoMinutesOld)
        XCTAssertNil(NativeLocationStore.coordinateForCheckIn(location: twoMinutesOld, now: now))
        XCTAssertNil(NativeLocationStore.recentSystemLocation(nil, now: now))
        XCTAssertNil(NativeLocationStore.recentSystemLocation(fix(age: 6 * 60, accuracy: 65), now: now))
        XCTAssertNil(NativeLocationStore.recentSystemLocation(fix(age: 30, accuracy: 1_500), now: now))
        XCTAssertNil(NativeLocationStore.recentSystemLocation(fix(age: 30, accuracy: -1), now: now))
        XCTAssertNil(NativeLocationStore.recentSystemLocation(fix(age: -30, accuracy: 65), now: now))
        let nullIsland = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 0, longitude: 0), altitude: 0,
                                    horizontalAccuracy: 65, verticalAccuracy: 10, timestamp: now.addingTimeInterval(-30))
        XCTAssertNil(NativeLocationStore.recentSystemLocation(nullIsland, now: now))
    }

    @MainActor
    func testNearbyTabsTriggerLocationResolution() {
        XCTAssertTrue(BytspotNativeShellView.requiresLocationForNearbyContent(.discover))
        XCTAssertTrue(BytspotNativeShellView.requiresLocationForNearbyContent(.map))
        XCTAssertFalse(BytspotNativeShellView.requiresLocationForNearbyContent(.home))
        XCTAssertFalse(BytspotNativeShellView.requiresLocationForNearbyContent(.concierge))
        XCTAssertFalse(BytspotNativeShellView.requiresLocationForNearbyContent(.profile))
    }

    @MainActor
    func testDeepLinkedNearbyTabsUseTheLocationResolutionPolicy() throws {
        let coordinator = NativeNavigationCoordinator()
        XCTAssertTrue(coordinator.handle(url: try XCTUnwrap(URL(string: "bytspot://discover"))))
        XCTAssertEqual(coordinator.requestedTab, .discover)
        XCTAssertTrue(BytspotNativeShellView.requiresLocationForNearbyContent(try XCTUnwrap(coordinator.requestedTab)))

        XCTAssertTrue(coordinator.handle(url: try XCTUnwrap(URL(string: "bytspot://map"))))
        XCTAssertEqual(coordinator.requestedTab, .map)
        XCTAssertTrue(BytspotNativeShellView.requiresLocationForNearbyContent(try XCTUnwrap(coordinator.requestedTab)))
    }

    @MainActor
    func testNativeRoutingDoesNotRouteLegacyGroupEvents() throws {
        let coordinator = NativeNavigationCoordinator()
        XCTAssertFalse(coordinator.handle(url: try XCTUnwrap(URL(string: "bytspot://group/legacy-event"))))
        XCTAssertNil(coordinator.requestedDestination)
    }

    @MainActor
    func testNativeRoutingPreservesCanonicalPartyPassHandoffs() throws {
        let coordinator = NativeNavigationCoordinator()
        let universal = try XCTUnwrap(URL(string: "https://bytspot.app/party/party-1?source=host-studio-party&handoff=1"))
        XCTAssertTrue(coordinator.handle(url: universal))
        guard case .party(let universalRoute) = coordinator.requestedDestination else { return XCTFail("Expected Party destination") }
        XCTAssertEqual(universalRoute.partyID, "party-1")

        let deepLink = try XCTUnwrap(URL(string: "bytspot://party/party-1"))
        XCTAssertTrue(coordinator.handle(url: deepLink))
        guard case .party(let deepLinkRoute) = coordinator.requestedDestination else { return XCTFail("Expected Party destination") }
        XCTAssertEqual(deepLinkRoute.partyID, "party-1")
        XCTAssertNil(NativePartyPassRoute(url: try XCTUnwrap(URL(string: "https://example.com/party/party-1"))))
    }

    /// A default App Clip link opens the full app whenever it is installed, so
    /// the app must read the same party the Clip reads instead of treating the
    /// Clip bundle id in `p` as a Black patch.
    @MainActor
    func testDefaultAppClipLinkOpensPartyRatherThanBlackPatch() throws {
        let bundleID = "com.bytspot.app.Clip"
        let openPass = try XCTUnwrap(URL(string: "https://appclip.apple.com/id?p=\(bundleID)&partyId=party-1"))

        let route = try XCTUnwrap(NativePartyPassRoute(url: openPass))
        XCTAssertEqual(route.partyID, "party-1")

        let coordinator = NativeNavigationCoordinator()
        XCTAssertTrue(coordinator.handle(url: openPass))
        guard case .party(let handled) = coordinator.requestedDestination else { return XCTFail("Expected Party destination") }
        XCTAssertEqual(handled.partyID, "party-1")

        // www-prefixed variant must resolve identically.
        XCTAssertEqual(NativePartyPassRoute(url: try XCTUnwrap(URL(string: "https://www.appclip.apple.com/id?p=\(bundleID)&partyId=party-2")))?.partyID, "party-2")
        // Without a party the link is not a party route; it must not invent one.
        XCTAssertNil(NativePartyPassRoute(url: try XCTUnwrap(URL(string: "https://appclip.apple.com/id?p=\(bundleID)"))))
    }

    /// The unified tier contract must never read a Bytspot bundle id as a tier,
    /// while still honouring every historical patch code.
    func testBundleIdentifierNeverCodesATier() {
        XCTAssertNil(BytspotTier.codedTier("com.bytspot.app.Clip"))
        XCTAssertNil(BytspotTier.codedTier("com.bytspot.app"))
        XCTAssertNil(BytspotTier.codedTier("VENUE-1234"))
        XCTAssertEqual(BytspotTier.codedTier("BLACK-123"), .black)
        XCTAssertEqual(BytspotTier.codedTier("BYT-B-123"), .black)
        XCTAssertEqual(BytspotTier.codedTier("BYT424-0301-B"), .black)
        XCTAssertEqual(BytspotTier.codedTier("PATCH_P"), .platinum)
        XCTAssertEqual(BytspotTier.codedTier("PATCH.G"), .green)
    }

    func testPartyPassContinuationBypassesFirstRunLaunchFlow() throws {
        let partyURL = try XCTUnwrap(URL(string: "https://bytspot.app/party/party-1?checkout=success"))
        let partyRoute = try XCTUnwrap(NativePartyPassRoute(url: partyURL))

        XCTAssertTrue(NativeAuthLaunchContract.bypassesLaunchFlow(for: .party(partyRoute)))
        XCTAssertFalse(NativeAuthLaunchContract.bypassesLaunchFlow(for: .accessWallet))
        XCTAssertFalse(NativeAuthLaunchContract.bypassesLaunchFlow(for: nil))
    }

    func testExternalLinkDestinationsBypassLaunchSuppression() throws {
        // Party share links and Stripe Checkout returns arrive as `.party`
        // destinations during the cold-start / post-auth hold window; they are
        // explicit user intent and must not be swallowed like stale tab requests.
        let partyURL = try XCTUnwrap(URL(string: "https://bytspot.app/party/party-1?checkout=success"))
        let partyRoute = try XCTUnwrap(NativePartyPassRoute(url: partyURL))
        XCTAssertTrue(BytspotNativeShellView.destinationBypassesLaunchSuppression(.party(partyRoute)))

        let patchURL = try XCTUnwrap(URL(string: "https://bytspot.app/p/BYT424-0301"))
        let patchRoute = try XCTUnwrap(BytspotPatchRoute(url: patchURL))
        XCTAssertTrue(BytspotNativeShellView.destinationBypassesLaunchSuppression(.patch(patchRoute)))

        XCTAssertFalse(BytspotNativeShellView.destinationBypassesLaunchSuppression(.profile))
        XCTAssertFalse(BytspotNativeShellView.destinationBypassesLaunchSuppression(.accessWallet))
    }

    private func evidence(
        discovery: Bool = true,
        meters: CLLocationDistance? = nil,
        accuracy: CLLocationAccuracy = 0,
        wasInZone: Bool = false,
        token: Bool = false,
        nfc: Bool = false
    ) -> BytspotTrustEvidence {
        BytspotTrustEvidence(staticDiscoveryReached: discovery, nearestVerifiedMeters: meters, horizontalAccuracy: accuracy, wasInZone: wasInZone, signedTokenVerified: token, nfcCounterVerified: nfc)
    }

    // MARK: - directScanPermitted (the load-bearing L2 gate)

    func testGateDeniedWhenDistanceUnknown() {
        XCTAssertFalse(NativeProximityGate.directScanPermitted(nearestVerifiedMeters: nil))
    }

    func testGateBoundaryArmsAtRadiusAndInside() {
        XCTAssertTrue(NativeProximityGate.directScanPermitted(nearestVerifiedMeters: arm))
        XCTAssertTrue(NativeProximityGate.directScanPermitted(nearestVerifiedMeters: 0))
        XCTAssertFalse(NativeProximityGate.directScanPermitted(nearestVerifiedMeters: arm + 1))
    }

    func testGateAccuracyFusionFailsafe() {
        XCTAssertTrue(NativeProximityGate.directScanPermitted(nearestVerifiedMeters: 0, horizontalAccuracy: floor))
        XCTAssertFalse(NativeProximityGate.directScanPermitted(nearestVerifiedMeters: 0, horizontalAccuracy: floor + 1))
        XCTAssertFalse(NativeProximityGate.directScanPermitted(nearestVerifiedMeters: 0, horizontalAccuracy: -1))
    }

    func testGateSchmittHysteresis() {
        let between = arm + 5
        XCTAssertFalse(NativeProximityGate.directScanPermitted(nearestVerifiedMeters: between, wasInZone: false))
        XCTAssertTrue(NativeProximityGate.directScanPermitted(nearestVerifiedMeters: between, wasInZone: true))
        XCTAssertFalse(NativeProximityGate.directScanPermitted(nearestVerifiedMeters: exit + 1, wasInZone: true))
        XCTAssertGreaterThan(exit, arm, "Schmitt release radius must be wider than the arm radius.")
    }

    // MARK: - BytspotTrustEngine.reduce (the single authority)

    func testReducerFailSafeBaseline() {
        XCTAssertEqual(BytspotTrustEngine.reduce(.none), .anonymous)
        XCTAssertEqual(BytspotTrustEngine.reduce(evidence(discovery: false, meters: 0, token: true, nfc: true)), .anonymous)
    }

    func testReducerL2FailSafeOnBadLocation() {
        XCTAssertEqual(BytspotTrustEngine.reduce(evidence(meters: nil)), .staticDiscovery)
        XCTAssertEqual(BytspotTrustEngine.reduce(evidence(meters: 0, accuracy: -1)), .staticDiscovery)
    }

    func testReducerNoRungSkip() {
        let outOfZone: CLLocationDistance = 9_999
        let inZone = arm - 10
        XCTAssertEqual(BytspotTrustEngine.reduce(evidence(meters: outOfZone, token: true, nfc: true)), .staticDiscovery)
        XCTAssertEqual(BytspotTrustEngine.reduce(evidence(meters: inZone, nfc: true)), .proximate)
    }

    func testReducerStrictMonotonicity() {
        let outOfZone: CLLocationDistance = 9_999
        let inZone = arm - 10
        let ladder: [BytspotTrustLevel] = [
            BytspotTrustEngine.reduce(evidence(meters: outOfZone)),
            BytspotTrustEngine.reduce(evidence(meters: inZone)),
            BytspotTrustEngine.reduce(evidence(meters: inZone, token: true)),
            BytspotTrustEngine.reduce(evidence(meters: inZone, token: true, nfc: true)),
        ]
        XCTAssertEqual(ladder, [.staticDiscovery, .proximate, .signedToken, .nfcCounterVerified])
        XCTAssertTrue(zip(ladder, ladder.dropFirst()).allSatisfy { $0 < $1 }, "Reducer must be strictly monotonic as evidence accrues.")
    }

    func testReducerL2RungMatchesGate() {
        let inZone = arm - 10
        XCTAssertEqual(BytspotTrustEngine.reduce(evidence(meters: inZone)) >= .proximate, NativeProximityGate.directScanPermitted(nearestVerifiedMeters: inZone))
    }

    // MARK: - Advisory descent rings (WS-A #3) — must leak no trust

    func testDescentRingConstantsAndNesting() {
        XCTAssertEqual(preStage, 250)
        XCTAssertEqual(discovery, 600)
        XCTAssertTrue(discovery > preStage && preStage > arm, "Rings must nest strictly outside the arm radius.")
    }

    func testDescentStageClassificationBoundaries() {
        XCTAssertEqual(NativeProximityGate.descentStage(nearestVerifiedMeters: nil), .faraway)
        XCTAssertEqual(NativeProximityGate.descentStage(nearestVerifiedMeters: 0), .armed)
        XCTAssertEqual(NativeProximityGate.descentStage(nearestVerifiedMeters: arm), .armed)
        XCTAssertEqual(NativeProximityGate.descentStage(nearestVerifiedMeters: arm + 1), .preStage)
        XCTAssertEqual(NativeProximityGate.descentStage(nearestVerifiedMeters: preStage), .preStage)
        XCTAssertEqual(NativeProximityGate.descentStage(nearestVerifiedMeters: preStage + 1), .discovery)
        XCTAssertEqual(NativeProximityGate.descentStage(nearestVerifiedMeters: discovery), .discovery)
        XCTAssertEqual(NativeProximityGate.descentStage(nearestVerifiedMeters: discovery + 1), .faraway)
    }

    func testDescentRingsGrantNoTrust() {
        func reduced(at meters: CLLocationDistance) -> BytspotTrustLevel {
            BytspotTrustEngine.reduce(evidence(meters: meters))
        }
        for meters in [discovery, preStage, arm + 1] {
            XCTAssertFalse(NativeProximityGate.directScanPermitted(nearestVerifiedMeters: meters), "An advisory ring must never permit direct scan.")
            XCTAssertEqual(reduced(at: meters), .staticDiscovery, "An advisory ring must never raise trust above L1.")
        }
        for meters in [discovery, preStage, arm + 1, arm, 0] {
            let armed = NativeProximityGate.descentStage(nearestVerifiedMeters: meters) == .armed
            XCTAssertEqual(armed, NativeProximityGate.directScanPermitted(nearestVerifiedMeters: meters), "Descent .armed must coincide exactly with the gate.")
        }
    }

    // MARK: - Capability matrix + irreversibility invariant (WS-A #4)

    func testCapabilityMatrix() {
        XCTAssertEqual(BytspotTrustCapability.initiateDirectScan.requiredLevel, .proximate)
        XCTAssertEqual(BytspotTrustCapability.saveToWallet.requiredLevel, .staticDiscovery)
        XCTAssertEqual(BytspotTrustCapability.createCheckoutHold.requiredLevel, .signedToken)
        XCTAssertEqual(BytspotTrustCapability.burnOneTimeAccess.requiredLevel, .nfcCounterVerified)
    }

    func testNoIrreversibleCapabilityAtOrBelowL2() {
        XCTAssertEqual(Set(BytspotTrustCapability.allCases.filter(\.isIrreversible)), [.createCheckoutHold, .burnOneTimeAccess])
        XCTAssertTrue(BytspotTrustCapability.allCases.filter(\.isIrreversible).allSatisfy { $0.requiredLevel > .proximate }, "An irreversible capability must require trust above L2 (proximate).")
    }

    // MARK: - Native Venue Details contract (WS-C)

    func testVenueDetailSurfaceIsL0ReadOnly() {
        XCTAssertEqual(NativeVenueDetailContract.surfaceCapability, .viewVenue)
        XCTAssertEqual(NativeVenueDetailContract.surfaceCapability.requiredLevel, .anonymous)
    }

    func testVenueDetailActionsMirrorContract() {
        XCTAssertEqual(NativeVenueDetailContract.checkinEndpoint, "venues.checkin")
        XCTAssertTrue(NativeVenueDetailContract.checkinIdempotent)
        XCTAssertEqual(NativeVenueDetailContract.actionIDs, ["navigate", "call", "share", "save", "getTickets", "checkIn", "concierge", "bookRide"])
    }

    func testVenueDetailCapabilityBindings() {
        XCTAssertEqual(NativeVenueDetailContract.actions.first(where: { $0.id == "getTickets" })?.kind, .capability(.saveToWallet))
        XCTAssertEqual(NativeVenueDetailContract.actions.first(where: { $0.id == "bookRide" })?.kind, .device)
        XCTAssertEqual(NativeVenueDetailContract.actions.first(where: { $0.id == "checkIn" })?.kind, .authedWrite(endpoint: "venues.checkin", idempotent: true))
    }

    func testManualCheckInEligibilityStaysVenueOnly() {
        XCTAssertTrue(NativeVenueDetailPresentation.supportsManualCheckIn(venue(name: "Nightlife Momentum", category: "nightlife", address: "Social venue")))
        XCTAssertTrue(NativeVenueDetailPresentation.supportsManualCheckIn(venue(name: "Morning Coffee Walk", category: "coffee", address: "Coffee nearby")))
        XCTAssertFalse(NativeVenueDetailPresentation.supportsManualCheckIn(venue(name: "Midtown Smart Parking", category: "parking", address: "Parking garage")))
        XCTAssertFalse(NativeVenueDetailPresentation.supportsManualCheckIn(venue(name: "GH Akwaaba Pass", category: "service", address: "FIFA Matchday Pass")))
    }

    func testManualCheckInStoreScopesHistoryAndPointsByAccount() {
        let accountA = NativeManualCheckInScope.testingAccount("manual-checkin-a-\(UUID().uuidString)")
        let accountB = NativeManualCheckInScope.testingAccount("manual-checkin-b-\(UUID().uuidString)")
        defer { NativeManualCheckInStore.clear(scope: accountA); NativeManualCheckInStore.clear(scope: accountB) }
        let checkedVenue = venue(name: "Account A Coffee", category: "coffee", address: "One profile only")
        let checkedAt = Date(timeIntervalSince1970: 1_735_000_000)
        let accountBBaseline = NativeManualCheckInStore.pointsBalance(scope: accountB)

        let (record, created) = NativeManualCheckInStore.record(venue: checkedVenue, idempotencyKey: "scope-a", scope: accountA, date: checkedAt, atVenue: true)

        XCTAssertTrue(created)
        XCTAssertEqual(NativeManualCheckInStore.all(scope: accountA).map(\.id), [record.id])
        XCTAssertTrue(NativeManualCheckInStore.all(scope: accountB).isEmpty)
        XCTAssertEqual(NativeManualCheckInStore.pendingPoints(scope: accountA), NativeManualCheckInStore.manualPointAward)
        XCTAssertEqual(NativeManualCheckInStore.pointsBalance(scope: accountA), accountBBaseline + NativeManualCheckInStore.manualPointAward)
        XCTAssertEqual(NativeManualCheckInStore.pointsBalance(scope: accountB), accountBBaseline)
        XCTAssertTrue(NativeManualCheckInStore.hasRecentCheckIn(venueID: checkedVenue.id, scope: accountA, now: checkedAt.addingTimeInterval(60)))
        XCTAssertFalse(NativeManualCheckInStore.hasRecentCheckIn(venueID: checkedVenue.id, scope: accountB, now: checkedAt.addingTimeInterval(60)))
    }

    func testManualCheckInStoreSignedOutScopeDoesNotExposeLegacyOrAccountRecords() throws {
        let account = NativeManualCheckInScope.testingAccount("manual-checkin-private-\(UUID().uuidString)")
        defer { NativeManualCheckInStore.clear(scope: account); UserDefaults.standard.removeObject(forKey: NativeManualCheckInStore.legacyStorageKey) }
        let checkedVenue = venue(name: "Private Dinner", category: "dining", address: "Account scoped")
        let legacyRecord = NativeManualCheckInRecord.manual(venue: checkedVenue, idempotencyKey: "legacy", date: Date(timeIntervalSince1970: 1_735_000_100), atVenue: true)
        let signedOutBaseline = NativeManualCheckInStore.pointsBalance(scope: .signedOut)
        UserDefaults.standard.set(try JSONEncoder().encode([legacyRecord]), forKey: NativeManualCheckInStore.legacyStorageKey)
        _ = NativeManualCheckInStore.record(venue: checkedVenue, idempotencyKey: "account", scope: account, date: Date(timeIntervalSince1970: 1_735_000_200), atVenue: true)

        XCTAssertTrue(NativeManualCheckInStore.all(scope: .signedOut).isEmpty)
        XCTAssertNil(UserDefaults.standard.data(forKey: NativeManualCheckInStore.legacyStorageKey))
        XCTAssertEqual(NativeManualCheckInStore.pointsBalance(scope: .signedOut), signedOutBaseline)
        XCTAssertFalse(NativeManualCheckInStore.hasRecentCheckIn(venueID: checkedVenue.id, scope: .signedOut, now: Date(timeIntervalSince1970: 1_735_000_260)))
    }

    func testManualCheckInStoreReadsDoNotWriteDefaultsWhenLegacyKeyIsAbsent() {
        // Profile and Access render these reads inside view bodies; a defaults write there
        // re-renders every @AppStorage view and loops forever.
        UserDefaults.standard.removeObject(forKey: NativeManualCheckInStore.legacyStorageKey)
        var notifications = 0
        let observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: nil) { _ in notifications += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        for _ in 0..<5 {
            _ = NativeManualCheckInStore.all(scope: .signedOut)
            _ = NativeManualCheckInStore.pointsLabel(scope: .signedOut)
        }

        XCTAssertEqual(notifications, 0, "Reading check-ins with no legacy records must not post UserDefaults.didChangeNotification")
    }

    func testManualCheckInSyncContextUsesCapturedTokenAfterSessionSwitch() throws {
        var liveToken: String? = "account-a-token"
        let context = NativeManualCheckInSyncContext.authenticated(token: liveToken)
        let accountAScope = context.scope
        liveToken = "account-b-token"

        let request = try context.apiClient().makeRequest(path: "/trpc/venues.checkin")

        XCTAssertTrue(context.canSync)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-a-token")
        XCTAssertNotEqual(NativeManualCheckInScope.authenticated(token: liveToken), accountAScope)
    }

    func testNativeCheckInV2ContractLocksManualCreateInput() throws {
        XCTAssertEqual(NativeCheckInV2Contract.createRoute, "/trpc/checkins.create")
        XCTAssertEqual(NativeCheckInV2Contract.providerCountsRoute, "/trpc/checkins.providerCounts")

        let input = NativeCheckInV2Contract.manualCreateInput(venueId: "venue-42", idempotencyKey: "idem-42", observedAt: "2026-07-17T12:00:00Z", patchId: "BYT424-0301-P")
        XCTAssertEqual(input["venueId"] as? String, "venue-42")
        XCTAssertEqual(input["idempotencyKey"] as? String, "idem-42")
        XCTAssertEqual(input["trustLevel"] as? String, "staticDiscovery")
        XCTAssertEqual(input["source"] as? String, "native_ios_manual")
        XCTAssertEqual(input["patchId"] as? String, "BYT424-0301-P")
    }

    func testNativeCheckInV2UsesStandardTRPCEnvelope() throws {
        let input = NativeCheckInV2Contract.manualCreateInput(venueId: "venue-42", idempotencyKey: "idem-42")
        let body = try JSONSerialization.data(withJSONObject: ["json": input])
        let bodyObject = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let json = try XCTUnwrap(bodyObject["json"] as? [String: Any])

        XCTAssertEqual(json["venueId"] as? String, "venue-42")
        XCTAssertEqual(json["trustLevel"] as? String, "staticDiscovery")
        XCTAssertNil(bodyObject["venueId"], "v2 checkins use the standard tRPC json envelope, unlike transformer-less groupEvents routes.")
    }

    func testRecommendationsDecodeServerPicksWithoutInventingDetail() throws {
        XCTAssertEqual(NativeLiveContentV2Contract.placesRecommendRoute, "/trpc/places.recommend")
        let payload: [String: Any] = [
            "placesSource": "google",
            "forYou": [
                ["id": "gp:abc_123", "kind": "place", "placeId": "abc_123", "name": "Refuge Coffee", "address": "1 Peachtree St", "lat": 33.7866, "lng": -84.3833,
                 "category": "coffee_shop", "rating": 4.6, "isOpen": true, "photoUrl": "https://api.example/places/photo?name=x",
                 "reasons": ["Fits coffee", "4.6★ · 176 reviews", "Open now", "5 min walk"]],
                ["id": "v1", "kind": "venue", "slug": "closers", "placeId": NSNull(), "name": "Closers", "address": "2 Peachtree St", "lat": 33.787, "lng": -84.384,
                 "category": "coffee", "rating": NSNull(), "isOpen": NSNull(), "photoUrl": "http://insecure.example/a.jpg",
                 "crowd": ["level": 1, "label": "Chill", "source": "typical"] as [String: Any], "reasons": ["Fits coffee", "Usually chill now", "3 min walk"]],
                ["id": "gp:nowhere", "kind": "place", "name": "No Coordinates", "lat": 0, "lng": 0, "reasons": [String]()],
            ] as [[String: Any]],
            "explore": [
                ["id": "gp:park", "kind": "place", "placeId": "park", "name": "Piedmont Park", "address": "", "lat": 33.785, "lng": -84.373,
                 "category": "park", "rating": 4.8, "isOpen": NSNull(), "reasons": ["4.8★ · 30,000 reviews", "12 min walk"]],
            ] as [[String: Any]],
        ]
        let recommendations = NativeRecommendations.decode(from: payload)
        XCTAssertEqual(recommendations.placesSource, "google")
        XCTAssertEqual(recommendations.forYou.map(\.name), ["Refuge Coffee", "Closers"], "A pick without real coordinates is dropped.")
        XCTAssertEqual(recommendations.explore.map(\.name), ["Piedmont Park"])

        let coffee = recommendations.forYou[0]
        XCTAssertFalse(coffee.isBytspotVenue)
        XCTAssertEqual(coffee.detail, "4.6★ · 176 reviews · Open now · 5 min walk")
        XCTAssertEqual(coffee.badge, "Open now")
        let summary = coffee.venueSummary(distance: "0.3 mi")
        XCTAssertEqual(summary.googlePlaceID, "abc_123")
        XCTAssertFalse(summary.parking.isKnown, "A recommended place carries no parking data.")
        XCTAssertEqual(summary.discoverType, "coffee")

        let venue = recommendations.forYou[1]
        XCTAssertTrue(venue.isBytspotVenue)
        XCTAssertNil(venue.photoURL, "Only https photos are shown.")
        XCTAssertEqual(venue.badge, "Chill")
        XCTAssertEqual(venue.venueSummary(distance: "0.2 mi").id, "v1")

        XCTAssertEqual(NativeRecommendations.decode(from: ["unexpected"]), .empty)
    }

    func testNativeLiveContentV2ContractLocksExternalAdapterRoutes() throws {
        XCTAssertEqual(NativeLiveContentV2Contract.eventsListRoute, "/trpc/events.list")
        XCTAssertEqual(NativeLiveContentV2Contract.ticketmasterProvider, "ticketmaster")
        XCTAssertEqual(NativeLiveContentV2Contract.placesEnrichRoute, "/trpc/places.enrich")
        XCTAssertEqual(NativeLiveContentV2Contract.vendorsMatchRoute, "/trpc/vendors.match")
        XCTAssertEqual(NativeLiveContentV2Contract.venueIntelligenceRoute, "/trpc/venues.intelligence")
        XCTAssertEqual(NativeLiveContentV2Contract.googleRoutesProxyStatus, "pending_backend_route")
        XCTAssertEqual(NativeLiveContentV2Contract.parkingSearchRoute, "/trpc/parking.search")
        XCTAssertEqual(NativeLiveContentV2Contract.parkingQuoteRoute, "/trpc/parking.quote")
        XCTAssertEqual(NativeLiveContentV2Contract.parkingReserveRoute, "/trpc/parking.reserve")
        XCTAssertEqual(NativeLiveContentV2Contract.parkingAvailabilityRoute, "/trpc/parking.availability")
        XCTAssertEqual(NativeLiveContentV2Contract.parkingCancelRoute, "/trpc/parking.cancel")
        XCTAssertEqual(NativeLiveContentV2Contract.menusListRoute, "/trpc/menus.list")
        XCTAssertEqual(NativeLiveContentV2Contract.menusGetRoute, "/trpc/menus.get")
        XCTAssertEqual(NativeLiveContentV2Contract.ordersQuoteRoute, "/trpc/orders.quote")
        XCTAssertEqual(NativeLiveContentV2Contract.ordersCreateRoute, "/trpc/orders.create")
        XCTAssertEqual(NativeLiveContentV2Contract.tablesSearchRoute, "/trpc/tables.search")
        XCTAssertEqual(NativeLiveContentV2Contract.tablesReserveRoute, "/trpc/tables.reserve")
        XCTAssertEqual(NativeLiveContentV2Contract.socialGroupsListRoute, "/trpc/social.groups.list")
        XCTAssertEqual(NativeLiveContentV2Contract.socialGroupsCreateRoute, "/trpc/social.groups.create")
        XCTAssertEqual(NativeLiveContentV2Contract.socialGroupsDeleteRoute, "/trpc/social.groups.delete")
        XCTAssertEqual(NativeLiveContentV2Contract.socialGroupsMembersAddRoute, "/trpc/social.groups.members.add")
        XCTAssertEqual(NativeLiveContentV2Contract.socialInvitesCreateRoute, "/trpc/social.invites.create")
        XCTAssertEqual(NativeLiveContentV2Contract.socialInvitesListRoute, "/trpc/social.invites.list")
        XCTAssertEqual(NativeLiveContentV2Contract.socialInvitesRespondRoute, "/trpc/social.invites.respond")
        XCTAssertEqual(NativeLiveContentV2Contract.socialInvitesCancelRoute, "/trpc/social.invites.cancel")
        XCTAssertEqual(NativeLiveContentV2Contract.partyDraftDeleteRoute, "/trpc/events.drafts.delete")
    }

    func testVenueDetailCategoryCannotInventAnAdmissionOrBookingAction() {
        let primaryAction = NativeVenueDetailContract.actions.first { $0.id == "getTickets" }!
        for place in [venue(name: "Broni Home Taste", category: "service", address: "Authentic Ghanaian Home Cooking · Pickup or delivery"),
                      venue(name: "GH Akwaaba Pass", category: "service", address: "FIFA Matchday Pass · Premium Event Access"),
                      venue(name: "Events Worth Leaving For", category: "entertainment", address: "Shows and event experiences")] {
            XCTAssertEqual(NativeVenueDetailPresentation.actionTitle(for: primaryAction, venue: place), "Details")
        }
    }

    // MARK: - Discover card control gate (local vs vendor)

    // MARK: - Discover listing plug (fulfillment, SKU merge, plan hold)

    /// Decoded from the contract on disk so the plug is tested against the
    /// catalog of record rather than whatever the host bundle happens to hold.
    private func listingCatalog() throws -> BookableTemplateCatalog {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("contracts/bookable-templates.json")
        return try BookableTemplateCatalog.decode(from: Data(contentsOf: url))
    }

    func testFulfillmentControlDerivationMatchesWebContract() throws {
        // Mirrors the web CONTROL_BY_CAPABILITY table in bookableProjection.ts:
        // book/request → vendor, details → local. If either surface changes this
        // table, one of these assertions breaks.
        XCTAssertEqual(NativeDiscoverFulfillment.book.control, NativeDiscoverCardControl.vendor)
        XCTAssertEqual(NativeDiscoverFulfillment.request.control, NativeDiscoverCardControl.vendor)
        XCTAssertEqual(NativeDiscoverFulfillment.details.control, NativeDiscoverCardControl.local)
        XCTAssertEqual(NativeDiscoverFulfillment.book.capabilityToken, "book")
        XCTAssertEqual(NativeDiscoverFulfillment.request.capabilityToken, "request")
        XCTAssertEqual(NativeDiscoverFulfillment.details.capabilityToken, "details")

        // The engine never produces a fulfillment whose derived control
        // contradicts the input control: a local card is always details, a
        // vendor card is always book/request — across every rail and settlement
        // state. This is the exact web §8 invariant, locked onto native.
        let catalog = try listingCatalog()
        for rail in ["dining", "parking", "nightlife", "service", "mobility", "entertainment", "coffee"] {
            for ready in [false, true] {
                let local = NativeDiscoverListing.fulfillment(control: NativeDiscoverCardControl.local, rail: rail, settlementReady: ready, catalog: catalog)
                XCTAssertEqual(local.control, NativeDiscoverCardControl.local, "local \(rail) ready=\(ready) derived \(local.control)")
                let vendor = NativeDiscoverListing.fulfillment(control: NativeDiscoverCardControl.vendor, rail: rail, settlementReady: ready, catalog: catalog)
                XCTAssertEqual(vendor.control, NativeDiscoverCardControl.vendor, "vendor \(rail) ready=\(ready) derived \(vendor.control)")
            }
        }
    }

    func testALocalCardMayOnlyWearChromeWeRecognise() throws {
        let catalog = try listingCatalog()
        let local = NativeDiscoverCardControl.local
        // Settlement verbs are refused.
        XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: "Book Table", control: local, rail: "dining", catalog: catalog), "Details")
        XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: "Reserve Spot", control: local, rail: "parking", catalog: catalog), "Details")
        // Verbless nouns that name a transaction are refused without any
        // wording heuristic, because the allowlist does not recognise them.
        for cta in ["Tickets", "Passes", "Table for 2", "VIP Table", "Admission", "Cover", "Entry", "Preorder", "Prebook", "Bottle Service", "Boletos"] {
            XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: cta, control: local, rail: "nightlife", catalog: catalog), "Details", "\(cta) survived on a local card")
        }
        // Recognised browse chrome survives untouched.
        for cta in ["View Menu", "Open details", "Details", "View Stay", "View Pass", "Plan Dining", "Plan Stop", "Plan Arrival", "Route", "Get Directions", "Request Transfer", "Check In", "Checked In"] {
            XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: cta, control: local, rail: "dining", catalog: catalog), cta, "\(cta) is honest chrome and must survive")
        }
    }

    func testAVerblessSettlementPromiseIsStillRefused() throws {
        let catalog = try listingCatalog()
        let local = NativeDiscoverCardControl.local
        // These sell a ticket and a spot on a list but name no verb, so
        // wording alone would let a local card keep them.
        for cta in ["Get Ticket", "Join Guest List"] {
            XCTAssertFalse(NativeDiscoverListing.isSettlementVerb(cta), "\(cta) has no settlement verb to catch")
            XCTAssertTrue(NativeDiscoverListing.promisesSettlement(cta, catalog: catalog), "\(cta) is sold by the catalog and must count as a promise")
            XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: cta, control: local, rail: "entertainment", catalog: catalog), "Details")
        }
        // Every CTA the catalog sells is a promise, so none survives on a local card.
        for template in catalog.templates {
            XCTAssertEqual(
                NativeDiscoverListing.primaryCTATitle(proposed: template.cta, control: local, rail: template.discoverType, catalog: catalog),
                "Details",
                "\(template.id) CTA \(template.cta) survived on a local card"
            )
        }
        // A browse verb is not a promise and is left alone.
        XCTAssertFalse(NativeDiscoverListing.promisesSettlement("View Menu", catalog: catalog))
    }

    func testAnAcquisitionVerbOnlyCountsAgainstAClaimedGood() throws {
        let catalog = try listingCatalog()
        let local = NativeDiscoverCardControl.local
        // Verbless promises from arbitrary API CTA text.
        for cta in ["Get Tickets", "Get Ticket", "Join Guest List", "Claim Pass", "Grab a Table", "RSVP", "Pre-book", "Register for Class"] {
            XCTAssertTrue(NativeDiscoverListing.promisesSettlement(cta, catalog: catalog), "\(cta) promises capacity and must be refused")
            XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: cta, control: local, rail: "entertainment", catalog: catalog), "Details")
        }
        // Honest browse chrome, including the pinned View Pass, survives and
        // is never mistaken for a promise on a controlled card either.
        for cta in ["Get Directions", "View Pass", "View Menu", "View Stay", "Plan Dining", "Plan Stop", "Plan Arrival", "Route", "Details", "Request Transfer", "Check In", "Checked In"] {
            XCTAssertFalse(NativeDiscoverListing.promisesSettlement(cta, catalog: catalog), "\(cta) is honest chrome and must survive")
            XCTAssertTrue(NativeDiscoverListing.isHonestChrome(cta), "\(cta) must be recognised chrome")
            XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: cta, control: local, rail: "dining", catalog: catalog), cta)
            XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: cta, control: NativeDiscoverCardControl.vendor, rail: "dining", catalog: catalog), cta)
        }
    }

    /// C1 card atom: fulfillment drives the capability token that the card
    /// accent reads, so the three-tier badge text is determined by fulfillment.
    func testFulfillmentCapabilityTokenMatchesDesignContract() {
        // 🟢 book → "book", 🟡 request → "request", ⚪ details → "details"
        XCTAssertEqual(NativeDiscoverFulfillment.book.capabilityToken, "book")
        XCTAssertEqual(NativeDiscoverFulfillment.request.capabilityToken, "request")
        XCTAssertEqual(NativeDiscoverFulfillment.details.capabilityToken, "details")
    }

    /// C1: a local card can never produce .book or .request fulfillment,
    /// so the green/amber accent is structurally impossible for catalog places.
    func testLocalCardNeverProducesBookOrRequestFulfillment() throws {
        let catalog = try listingCatalog()
        let local = NativeDiscoverCardControl.local
        for rail in ["dining", "nightlife", "coffee", "parking", "shopping", "entertainment", "mobility", "service", "fitness", "boutique_apartment"] {
            for ready in [true, false] {
                let f = NativeDiscoverListing.fulfillment(control: local, rail: rail, settlementReady: ready, catalog: catalog)
                XCTAssertEqual(f, .details, "local card on \(rail) ready=\(ready) got \(f) instead of .details")
            }
        }
    }

    func testHomeAIPickRefusesAPromiseALocalCardCannotKeep() throws {
        let catalog = try listingCatalog()
        let local = NativeDiscoverCardControl.local
        // Home AI Pick hands its already-transformed title to the same plug,
        // so a local card's promise is refused on Home exactly as in Discover.
        XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: "Book Now", control: local, rail: "entertainment", catalog: catalog), "Details")
        XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: "Get Tickets", control: local, rail: "entertainment", catalog: catalog), "Details")
        // Home's own category chrome is not a promise and passes through.
        XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: "View Stay", control: local, rail: "boutique_apartment", catalog: catalog), "View Stay")
        XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: "Plan Stop", control: local, rail: "coffee", catalog: catalog), "Plan Stop")
    }

    func testAPlanFromOutsideTheCorridorIsNeverPriced() throws {
        let catalog = try listingCatalog()
        let door = try XCTUnwrap(NativeAtlantaCorridor.midtown.first { $0.id == "door-stall-colony" })
        let known = NativeAtlantaCorridor.plan(for: door)
        XCTAssertNotNil(NativeAtlantaCorridor.discoverType(forPlan: known))
        // An unknown hang has no rail, so it cannot borrow dining's SKU.
        XCTAssertNil(NativeDiscoverListing.planHold(control: NativeDiscoverCardControl.vendor, rail: nil, settlementReady: true, catalog: catalog))
        XCTAssertEqual(NativeDiscoverListing.homePlanCTATitle(for: known, proposed: "Reserve Spot", rail: nil, catalog: catalog), "Details")
    }

    func testARailOnlySettlesThroughASKUThatCanSettle() throws {
        let catalog = try listingCatalog()
        // Every SKU the plug picks for a rail must itself be able to settle.
        for category in catalog.visibleDiscoverCategories(includeVendorGated: true) {
            guard let picked = NativeDiscoverListing.skuTemplate(forRail: category.id, catalog: catalog) else { continue }
            XCTAssertTrue(NativeDiscoverListing.canSettle(picked), "\(picked.id) was picked for \(category.id) but cannot settle")
        }
    }

    func testAControlledVendorAsksUntilSettlementExists() throws {
        let catalog = try listingCatalog()
        let vendor = NativeDiscoverCardControl.vendor
        let local = NativeDiscoverCardControl.local
        // Payouts are not live, so a controlled vendor may ask but not charge.
        XCTAssertEqual(NativeDiscoverListing.fulfillment(control: vendor, rail: "dining", catalog: catalog), .request)
        XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: "Reserve Table", control: vendor, rail: "dining", catalog: catalog), "Request")
        XCTAssertEqual(NativeDiscoverListing.fulfillment(control: local, rail: "dining", catalog: catalog), .details)
        // With settlement on, the same vendor card keeps its own verb.
        XCTAssertEqual(NativeDiscoverListing.fulfillment(control: vendor, rail: "dining", settlementReady: true, catalog: catalog), .book)
        XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: "Reserve Table", control: vendor, rail: "dining", settlementReady: true, catalog: catalog), "Reserve Table")
        // A local card stays refused even after settlement exists.
        XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: "Reserve Table", control: local, rail: "dining", settlementReady: true, catalog: catalog), "Details")
    }

    func testAControlledVendorAsksWheneverItsCopyIsNotOurs() throws {
        let catalog = try listingCatalog()
        let vendor = NativeDiscoverCardControl.vendor
        // Vendor-authored copy is unknown copy. Noun-only and non-English
        // promises are refused on the vendor path too, not just locally.
        for cta in ["Book Massage", "Get Tickets", "Tickets", "VIP Table", "Admission", "Boletos", "Ghanaian Home Cooking"] {
            XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: cta, control: vendor, rail: "service", catalog: catalog), "Request", "\(cta) survived on a controlled vendor card")
        }
        // Our own asking chrome and browse chrome survive.
        for cta in ["Request Service", "Request Transfer", "Plan Group Ride", "View Menu", "View Pass", "Details"] {
            XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: cta, control: vendor, rail: "service", catalog: catalog), cta, "\(cta) is ours and must survive")
        }
    }

    func testEveryCTAThisAppAuthorsSurvivesItsOwnPlug() throws {
        let catalog = try listingCatalog()
        // Locally generated, non-settlement labels must not collapse to
        // Details just because the allowlist forgot them.
        let localAuthored = ["Explore", "Explore Shops", "Open details", "Tap verified", "Request", "Plan Dining", "Plan Night", "View Event", "View Parking", "View Menu", "View Pass", "View Stay", "Plan Stop", "Plan Arrival", "Route", "Details", "Check In", "Checked In"]
        for cta in localAuthored {
            XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: cta, control: NativeDiscoverCardControl.local, rail: "dining", catalog: catalog), cta, "\(cta) is app-authored honest chrome and must survive on a local card")
        }
        // Asking claims nothing, so it is honest on a local card too.
        for cta in ["Request Service", "Request Transfer", "Plan Group Ride", "Request Quote"] {
            XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: cta, control: NativeDiscoverCardControl.local, rail: "mobility", catalog: catalog), cta, "\(cta) asks for nothing held and must survive locally")
        }
        // And survives the vendor request path.
        for cta in ["Request Service", "Request Transfer", "Plan Group Ride"] {
            XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: cta, control: NativeDiscoverCardControl.vendor, rail: "mobility", catalog: catalog), cta, "\(cta) is app-authored asking chrome and must survive")
        }
    }

    func testOnlyOurOwnEventCardEarnsTheArrivalPath() throws {
        let catalog = try listingCatalog()
        // Our own event cards earn the arrival rewrite.
        XCTAssertTrue(NativeDiscoverListing.isAppAuthoredEventCTA(cta: "Book Ride", id: "event-123", badgeText: "LIVE EVENT"))
        XCTAssertTrue(NativeDiscoverListing.isAppAuthoredEventCTA(cta: "Book Ride", id: "nightlife-event-9", badgeText: "LIVE EVENT"))
        // A vendor sending the same two words has not earned it.
        XCTAssertFalse(NativeDiscoverListing.isAppAuthoredEventCTA(cta: "Book Ride", id: "service-massage", badgeText: "LIVE EVENT"))
        XCTAssertFalse(NativeDiscoverListing.isAppAuthoredEventCTA(cta: "Book Ride", id: "event-123", badgeText: "LIVE API"))
        XCTAssertFalse(NativeDiscoverListing.isAppAuthoredEventCTA(cta: "Plan Arrival", id: "event-123", badgeText: "LIVE EVENT"))
        // So its CTA is refused by the plug rather than rewritten.
        XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: "Book Ride", control: NativeDiscoverCardControl.vendor, rail: "service", catalog: catalog), "Request")
        XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: "Book Ride", control: NativeDiscoverCardControl.local, rail: "service", catalog: catalog), "Details")
    }

    func testAVendorCannotTalkItsWayIntoTheMenu() throws {
        let catalog = try listingCatalog()
        // A vendor service card whose copy merely contains "Menu" is refused
        // the label, so it cannot reach the partner menu or its checkout.
        for cta in ["Book Menu", "Menu Order", "Order from Menu", "Get Menu"] {
            XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: cta, control: NativeDiscoverCardControl.vendor, rail: "service", catalog: catalog), "Request", "\(cta) survived on a vendor service card")
        }
        // Our own dining chrome is unaffected.
        XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: "View Menu", control: NativeDiscoverCardControl.vendor, rail: "dining", catalog: catalog), "View Menu")
        XCTAssertEqual(NativeDiscoverListing.primaryCTATitle(proposed: "Plan Dining", control: NativeDiscoverCardControl.local, rail: "dining", catalog: catalog), "Plan Dining")
    }

    func testARailWithNoSKUCannotSettle() throws {
        let catalog = try listingCatalog()
        let vendor = NativeDiscoverCardControl.vendor
        // A rail the catalog does not sell can never reach BOOK.
        XCTAssertNil(NativeDiscoverListing.skuTemplate(forRail: "not-a-rail", catalog: catalog))
        XCTAssertEqual(NativeDiscoverListing.fulfillment(control: vendor, rail: "not-a-rail", settlementReady: true, catalog: catalog), .request)
        // The SKU merge is deterministic, so two surfaces price the same rail alike.
        XCTAssertEqual(NativeDiscoverListing.skuTemplate(forRail: "dining", catalog: catalog)?.id, "dining.booth")
        XCTAssertEqual(NativeDiscoverListing.skuTemplate(forRail: "parking", catalog: catalog)?.id, "stall.reserved-parking")
    }

    func testAHoldIsOnlyIssuedByAPathThatCouldSettle() throws {
        let catalog = try listingCatalog()
        let vendor = NativeDiscoverCardControl.vendor
        let local = NativeDiscoverCardControl.local
        XCTAssertNil(NativeDiscoverListing.planHold(control: vendor, rail: "dining", catalog: catalog))
        XCTAssertNil(NativeDiscoverListing.planHold(control: local, rail: "dining", settlementReady: true, catalog: catalog))
        let template = try XCTUnwrap(NativeDiscoverListing.skuTemplate(forRail: "dining", catalog: catalog))
        let hold = NativeDiscoverListing.planHold(control: vendor, rail: "dining", settlementReady: true, catalog: catalog)
        XCTAssertEqual(hold?.seconds, template.timing.holdSecs)
    }

    func testATypicalHomePlanNeverAdvertisesAHold() throws {
        let catalog = try listingCatalog()
        // Typical catalog cannot settle, so Home carries no hold and no verb.
        let door = try XCTUnwrap(NativeAtlantaCorridor.midtown.first { $0.id == "door-stall-colony" })
        let typical = NativeAtlantaCorridor.plan(for: door)
        let rail = NativeAtlantaCorridor.discoverType(forPlan: typical)
        XCTAssertFalse(typical.canCheckout)
        XCTAssertNil(NativeDiscoverListing.planHold(for: typical, rail: rail, catalog: catalog))
        XCTAssertEqual(NativeDiscoverListing.homePlanCTATitle(for: typical, proposed: "Reserve Spot", rail: rail, catalog: catalog), "Details")
        // Home's real CTA is not a settlement verb, so the plug leaves it alone.
        XCTAssertEqual(NativeAtlantaCorridor.primaryCTATitle(for: typical), "Route")
        XCTAssertEqual(NativeDiscoverListing.homePlanCTATitle(for: typical, proposed: "Route", rail: rail, catalog: catalog), "Route")
    }

    func testHomePlanRailsMapOntoDiscoverRails() throws {
        let catalog = try listingCatalog()
        let rails = Set(NativeAtlantaCorridor.atlanta.map { NativeAtlantaCorridor.discoverType(for: $0) })
        let catalogRails = Set(catalog.visibleDiscoverCategories(includeVendorGated: true).map(\.id))
        XCTAssertFalse(catalogRails.isEmpty)
        for rail in rails {
            XCTAssertTrue(catalogRails.contains(rail), "\(rail) is a Home plan rail Discover does not carry")
        }
    }

    func testDiscoverControlGateOnlyControlsCanonicalVendorsAndRealPatches() {
        // A sample partner identity is not fulfillment authority.
        XCTAssertFalse(NativeDiscoverCardControl.isControlled(cardID: "broni-home-taste"))
        XCTAssertFalse(NativeDiscoverCardControl.isControlled(cardID: "broni"))
        XCTAssertFalse(NativeDiscoverCardControl.isControlled(cardID: "gh-akwaaba-pass"))
        XCTAssertFalse(NativeDiscoverCardControl.isControlled(cardID: "service-valet-ride"))
        XCTAssertTrue(NativeDiscoverCardControl.controlledCardIDs.isEmpty)
        // Local dining/coverage/Google-shaped IDs are not.
        XCTAssertFalse(NativeDiscoverCardControl.isControlled(cardID: "dinner-vibe"))
        XCTAssertFalse(NativeDiscoverCardControl.isControlled(cardID: "coverage-dining-1-dinner-vibe"))
        // A real hardware patch controls the venue; the DISCOVER-VERIFIED pseudo-badge does not.
        XCTAssertTrue(NativeDiscoverCardControl.isControlled(venue: venue(name: "Colony Square", category: "dining", address: "1197 Peachtree St NE", patchId: "BYT424-0301-P")))
        XCTAssertFalse(NativeDiscoverCardControl.isControlled(venue: venue(name: "Local Diner", category: "dining", address: "Somewhere", patchId: "DISCOVER-VERIFIED")))
        XCTAssertFalse(NativeDiscoverCardControl.isControlled(venue: venue(name: "Local Diner", category: "dining", address: "Somewhere", patchId: nil)))
    }

    func testLocalDiningVenueNeverEarnsMenuChrome() {
        let primaryAction = NativeVenueDetailContract.actions.first { $0.id == "getTickets" }!
        let localDiner = venue(name: "Local Diner", category: "dining", address: "Open now")
        XCTAssertEqual(NativeVenueDetailPresentation.actionTitle(for: primaryAction, venue: localDiner), "Details")
        XCTAssertEqual(NativeVenueDetailPresentation.actionSystemImage(for: primaryAction, venue: localDiner), "fork.knife")
        let section = NativeVenueDetailPresentation.detailSection(for: localDiner)
        XCTAssertEqual(section?.title, "Place details")
        XCTAssertEqual(section?.highlights, ["Route", "Add to Plan"])
        XCTAssertFalse(section?.highlights.contains("Menu preview") ?? true, "Local dining must not advertise menu items.")
    }

    func testLegacyPatchBadgeDoesNotGrantMenuInventoryInPlaceDetails() {
        let primaryAction = NativeVenueDetailContract.actions.first { $0.id == "getTickets" }!
        let patchDiner = venue(name: "Colony Square", category: "dining", address: "1197 Peachtree St NE", patchId: "BYT424-0301-P")
        // A legacy control badge is not a source-backed menu or booking offering.
        XCTAssertTrue(NativeDiscoverCardControl.isControlled(venue: patchDiner))
        XCTAssertEqual(NativeVenueDetailPresentation.actionTitle(for: primaryAction, venue: patchDiner), "Details")
        let section = NativeVenueDetailPresentation.detailSection(for: patchDiner)
        XCTAssertEqual(section?.title, "Place details")
        XCTAssertEqual(section?.highlights, ["Route", "Add to Plan"])
        XCTAssertFalse(section?.highlights.contains("Menu preview") ?? true)
    }

    func testOfflineDeckIsEmptyAndTheRideHandoffStaysLocal() {
        XCTAssertTrue(NativeTabContentSnapshot.fallback.discoverCards.isEmpty)
        XCTAssertTrue(NativeTabContentSnapshot.fallback.venues.isEmpty)
        XCTAssertTrue(NativeTabContentSnapshot.fallback.events.isEmpty)
        XCTAssertTrue(NativeTabContentSnapshot.unresolved.discoverCards.isEmpty)
        XCTAssertEqual(NativeTabContentStore.rideHandoffCard.control, NativeDiscoverCardControl.local)
    }

    func testServicesRailOnlyListsControlledVendorCards() {
        let snapshot = NativeTabContentSnapshot.fallback
        let services = NativeLocationAwareUIContent.discoverCards(in: snapshot, matching: "service")
        XCTAssertTrue(services.isEmpty, "The offline deck lists no sample service partners.")
        XCTAssertTrue(services.allSatisfy { $0.control == NativeDiscoverCardControl.vendor || NativeDiscoverCardControl.isControlled(cardID: $0.id) })
    }

    @MainActor
    func testLocationAwareDistanceRebuildPreservesVendorControl() {
        let midtown = NativeLocationCoordinate.verifiedMidtown
        let patchVenue = NativeVenueSummary(id: "patch-diner", name: "Patch Diner", category: "restaurant", address: "Midtown", distance: "—", rating: 4.8, latitude: midtown.latitude + 0.002, longitude: midtown.longitude, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: ""), verifiedPatchId: "BYT424-0301-P", imageUrl: nil)
        let patchCard = NativeDiscoverSummary(id: "venue-patch-diner", type: "dining", title: "Patch Diner", subtitle: "Midtown", distance: "—", rating: "4.8", icon: "fork.knife", verified: true, entryType: "free", cta: "View Menu", imageUrl: nil, categoryLabel: "Dining", badgeText: "LIVE", metadataLine: "Live", features: [], vibeScore: 8, availability: "Open", membershipRequired: false, control: NativeDiscoverCardControl.vendor)

        let rebuilt = NativeTabContentStore.locationAwareCards([patchCard], sourceVenues: [patchVenue], location: midtown)

        let card = rebuilt.first { $0.id == patchCard.id }
        XCTAssertNotNil(card, "A nearby patch venue card must survive location-aware filtering.")
        XCTAssertNotEqual(card?.distance, "—", "Distance must be recalculated from the source venue.")
        XCTAssertEqual(card?.control, NativeDiscoverCardControl.vendor, "Distance rebuild must not drop vendor control from a patch-verified venue card.")
    }

    func testVenueDetailHeaderBadgesStayConsumerFacing() {
        XCTAssertNil(NativeVenueDetailPresentation.headerBadgeTitle(for: venue(name: "Dinner Spots", category: "dining", address: "Open now", patchId: nil)))
        XCTAssertEqual(NativeVenueDetailPresentation.headerBadgeTitle(for: venue(name: "Dinner Spots", category: "dining", address: "Open now", patchId: "DISCOVER-VERIFIED")), "DINING")
        XCTAssertEqual(NativeVenueDetailPresentation.headerBadgeTitle(for: venue(name: "Broni Home Taste", category: "service", address: "Authentic Ghanaian Home Cooking", patchId: "DISCOVER-VERIFIED")), "DINING")
        XCTAssertEqual(NativeVenueDetailPresentation.headerBadgeTitle(for: venue(name: "Colony Square", category: "dining", address: "1197 Peachtree St NE", patchId: "BYT424-0301-P")), "VERIFIED PATCH")
    }

    func testVenueDetailCategoryDoesNotInventIncludedProducts() {
        for place in [venue(name: "Broni Home Taste", category: "service", address: "Authentic Ghanaian Home Cooking · Pickup or delivery"),
                      venue(name: "GH Akwaaba Pass", category: "service", address: "FIFA Matchday Pass · Premium Event Access")] {
            let section = NativeVenueDetailPresentation.detailSection(for: place)
            XCTAssertEqual(section?.title, "Place details")
            XCTAssertEqual(section?.systemImage, "mappin")
            XCTAssertEqual(section?.highlights, ["Route", "Add to Plan"])
        }
    }

    func testVenueHoursCoffeeParity() {
        XCTAssertEqual(NativeVenueHours.openStatus(category: "coffee", hour: 8, minute: 0, weekday: 3).label, "Hours unknown")
        XCTAssertFalse(NativeVenueHours.openStatus(category: "coffee", hour: 5, minute: 0, weekday: 3).isOpen)
    }

    private func venue(name: String, category: String, address: String, patchId: String? = nil) -> NativeVenueSummary {
        NativeVenueSummary(id: name.lowercased().replacingOccurrences(of: " ", with: "-"), name: name, category: category, address: address, distance: "0.4 mi", rating: 4.9, latitude: 33.7866, longitude: -84.3833, crowd: NativeCrowdSummary(level: 2, label: "Open", waitMins: nil), parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "Free"), verifiedPatchId: patchId, imageUrl: nil)
    }

    // MARK: - Map Functions entitlement matrix (WS-B)
    // Mirrors contracts/native-trust-contract.json mapFunctions.

    func testEveryMapFunctionIsFree() {
        XCTAssertEqual(BytspotMapFunctionCatalog.freeFunctions, ["smart-parking", "live-venue-data", "trending-hotspots", "ai-navigation", "spot-radar", "traffic-intelligence"])
    }

    func testNoMapFunctionIsGatedBehindMembership() {
        // Membership buys real-world access, not map intelligence. Gating a map
        // function is what would pull the subscription under Apple's IAP rule.
        XCTAssertTrue(BytspotMapFunctionCatalog.gatedFunctionTokens.isEmpty)
        for token in BytspotMapFunctionCatalog.intelligenceFunctionTokens {
            XCTAssertTrue(BytspotMapFunctionCatalog.freeFunctions.contains(token), "\(token) must be free.")
        }
    }

    func testCanonicalMembershipAccess() {
        XCTAssertFalse(BytspotTier.green.hasPlatinumAccess)
        XCTAssertTrue(BytspotTier.platinum.hasPlatinumAccess)
        XCTAssertTrue(BytspotTier.black.hasPlatinumAccess)
    }

    func testNativeTabContentFallbackStartsWithoutBestValueOverlay() {
        XCTAssertTrue(NativeTabContentSnapshot.fallback.bestValueOptions.isEmpty)
    }

    func testNativeTabContentCanCarryBestValueOptions() {
        let option = NativeLiveValueOption(id: "parking-value-1", productType: "parking", title: "Midtown Smart Parking", providerName: "Bytspot", source: "mixed", estimatedTotalCents: 1200, marketReferenceCents: 1800, distanceMeters: 320, availability: "Available", priceParityScore: 92, valueScore: 88, eligible: true, explanation: ["Below market reference"])
        let snapshot = NativeTabContentSnapshot(venues: [], discoverCards: [], events: [], source: .mixed, lastUpdated: nil, errorMessage: nil, bestValueOptions: [option])

        XCTAssertEqual(snapshot.bestValueOptions.first?.id, "parking-value-1")
        XCTAssertEqual(snapshot.bestValueOptions.first?.priceParityScore, 92)
        XCTAssertEqual(snapshot.bestValueOptions.first?.valueScore, 88)
    }

    func testBestValueOptionsRequireMeasuredDistanceWithinLocalRadius() {
        func option(id: String, distanceMeters: Double?) -> NativeLiveValueOption {
            NativeLiveValueOption(id: id, productType: "parking", title: id, providerName: "Bytspot", source: "live", estimatedTotalCents: 800, marketReferenceCents: 1200, distanceMeters: distanceMeters, availability: "Available", priceParityScore: 90, valueScore: 90, eligible: true, explanation: [])
        }
        let radiusMeters = NativeTabContentStore.localVenueRadiusMiles * 1_609.344
        let local = option(id: "local", distanceMeters: 320)
        let boundary = option(id: "boundary", distanceMeters: radiusMeters)
        let far = option(id: "far", distanceMeters: radiusMeters + 1)
        let missing = option(id: "missing", distanceMeters: nil)
        let invalid = option(id: "invalid", distanceMeters: .infinity)

        XCTAssertEqual(NativeTabContentStore.localValueOptions([far, missing, local, invalid, boundary]).map(\.id), [local.id, boundary.id])
    }

    func testLocationScopedBestValueRejectsFallbackAndStaleRegionalOrigins() {
        let atlanta = NativeLocationCoordinate(latitude: 33.7866, longitude: -84.3833, isFallback: false)
        let nearbyAtlanta = NativeLocationCoordinate(latitude: 33.7900, longitude: -84.3800, isFallback: false)
        let seattle = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)

        XCTAssertTrue(NativeTabContentStore.canPresentLocationScopedContent(origin: atlanta, current: nearbyAtlanta))
        XCTAssertFalse(NativeTabContentStore.canPresentLocationScopedContent(origin: atlanta, current: seattle))
        XCTAssertFalse(NativeTabContentStore.canPresentLocationScopedContent(origin: .midtown, current: seattle))
        XCTAssertFalse(NativeTabContentStore.canPresentLocationScopedContent(origin: nil, current: seattle))
    }

    @MainActor
    func testLocationChangeInvalidationRemovesBestValueRowsAndDerivedCards() {
        let option = NativeLiveValueOption(id: "atlanta-parking", productType: "parking", title: "Midtown Parking", providerName: "Bytspot", source: "live", estimatedTotalCents: 800, marketReferenceCents: 1200, distanceMeters: 320, availability: "Available", priceParityScore: 90, valueScore: 90, eligible: true, explanation: [])
        let valueCard = NativeDiscoverSummary(id: "best-value-atlanta-parking", type: "parking", title: "Midtown Parking", subtitle: "Ranked value", distance: "0.2 mi", rating: "Value 90", icon: "parkingsign", verified: true, entryType: "paid", cta: "View", imageUrl: nil, categoryLabel: "Parking", badgeText: "BEST VALUE", metadataLine: "$8", features: [], vibeScore: 9, availability: "Available", membershipRequired: true)
        let localCard = NativeDiscoverSummary(id: "local-place", type: "coffee", title: "Local Place", subtitle: "Live provider", distance: "0.4 mi", rating: "Nearby", icon: "cup.and.saucer", verified: false, entryType: "free", cta: "Open details", imageUrl: nil, categoryLabel: "Coffee", badgeText: "APPLE MAPS", metadataLine: "Live place", features: [], vibeScore: 6, availability: "Open", membershipRequired: false)
        let snapshot = NativeTabContentSnapshot(venues: [], discoverCards: [valueCard, localCard], events: [], source: .mixed, lastUpdated: Date(), errorMessage: nil, bestValueOptions: [option])

        let invalidated = NativeTabContentStore.removingLocationScopedContent(from: snapshot)

        XCTAssertEqual(invalidated.discoverCards.map(\.id), [localCard.id])
        XCTAssertTrue(invalidated.bestValueOptions.isEmpty)
        XCTAssertEqual(invalidated.source, .live)
    }

    @MainActor
    func testRegionalSnapshotOriginRejectsAllStaleAtlantaContentForSeattleAndProfileConsumers() {
        let atlanta = NativeLocationCoordinate.verifiedMidtown
        let seattle = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)
        let option = NativeLiveValueOption(id: "atlanta-parking", productType: "parking", title: "Midtown Parking", providerName: "Bytspot", source: "live", estimatedTotalCents: 800, marketReferenceCents: 1200, distanceMeters: 320, availability: "Available", priceParityScore: 90, valueScore: 90, eligible: true, explanation: [])
        let atlantaVenue = NativeVenueSummary(id: "atlanta-venue", name: "Peachtree Venue", category: "dining", address: "Peachtree St NE", distance: "0.2 mi", rating: 4.5, latitude: 33.7870, longitude: -84.3835, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: ""), verifiedPatchId: nil, imageUrl: nil)
        let atlantaSnapshot = NativeTabContentSnapshot(venues: [atlantaVenue], discoverCards: [], events: [], source: .mixed, lastUpdated: Date(), errorMessage: nil, bestValueOptions: [option])

        let current = NativeTabContentStore.locationSafeSnapshot(atlantaSnapshot, origin: atlanta, bestValueOrigin: atlanta, current: atlanta)
        let stale = NativeTabContentStore.locationSafeSnapshot(atlantaSnapshot, origin: atlanta, bestValueOrigin: atlanta, current: seattle)
        let unresolved = NativeTabContentStore.locationSafeSnapshot(atlantaSnapshot, origin: atlanta, bestValueOrigin: atlanta, current: .midtown)

        XCTAssertFalse(current.venues.isEmpty)
        for snapshot in [stale, unresolved] {
            XCTAssertTrue(snapshot.venues.isEmpty)
            XCTAssertTrue(snapshot.events.isEmpty)
            XCTAssertTrue(snapshot.bestValueOptions.isEmpty)
            XCTAssertTrue(Set(snapshot.discoverCards.map(\.id)).isDisjoint(with: retiredSampleCardIDs))
            let copy = snapshot.discoverCards.flatMap { [$0.title, $0.subtitle, $0.metadataLine] }.joined(separator: " ")
            XCTAssertFalse(copy.localizedCaseInsensitiveContains("Atlanta"))
            XCTAssertFalse(copy.localizedCaseInsensitiveContains("Midtown"))
        }
    }

    @MainActor
    func testUnresolvedLocationPublishesNeutralContentAndRejectsDerivedBestValueCards() {
        let option = NativeLiveValueOption(id: "fallback-parking", productType: "parking", title: "Midtown Smart Parking", providerName: "Bytspot", source: "live", estimatedTotalCents: 800, marketReferenceCents: 1200, distanceMeters: 320, availability: "Available", priceParityScore: 90, valueScore: 90, eligible: true, explanation: [])
        let unresolvedCards = NativeTabContentStore.liveDiscoverCards(apiCards: NativeTabContentSnapshot.fallback.discoverCards, venues: NativeTabContentSnapshot.fallback.venues, events: NativeTabContentSnapshot.fallback.events, valueOptions: [option], location: .midtown)
        let verifiedAtlantaCards = NativeTabContentStore.liveDiscoverCards(apiCards: [], venues: [], valueOptions: [option], location: .verifiedMidtown)
        let store = NativeTabContentStore()
        let unresolvedCopy = (unresolvedCards.flatMap { [$0.title, $0.subtitle, $0.metadataLine] } + [NativeLocationCoordinate.midtown.displayName, NativeLocationCoordinate.midtown.shortLabel]).joined(separator: " ")

        XCTAssertTrue(store.snapshot.venues.isEmpty)
        XCTAssertTrue(store.snapshot.events.isEmpty)
        XCTAssertTrue(store.snapshot.bestValueOptions.isEmpty)
        XCTAssertFalse(unresolvedCards.contains { $0.badgeText.localizedCaseInsensitiveContains("BEST VALUE") })
        XCTAssertTrue(Set(unresolvedCards.map(\.id)).isDisjoint(with: retiredSampleCardIDs))
        XCTAssertFalse(unresolvedCopy.localizedCaseInsensitiveContains("Atlanta"))
        XCTAssertFalse(unresolvedCopy.localizedCaseInsensitiveContains("Midtown"))
        XCTAssertTrue(verifiedAtlantaCards.contains { $0.badgeText.localizedCaseInsensitiveContains("BEST VALUE") })
    }

    func testLoadedContentIsReusedOnlyForTheSameAccountAreaAndTwoMinutes() {
        let loadedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let here = NativeLocationCoordinate.verifiedMidtown
        let nearby = NativeLocationCoordinate(latitude: here.latitude + 0.005, longitude: here.longitude, isFallback: false)
        let acrossTown = NativeLocationCoordinate(latitude: here.latitude + 0.1, longitude: here.longitude, isFallback: false)
        func reuse(loadedAt: Date? = loadedAt, origin: NativeLocationCoordinate? = here, loadedUser: String? = "u1", user: String? = "u1", hasError: Bool = false, at location: NativeLocationCoordinate = here, after seconds: TimeInterval = 30) -> Bool {
            NativeTabContentStore.canReuseSnapshot(loadedAt: loadedAt, origin: origin, loadedUserID: loadedUser, currentUserID: user, hasError: hasError, location: location, now: loadedAt.map { $0.addingTimeInterval(seconds) } ?? Date())
        }
        XCTAssertTrue(reuse())
        XCTAssertTrue(reuse(at: nearby), "A few hundred feet is the same area")
        XCTAssertFalse(reuse(at: acrossTown))
        XCTAssertFalse(reuse(after: NativeTabContentStore.freshnessInterval))
        XCTAssertFalse(reuse(after: -5), "A clock moved backwards is not proof of freshness")
        XCTAssertFalse(reuse(user: "u2"))
        XCTAssertFalse(reuse(user: nil), "Signing out reloads")
        XCTAssertFalse(reuse(hasError: true), "A failed load is retried, not kept")
        XCTAssertFalse(reuse(loadedAt: nil))
        XCTAssertFalse(reuse(origin: nil))
        XCTAssertFalse(reuse(at: .midtown), "No real location fix, nothing reused")
    }

    @MainActor
    func testEveryBarTabAndMapAreKeptAliveBetweenTabsButProfileIsRebuilt() {
        XCTAssertEqual(BytspotNativeShellView.keptAliveTabKinds, [.home, .discover, .map, .concierge, .plan, .host])
        XCTAssertTrue(Set(BytspotNativeTab.barTabs).isSubset(of: BytspotNativeShellView.keptAliveTabKinds),
                      "switching between bar tabs never rebuilds one")
        XCTAssertFalse(BytspotNativeShellView.keptAliveTabKinds.contains(.profile))
    }

    func testRememberedCategoriesGiveTheSameAnswerAsAFreshScan() {
        let categories = ["restaurant", "bar", "night_club", "coffee", "transport", "cabin", "retreat", "Retreat", "hotel",
                          "museum", "spa", "parking garage", "private jet", "live music venue", "", "unknown thing"]
        for category in categories {
            let fresh = NativeDiscoverCategoryNormalizer.uncachedType(for: category)
            XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: category), fresh, category)
            XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: category), fresh, "second read of \(category)")
        }
    }

    @MainActor
    func testNearbyPartyProjectsIntoADiscoverCardWithTheServersOwnCapability() {
        let startsAt = Date().addingTimeInterval(3 * 60 * 60)
        let card = NativeTabContentStore.partyDiscoverCard(from: [
            "id": "party-7", "title": "Rooftop Listening Session", "venueName": "Ponce Rooftop",
            "startsAt": ISO8601DateFormatter().string(from: startsAt), "accessMode": "free-rsvp",
            "capability": "book", "requiredMembershipTier": "green", "capacity": 40,
            "spacesRemaining": 12, "distanceMiles": 1.4, "latitude": 33.7729, "longitude": -84.3654,
        ])
        XCTAssertEqual(card?.id, "party-party-7")
        XCTAssertEqual(card?.type, "event")
        XCTAssertEqual(card?.title, "Rooftop Listening Session")
        XCTAssertEqual(card?.subtitle, "Ponce Rooftop")
        XCTAssertEqual(card?.distance, "1.4 mi")
        XCTAssertEqual(card?.cta, NativeDiscoverBookableCapability.book.statusLabel)
        XCTAssertEqual(card?.badgeText, "OPEN DOOR")
        XCTAssertTrue(card?.metadataLine.contains("12 left") == true)
        XCTAssertEqual(card?.membershipRequired, true)
        XCTAssertEqual(card?.control, NativeDiscoverCardControl.vendor)
        XCTAssertEqual(card?.latitude, 33.7729)
    }

    @MainActor
    func testAFullPartyStillAppearsAndSaysSo() {
        // Being full is a fact about the party, not a reason to imply it does
        // not exist. The card must show and must not offer to book it.
        let card = NativeTabContentStore.partyDiscoverCard(from: [
            "id": "party-8", "title": "Sold Out Warehouse", "venueName": "Westside",
            "startsAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(7200)),
            "accessMode": "paid-ticket", "capability": "book", "requiredMembershipTier": "",
            "capacity": 30, "spacesRemaining": 0, "distanceMiles": 2.0,
        ])
        XCTAssertNotNil(card)
        XCTAssertEqual(card?.badgeText, "FULL")
        XCTAssertEqual(card?.categoryLabel, "Open door")
        XCTAssertEqual(card?.cta, "Full")
        XCTAssertEqual(card?.entryType, "paid")
        XCTAssertEqual(card?.membershipRequired, false)
    }

    @MainActor
    func testAPartyCardShowsTheHostsHttpsCoverAndNothingElse() {
        func card(_ extra: [String: Any]) -> NativeDiscoverSummary? {
            let base: [String: Any] = [
                "id": "party-9", "title": "Cover Night", "venueName": "Old Fourth Ward",
                "startsAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(7200)),
                "accessMode": "free-rsvp", "capability": "book", "requiredMembershipTier": "",
            ]
            return NativeTabContentStore.partyDiscoverCard(from: base.merging(extra) { _, new in new })
        }
        let cover = "https://cdn.bytspot.com/parties/party-9/cover.jpg"
        XCTAssertEqual(card(["coverURL": cover])?.imageUrl?.absoluteString, cover)
        let motion = card(["coverURL": cover, "thumbnailURL": cover + "-thumb", "motionURL": cover + ".mp4"])
        XCTAssertEqual(motion?.nearbyParty?.thumbnailURL?.absoluteString, cover + "-thumb")
        XCTAssertEqual(motion?.nearbyParty?.motionURL?.absoluteString, cover + ".mp4")
        XCTAssertNil(card(["motionURL": "file:///local.mp4"])?.nearbyParty?.motionURL)
        XCTAssertEqual(card(["heroImageURL": cover])?.imageUrl?.absoluteString, cover)
        XCTAssertEqual(card(["thumbnailURL": cover])?.imageUrl?.absoluteString, cover)
        XCTAssertEqual(card(["coverURL": "", "heroImageURL": cover])?.imageUrl?.absoluteString, cover)
        XCTAssertNil(card([:])?.imageUrl)
        XCTAssertNil(card(["coverURL": NSNull()])?.imageUrl)
        XCTAssertNil(card(["coverURL": "  "])?.imageUrl)
        XCTAssertNil(card(["coverURL": "http://cdn.bytspot.com/parties/party-9/cover.jpg"])?.imageUrl)
        XCTAssertNil(card(["coverURL": "file:///tmp/cover.jpg"])?.imageUrl)
        XCTAssertNotNil(card(["coverURL": "http://cdn.bytspot.com/cover.jpg"]), "A bad cover never hides the party.")
    }

    @MainActor
    func testAPartyWithoutIdentityOrStartTimeIsNotInvented() {
        XCTAssertNil(NativeTabContentStore.partyDiscoverCard(from: ["title": "No id", "startsAt": "2026-09-21T02:00:00Z"]))
        XCTAssertNil(NativeTabContentStore.partyDiscoverCard(from: ["id": "p", "startsAt": "2026-09-21T02:00:00Z"]))
        XCTAssertNil(NativeTabContentStore.partyDiscoverCard(from: ["id": "p", "title": "No start"]))
        XCTAssertNil(NativeTabContentStore.partyDiscoverCard(from: ["id": "p", "title": "Bad start", "startsAt": "not-a-date"]))
    }

    @MainActor
    func testPartiesLeadTheDeckAndAnEmptyNightIsSimplyAShorterDeck() {
        let party = NativeTabContentStore.partyDiscoverCard(from: [
            "id": "party-9", "title": "Courtyard Session", "venueName": "Old Fourth Ward",
            "startsAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(5400)),
            "accessMode": "free-rsvp", "capability": "book", "requiredMembershipTier": "",
            "capacity": 20, "spacesRemaining": 5, "distanceMiles": 0.6,
            "latitude": 33.7866, "longitude": -84.3833,
        ])
        let venues = [venue(name: "Tongue & Groove", category: "club", address: "Venue row")]
        let withParty = NativeTabContentStore.liveDiscoverCards(apiCards: [], venues: venues, parties: [party!], location: .verifiedMidtown)
        XCTAssertEqual(withParty.first?.title, "Courtyard Session")

        // No gatherings tonight must not leave a shelf behind claiming supply.
        let withoutParty = NativeTabContentStore.liveDiscoverCards(apiCards: [], venues: venues, parties: [], location: .verifiedMidtown)
        XCTAssertFalse(withoutParty.contains { $0.categoryLabel == "Open door" })
    }

    /// The card must not advertise a category the server gate can never fill.
    /// Every approval-only host type is excluded from discovery, so naming the
    /// channel "party" would promise house, rooftop, pool and birthday and
    /// then show none of them.
    @MainActor
    func testTheChannelDoesNotNameItselfAfterTheCategoryItCanNeverShow() {
        let partyTypes = NativeHostType.catalog.filter { $0.category == .party }
        XCTAssertFalse(partyTypes.isEmpty)
        for type in partyTypes {
            XCTAssertEqual(type.door, .approvalOnly, "\(type.id) would change what this channel can show.")
            XCTAssertEqual(type.door.allowedDoors, [.privateApproval])
        }

        let card = NativeTabContentStore.partyDiscoverCard(from: [
            "id": "party-11", "title": "Neighborhood Market", "venueName": "Krog Street",
            "startsAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600)),
            "accessMode": "free-rsvp", "capability": "book", "requiredMembershipTier": "green",
            "capacity": 50, "spacesRemaining": 20, "distanceMiles": 1.0,
        ])
        XCTAssertEqual(card?.categoryLabel, "Open door")
        XCTAssertEqual(card?.badgeText, "OPEN DOOR")
        XCTAssertEqual(card?.features.first, "Open door")
        XCTAssertFalse(card?.categoryLabel.localizedCaseInsensitiveContains("part") == true)
        XCTAssertFalse(card?.badgeText.localizedCaseInsensitiveContains("part") == true)
    }

    @MainActor
    func testAnUnresolvedLocationShowsNoPartiesEvenWhenSomeWereFetched() {
        let party = NativeTabContentStore.partyDiscoverCard(from: [
            "id": "party-10", "title": "Should Never Show", "venueName": "Somewhere",
            "startsAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600)),
            "accessMode": "free-rsvp", "capability": "book", "requiredMembershipTier": "",
            "capacity": 10, "spacesRemaining": 3, "distanceMiles": 0.2,
        ])
        let cards = NativeTabContentStore.liveDiscoverCards(apiCards: [], venues: [], parties: [party!], location: .midtown)
        XCTAssertFalse(cards.contains { $0.title == "Should Never Show" })
        XCTAssertFalse(cards.contains { $0.categoryLabel == "Open door" })
    }

    @MainActor
    func testPartyTimeLabelNamesTonightAndTomorrowRatherThanADate() {
        let calendar = Calendar.current
        let now = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: Date())!
        let tonight = calendar.date(byAdding: .hour, value: 3, to: now)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
        XCTAssertTrue(NativeTabContentStore.partyTimeLabel(tonight, now: now).hasPrefix("Tonight "))
        XCTAssertTrue(NativeTabContentStore.partyTimeLabel(tomorrow, now: now).hasPrefix("Tomorrow "))
        let nextWeek = calendar.date(byAdding: .day, value: 6, to: now)!
        let label = NativeTabContentStore.partyTimeLabel(nextWeek, now: now)
        XCTAssertFalse(label.hasPrefix("Tonight"))
        XCTAssertFalse(label.hasPrefix("Tomorrow"))
    }

    @MainActor
    func testLiveDiscoverCardsExpandBootstrapWithVenueAndEventRows() {
        let apiCard = NativeDiscoverSummary(id: "api-fado", type: "nightlife", title: "Fado Irish Pub", subtitle: "Live API bootstrap", distance: "0.4 mi", rating: "4.6", icon: "music.note", verified: true, entryType: "paid", cta: "Open details", imageUrl: nil, categoryLabel: "Nightlife", badgeText: "LIVE API", metadataLine: "Busy tonight", features: ["Nightlife"], vibeScore: 8, availability: "Busy", membershipRequired: false)
        let venues = [
            venue(name: "Fado Irish Pub", category: "bar", address: "Bootstrap duplicate"),
            venue(name: "Tongue & Groove", category: "club", address: "Venue-only API row")
        ]
        let events = [NativeEventSummary(id: "midtown-tonight", title: "Midtown Tonight", venue: "Atlanta", time: "Tonight", price: "Free", emoji: "🎟️", imageUrl: nil, category: "community")]

        let cards = NativeTabContentStore.liveDiscoverCards(apiCards: [apiCard], venues: venues, events: events, location: .verifiedMidtown)

        XCTAssertEqual(cards.filter { $0.title == "Fado Irish Pub" }.count, 1)
        XCTAssertTrue(cards.contains { $0.title == "Tongue & Groove" && $0.type == "nightlife" })
        XCTAssertTrue(cards.contains { $0.title == "Midtown Tonight" && $0.type == "entertainment" })
        XCTAssertEqual(cards.first?.title, "Fado Irish Pub")
    }

    @MainActor
    func testLiveDiscoverCardsAddsNightlifeCompanionsForMusicEvents() {
        let events = [NativeEventSummary(id: "steven-g", title: "Steven G", venue: "The Masquerade - Purgatory", time: "Tonight", price: "Paid", emoji: "🎶", imageUrl: nil, category: "concert")]

        let cards = NativeTabContentStore.liveDiscoverCards(apiCards: [], venues: [], events: events, location: .verifiedMidtown)

        XCTAssertTrue(cards.contains { $0.id == "event-steven-g" && $0.type == "entertainment" })
        XCTAssertTrue(cards.contains { $0.id == "nightlife-event-steven-g" && $0.type == "nightlife" && $0.title.contains("Night out") })
    }

    @MainActor
    func testLiveDiscoverCardsAddsCategoryCompanionsForApiVenues() {
        let dining = venue(name: "South City Kitchen", category: "restaurant", address: "API dining row")
        let shopping = venue(name: "Ponce City Market", category: "market", address: "API shopping row")
        let parking = NativeVenueSummary(id: "generic-deck", name: "Generic API Deck", category: "venue", address: "API parking row", distance: "0.5 mi", rating: 4.3, latitude: 33.78, longitude: -84.38, crowd: nil, parking: NativeParkingSummary(totalAvailable: 18, priceLabel: "$8/hr"), verifiedPatchId: nil, imageUrl: nil)

        let cards = NativeTabContentStore.liveDiscoverCards(apiCards: [], venues: [dining, shopping, parking], location: .verifiedMidtown)

        XCTAssertTrue(cards.contains { $0.title == "Dinner plan: South City Kitchen" && $0.type == "dining" })
        XCTAssertTrue(cards.contains { $0.title == "Shop stop: Ponce City Market" && $0.type == "shopping" })
        XCTAssertTrue(cards.contains { $0.title == "Parking nearby: Generic API Deck" && $0.type == "parking" })
    }

    @MainActor
    func testSparseApiDeckIsNotPaddedWithGeneratedCards() {
        let cards = NativeTabContentStore.liveDiscoverCards(apiCards: [], venues: [venue(name: "One Restaurant", category: "restaurant", address: "API dining row")], events: [], location: .verifiedMidtown)

        XCTAssertTrue(cards.contains { $0.type == "dining" && $0.badgeText == "LIVE API" })
        XCTAssertFalse(cards.contains { $0.badgeText == "CURATED" || $0.id.hasPrefix("coverage-") })
        XCTAssertEqual(cards.filter { $0.id.hasPrefix("starter-") }.map(\.id), [NativeTabContentStore.rideHandoffCardID])
        XCTAssertTrue(cards.filter { $0.type == "shopping" || $0.type == "boutique_apartment" || $0.type == "fitness" }.isEmpty)
        XCTAssertTrue(cards.allSatisfy { $0.type != "mobility" || $0.categoryLabel == "Mobility" })
    }

    @MainActor
    func testDiscoverSourceReflectsMixedLiveAndCuratedCoverage() {
        let cards = NativeTabContentStore.liveDiscoverCards(apiCards: [], venues: [venue(name: "One Restaurant", category: "restaurant", address: "API dining row")], events: [], location: .verifiedMidtown)
        let curated = NativeDiscoverSummary(id: "curated", type: "dining", title: "Curated", subtitle: "", distance: "Nearby", rating: "Explore", icon: "fork.knife", verified: false, entryType: "free", cta: "Explore", imageUrl: nil, categoryLabel: "Dining", badgeText: "CURATED", metadataLine: "", features: [], vibeScore: 6, availability: "", membershipRequired: false)

        XCTAssertEqual(NativeTabContentStore.source(forVisibleDeck: cards, hasLiveInputs: true), .live, "The ride handoff does not make a live deck curated.")
        XCTAssertEqual(NativeTabContentStore.source(forVisibleDeck: cards + [curated], hasLiveInputs: true), .mixed)
        XCTAssertEqual(NativeTabContentStore.source(forVisibleDeck: [curated], hasLiveInputs: false), .fallback)
    }

    @MainActor
    func testLiveVenueRowsUseLiveApiBadge() {
        let cards = NativeTabContentStore.liveDiscoverCards(apiCards: [], venues: [venue(name: "South City Kitchen", category: "restaurant", address: "API dining row")], events: [], location: .verifiedMidtown)

        XCTAssertEqual(cards.first { $0.title == "South City Kitchen" }?.badgeText, "LIVE API")
    }

    func testServiceHereNoSelectionAsksForAMapPlace() {
        let plan = NativeServiceHerePlanner.plan(context: serviceHereContext(bestValueTitle: "Midtown Smart Parking", bestValueSummary: "$8 · score 88"))

        XCTAssertEqual(plan.title, "Service Here")
        XCTAssertEqual(plan.eyebrow, "RECOMMENDED")
        XCTAssertEqual(plan.bestMove.action, .choosePlace)
        XCTAssertEqual(plan.bestMove.title, "Choose a place")
        XCTAssertEqual(NativeServiceHerePlanner.mapModeAfterSelection(plan.bestMove.action), "Nearby")
        XCTAssertTrue(plan.quickActions.isEmpty)
    }

    func testServiceHereParkingSelectionPrioritizesParkingRoute() {
        let plan = NativeServiceHerePlanner.plan(context: serviceHereContext(selectedKind: .parking, selectedTitle: "Deck A", selectedSubtitle: "18 spots · $8/hr"))

        XCTAssertEqual(plan.bestMove.action, .reserveParking)
        XCTAssertEqual(plan.bestMove.title, "Route to this parking")
        XCTAssertTrue(plan.bestMove.subtitle.contains("Deck A"))
        XCTAssertEqual(plan.quickActions.first?.action, .route)
        XCTAssertFalse(plan.quickActions.contains { $0.action == .reserveParking })
    }

    func testServiceHereSelectedParkingIgnoresDifferentBestValueCopy() {
        let plan = NativeServiceHerePlanner.plan(context: serviceHereContext(selectedKind: .parking, selectedTitle: "Deck A", selectedSubtitle: "18 spots · $8/hr", bestValueTitle: "Midtown Smart Parking", bestValueSummary: "$6 · score 91"))

        XCTAssertEqual(plan.bestMove.action, .reserveParking)
        XCTAssertEqual(plan.bestMove.title, "Route to this parking")
        XCTAssertTrue(plan.bestMove.subtitle.contains("Deck A"))
        XCTAssertFalse(plan.bestMove.subtitle.contains("Midtown Smart Parking"))
    }

    func testServiceHerePartnerInVerifiedZonePrioritizesAccessScan() {
        let plan = NativeServiceHerePlanner.plan(context: serviceHereContext(selectedKind: .partner, selectedTitle: "Colony Square", selectedSubtitle: "Verified Tap Zone", isWithinVerifiedZone: true))

        XCTAssertEqual(plan.bestMove.action, .accessScan)
        XCTAssertEqual(plan.bestMove.title, "Check in here")
        XCTAssertEqual(plan.bestMove.subtitle, "You're close enough to check in.")
        XCTAssertFalse(plan.bestMove.subtitle.contains("QR"))
    }

    func testServiceHereRouteActionIsReachableForSelectedPins() {
        let plan = NativeServiceHerePlanner.plan(context: serviceHereContext(selectedKind: .partner, selectedTitle: "Colony Square", selectedSubtitle: "Verified Tap Zone"))

        let route = plan.quickActions.first { $0.action == .route }
        XCTAssertNil(route, "Directions are already the recommended action and should not be repeated.")
        XCTAssertEqual(plan.bestMove.title, "Get directions")
        XCTAssertTrue(plan.bestMove.subtitle.contains("Colony Square"))
    }

    func testServiceHereQuickActionsAreUniqueAndUseful() {
        let plan = NativeServiceHerePlanner.plan(context: serviceHereContext(selectedKind: .partner, selectedTitle: "Colony Square", selectedSubtitle: "Nearby"))
        let actions = plan.quickActions.map(\.action)

        XCTAssertEqual(actions.count, Set(actions).count)
        XCTAssertTrue(actions.contains(.reserveParking))
        XCTAssertTrue(actions.contains(.bookVenue))
        XCTAssertTrue(actions.contains(.concierge))
        XCTAssertTrue(actions.contains(.accessScan))
        XCTAssertFalse(actions.contains(.valet))
        XCTAssertFalse(actions.contains(.seeAllServices))
        XCTAssertFalse(actions.contains(plan.bestMove.action))
    }

    @MainActor
    func testNightlifeRequestsFollowTheUsersLocation() throws {
        let location = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)
        let input = NativeTabContentStore.eventQueryInput(location: location)
        let point = try XCTUnwrap(input["location"] as? [String: Any])

        XCTAssertEqual(point["lat"] as? Double, 47.6062)
        XCTAssertEqual(point["lng"] as? Double, -122.3321)
        XCTAssertEqual(point["radiusMiles"] as? Double, NativeTabContentStore.nightlifeRadiusMiles)
        XCTAssertNil(input["city"])
        XCTAssertFalse(NativeTabContentStore.canUseCurrentEventFeed(at: location))
        XCTAssertFalse(NativeTabContentStore.canUseCurrentEventFeed(at: .midtown))
        XCTAssertTrue(NativeTabContentStore.canUseCurrentEventFeed(at: .verifiedMidtown))
    }

    @MainActor
    func testFarVenuesDoNotEnterTheLocalFeed() {
        let location = NativeLocationCoordinate(latitude: 33.7866, longitude: -84.3833, isFallback: false)
        let nearby = NativeVenueSummary(id: "near-night", name: "Nearby Lounge", category: "nightlife", address: "Atlanta", distance: "—", rating: 4.7, latitude: 33.79, longitude: -84.38, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: ""), verifiedPatchId: nil, imageUrl: nil)
        let far = NativeVenueSummary(id: "far-night", name: "Far Lounge", category: "nightlife", address: "Far away", distance: "—", rating: 4.7, latitude: 32.08, longitude: -81.09, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: ""), verifiedPatchId: nil, imageUrl: nil)
        let farDining = NativeVenueSummary(id: "far-food", name: "Far Restaurant", category: "restaurant", address: "Far away", distance: "—", rating: 4.7, latitude: 32.08, longitude: -81.09, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: ""), verifiedPatchId: nil, imageUrl: nil)

        let venues = NativeTabContentStore.locationAwareVenues([far, nearby, farDining], location: location)

        XCTAssertTrue(venues.contains { $0.id == nearby.id })
        XCTAssertFalse(venues.contains { $0.id == far.id })
        XCTAssertFalse(venues.contains { $0.id == farDining.id })
    }

    @MainActor
    func testNonAtlantaHomePresentationAndVenueDeckStayLocal() {
        let seattle = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)
        let atlanta = NativeVenueSummary(id: "atlanta", name: "Atlanta Venue", category: "restaurant", address: "Atlanta", distance: "—", rating: nil, latitude: 33.7866, longitude: -84.3833, crowd: nil, parking: NativeParkingSummary(totalAvailable: 20, priceLabel: "$8/hr"), verifiedPatchId: nil, imageUrl: nil)
        let local = NativeVenueSummary(id: "seattle", name: "Seattle Venue", category: "restaurant", address: "Seattle", distance: "—", rating: nil, latitude: 47.61, longitude: -122.33, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: ""), verifiedPatchId: nil, imageUrl: nil)
        let atlantaCard = NativeDiscoverSummary(id: "venue-atlanta", type: "dining", title: "Atlanta Venue", subtitle: "Atlanta", distance: "—", rating: "Live", icon: "fork.knife", verified: false, entryType: "free", cta: "Open details", imageUrl: nil, categoryLabel: "Dining", badgeText: "LIVE", metadataLine: "Live", features: [], vibeScore: 0, availability: "Live", membershipRequired: false)
        let unknownLiveCard = NativeDiscoverSummary(id: "unknown-live", type: "dining", title: "Unknown Venue", subtitle: "Unknown", distance: "—", rating: "Live", icon: "fork.knife", verified: false, entryType: "free", cta: "Open details", imageUrl: nil, categoryLabel: "Dining", badgeText: "LIVE", metadataLine: "Live", features: [], vibeScore: 0, availability: "Live", membershipRequired: false)
        let localPlaceCard = NativeDiscoverSummary(id: "local-place", type: "dining", title: "Local Place", subtitle: "Seattle", distance: "0.4 mi", rating: "Nearby", icon: "fork.knife", verified: false, entryType: "free", cta: "Open details", imageUrl: nil, categoryLabel: "Dining", badgeText: "APPLE MAPS", metadataLine: "Nearby", features: [], vibeScore: 0, availability: "Nearby", membershipRequired: false)
        let unmeasuredPlaceCard = NativeDiscoverSummary(id: "unmeasured-place", type: "dining", title: "Unmeasured Place", subtitle: "Unknown", distance: "Nearby", rating: "Nearby", icon: "fork.knife", verified: false, entryType: "free", cta: "Open details", imageUrl: nil, categoryLabel: "Dining", badgeText: "GOOGLE PLACES", metadataLine: "Nearby", features: [], vibeScore: 0, availability: "Nearby", membershipRequired: false)
        let farPlaceCard = NativeDiscoverSummary(id: "far-place", type: "dining", title: "Far Place", subtitle: "Far", distance: "100 mi", rating: "Nearby", icon: "fork.knife", verified: false, entryType: "free", cta: "Open details", imageUrl: nil, categoryLabel: "Dining", badgeText: "GOOGLE PLACES", metadataLine: "Nearby", features: [], vibeScore: 0, availability: "Nearby", membershipRequired: false)

        let venues = NativeTabContentStore.locationAwareVenues([atlanta, local], location: seattle)
        let cards = NativeTabContentStore.locationAwareCards([atlantaCard, unknownLiveCard, localPlaceCard, unmeasuredPlaceCard, farPlaceCard], sourceVenues: [atlanta, local], location: seattle)
        let eyebrow = NativeHomeRegionPresentation.contextualEyebrow(hour: 13, location: seattle)

        XCTAssertEqual(venues.map(\.id), [local.id])
        XCTAssertEqual(cards.map(\.id), [localPlaceCard.id])
        XCTAssertEqual(NativeHomeRegionPresentation.cityBadge(for: seattle), "Nearby")
        XCTAssertEqual(NativeHomeRegionPresentation.cityBadge(for: seattle, locality: "Seattle"), "Seattle")
        XCTAssertEqual(NativeHomeRegionPresentation.cityBadge(for: seattle, locality: "  Decatur  "), "Decatur")
        // A long place name is shortened here, not by the layout: an unbounded
        // chip makes the header card size the whole page column.
        let long = NativeHomeRegionPresentation.cityBadge(for: seattle, locality: "Rancho Santa Margarita")
        XCTAssertEqual(long, "Rancho Santa\u{2026}")
        XCTAssertLessThanOrEqual(long.count, NativeHomeRegionPresentation.cityBadgeCharacterLimit)
        XCTAssertEqual(NativeHomeRegionPresentation.cityBadge(for: seattle, locality: "San Francisco"), "San Francisco")
        XCTAssertFalse((eyebrow.0 + eyebrow.1).localizedCaseInsensitiveContains("Midtown"))
        XCTAssertFalse(NativeHomeRegionPresentation.launchTitle(intent: "parking", location: seattle).localizedCaseInsensitiveContains("Midtown"))
        XCTAssertEqual(NativeHomeRegionPresentation.cityBadge(for: .midtown), "Nearby")
        XCTAssertFalse(NativeHomeRegionPresentation.launchTitle(intent: "parking", location: .midtown).localizedCaseInsensitiveContains("Midtown"))
        XCTAssertEqual(NativeHomeRegionPresentation.cityBadge(for: .verifiedMidtown, locality: "Atlanta"), "Atlanta")
    }

    @MainActor
    func testProviderPlacesRequireValidCoordinatesWithinTheLocalRadius() {
        let seattle = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)
        let localGoogle = NativePlaceSearchResult(id: "local-google", name: "Local Google", address: "Seattle", category: "restaurant", latitude: 47.61, longitude: -122.33, rating: 4.7, photoUrl: nil, provider: "google_places")
        let localApple = NativePlaceSearchResult(id: "local-apple", name: "Local Apple", address: "Seattle", category: "cafe", latitude: 47.608, longitude: -122.335, rating: nil, photoUrl: nil, provider: "apple_maps")
        let farGoogle = NativePlaceSearchResult(id: "far-google", name: "Far Google", address: "Atlanta", category: "restaurant", latitude: 33.7866, longitude: -84.3833, rating: 4.7, photoUrl: nil, provider: "google_places")
        let missingGoogle = NativePlaceSearchResult(id: "missing-google", name: "Missing Google", address: "Unknown", category: "restaurant", latitude: nil, longitude: nil, rating: nil, photoUrl: nil, provider: "google_places")
        let zeroGoogle = NativePlaceSearchResult(id: "zero-google", name: "Zero Google", address: "Unknown", category: "restaurant", latitude: 0, longitude: 0, rating: nil, photoUrl: nil, provider: "google_places")

        let places = NativeLiveDiscoveryAPI.validatedLocalPlaces([farGoogle, missingGoogle, zeroGoogle, localGoogle, localApple], origin: seattle)

        XCTAssertEqual(places.map(\.id), [localGoogle.id, localApple.id])
    }

    func testLocalPlaceWithMissingAddressUsesRegionNeutralFallback() throws {
        let row: [String: Any] = ["id": "seattle-local", "name": "Seattle Local", "lat": 47.61, "lng": -122.33, "provider": "apple_maps"]
        let pair: EnumeratedSequence<[Any]>.Element = (offset: 0, element: row)

        let place = try XCTUnwrap(NativeLiveDiscoveryAPI.placeResult(pair))

        XCTAssertEqual(place.address, "Address unavailable")
        XCTAssertFalse(place.address.localizedCaseInsensitiveContains("Atlanta"))
        XCTAssertFalse(place.address.localizedCaseInsensitiveContains("Midtown"))
    }

    func testRegionalProfileContactAndBlankRouteCopyStayNeutral() {
        let seattle = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)
        let venue = NativeVenueSummary(id: "seattle-cafe", name: "Seattle Cafe", category: "cafe", address: "1 Pike St, Seattle, WA", distance: "0.4 mi", rating: 4.7, latitude: 47.61, longitude: -122.33, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "Check nearby"), verifiedPatchId: nil, imageUrl: nil)
        let blankRouteSuggestions = NativeSearchRouter.suggestions(query: "route to", snapshot: .fallback, location: seattle)
        let namedRouteSuggestions = NativeSearchRouter.suggestions(query: "route to Pike Place", snapshot: .fallback, location: seattle)
        let copy = [NativeProfileRegionalPresentation.cityPlaceholder, NativeVenueDetailRegionalPresentation.contactSearchQuery(for: venue)].joined(separator: " ")

        XCTAssertFalse(copy.localizedCaseInsensitiveContains("Atlanta"))
        XCTAssertFalse(copy.localizedCaseInsensitiveContains("Midtown"))
        XCTAssertTrue(NativeVenueDetailRegionalPresentation.contactSearchQuery(for: venue).contains("Seattle"))
        XCTAssertFalse(blankRouteSuggestions.contains { $0.title.hasPrefix("Route to ") })
        XCTAssertTrue(namedRouteSuggestions.contains { $0.title == "Route to Pike Place" && $0.address == "Pike Place" })
    }

    @MainActor
    func testHomeEmptyStateDoesNotDependOnLaunchCompletion() {
        let emptySnapshot = NativeTabContentSnapshot(venues: [], discoverCards: NativeTabContentSnapshot.fallback.discoverCards, events: [], source: .fallback, lastUpdated: nil, errorMessage: nil)
        let eventOnlySnapshot = NativeTabContentSnapshot(venues: [], discoverCards: NativeTabContentSnapshot.fallback.discoverCards, events: NativeTabContentSnapshot.fallback.events, source: .fallback, lastUpdated: nil, errorMessage: nil)
        let valueOnlyCard = NativeDiscoverSummary(id: "best-value", type: "parking", title: "Best Value", subtitle: "Local query", distance: "Nearby", rating: "Value 88", icon: "parkingsign", verified: true, entryType: "paid", cta: "View", imageUrl: nil, categoryLabel: "Parking", badgeText: "BEST VALUE", metadataLine: "$8", features: [], vibeScore: 8, availability: "Available", membershipRequired: true)
        let valueOnlySnapshot = NativeTabContentSnapshot(venues: [], discoverCards: [valueOnlyCard], events: [], source: .live, lastUpdated: Date(), errorMessage: nil)
        let localPlace = NativeDiscoverSummary(id: "local-place", type: "coffee", title: "Local Place", subtitle: "Seattle", distance: "0.4 mi", rating: "Nearby", icon: "cup.and.saucer", verified: false, entryType: "free", cta: "Open details", imageUrl: nil, categoryLabel: "Coffee", badgeText: "APPLE MAPS", metadataLine: "Live place", features: [], vibeScore: 6, availability: "Live place", membershipRequired: false)
        let unmeasuredPlace = NativeDiscoverSummary(id: "unmeasured-place", type: "coffee", title: "Unmeasured Place", subtitle: "Unknown", distance: "Nearby", rating: "Nearby", icon: "cup.and.saucer", verified: false, entryType: "free", cta: "Open details", imageUrl: nil, categoryLabel: "Coffee", badgeText: "GOOGLE PLACES", metadataLine: "Live place", features: [], vibeScore: 6, availability: "Live place", membershipRequired: false)
        let localSnapshot = NativeTabContentSnapshot(venues: [], discoverCards: [localPlace], events: [], source: .live, lastUpdated: Date(), errorMessage: nil)
        let unmeasuredSnapshot = NativeTabContentSnapshot(venues: [], discoverCards: [unmeasuredPlace], events: [], source: .live, lastUpdated: Date(), errorMessage: nil)

        XCTAssertTrue(NativeHomeRegionPresentation.shouldShowLocalEmptyState(in: emptySnapshot, launchPicksCompleted: false, launchPickCount: 0))
        XCTAssertTrue(NativeHomeRegionPresentation.shouldShowLocalEmptyState(in: emptySnapshot, launchPicksCompleted: true, launchPickCount: 0))
        XCTAssertTrue(NativeHomeRegionPresentation.shouldShowLocalEmptyState(in: eventOnlySnapshot, launchPicksCompleted: false, launchPickCount: 0))
        XCTAssertTrue(NativeHomeRegionPresentation.shouldShowLocalEmptyState(in: valueOnlySnapshot, launchPicksCompleted: false, launchPickCount: 0))
        XCTAssertTrue(NativeHomeRegionPresentation.shouldShowLocalEmptyState(in: unmeasuredSnapshot, launchPicksCompleted: false, launchPickCount: 0))
        XCTAssertTrue(NativeHomeRegionPresentation.shouldShowLocalEmptyState(in: localSnapshot, launchPicksCompleted: false, launchPickCount: 0))
        XCTAssertEqual(NativeHomeRegionPresentation.trustedProviderCards(in: localSnapshot).map(\.id), ["local-place"])
    }

    @MainActor
    func testNearbyPlacesLeadTheVisibleDeck() {
        let local = NativeDiscoverSummary(id: "local-nightlife", type: "nightlife", title: "Nearby Nightlife", subtitle: "Near you", distance: "0.4 mi", rating: "Nearby", icon: "music.note", verified: false, entryType: "free", cta: "Open details", imageUrl: nil, categoryLabel: "Nightlife", badgeText: "APPLE MAPS", metadataLine: "Nearby", features: ["Nightlife"], vibeScore: 7, availability: "Nearby", membershipRequired: false)
        let location = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)

        let cards = NativeTabContentStore.liveDiscoverCards(apiCards: [], venues: [], placeCards: [local], location: location)

        XCTAssertGreaterThan(NativeDiscoverRanking.nearbySourcePriority(local.badgeText), NativeDiscoverRanking.nearbySourcePriority("CURATED"))
        XCTAssertEqual(cards.map(\.id), [local.id, NativeTabContentStore.rideHandoffCardID], "Categories are not padded with generated cards; only the Uber / Lyft handoff is added.")
    }

    @MainActor
    func testAPlaceOnBytspotKeepsItsOwnCardWhenGoogleListsTheSamePlace() {
        var partner = venue(name: "Tribe & Spice", category: "dining", address: "Midtown")
        partner.control = .bytspot
        let listed = venue(name: "Lucian", category: "dining", address: "Buckhead")
        var renamed = venue(name: "My Sisters Room/ MSR", category: "bar", address: "Midtown")
        renamed.googlePlaceID = "SistersRoom"
        func google(_ title: String) -> NativeDiscoverSummary {
            NativeDiscoverSummary(id: "place-\(title)", type: "dining", title: title, subtitle: "Near you", distance: "0.4 mi", rating: "4.6",
                                  icon: "fork.knife", verified: false, entryType: "free", cta: "Open details", imageUrl: nil, categoryLabel: "Dining",
                                  badgeText: "GOOGLE PLACES", metadataLine: "", features: [], vibeScore: 6, availability: "Open", membershipRequired: false,
                                  latitude: 33.7866, longitude: -84.3833)
        }
        let location = NativeLocationCoordinate(latitude: 33.7866, longitude: -84.3833, isFallback: false)
        let ids = NativeTabContentStore.liveDiscoverCards(apiCards: [], venues: [partner, listed, renamed],
                                                          placeCards: [google("Tribe & Spice"), google("Lucian"), google("SistersRoom"), google("NewPlace")], location: location).map(\.id)
        XCTAssertTrue(ids.contains("venue-\(partner.id)"), "the partner's own card, which carries the badge")
        XCTAssertFalse(ids.contains("place-Tribe & Spice"), "not a second card for the same place")
        XCTAssertTrue(ids.contains("venue-\(listed.id)"), "a listed place keeps its booking link and check-in")
        XCTAssertFalse(ids.contains("place-Lucian"))
        XCTAssertFalse(ids.contains("place-SistersRoom"), "the same Google place under another name")
        XCTAssertTrue(ids.contains("place-NewPlace"), "a place we have not listed still shows")
    }

    @MainActor
    func testACabinIsAStayAndARetreatShowsOnStayAndWellness() throws {
        let cabin = venue(name: "Blue Ridge Cabin", category: "cabin", address: "Ellijay")
        let retreat = venue(name: "Serenbe Retreat", category: "retreat", address: "Chattahoochee Hills")
        let cards = NativeTabContentStore.discoverCards(from: [cabin, retreat])
        let cabinCard = try XCTUnwrap(cards.first { $0.title == "Blue Ridge Cabin" })
        let retreatCard = try XCTUnwrap(cards.first { $0.title == "Serenbe Retreat" })
        func shows(_ card: NativeDiscoverSummary, on pill: String) -> Bool {
            NativeDiscoverBookablePresentation.matchesCategory(card.type, filter: pill, sourceCategory: card.categoryLabel)
                || NativeDiscoverBookablePresentation.alsoMatches(category: card.rankFacts?.category, filter: pill)
        }
        XCTAssertTrue(shows(cabinCard, on: "stay"))
        XCTAssertFalse(shows(cabinCard, on: "wellness"))
        XCTAssertTrue(shows(retreatCard, on: "stay"))
        XCTAssertTrue(shows(retreatCard, on: "wellness"))
        XCTAssertFalse(shows(retreatCard, on: "events"), "a retreat is not an event")
        XCTAssertEqual(NativeDiscoverBookablePresentation.rail(category: "retreat"), "stay")
    }

    @MainActor
    func testEveryListedVenueReachesItsPillNotOnlyTheFirstInTheAlphabet() {
        let fillers = (1...30).map { venue(name: String(format: "A Place %02d", $0), category: "restaurant", address: "Midtown") }
        let late = venue(name: "Prestige Helicopters", category: "transport", address: "3150 Corsair Dr")
        let cards = NativeTabContentStore.discoverCards(from: fillers + [late])
        XCTAssertEqual(cards.count, 31)
        let card = try? XCTUnwrap(cards.first { $0.id == "venue-prestige-helicopters" })
        XCTAssertNotNil(card)
        XCTAssertTrue(NativeDiscoverBookablePresentation.matchesCategory(card?.type ?? "", filter: "move", sourceCategory: card?.categoryLabel))
    }

    @MainActor
    func testAnEmptyAreaShowsOnlyTheRideHandoffAndNoLocationShowsNothing() {
        let seattle = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)
        XCTAssertEqual(NativeTabContentStore.liveDiscoverCards(apiCards: [], venues: [], location: seattle).map(\.id), [NativeTabContentStore.rideHandoffCardID])
        XCTAssertTrue(NativeTabContentStore.liveDiscoverCards(apiCards: [], venues: [], location: .midtown).isEmpty)
        XCTAssertTrue(NativeTabContentStore.discoverCards(from: []).isEmpty)
    }

    @MainActor
    func testNonAtlantaFallbackIsGenericAndRegionSafe() {
        let location = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)
        let curatedFromAPI = NativeDiscoverSummary(id: "dinner-vibe", type: "dining", title: "Dinner Spots That Match Your Vibe", subtitle: "", distance: "Nearby", rating: "Explore", icon: "fork.knife", verified: false, entryType: "free", cta: "Open details", imageUrl: nil, categoryLabel: "Dining", badgeText: "CURATED", metadataLine: "Suggestions for your area", features: [], vibeScore: 6, availability: "Check nearby", membershipRequired: false)
        let cards = NativeTabContentStore.locationAwareCards([curatedFromAPI], sourceVenues: [], location: location)

        XCTAssertTrue(cards.isEmpty, "A curated card with no place behind it is not shown.")
    }

    @MainActor
    func testNonAtlantaUIConsumersKeepEmptyRegionalContentEmpty() {
        let location = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)
        let cards = NativeTabContentStore.locationAwareCards(NativeTabContentSnapshot.fallback.discoverCards, sourceVenues: NativeTabContentSnapshot.fallback.venues, location: location)
        let snapshot = NativeTabContentSnapshot(venues: [], discoverCards: cards, events: [], source: .fallback, lastUpdated: nil, errorMessage: nil)
        let forbiddenTitles = ["Midtown Boutique Suite", "Private Airport Transfer", "Group Transport", "Broni Home Taste", "GH Akwaaba Pass"]

        XCTAssertTrue(NativeLocationAwareUIContent.venues(in: snapshot).isEmpty)
        XCTAssertTrue(NativeAuthLaunchContract.launchVenueCandidates(from: snapshot.venues).isEmpty)
        XCTAssertTrue(NativeLocationAwareUIContent.discoverCards(in: snapshot, matching: "boutique_apartment").isEmpty)
        XCTAssertTrue(NativeLocationAwareUIContent.discoverCards(in: snapshot, matching: "mobility").isEmpty)
        XCTAssertTrue(NativeLocationAwareUIContent.discoverCards(in: snapshot, matching: "service").isEmpty)
        XCTAssertTrue(Set(NativeSearchRouter.suggestions(query: "food", snapshot: snapshot, location: location).map(\.title)).isDisjoint(with: Set(forbiddenTitles)))

        let unresolved = NativeLocationAwareUIContent.unresolvedVenue(id: "local-idea", name: "Local idea", category: "parking", address: "Check nearby", distance: "Nearby", imageURL: nil)
        XCTAssertEqual(unresolved.id, "suggestion-local-idea")
        XCTAssertFalse(NativeLocationAwareUIContent.hasKnownCoordinates(unresolved))
        XCTAssertNil(unresolved.rating)
        XCTAssertNil(unresolved.crowd)
        XCTAssertEqual(unresolved.parking, NativeParkingSummary(totalAvailable: 0, priceLabel: "Check nearby", isKnown: false))
        XCTAssertFalse(NativeVenueDetailPresentation.supportsManualCheckIn(unresolved))

        let mapFallback = NativeLocationAwareUIContent.mapFallback(for: location)
        XCTAssertEqual(mapFallback.mode, "Nearby")
        XCTAssertFalse(mapFallback.destination.localizedCaseInsensitiveContains("Midtown"))
        XCTAssertNil(NativeLocationAwareUIContent.mapHandoffVenue(destination: mapFallback.destination, mode: mapFallback.mode, venues: snapshot.venues))
        XCTAssertNil(NativeLocationAwareUIContent.mapHandoffVenue(destination: unresolved.name, mode: "Smart Parking", venues: snapshot.venues))
    }

    func testMapAnnotationsProjectExactCoordinatesAndDoNotRepeatSixPositions() throws {
        let coordinates = [(33.7878, -84.3832), (33.790, -84.389), (33.779, -84.376),
                           (47.6062, -122.3321), (40.7128, -74.0060), (51.5074, -0.1278),
                           (-33.8688, 151.2093), (35.6762, 139.6503)]
        let payloads = try coordinates.enumerated().map { index, point in
            try XCTUnwrap(NativeMapAnnotationPayload(id: "venue-\(index)", title: "Place", caption: "Address",
                latitude: point.0, longitude: point.1, selectedID: nil))
        }
        for (payload, point) in zip(payloads, coordinates) {
            XCTAssertEqual(payload.point.coordinate.latitude, point.0)
            XCTAssertEqual(payload.point.coordinate.longitude, point.1)
        }
        let projected = payloads.map { MKMapPoint($0.point.coordinate) }
        XCTAssertEqual(Set(projected.map { "\($0.x),\($0.y)" }).count, coordinates.count)
        XCTAssertGreaterThan(projected[0].distance(to: projected[3]), 1_000_000)
    }

    func testMapAnnotationRejectsMissingInvalidAndNonfiniteCoordinates() {
        let invalid: [(Double?, Double?)] = [(nil, -84), (33, nil), (nil, nil), (0, 0),
            (.nan, -84), (33, .nan), (.infinity, -84), (33, -.infinity),
            (90.001, 0), (-90.001, 0), (0, 180.001), (0, -180.001)]
        for (latitude, longitude) in invalid {
            XCTAssertNil(NativeMapAnnotationPayload(id: "invalid", title: "Place", caption: "",
                latitude: latitude, longitude: longitude, selectedID: "invalid"))
        }
        for (latitude, longitude) in [(0.0, 1.0), (1.0, 0.0), (90.0, 180.0), (-90.0, -180.0)] {
            XCTAssertNotNil(NativeMapAnnotationPayload(id: "valid", title: "Place", caption: "",
                latitude: latitude, longitude: longitude, selectedID: nil))
        }
    }

    func testMapPhotosRequireTheirOwnProvenanceAndSafeURL() throws {
        let image = try XCTUnwrap(URL(string: "https://media.example/owned.jpg"))
        let richImage = try XCTUnwrap(URL(string: "https://media.example/party.jpg"))
        func payload(_ provenance: NativeVenuePhotoProvenance, url: URL?, details: NativeVenueRichDetails? = nil) throws -> NativeMapAnnotationPayload {
            try XCTUnwrap(NativeMapAnnotationPayload(id: "venue", title: "Place", caption: "Address",
                latitude: 33.7878, longitude: -84.3832, selectedID: nil,
                venueImage: url, provenance: provenance, details: details))
        }
        for provenance in [NativeVenuePhotoProvenance.bytspotOwned, .partyMedia] {
            XCTAssertEqual(try payload(provenance, url: image).photoURL, image)
            XCTAssertNil(try payload(provenance, url: nil).photoURL)
            XCTAssertNil(try payload(provenance, url: URL(string: "http://media.example/photo.jpg")).photoURL)
            XCTAssertNil(try payload(provenance, url: URL(string: "file:///photo.jpg")).photoURL)
        }
        for value in [nil, "unknown", "google_places", "borrowed"] as [String?] {
            XCTAssertNil(try payload(NativeVenuePhotoProvenance.parse(value), url: image).photoURL)
        }
        var details = NativeVenueRichDetails()
        details.photoURLs = [richImage]
        // An owned primary cannot authorize borrowed detail photos, or vice versa.
        XCTAssertNil(try payload(.bytspotOwned, url: nil, details: details).photoURL)
        XCTAssertNil(try payload(.borrowed, url: image, details: details).photoURL)
        details.photoProvenance = .partyMedia
        XCTAssertEqual(try payload(.borrowed, url: image, details: details).photoURL, richImage)
        XCTAssertEqual(try payload(.bytspotOwned, url: image, details: details).photoURL, image)
    }

    func testMapMarkerIdentityAndSelectionDoNotDependOnPhotoOrDisplayName() throws {
        func payload(_ id: String, selected: String?, photo: Bool) throws -> NativeMapAnnotationPayload {
            try XCTUnwrap(NativeMapAnnotationPayload(id: id, title: "Same title", caption: "Same caption",
                latitude: 33.7878, longitude: -84.3832, selectedID: selected,
                venueImage: photo ? URL(string: "https://media.example/photo.jpg") : nil, provenance: .bytspotOwned))
        }
        let neutral = try payload("venue-a", selected: "venue-a", photo: false)
        let photo = try payload("venue-a", selected: "venue-a", photo: true)
        XCTAssertEqual(neutral.id, photo.id)
        XCTAssertEqual(neutral.point, photo.point)
        XCTAssertTrue(neutral.isSelected)
        XCTAssertTrue(photo.isSelected)
        XCTAssertFalse(try payload("venue-b", selected: "venue-a", photo: true).isSelected)
        XCTAssertFalse(try payload("venue-a", selected: nil, photo: true).isSelected)
    }

    func testSelectedPinIsHighlightedAndTheOthersStepBack() throws {
        func payload(_ id: String, selected: String?) throws -> NativeMapAnnotationPayload {
            try XCTUnwrap(NativeMapAnnotationPayload(id: id, title: "Place", caption: "",
                latitude: 33.7878, longitude: -84.3832, selectedID: selected))
        }
        XCTAssertFalse(try payload("venue-a", selected: "venue-a").isDimmed)
        XCTAssertTrue(try payload("venue-b", selected: "venue-a").isDimmed)
        XCTAssertFalse(try payload("venue-b", selected: nil).isDimmed, "With nothing selected, no pin fades.")
        XCTAssertGreaterThan(NativeMapPinFocusStyle.photoSize(isSelected: true), NativeMapPinFocusStyle.photoSize(isSelected: false))
        XCTAssertEqual(NativeMapPinFocusStyle.alpha(isDimmed: false), 1)
        XCTAssertLessThan(NativeMapPinFocusStyle.alpha(isDimmed: true), 0.5)
        XCTAssertGreaterThan(NativeMapPinFocusStyle.alpha(isDimmed: true), 0.3, "Faded pins must stay visible and tappable.")
    }

    func testNightMapIsTiltedWithGlowingNightlifeAndDayIsFlat() throws {
        XCTAssertGreaterThan(NativeMapLookPolicy.pitch(darkAppearance: true), 0)
        XCTAssertEqual(NativeMapLookPolicy.pitch(darkAppearance: false), 0, "Day stays flat for easy reading.")

        XCTAssertEqual(NativeMapLookPolicy.glow(kind: .parking, crowdLevel: 4), 0, "Parking never glows.")
        let quiet = NativeMapLookPolicy.glow(kind: .venue, crowdLevel: 1)
        let packed = NativeMapLookPolicy.glow(kind: .venue, crowdLevel: 4)
        XCTAssertGreaterThan(quiet, 0)
        XCTAssertGreaterThan(packed, quiet, "A busier place glows more.")
        XCTAssertLessThanOrEqual(packed, 1)
        XCTAssertEqual(NativeMapLookPolicy.glow(kind: .partner, crowdLevel: nil), quiet)
        XCTAssertEqual(NativeMapLookPolicy.glow(kind: .access, crowdLevel: 9), packed)

        let payload = try XCTUnwrap(NativeMapAnnotationPayload(id: "a", title: "Place", caption: "", latitude: 33.78, longitude: -84.38,
                                                               selectedID: nil, glow: 3))
        XCTAssertEqual(payload.glow, 1)

        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("App/NativeShellView.swift"), encoding: .utf8)
        let map = try XCTUnwrap(source.range(of: "private struct NativeGeographicMap: UIViewRepresentable {"))
        let mapEnd = try XCTUnwrap(source.range(of: "private struct NativeMapExploreView: View {", range: map.upperBound..<source.endIndex))
        let mapSource = String(source[map.lowerBound..<mapEnd.lowerBound])
        XCTAssertFalse(mapSource.contains("map.isPitchEnabled = false"))
        XCTAssertTrue(mapSource.contains("map.isPitchEnabled = dark"))
        XCTAssertTrue(mapSource.contains("MKStandardMapConfiguration(elevationStyle: dark ? .realistic : .flat)"))
        XCTAssertTrue(mapSource.contains("configuration.pointOfInterestFilter = .excludingAll"), "3D must not bring Apple's place labels back.")
    }

    func testRouteLineAppearsOnlyWhenAskedAndFitsAboveThePanel() throws {
        let here = CLLocationCoordinate2D(latitude: 33.78101, longitude: -84.38302)
        let venue = CLLocationCoordinate2D(latitude: 33.7878, longitude: -84.3832)
        XCTAssertNil(NativeMapRoutePolicy.key(origin: nil, destination: venue), "No device fix, no invented route.")
        XCTAssertNil(NativeMapRoutePolicy.key(origin: here, destination: nil), "No route asked for, no line.")
        let key = try XCTUnwrap(NativeMapRoutePolicy.key(origin: here, destination: venue))
        let nudged = CLLocationCoordinate2D(latitude: 33.78104, longitude: -84.38299)
        XCTAssertEqual(NativeMapRoutePolicy.key(origin: nudged, destination: venue), key, "A few metres of drift must not re-route.")
        let elsewhere = CLLocationCoordinate2D(latitude: 33.7700, longitude: -84.3900)
        XCTAssertNotEqual(NativeMapRoutePolicy.key(origin: here, destination: elsewhere), key)

        let margins = NativeMapViewportPolicy.margins(panelFootprint: 300)
        let padding = try XCTUnwrap(NativeMapRoutePolicy.fitPadding(margins: margins, mapHeight: 800))
        XCTAssertGreaterThan(padding.bottom, margins.bottom, "The route sits above the panel, not under it.")
        XCTAssertGreaterThan(padding.top, margins.top)
        XCTAssertNil(NativeMapRoutePolicy.fitPadding(margins: NativeMapViewportPolicy.margins(panelFootprint: 650), mapHeight: 800))

        XCTAssertEqual(NativeMapRoutePolicy.etaLabel(seconds: 10), "1 min")
        XCTAssertEqual(NativeMapRoutePolicy.etaLabel(seconds: 720), "12 min")
        XCTAssertEqual(NativeMapRoutePolicy.etaLabel(seconds: 3600), "1 hr")
        XCTAssertEqual(NativeMapRoutePolicy.etaLabel(seconds: 3900), "1 hr 5 min")

        XCTAssertLessThan(NativeMapPinFocusStyle.alpha(isDimmed: true, isRouteMode: true), NativeMapPinFocusStyle.alpha(isDimmed: true))
        XCTAssertEqual(NativeMapPinFocusStyle.alpha(isDimmed: false, isRouteMode: true), 1, "The destination never fades.")
        let other = try XCTUnwrap(NativeMapAnnotationPayload(id: "b", title: "Place", caption: "", latitude: 33.78, longitude: -84.38,
                                                             selectedID: "a", isRouteMode: true))
        XCTAssertTrue(other.isDimmed)
        XCTAssertTrue(other.isRouteMode)
        XCTAssertFalse(try XCTUnwrap(NativeMapAnnotationPayload(id: "b", title: "Place", caption: "", latitude: 33.78, longitude: -84.38,
                                                                selectedID: nil, isRouteMode: true)).isRouteMode)
    }

    func testMapCameraCommandsAreConsumedOnceAndPermitExplicitRefocus() {
        var gate = NativeMapCameraCommandGate()
        let initial = UUID()
        XCTAssertFalse(gate.consume(nil))
        XCTAssertTrue(gate.consume(initial))
        // Pan observations, filter, selection ring and sheet renders reuse the
        // command ID. They must not snap back to the last requested region.
        for _ in 0..<10 { XCTAssertFalse(gate.consume(initial)) }
        XCTAssertFalse(gate.consume(nil))
        XCTAssertFalse(gate.consume(initial))
        XCTAssertTrue(gate.consume(UUID()))
    }

    func testMapInitialFocusUsesHandoffCoordinateThenPreservesNativeCamera() throws {
        let destination = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let initial = try XCTUnwrap(NativeMapCameraFocusPolicy.initialRegion(on: destination, hasEstablishedCamera: false))
        XCTAssertEqual(initial.center.latitude, destination.latitude)
        XCTAssertEqual(initial.center.longitude, destination.longitude)
        XCTAssertEqual(initial.span.latitudeDelta, NativeMapRegionPresentation.defaultSpanDelta)
        XCTAssertEqual(initial.span.longitudeDelta, NativeMapRegionPresentation.defaultSpanDelta)
        XCTAssertNil(NativeMapCameraFocusPolicy.initialRegion(on: destination, hasEstablishedCamera: true))

        // Pinch, +/- buttons and heading tracking all change MapKit's actual
        // camera, not the obsolete illustration zoom scale. Focus keeps it.
        for altitude in [240.0, 4_800.0, 90_000.0] {
            let current = MKMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: 33.78, longitude: -84.38),
                                      fromDistance: altitude, pitch: 0, heading: 73)
            let focused = NativeMapCameraFocusPolicy.centeredCamera(on: destination, preserving: current)
            XCTAssertEqual(focused.centerCoordinate.latitude, destination.latitude)
            XCTAssertEqual(focused.centerCoordinate.longitude, destination.longitude)
            XCTAssertEqual(focused.altitude, current.altitude, accuracy: 0.001)
            XCTAssertEqual(focused.heading, current.heading, accuracy: 0.001)
            XCTAssertEqual(focused.pitch, current.pitch)
            XCTAssertEqual(current.centerCoordinate.latitude, 33.78, accuracy: 0.000_001)
            XCTAssertFalse(focused === current)
        }
    }

    func testMapInitialLocationFocusDoesNotDependOnAnOpenPanel() {
        // A first fix must work whether Functions was open at launch or the
        // guest opened a panel while location was still resolving.
        XCTAssertFalse(NativeMapCameraFocusPolicy.permitsInitialLocationFocus(
            hasEstablishedCamera: false, userMovedCamera: false, isTracking: false,
            hasDestination: false, hasResolvedLocation: false))
        XCTAssertTrue(NativeMapCameraFocusPolicy.permitsInitialLocationFocus(
            hasEstablishedCamera: false, userMovedCamera: false, isTracking: false,
            hasDestination: false, hasResolvedLocation: true))
        let protectedStates: [(String, Bool, Bool, Bool, Bool, Bool)] = [
            ("already centered", true, false, false, false, true),
            ("user pan or zoom", false, true, false, false, true),
            ("following", false, false, true, false, true),
            ("selected or pending destination", false, false, false, true, true),
            ("denied, missing or fallback fix", false, false, false, false, false)
        ]
        for (label, established, moved, tracking, destination, location) in protectedStates {
            XCTAssertFalse(NativeMapCameraFocusPolicy.permitsInitialLocationFocus(
                hasEstablishedCamera: established, userMovedCamera: moved, isTracking: tracking,
                hasDestination: destination, hasResolvedLocation: location), label)
        }
    }

    func testMapWithoutAFixOpensOnStoredOrFallbackCoordinateOnce() {
        // Denied or still resolving: open on the stored/fallback coordinate,
        // not MapKit's world view.
        XCTAssertTrue(NativeMapCameraFocusPolicy.permitsStoredLocationFocus(
            hasEstablishedCamera: false, hasAppliedStoredFocus: false, userMovedCamera: false,
            isTracking: false, hasDestination: false, hasResolvedLocation: false))
        let protectedStates: [(String, Bool, Bool, Bool, Bool, Bool, Bool)] = [
            ("already centered", true, false, false, false, false, false),
            ("stored focus already applied", false, true, false, false, false, false),
            ("user pan or zoom", false, false, true, false, false, false),
            ("following", false, false, false, true, false, false),
            ("selected or pending destination", false, false, false, false, true, false),
            ("real fix takes the device path", false, false, false, false, false, true)
        ]
        for (label, established, applied, moved, tracking, destination, location) in protectedStates {
            XCTAssertFalse(NativeMapCameraFocusPolicy.permitsStoredLocationFocus(
                hasEstablishedCamera: established, hasAppliedStoredFocus: applied, userMovedCamera: moved,
                isTracking: tracking, hasDestination: destination, hasResolvedLocation: location), label)
        }
        // The stored focus does not establish the camera, so a later first
        // real fix still centers once.
        XCTAssertTrue(NativeMapCameraFocusPolicy.permitsInitialLocationFocus(
            hasEstablishedCamera: false, userMovedCamera: false, isTracking: false,
            hasDestination: false, hasResolvedLocation: true))
    }

    func testMapLaunchWiringRetriesPreviewOnlyAfterAValidCandidateArrives() throws {
        let sourceURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/NativeShellView.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        func section(_ start: String, _ end: String) throws -> String {
            let first = try XCTUnwrap(source.range(of: start))
            let last = try XCTUnwrap(source.range(of: end, range: first.upperBound..<source.endIndex))
            return String(source[first.lowerBound..<last.lowerBound])
        }
        let preview = try section("    private func applySelectedPinPreviewIfRequested()", "    private static var previewSelectedPinToken:")
        let resolved = try XCTUnwrap(preview.range(of: "guard let pin = resolved else { return }"))
        for mutation in ["didApplySelectedPinPreview = true", "didConsumeExplicitMapLaunch = true", "didOpenMapContext = true", "selectedPin = pin", "focusGeographicCamera(on: pin.coordinate)"] {
            let write = try XCTUnwrap(preview.range(of: mutation))
            XCTAssertLessThan(resolved.lowerBound, write.lowerBound, mutation)
        }
        XCTAssertTrue(preview.contains("!didApplySelectedPinPreview, !userMovedCamera, recenterMode == .off"))
        XCTAssertTrue(preview.contains("!didConsumeExplicitMapLaunch"))
        XCTAssertTrue(preview.contains("NativeVenueSummary.hasValidMapCoordinate"))
        XCTAssertFalse(preview.contains("asyncAfter"))
        XCTAssertFalse(preview.contains(".samples"))
        XCTAssertTrue(source.contains(".onChange(of: tabContentStore.snapshot) { _ in applySelectedPinPreviewIfRequested() }"))
        let updates = try section("    private func handleHeadingLocationChange()", "    private func autoOpenTrafficIntelIfRequested()")
        XCTAssertEqual(updates.components(separatedBy: "applySelectedPinPreviewIfRequested()").count - 1, 2)
        let initial = try section("    private func centerOnCurrentLocationIfAppropriate()", "    private func handleHeadingLocationChange()")
        XCTAssertTrue(initial.contains("NativeMapCameraFocusPolicy.permitsInitialLocationFocus("))
        XCTAssertTrue(initial.contains("hasResolvedLocation: hasResolvedDeviceLocation"))
        XCTAssertTrue(initial.contains("NativeMapCameraFocusPolicy.permitsStoredLocationFocus("))
        XCTAssertTrue(initial.contains("locationStore.coordinate.latitude"))
        XCTAssertFalse(initial.contains("didResolveInitialCamera = true"))
        // A focus issued on map appear precedes layout; it must wait for a size.
        XCTAssertTrue(source.contains("let map = NativeLayoutDeferringMapView()"))
        XCTAssertTrue(source.contains("if map.bounds.isEmpty, let deferring = map as? NativeLayoutDeferringMapView {"))
        XCTAssertTrue(initial.contains("directMapRouteStore.pendingRoute != nil"))
        XCTAssertTrue(initial.contains("NativeMapFocusHandoff.hasPendingFocus"))
        XCTAssertTrue(initial.contains("handoffMapCenter != nil"))
        XCTAssertFalse(initial.contains("isPlainMapOpen"))
        XCTAssertFalse(initial.contains("showFunctionSheet"))
        XCTAssertFalse(initial.contains(".midtown"))
    }

    func testMapStartupResetYieldsToTrackingPanCommandsHandoffAndSelection() {
        let cases: [(String, Bool, Bool, Bool, Bool, Int, Bool)] = [
            ("off and untouched", true, false, false, false, 7, true),
            ("retained follow", true, true, false, false, 7, false),
            ("retained heading", true, true, false, false, 7, false),
            ("user pan", true, false, true, false, 7, false),
            ("new camera command", true, false, false, false, 8, false),
            ("quick recenter then off", true, false, false, false, 10, false),
            ("pending or consumed handoff", true, false, false, true, 7, false),
            ("selected destination", false, false, false, false, 7, false)
        ]
        for (label, plain, tracking, pan, handoff, generation, expected) in cases {
            XCTAssertEqual(NativeMapStartupResetPolicy.permitsReset(isPlainMapOpen: plain,
                isTracking: tracking, userMovedCamera: pan, hasHandoff: handoff,
                capturedGeneration: 7, currentGeneration: generation), expected, label)
        }
    }

    func testMapPhotoBufferRejectsOversizedHeaderButAcceptsUnknownSize() throws {
        let maximum = NativeMapPhotoBuffer.maximumBytes
        XCTAssertEqual(maximum, 8 * 1024 * 1024)
        for size in [-2, -1, 0, 1, Int64(maximum)] {
            XCTAssertNoThrow(try NativeMapPhotoBuffer(expectedContentLength: size))
        }
        for size in [Int64(maximum) + 1, Int64.max] {
            XCTAssertThrowsError(try NativeMapPhotoBuffer(expectedContentLength: size)) { error in
                XCTAssertTrue(error is NativeMapPhotoBuffer.Failure)
            }
        }
        let url = try XCTUnwrap(URL(string: "https://media.example/owned.jpg"))
        for headers in [[:], ["Content-Length": "invalid"], ["Content-Length": "-1"]] {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers))
            XCTAssertNoThrow(try NativeMapPhotoBuffer(expectedContentLength: response.expectedContentLength))
        }
        let oversized = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Length": String(maximum + 1)]))
        XCTAssertThrowsError(try NativeMapPhotoBuffer(expectedContentLength: oversized.expectedContentLength))
    }

    func testMapPhotoBufferBoundsActualBytesAcrossResponseChunks() throws {
        // An understated header cannot authorize an unbounded body.
        // Chunk boundaries must not reset the accumulated byte count.
        var buffer = try NativeMapPhotoBuffer(expectedContentLength: 1)
        let chunk = [UInt8](repeating: 42, count: 16 * 1024)
        for _ in 0..<(NativeMapPhotoBuffer.maximumBytes / chunk.count) {
            for byte in chunk { try buffer.append(byte) }
        }
        XCTAssertEqual(buffer.data.count, NativeMapPhotoBuffer.maximumBytes)
        XCTAssertThrowsError(try buffer.append(43)) { error in
            XCTAssertTrue(error is NativeMapPhotoBuffer.Failure)
        }
        XCTAssertEqual(buffer.data.count, NativeMapPhotoBuffer.maximumBytes)
        XCTAssertEqual(buffer.data.last, 42)
    }

    func testMapPhotoCancellationStopsBufferingAndThumbnailDecode() async throws {
        let task = Task { () -> Bool in
            var buffer = try NativeMapPhotoBuffer(expectedContentLength: -1)
            try buffer.append(42)
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                try buffer.append(43)
                return false
            } catch is CancellationError {
                guard buffer.data.count == 1 else { return false }
            }
            do {
                _ = try await NativeMapPhotoLoader.decodeThumbnail(buffer.data)
                return false
            } catch is CancellationError {
                return true
            }
        }
        let cancelled = try await task.value
        XCTAssertTrue(cancelled)
        let invalidThumbnail = try await NativeMapPhotoLoader.decodeThumbnail(Data([0, 1, 2]))
        XCTAssertNil(invalidThumbnail)
    }

    func testMapCameraAndStartupWiringNeverReplaysObservationAsCommand() throws {
        let sourceURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/NativeShellView.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        func section(_ start: String, _ end: String) throws -> String {
            let first = try XCTUnwrap(source.range(of: start))
            let last = try XCTUnwrap(source.range(of: end, range: first.upperBound..<source.endIndex))
            return String(source[first.lowerBound..<last.lowerBound])
        }
        let focus = try section("    private func focusGeographicCamera(on", "    private var visualMarkers:")
        XCTAssertTrue(focus.contains(".focus(coordinate)"))
        XCTAssertTrue(focus.contains("cameraActionGeneration += 1"))
        XCTAssertFalse(focus.contains("mapZoomScale"))
        XCTAssertFalse(focus.contains("region ="))
        XCTAssertTrue(source.contains("preserving: map.camera"))
        XCTAssertTrue(source.contains("coordinator.cameraGate.consume(request.id)"))
        let observations = try section("        func mapView(_ mapView: MKMapView, regionWillChangeAnimated", "private struct NativeMapExploreView:")
        XCTAssertFalse(observations.contains("NativeMapCameraRequest("))
        XCTAssertFalse(observations.contains("focusGeographicCamera("))
        let startupGate = try section("    private func permitsStartupReset(capturedGeneration:", "    private func resetPlainMapLaunchIfNeeded()")
        XCTAssertTrue(startupGate.contains("isTracking: recenterMode != .off"))
        XCTAssertTrue(startupGate.contains("userMovedCamera: userMovedCamera"))
        XCTAssertTrue(startupGate.contains("hasHandoff: consumedHandoffMapCenter != nil || handoffMapCenter != nil"))
        let startup = try section("    private func resetPlainMapLaunchIfNeeded()", "    /// Centres the camera on a Clip handoff")
        let reset = try XCTUnwrap(startup.range(of: "resetPlainMapState()"))
        let capture = try XCTUnwrap(startup.range(of: "let generation = cameraActionGeneration"))
        XCTAssertLessThan(reset.lowerBound, capture.lowerBound)
        XCTAssertTrue(startup.contains("guard permitsStartupReset(capturedGeneration: generation) else { return }"))
        let deliberateOpen = try section("    private func consumePlainMapOpenIfNeeded()", "    private func resetPlainMapState()")
        XCTAssertTrue(deliberateOpen.contains("resetPlainMapState()"))
        XCTAssertFalse(deliberateOpen.contains("permitsStartupReset"))
        let recenter = try section("    private func cycleRecenterMode()", "    private func dropRecenterModeForUserPan()")
        XCTAssertTrue(recenter.contains("cameraActionGeneration += 1"))
    }

    func testMapRenderedLayerUsesMapKitWithoutUnpositionedIllustrations() throws {
        let sourceURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/NativeShellView.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private struct NativeMapExploreView: View {"))
        let tail = source[start.upperBound...]
        let bodyStart = try XCTUnwrap(tail.range(of: "    var body: some View {"))
        let bodyEnd = try XCTUnwrap(tail.range(of: "    private func startLocationGateIfNeeded()"))
        let body = String(source[bodyStart.lowerBound..<bodyEnd.lowerBound])
        XCTAssertTrue(body.contains("NativeGeographicMap(payloads: geographicPayloads"))
        XCTAssertFalse(body.contains("NativeDarkMapBackdrop("))
        XCTAssertFalse(body.contains("mapMarkers(in:"))
        XCTAssertFalse(body.contains("mapMagnificationGesture"))
        XCTAssertTrue(body.contains("topSearchOverlay"))
        XCTAssertTrue(body.contains("mapControls"))
        XCTAssertTrue(body.contains("spatialSheet(maxHeight:"))
        XCTAssertTrue(body.contains("NativeTrafficIntelSheet(venue: venue, reports: visibleCommunityReports"))
        XCTAssertTrue(source.contains("guard let url = payload.photoURL else { return }"))
        XCTAssertTrue(source.contains("self.imageGeneration == generation"))
        XCTAssertTrue(source.contains("self.representedID == payload.id"))
        XCTAssertTrue(source.contains("self.requestedURL == url"))
        let imageStart = try XCTUnwrap(source.range(of: "        imageTask = Task { @MainActor [weak self] in"))
        let imageEnd = try XCTUnwrap(source.range(of: "    override func traitCollectionDidChange", range: imageStart.upperBound..<source.endIndex))
        let imageTask = String(source[imageStart.lowerBound..<imageEnd.lowerBound])
        XCTAssertTrue(imageTask.contains("try await NativeMapPhotoLoader.thumbnail(from: url)"))
        XCTAssertFalse(imageTask.contains("CGImageSourceCreateThumbnailAtIndex"))
        XCTAssertFalse(imageTask.contains("URLSession.shared.data(from:"))
        let loaded = try XCTUnwrap(imageTask.range(of: "try await NativeMapPhotoLoader.thumbnail"))
        let generationGuard = try XCTUnwrap(imageTask.range(of: "self.imageGeneration == generation"))
        let assignment = try XCTUnwrap(imageTask.range(of: "self.photo.image = UIImage"))
        XCTAssertLessThan(loaded.lowerBound, generationGuard.lowerBound)
        XCTAssertLessThan(generationGuard.lowerBound, assignment.lowerBound)
        XCTAssertTrue(source.contains("nonisolated static func thumbnail(from url: URL) async throws"))
        XCTAssertTrue(source.contains("nonisolated static func decodeThumbnail(_ data: Data) async throws"))
        XCTAssertTrue(source.contains("URLSession.shared.bytes(from: url)"))
        XCTAssertTrue(source.contains("defer { bytes.task.cancel() }"))
        XCTAssertTrue(source.contains("for try await byte in bytes { try buffer.append(byte) }"))
        XCTAssertTrue(source.contains("imageTask?.cancel()"))
        XCTAssertTrue(source.contains("selectMarker(marker)"))
    }

    func testNonAtlantaMapPresentationCentersLocallyAndSuppressesAtlantaSamples() {
        let seattle = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)
        let region = NativeMapRegionPresentation.region(for: seattle)
        let labels = NativeMapRegionPresentation.backdropLabels(for: seattle)

        XCTAssertEqual(region.center.latitude, seattle.latitude, accuracy: 0.000_001)
        XCTAssertEqual(region.center.longitude, seattle.longitude, accuracy: 0.000_001)
        XCTAssertEqual(labels, NativeMapRegionPresentation.localBackdropLabels)
        XCTAssertFalse(NativeMapRegionPresentation.showsAtlantaSamples(for: seattle))
        XCTAssertTrue(Set(labels).isDisjoint(with: Set(NativeMapRegionPresentation.atlantaBackdropLabels)))
    }

    func testAtlantaMapPresentationRetainsRegionalBackdropSamples() {
        XCTAssertEqual(NativeMapRegionPresentation.backdropLabels(for: .verifiedMidtown), NativeMapRegionPresentation.atlantaBackdropLabels)
        XCTAssertTrue(NativeMapRegionPresentation.showsAtlantaSamples(for: .verifiedMidtown))
    }

    func testUnresolvedMapLocationFailsClosedInsteadOfPresentingAtlantaFallback() {
        XCTAssertEqual(
            NativeMapRegionPresentation.backdropLabels(for: .midtown, hasResolvedLocation: false),
            NativeMapRegionPresentation.localBackdropLabels
        )
        XCTAssertFalse(NativeMapRegionPresentation.showsAtlantaSamples(for: .midtown, hasResolvedLocation: false))
        XCTAssertEqual(
            NativeMapRegionPresentation.backdropLabels(for: .midtown, hasResolvedLocation: true),
            NativeMapRegionPresentation.localBackdropLabels
        )
        XCTAssertFalse(NativeMapRegionPresentation.showsAtlantaSamples(for: .midtown, hasResolvedLocation: true))
    }

    func testMapZoomClampsAndUpdatesRegionSpanMonotonically() {
        XCTAssertEqual(NativeMapRegionPresentation.clampedZoomScale(0.1), NativeMapRegionPresentation.minimumZoomScale)
        XCTAssertEqual(NativeMapRegionPresentation.clampedZoomScale(10), NativeMapRegionPresentation.maximumZoomScale)

        let zoomedOut = NativeMapRegionPresentation.span(forZoomScale: NativeMapRegionPresentation.minimumZoomScale)
        let normal = NativeMapRegionPresentation.span(forZoomScale: 1)
        let zoomedIn = NativeMapRegionPresentation.span(forZoomScale: NativeMapRegionPresentation.maximumZoomScale)
        XCTAssertGreaterThan(zoomedOut.latitudeDelta, normal.latitudeDelta)
        XCTAssertLessThan(zoomedIn.latitudeDelta, normal.latitudeDelta)
        XCTAssertEqual(zoomedIn.latitudeDelta, zoomedIn.longitudeDelta, accuracy: 0.000_001)
    }

    func testNonAtlantaConciergeCopyFailsClosedToTheCurrentArea() {
        let seattle = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)
        let copy = [
            NativeConciergeRegionPresentation.welcomeMessage(for: seattle),
            NativeConciergeRegionPresentation.cityName(for: seattle),
            NativeConciergeRegionPresentation.fallbackResponse(for: .parking, location: seattle),
            NativeConciergeRegionPresentation.fallbackResponse(for: .stay, location: seattle),
            NativeConciergeRegionPresentation.fallbackResponse(for: .open, location: seattle),
            NativeConciergeRegionPresentation.fallbackResponse(for: .general, location: seattle)
        ].joined(separator: " ")

        for forbidden in ["Midtown", "Atlanta", "Colony Square", "Arts Center", "Broni", "Akwaaba"] {
            XCTAssertFalse(copy.localizedCaseInsensitiveContains(forbidden), "Non-Atlanta Concierge copy leaked \(forbidden).")
        }
        XCTAssertEqual(NativeConciergeRegionPresentation.cityName(for: seattle), "Near you")
    }

    func testAtlantaConciergeUsesTheSameDiscoveryCopyAsOtherCities() {
        let atlanta = NativeLocationCoordinate(latitude: 33.7866, longitude: -84.3833, isFallback: false)
        XCTAssertEqual(NativeConciergeRegionPresentation.cityName(for: atlanta), "Near you")
        XCTAssertEqual(NativeConciergeRegionPresentation.welcomeMessage(for: atlanta), NativeConciergeRegionPresentation.genericWelcomeMessage)
        for topic in [NativeConciergeRegionPresentation.Topic.parking, .stay, .open, .general] {
            let reply = NativeConciergeRegionPresentation.fallbackResponse(for: topic, location: atlanta)
            for invented in ["Midtown Smart Parking", "22 spots", "Broni", "Akwaaba", "Midtown Boutique Suite", "available now"] {
                XCTAssertFalse(reply.contains(invented), "offline Concierge must not claim availability it has not checked")
            }
        }
        XCTAssertTrue(NativeConciergeRegionPresentation.permitsLiveConcierge(query: "Find parking nearby", location: atlanta))
    }

    func testFallbackMidtownCoordinateIsNotVerifiedAtlantaConciergeContext() {
        XCTAssertEqual(NativeConciergeRegionPresentation.cityName(for: .midtown), "Location needed")
        XCTAssertEqual(NativeConciergeRegionPresentation.welcomeMessage(for: .midtown), NativeConciergeRegionPresentation.genericWelcomeMessage)
        XCTAssertFalse(NativeConciergeRegionPresentation.fallbackResponse(for: .parking, location: .midtown).contains("Midtown"))
        XCTAssertFalse(NativeConciergeRegionPresentation.isVerifiedAtlanta(.midtown))
    }

    func testConciergeLocationGuardIsGeographyIndependentAndCannotBeBypassedByProse() {
        // Release A resolves places from supplied coordinates, not the old Atlanta chat context.
        // These legacy helpers now guard only location; typed DTOs validate discovery content.
        let seattle = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)
        for query in ["Find coffee nearby", "Show Seattle options, no Atlanta", "Restaurants near Midtown", "Plan a trip to Atlanta"] {
            XCTAssertTrue(NativeConciergeRegionPresentation.permitsLiveConcierge(query: query, location: seattle))
            XCTAssertTrue(NativeConciergeRegionPresentation.permitsRemoteContent(["Nearby places"], query: query, location: seattle))
            XCTAssertFalse(NativeConciergeRegionPresentation.permitsLiveConcierge(query: query, location: .midtown))
            XCTAssertFalse(NativeConciergeRegionPresentation.permitsRemoteContent(["Atlanta"], query: query, location: .midtown))
        }
        for latitude in [Double.nan, .infinity, 91] {
            let invalid = NativeLocationCoordinate(latitude: latitude, longitude: -122, isFallback: false)
            XCTAssertFalse(NativeConciergeRegionPresentation.permitsLiveConcierge(query: "Atlanta", location: invalid))
        }
    }

    func testSmartParkingHandoffKeepsNamedVenueAndRejectsUnknownNames() {
        let parking = NativeParkingSummary(totalAvailable: 12, priceLabel: "$8/hr")
        let deckA = NativeVenueSummary(id: "deck-a", name: "Deck A", category: "parking", address: "1 First St", distance: "0.2 mi", rating: 4.5, latitude: 47.61, longitude: -122.33, crowd: nil, parking: parking, verifiedPatchId: nil, imageUrl: nil)
        let deckB = NativeVenueSummary(id: "deck-b", name: "Deck B", category: "parking", address: "2 Second St", distance: "0.4 mi", rating: 4.6, latitude: 47.62, longitude: -122.34, crowd: nil, parking: parking, verifiedPatchId: nil, imageUrl: nil)
        let restaurantB = NativeVenueSummary(id: "restaurant-b", name: "Deck B", category: "restaurant", address: "3 Third St", distance: "0.3 mi", rating: 4.4, latitude: 47.615, longitude: -122.335, crowd: nil, parking: parking, verifiedPatchId: nil, imageUrl: nil)
        let collidingDeckA = NativeVenueSummary(id: "deck-a-collision", name: "Deck-A", category: "parking", address: "4 Fourth St", distance: "0.5 mi", rating: 4.3, latitude: 47.625, longitude: -122.345, crowd: nil, parking: parking, verifiedPatchId: nil, imageUrl: nil)
        let venues = [restaurantB, deckA, deckB, collidingDeckA]

        XCTAssertEqual(NativeLocationAwareUIContent.mapHandoffVenue(destination: "  DECK B  ", mode: "Smart Parking", venues: venues)?.id, deckB.id)
        XCTAssertNil(NativeLocationAwareUIContent.mapHandoffVenue(destination: "Unknown Deck", mode: "Smart Parking", venues: venues))
        XCTAssertEqual(NativeLocationAwareUIContent.mapHandoffVenue(destination: "Parking near me", mode: "Smart Parking", venues: venues)?.id, deckA.id)
        XCTAssertNil(NativeLocationAwareUIContent.mapHandoffVenue(destination: "Deck A", mode: "Smart Parking", venues: venues))
    }

    @MainActor
    func testMalformedLiveParkingRowsCannotBecomeMapCandidates() {
        let row: [String: Any] = ["id": "remote-deck", "name": "Remote Deck", "category": "parking", "address": "Seattle"]
        let venues = [row].compactMap(NativeTabContentStore.venue(from:))
        let snapshot = NativeTabContentSnapshot(venues: venues, discoverCards: [], events: [], source: .live, lastUpdated: Date(), errorMessage: nil)
        let location = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)

        XCTAssertTrue(snapshot.venues.isEmpty)
        XCTAssertFalse(NativeVenueSummary.hasValidMapCoordinate(latitude: 0, longitude: 0))
        XCTAssertFalse(NativeVenueSummary.hasValidMapCoordinate(latitude: .infinity, longitude: -122.3321))
        XCTAssertFalse(NativeVenueSummary.hasValidMapCoordinate(latitude: 91, longitude: -122.3321))
        XCTAssertNil(NativeLocationAwareUIContent.mapHandoffVenue(destination: "Remote Deck", mode: "Smart Parking", venues: snapshot.venues))
        XCTAssertEqual(NativeLocationAwareUIContent.mapFallback(for: location).mode, "Nearby")
    }

    func testMapFocusHandoffRejectsUnresolvedParkingCoordinates() {
        let suiteName = "NativeMapFocusHandoffTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else { return XCTFail("Could not create isolated defaults") }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let parking = NativeParkingSummary(totalAvailable: 0, priceLabel: "Check nearby")
        let valid = NativeVenueSummary(id: "valid-deck", name: "Valid Deck", category: "parking", address: "1 First St", distance: "Nearby", rating: nil, latitude: 47.61, longitude: -122.33, crowd: nil, parking: parking, verifiedPatchId: nil, imageUrl: nil)
        let unresolved = NativeVenueSummary(id: "unresolved-deck", name: "Unresolved Deck", category: "parking", address: "Check nearby", distance: "Nearby", rating: nil, latitude: 0, longitude: 0, crowd: nil, parking: parking, verifiedPatchId: nil, imageUrl: nil)

        NativeMapFocusHandoff.store(venue: valid, defaults: defaults)
        XCTAssertTrue(NativeMapFocusHandoff.hasPendingFocus(in: defaults))
        NativeMapFocusHandoff.store(venue: unresolved, defaults: defaults)
        XCTAssertFalse(NativeMapFocusHandoff.hasPendingFocus(in: defaults))
        XCTAssertNil(defaults.object(forKey: NativeMapFocusHandoff.latitudeKey))
        XCTAssertNil(defaults.object(forKey: NativeMapFocusHandoff.longitudeKey))
    }

    func testMapFocusConsumerKeepsAuthoritativeCoordinateAgainstTitleCollision() {
        let handoffLatitude = 33.7870
        let handoffLongitude = -84.3830
        let candidates = [
            NativeMapFocusPinCandidate(id: "different-provider", title: "Provider Cafe", latitude: 33.7970, longitude: -84.3930),
            NativeMapFocusPinCandidate(id: "provider-annex", title: "Provider Cafe Annex", latitude: 33.7870, longitude: -84.3830)
        ]

        XCTAssertNil(NativeMapFocusPinResolutionPolicy.matchingIndex(handoffID: "place-provider-cafe", handoffTitle: "Provider Cafe", latitude: handoffLatitude, longitude: handoffLongitude, candidates: candidates))
        XCTAssertNil(NativeMapFocusPinResolutionPolicy.matchingIndex(handoffID: "different-provider", handoffTitle: "Provider Cafe", latitude: handoffLatitude, longitude: handoffLongitude, candidates: candidates))
        let coordinateConsistent = NativeMapFocusPinCandidate(id: "native-provider", title: "Provider Cafe", latitude: handoffLatitude + 0.00001, longitude: handoffLongitude)
        XCTAssertEqual(NativeMapFocusPinResolutionPolicy.matchingIndex(handoffID: "place-provider-cafe", handoffTitle: "Provider Cafe", latitude: handoffLatitude, longitude: handoffLongitude, candidates: [coordinateConsistent]), 0)
        let focused = NativeMapFocusPinCandidate(id: "place-provider-cafe", title: "Provider Cafe", latitude: handoffLatitude, longitude: handoffLongitude)
        let sameIDElsewhere = NativeMapFocusPinCandidate(id: focused.id, title: focused.title, latitude: 33.8070, longitude: -84.4030)
        XCTAssertEqual(NativeMapFocusPinResolutionPolicy.mergeAction(focused: focused, candidates: [sameIDElsewhere]), .replaceExisting(indices: [0]))
        XCTAssertEqual(NativeMapFocusPinResolutionPolicy.mergeAction(focused: focused, candidates: [coordinateConsistent]), .append)
        let sameIDNearby = NativeMapFocusPinCandidate(id: focused.id, title: focused.title, latitude: handoffLatitude + 0.00001, longitude: handoffLongitude)
        XCTAssertEqual(NativeMapFocusPinResolutionPolicy.mergeAction(focused: focused, candidates: [sameIDNearby]), .keepExisting(index: 0))
    }

    @MainActor
    func testDiscoverRouteEligibilityResolvesGeneratedVenueCardsAndFailsClosedWithoutCoordinates() throws {
        let parking = NativeParkingSummary(totalAvailable: 12, priceLabel: "$8/hr")
        let venue = NativeVenueSummary(id: "route-deck", name: "Route Deck", category: "parking", address: "1 Route St", distance: "0.2 mi", rating: 4.7, latitude: 33.7866, longitude: -84.3833, crowd: nil, parking: parking, verifiedPatchId: nil, imageUrl: nil)
        let event = NativeEventSummary(id: "route-event", title: "Route Event", venue: "Event Hall", time: "Tonight", price: "Free", emoji: "🎟️", imageUrl: nil, address: "99 Event Way", latitude: 33.7870, longitude: -84.3830)
        let generated = NativeTabContentStore.homeDiscoverCards(venues: [venue], events: [event])
        let venueCard = try XCTUnwrap(generated.first { $0.id == "venue-\(venue.id)" })
        let companionCard = try XCTUnwrap(generated.first { $0.id.hasPrefix("companion-") })
        let eventCard = try XCTUnwrap(generated.first { $0.id == "event-\(event.id)" })
        let providerCard = NativeDiscoverSummary(id: "place-provider-cafe", type: "coffee", title: "Provider Cafe", subtitle: "2 Route St", distance: "0.3 mi", rating: "4.8", icon: "cup.and.saucer", verified: false, entryType: "free", cta: "Open details", imageUrl: nil, categoryLabel: "Coffee", badgeText: "APPLE MAPS", metadataLine: "Live place", features: [], vibeScore: 7, availability: "Live place", membershipRequired: false, latitude: 33.7870, longitude: -84.3830)
        let unresolved = NativeDiscoverSummary(id: "unresolved", type: "parking", title: "Unknown Deck", subtitle: "Address pending", distance: "Nearby", rating: "Explore", icon: "parkingsign", verified: false, entryType: "free", cta: "Explore", imageUrl: nil, categoryLabel: "Parking", badgeText: "CURATED", metadataLine: "Check nearby", features: [], vibeScore: 1, availability: "Check nearby", membershipRequired: false)
        let localProviderCards = NativeTabContentStore.locationAwareCards([providerCard], sourceVenues: [], location: .verifiedMidtown)

        XCTAssertEqual(NativeDiscoverRouteResolver.routeVenue(for: venueCard, venues: [venue])?.id, venue.id)
        XCTAssertEqual(NativeDiscoverRouteResolver.routeVenue(for: companionCard, venues: [venue])?.id, venue.id)
        XCTAssertEqual(eventCard.subtitle, event.venue)
        XCTAssertEqual(eventCard.address, event.address)
        XCTAssertEqual(NativeDiscoverRouteResolver.routeVenue(for: eventCard, venues: [])?.address, event.address)
        XCTAssertEqual(NativeDiscoverRouteResolver.routeVenue(for: eventCard, venues: [])?.latitude, event.latitude)
        XCTAssertEqual(NativeDiscoverRouteResolver.routeVenue(for: eventCard, venues: [])?.longitude, event.longitude)
        XCTAssertEqual(eventCard.cta, "Book Ride")
        let unresolvedEventWithVenueCollision = NativeDiscoverSummary(id: "event-route-deck", type: "entertainment", title: venue.name, subtitle: venue.address, distance: "Tonight", rating: "Live", icon: "ticket.fill", verified: true, entryType: "free", cta: "View Event", imageUrl: nil, categoryLabel: "Events", badgeText: "LIVE EVENT", metadataLine: "Tonight", features: [], vibeScore: 8, availability: "Tonight", membershipRequired: false)
        XCTAssertNil(NativeDiscoverRouteResolver.routeVenue(for: unresolvedEventWithVenueCollision, venues: [venue]))
        XCTAssertEqual(NativeDiscoverRouteResolver.routeVenue(for: providerCard, venues: [])?.id, providerCard.id)
        XCTAssertEqual(localProviderCards.first?.latitude, providerCard.latitude)
        XCTAssertEqual(localProviderCards.first?.longitude, providerCard.longitude)
        XCTAssertNil(NativeDiscoverRouteResolver.routeVenue(for: unresolved, venues: [venue]))

        let providerLatitude = try XCTUnwrap(providerCard.latitude)
        let providerLongitude = try XCTUnwrap(providerCard.longitude)
        let sameTitleElsewhere = NativeVenueSummary(id: "different-provider", name: providerCard.title, category: "coffee", address: "Wrong place", distance: "0.5 mi", rating: nil, latitude: 33.7970, longitude: -84.3930, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "—"), verifiedPatchId: nil, imageUrl: nil)
        let exactIDElsewhere = NativeVenueSummary(id: providerCard.id, name: providerCard.title, category: "coffee", address: "Wrong ID place", distance: "0.6 mi", rating: nil, latitude: 33.8070, longitude: -84.4030, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "—"), verifiedPatchId: nil, imageUrl: nil)
        let partialTitleNearby = NativeVenueSummary(id: "provider-annex", name: "Provider Cafe Annex", category: "coffee", address: "Nearby annex", distance: "0.3 mi", rating: nil, latitude: providerLatitude, longitude: providerLongitude, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "—"), verifiedPatchId: nil, imageUrl: nil)
        let suiteName = "NativeProviderDiscoverRouteHandoff.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        for candidate in [sameTitleElsewhere, exactIDElsewhere, partialTitleNearby] {
            let resolved = try XCTUnwrap(NativeDiscoverRouteResolver.routeVenue(for: providerCard, venues: [candidate]))
            XCTAssertEqual(resolved.id, providerCard.id)
            XCTAssertEqual(resolved.latitude, providerCard.latitude)
            XCTAssertEqual(resolved.longitude, providerCard.longitude)
            NativeMapFocusHandoff.store(venue: resolved, defaults: defaults)
            XCTAssertEqual(defaults.string(forKey: NativeMapFocusHandoff.idKey), providerCard.id)
            XCTAssertEqual(defaults.double(forKey: NativeMapFocusHandoff.latitudeKey), providerLatitude)
            XCTAssertEqual(defaults.double(forKey: NativeMapFocusHandoff.longitudeKey), providerLongitude)
            if candidate.id == providerCard.id {
                let focused = NativeMapFocusPinCandidate(id: resolved.id, title: resolved.name, latitude: resolved.latitude, longitude: resolved.longitude)
                let live = NativeMapFocusPinCandidate(id: candidate.id, title: candidate.name, latitude: candidate.latitude, longitude: candidate.longitude)
                XCTAssertEqual(NativeMapFocusPinResolutionPolicy.mergeAction(focused: focused, candidates: [live]), .replaceExisting(indices: [0]))
            }
        }
    }

    func testEventRideQuoteInputRequiresVerifiedCoordinatePairs() throws {
        let event = NativeVenueSummary(id: "event-ride", name: "Coordinate Event", category: "entertainment", address: "1 Event Way", distance: "Tonight", rating: nil, latitude: 33.787, longitude: -84.383, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "—"), verifiedPatchId: nil, imageUrl: nil)
        let pickup = NativeLocationCoordinate(latitude: 33.781, longitude: -84.390, isFallback: false)
        let input = try XCTUnwrap(NativeEventRideBookingContract.quoteInput(event: event, pickup: pickup))

        XCTAssertEqual(input["source"] as? String, "native-event-discovery")
        XCTAssertEqual(input["bookingType"] as? String, "event_ride")
        XCTAssertEqual(input["eventId"] as? String, event.id)
        XCTAssertEqual(input["pickupLat"] as? Double, pickup.latitude)
        XCTAssertEqual(input["pickupLng"] as? Double, pickup.longitude)
        XCTAssertEqual(input["dropoffLat"] as? Double, event.latitude)
        XCTAssertEqual(input["dropoffLng"] as? Double, event.longitude)
        XCTAssertEqual((input["pickupLocation"] as? [String: Double])?["lat"], pickup.latitude)
        XCTAssertEqual((input["dropoffLocation"] as? [String: Double])?["lng"], event.longitude)

        let unresolvedEvent = NativeVenueSummary(id: "unresolved-event", name: "Unresolved Event", category: "entertainment", address: "Address pending", distance: "Tonight", rating: nil, latitude: 0, longitude: 0, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "—"), verifiedPatchId: nil, imageUrl: nil)
        XCTAssertNil(NativeEventRideBookingContract.quoteInput(event: unresolvedEvent, pickup: pickup))
        XCTAssertNil(NativeEventRideBookingContract.quoteInput(event: event, pickup: .midtown))
    }

    func testEventRidePickupRequiresFreshAccurateFixAndReservationKeepsQuotedCoordinate() throws {
        let now = Date()
        let freshLocation = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 33.781, longitude: -84.390), altitude: 0, horizontalAccuracy: 25, verticalAccuracy: 25, timestamp: now)
        let quotedPickup = try XCTUnwrap(NativeLocationStore.coordinateForRideBooking(location: freshLocation, now: now))
        let staleLocation = CLLocation(coordinate: freshLocation.coordinate, altitude: 0, horizontalAccuracy: 25, verticalAccuracy: 25, timestamp: now.addingTimeInterval(-61))
        let inaccurateLocation = CLLocation(coordinate: freshLocation.coordinate, altitude: 0, horizontalAccuracy: 251, verticalAccuracy: 25, timestamp: now)
        XCTAssertNil(NativeLocationStore.coordinateForRideBooking(location: staleLocation, now: now))
        XCTAssertNil(NativeLocationStore.coordinateForRideBooking(location: inaccurateLocation, now: now))

        let nearbyCurrent = NativeLocationCoordinate(latitude: 33.7812, longitude: -84.3901, isFallback: false)
        let movedCurrent = NativeLocationCoordinate(latitude: 33.791, longitude: -84.400, isFallback: false)
        XCTAssertTrue(NativeEventRideBookingContract.quotedPickupMatchesCurrent(quotedPickup, current: nearbyCurrent))
        XCTAssertFalse(NativeEventRideBookingContract.quotedPickupMatchesCurrent(quotedPickup, current: movedCurrent))

        let event = NativeVenueSummary(id: "event-ride", name: "Coordinate Event", category: "entertainment", address: "1 Event Way", distance: "Tonight", rating: nil, latitude: 33.787, longitude: -84.383, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "—"), verifiedPatchId: nil, imageUrl: nil)
        let quote = NativeMobilityQuoteRecord(id: "quote-123", provider: "bytspot", providerQuoteId: nil, serviceClass: "standard", serviceTitle: "Event ride", priceLabel: "$24", etaLabel: "6 min", pickupLabel: nil, dropoffLabel: nil, cancellationLabel: nil, providerBookingMode: nil, requiresAccountLink: nil, currency: nil, expiresAt: nil)
        let reservation = try XCTUnwrap(NativeEventRideBookingContract.reservationInput(quote: quote, event: event, pickup: quotedPickup))
        XCTAssertEqual(reservation["quoteId"] as? String, quote.id)
        XCTAssertEqual(reservation["pickupLat"] as? Double, quotedPickup.latitude)
        XCTAssertEqual(reservation["pickupLng"] as? Double, quotedPickup.longitude)
    }

    @MainActor
    func testNativeRideBookingRouteRetainsReservationRecord() throws {
        let coordinator = NativeNavigationCoordinator()
        let ride = NativeMobilityRideRecord(id: "ride-123", provider: "bytspot", providerReservationId: "reservation-123", status: "confirmed", serviceTitle: "Event ride", priceLabel: "$24", etaLabel: "6 min", pickupLabel: "Current location", dropoffLabel: "1 Event Way")

        coordinator.presentBooking(ride: ride)

        XCTAssertEqual(coordinator.requestedTab, .home)
        guard case let .booking(status, url, routedRide?) = coordinator.requestedDestination else { return XCTFail("Expected record-aware booking destination") }
        XCTAssertEqual(status, "confirmed")
        XCTAssertEqual(routedRide, ride)
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "rideId" })?.value, ride.id)
    }

    @MainActor
    func testEventDecoderPreservesVerifiedNormalizedAndTicketmasterVenueLocations() throws {
        let normalized = try XCTUnwrap(NativeTabContentStore.event(from: [
            "id": "normalized-event", "title": "Normalized Event", "venue": "Venue", "address": "10 Event Way, Atlanta, GA", "lat": 33.7866, "lng": -84.3833
        ]))
        let ticketmaster = try XCTUnwrap(NativeTabContentStore.event(from: [
            "id": "ticketmaster-event", "name": "Ticketmaster Event", "lat": 33.7866,
            "_embedded": ["venues": [[
                "name": "Venue", "address": ["line1": "1 AMB Dr NW"], "city": ["name": "Atlanta"], "state": ["stateCode": "GA"], "postalCode": "30313",
                "location": ["latitude": "33.7553", "longitude": "-84.4006"]
            ]]]
        ]))

        XCTAssertEqual(normalized.address, "10 Event Way, Atlanta, GA")
        XCTAssertEqual(normalized.latitude, 33.7866)
        XCTAssertEqual(normalized.longitude, -84.3833)
        XCTAssertEqual(ticketmaster.address, "1 AMB Dr NW, Atlanta, GA, 30313")
        XCTAssertEqual(ticketmaster.latitude, 33.7553)
        XCTAssertEqual(ticketmaster.longitude, -84.4006)
    }

    func testDiscoverRouteResolverPrefersExactAndLongestCompanionVenueIDs() {
        let parking = NativeParkingSummary(totalAvailable: 5, priceLabel: "$6/hr")
        let garage = NativeVenueSummary(id: "garage", name: "Garage", category: "parking", address: "1 Short St", distance: "0.2 mi", rating: nil, latitude: 33.7870, longitude: -84.3830, crowd: nil, parking: parking, verifiedPatchId: nil, imageUrl: nil)
        let parkside = NativeVenueSummary(id: "parkside-garage", name: "Parkside Garage", category: "parking", address: "2 Long St", distance: "0.3 mi", rating: nil, latitude: 33.7871, longitude: -84.3831, crowd: nil, parking: parking, verifiedPatchId: nil, imageUrl: nil)
        let venues = [garage, parkside]

        XCTAssertEqual(NativeDiscoverRouteResolver.matchingVenue(cardID: "venue-parkside-garage", title: parkside.name, venues: venues)?.id, parkside.id)
        XCTAssertEqual(NativeDiscoverRouteResolver.matchingVenue(cardID: "companion-parking-parkside-garage", title: "Parking nearby: \(parkside.name)", venues: venues)?.id, parkside.id)
    }

    func testSavedMapRouteCodecIsDeterministicAndIgnoresBlankRows() {
        let raw = NativeMapSavedRoutes.rawValue(for: ["route-b", "route-a"])

        XCTAssertEqual(raw, "route-a\nroute-b")
        XCTAssertEqual(NativeMapSavedRoutes.ids(from: "\n\(raw)\n\n"), ["route-a", "route-b"])
        XCTAssertEqual(NativeMapSavedRoutes.storageKey, "bytspot_native_saved_map_route_ids")
    }

    func testOrdinaryMapHandoffDoesNotImplyPartnerOrAccessVerification() {
        let suiteName = "NativeOrdinaryMapHandoffTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else { return XCTFail("Could not create isolated defaults") }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let venue = NativeVenueSummary(id: "provider-cafe", name: "Provider Cafe", category: "coffee", address: "2 Route St", distance: "0.3 mi", rating: 4.8, latitude: 33.7870, longitude: -84.3830, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "—"), verifiedPatchId: nil, imageUrl: nil)

        NativeMapFocusHandoff.store(venue: venue, defaults: defaults)

        XCTAssertEqual(defaults.string(forKey: NativeMapFocusHandoff.kindKey), "venue")
        XCTAssertEqual(NativeMapPinKind.forVenue(venue), .venue)
        XCTAssertNotEqual(NativeMapPinKind.forVenue(venue), .access)
        XCTAssertEqual(NativeMapPinKind.forVenue(NativeVenueSummary(id: "verified", name: "Verified", category: "coffee", address: "3 Route St", distance: "0.4 mi", rating: nil, latitude: 33.7871, longitude: -84.3831, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "—"), verifiedPatchId: "BYT-VERIFIED", imageUrl: nil)), .partner)
        XCTAssertEqual(NativeMapPinKind.forVenue(NativeVenueSummary(id: "parking", name: "Parking", category: "parking", address: "4 Route St", distance: "0.5 mi", rating: nil, latitude: 33.7872, longitude: -84.3832, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "Check nearby"), verifiedPatchId: nil, imageUrl: nil)), .parking)
        let verifiedParking = NativeVenueSummary(id: "verified-parking", name: "Verified Parking", category: "parking", address: "5 Route St", distance: "0.6 mi", rating: nil, latitude: 33.7873, longitude: -84.3833, crowd: nil, parking: NativeParkingSummary(totalAvailable: 8, priceLabel: "$8/hr"), verifiedPatchId: "BYT-PARKING", imageUrl: nil)
        NativeMapFocusHandoff.store(venue: verifiedParking, defaults: defaults)
        XCTAssertEqual(NativeMapPinKind.forVenue(verifiedParking), .partner)
        XCTAssertEqual(defaults.string(forKey: NativeMapFocusHandoff.kindKey), NativeMapPinKind.forVenue(verifiedParking).storageValue)
    }

    func testMapSearchRoutePolicyFailsClosedForUnresolvedTextDestination() {
        let snapshot = NativeTabContentSnapshot(venues: [], discoverCards: [], events: [], source: .live, lastUpdated: Date(), errorMessage: nil)
        let suggestion = NativeSearchSuggestion(id: "parking-near-me", title: "Parking near me", subtitle: "Search nearby", address: "Parking near me", icon: "parkingsign", actionLabel: "Route", badge: "Map", score: 100, route: .map(destination: "Parking near me", mode: "Route"))

        XCTAssertNil(NativeMapSearchRoutePolicy.routeVenue(for: suggestion, snapshot: snapshot, venues: []))
    }

    func testMapSearchRoutePolicyRejectsPartialVenueNamesAndAcceptsExactNames() {
        let snapshot = NativeTabContentSnapshot(venues: [], discoverCards: [], events: [], source: .live, lastUpdated: Date(), errorMessage: nil)
        let venue = NativeVenueSummary(id: "parkside-garage", name: "Parkside Garage", category: "parking", address: "10 Park St", distance: "0.4 mi", rating: nil, latitude: 33.7874, longitude: -84.3834, crowd: nil, parking: NativeParkingSummary(totalAvailable: 5, priceLabel: "$6/hr"), verifiedPatchId: nil, imageUrl: nil)
        let partial = NativeSearchSuggestion(id: "route-park", title: "Route to Park", subtitle: "Open Map", address: "Park", icon: "arrow.triangle.turn.up.right.diamond.fill", actionLabel: "Route", badge: "Map", score: 200, route: .map(destination: "Park", mode: "Route"))
        let exact = NativeSearchSuggestion(id: "route-parkside", title: "Route to Parkside Garage", subtitle: "Open Map", address: venue.name, icon: "arrow.triangle.turn.up.right.diamond.fill", actionLabel: "Route", badge: "Map", score: 200, route: .map(destination: venue.name, mode: "Route"))
        let normalizedExact = NativeSearchSuggestion(id: "route-normalized-parkside", title: "Route to Parkside---Garage", subtitle: "Open Map", address: venue.name, icon: "arrow.triangle.turn.up.right.diamond.fill", actionLabel: "Route", badge: "Map", score: 200, route: .map(destination: "  Parkside---   Garage  ", mode: "Route"))
        let duplicateName = NativeVenueSummary(id: "other-parkside", name: venue.name, category: "parking", address: "11 Park St", distance: "0.5 mi", rating: nil, latitude: 33.7875, longitude: -84.3835, crowd: nil, parking: NativeParkingSummary(totalAvailable: 2, priceLabel: "$7/hr"), verifiedPatchId: nil, imageUrl: nil)

        XCTAssertNil(NativeMapSearchRoutePolicy.routeVenue(for: partial, snapshot: snapshot, venues: [venue]))
        XCTAssertEqual(NativeMapSearchRoutePolicy.routeVenue(for: exact, snapshot: snapshot, venues: [venue])?.id, venue.id)
        XCTAssertEqual(NativeMapSearchRoutePolicy.routeVenue(for: normalizedExact, snapshot: snapshot, venues: [venue])?.id, venue.id)
        XCTAssertNil(NativeMapSearchRoutePolicy.routeVenue(for: exact, snapshot: snapshot, venues: [venue, duplicateName]))
    }

    func testMapFunctionSheetUsesAViewportBoundedScrollableHeight() {
        XCTAssertGreaterThan(NativeMapInteractionContract.functionSheetMaxHeightFraction, 0.5)
        XCTAssertLessThan(NativeMapInteractionContract.functionSheetMaxHeightFraction, 1.0)
    }

    func testMapViewportKeepsTheLegalLabelAndTheFocusAboveTheFloatingPanel() {
        let closed = NativeMapViewportPolicy.margins(panelFootprint: 0)
        XCTAssertEqual(closed, NativeMapViewportPolicy.baseMargins)
        XCTAssertEqual(NativeMapViewportPolicy.margins(panelFootprint: -20), closed)
        let open = NativeMapViewportPolicy.margins(panelFootprint: 400)
        XCTAssertEqual(open.bottom, NativeMapViewportPolicy.baseMargins.bottom + 400)
        XCTAssertEqual(open.top, NativeMapViewportPolicy.baseMargins.top)
        XCTAssertEqual(NativeMapViewportPolicy.visibleCenterLift(margins: open), (open.bottom - open.top) / 2)

        let region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 33.7875, longitude: -84.3835),
                                        span: MKCoordinateSpan(latitudeDelta: 0.08, longitudeDelta: 0.08))
        let lifted = NativeMapViewportPolicy.liftedRegion(region, mapHeight: 800, margins: open)
        let expectedShift = 0.08 * Double(NativeMapViewportPolicy.visibleCenterLift(margins: open) / 800)
        XCTAssertEqual(lifted.center.latitude, region.center.latitude - expectedShift, accuracy: 1e-9)
        XCTAssertEqual(lifted.center.longitude, region.center.longitude)
        XCTAssertEqual(lifted.span.latitudeDelta, region.span.latitudeDelta)
        XCTAssertEqual(NativeMapViewportPolicy.liftedRegion(region, mapHeight: 0, margins: open).center.latitude, region.center.latitude)
    }

    func testMapCardsAreGlassOverTheMapWithTheStarfieldInsideNotBehind() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("App/NativeShellView.swift"), encoding: .utf8)
        let design = try String(contentsOf: root.appendingPathComponent("App/NativeShellDesignSystem.swift"), encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private struct NativeMapExploreView: View {"))
        let tail = source[start.upperBound...]
        let bodyStart = try XCTUnwrap(tail.range(of: "    var body: some View {"))
        let bodyEnd = try XCTUnwrap(tail.range(of: "    private func startLocationGateIfNeeded()"))
        let body = String(source[bodyStart.lowerBound..<bodyEnd.lowerBound])
        XCTAssertTrue(body.contains("ZStack(alignment: .bottom) {"), "The panel floats over the map.")
        XCTAssertFalse(body.contains("NativeDeepSpaceGround()"), "No starfield behind the map.")
        XCTAssertTrue(body.contains("panelFootprint: saleMeetStore.card != nil ? saleMeetCardHeight : shouldShowSpatialSheet ? mapPanelFootprint(available: proxy.size.height) : 0"))
        XCTAssertTrue(source.contains("NativeMapGlass(shape: RoundedRectangle(cornerRadius: NativePolish.mapSheetRadius, style: .continuous))"))
        XCTAssertTrue(source.contains("map.layoutMargins = NativeMapViewportPolicy.margins(panelFootprint: panelFootprint)"))

        let glass = try XCTUnwrap(design.range(of: "struct NativeMapGlass<S: Shape>: View {"))
        let glassEnd = try XCTUnwrap(design.range(of: "struct BytspotNativeBackground: View {", range: glass.upperBound..<design.endIndex))
        let glassBody = String(design[glass.lowerBound..<glassEnd.lowerBound])
        XCTAssertTrue(glassBody.contains("if reduceTransparency {"))
        XCTAssertTrue(glassBody.contains(".fill(.ultraThinMaterial).environment(\\.colorScheme, .dark)"))
        XCTAssertTrue(glassBody.contains("NativeGlassSky(daylight: colorScheme == .light).clipShape(shape)"))
        let sky = try XCTUnwrap(design.range(of: "struct NativeGlassSky: View {"))
        let skyBody = String(design[sky.lowerBound..<glass.lowerBound])
        XCTAssertTrue(skyBody.contains("if reduceMotion {"), "Stars hold still under Reduce Motion.")
        XCTAssertTrue(skyBody.contains("NativeDeepSpaceGround.draw(in: context, size: size, time: 0, twinkling: false)"))
    }

    func testMapPanelRestsAtPeekHalfAndNearFullWithHalfMatchingTheOriginalHeight() {
        let available: CGFloat = 700
        let peek = NativeMapPanelDetent.peek.height(available: available)
        let half = NativeMapPanelDetent.half.height(available: available)
        let nearFull = NativeMapPanelDetent.nearFull.height(available: available)
        XCTAssertEqual(half, min(available * NativeMapInteractionContract.functionSheetMaxHeightFraction, max(80, available - 300)))
        XCTAssertLessThan(peek, half)
        XCTAssertLessThan(half, nearFull)
        XCTAssertEqual(nearFull, available - NativeMapPanelDetent.nearFullMapReserve)
        XCTAssertLessThanOrEqual(NativeMapPanelDetent.peek.height(available: 300), NativeMapPanelDetent.half.height(available: 300))
        XCTAssertGreaterThanOrEqual(NativeMapPanelDetent.nearFull.height(available: 300), NativeMapPanelDetent.half.height(available: 300))
    }

    func testMapPanelKeepsTheRouteCardVisibleAndAnActiveRouteAtHalfOrAbove() {
        let available: CGFloat = 700
        let half = NativeMapPanelDetent.half.height(available: available)
        XCTAssertEqual(NativeMapPanelDetent.peek.height(available: available, peekMinimum: NativeMapPanelDetent.routeCardPeek), NativeMapPanelDetent.routeCardPeek)
        XCTAssertGreaterThan(NativeMapPanelDetent.routeCardPeek, NativeMapPanelDetent.peek.height(available: available))
        XCTAssertLessThanOrEqual(NativeMapPanelDetent.peek.height(available: 320, peekMinimum: NativeMapPanelDetent.routeCardPeek), NativeMapPanelDetent.half.height(available: 320))
        XCTAssertEqual(NativeMapPanelDetent.peek.atLeast(.half), .half)
        XCTAssertEqual(NativeMapPanelDetent.nearFull.atLeast(.half), .nearFull)
        XCTAssertEqual(NativeMapPanelDetent.snapped(from: .half, translation: 40, predictedTranslation: 300, available: available, lowest: .half), .half)
        XCTAssertEqual(NativeMapPanelDetent.snapped(from: .peek, translation: -10, predictedTranslation: -10, available: available, lowest: .half), .half)
        XCTAssertEqual(NativeMapPanelDetent.snapped(from: .nearFull, translation: 200, predictedTranslation: 400, available: available, lowest: .half), .half)
        XCTAssertEqual(NativeMapPanelDetent.liveHeight(from: .half, translation: 500, available: available, lowest: .half), half)
    }

    func testFloatingMapButtonsHideWhenTheMapAreaAboveThePanelIsTooShort() {
        let compact = NativeMapControlsFit.requiredHeight(fullStack: false)
        let full = NativeMapControlsFit.requiredHeight(fullStack: true)
        XCTAssertGreaterThan(full, compact)
        XCTAssertGreaterThan(compact, NativePolish.mapActionTopInset + 2 * NativePolish.mapActionPrimarySize)
        XCTAssertTrue(NativeMapControlsFit.fits(mapHeight: compact, fullStack: false))
        XCTAssertFalse(NativeMapControlsFit.fits(mapHeight: compact - 1, fullStack: false))
        XCTAssertFalse(NativeMapControlsFit.fits(mapHeight: NativeMapPanelDetent.nearFullMapReserve, fullStack: false))
    }

    func testDiscoverMoreNearbyListsCardsWithinAMileClosestFirst() {
        XCTAssertEqual(NativeDiscoverMoreNearbyPolicy.indices(miles: [0.2, 0.8, 0.1, 0.5], current: 0), [2, 3, 1])
        XCTAssertEqual(NativeDiscoverMoreNearbyPolicy.indices(miles: [nil, 1.0, 1.01, 0.3], current: 2), [3, 1])
        XCTAssertEqual(NativeDiscoverMoreNearbyPolicy.indices(miles: [0.4, 0.4, 0.4], current: 1), [0, 2])
        XCTAssertEqual(NativeDiscoverMoreNearbyPolicy.indices(miles: [nil, nil], current: 0), [])
        XCTAssertEqual(NativeDiscoverMoreNearbyPolicy.indices(miles: Array(repeating: 0.5, count: 20), current: 3).count, NativeDiscoverMoreNearbyPolicy.limit)
        XCTAssertEqual(NativeDiscoverMoreNearbyPolicy.rowCategory("Nearby"), nil)
        XCTAssertEqual(NativeDiscoverMoreNearbyPolicy.rowCategory(" "), nil)
        XCTAssertEqual(NativeDiscoverMoreNearbyPolicy.rowCategory("Coffee"), "Coffee")
    }

    func testDiscoverMoreNearbyRowOffersCheckInAtThePlaceOtherwiseBook() {
        let booking = NativeDiscoverNearbyBooking(url: URL(string: "https://resy.com/cities/atl/venues/example")!, label: "Resy")
        XCTAssertEqual(NativeDiscoverMoreNearbyPolicy.action(canCheckIn: true, isAtPlace: true, booking: booking), .checkIn)
        XCTAssertEqual(NativeDiscoverMoreNearbyPolicy.action(canCheckIn: true, isAtPlace: false, booking: booking), .book(booking))
        XCTAssertEqual(NativeDiscoverMoreNearbyPolicy.action(canCheckIn: false, isAtPlace: true, booking: booking), .book(booking))
        XCTAssertEqual(NativeDiscoverMoreNearbyPolicy.action(canCheckIn: true, isAtPlace: false, booking: nil), .checkIn, "Eligible rows without booking links show the shared directions/arrival control")
        XCTAssertEqual(NativeDiscoverMoreNearbyPolicy.action(canCheckIn: false, isAtPlace: false, booking: nil), NativeDiscoverMoreNearbyPolicy.Action.none)
    }

    func testDiscoverLeavesOutPlacesWithoutADiscoverCategory() {
        XCTAssertFalse(NativeDiscoverBrowsePolicy.hasDiscoverCategory(type: "real_estate_agency", sourceCategory: "real_estate_agency"))
        XCTAssertFalse(NativeDiscoverBrowsePolicy.hasDiscoverCategory(type: "accounting", sourceCategory: "Other"))
        XCTAssertFalse(NativeDiscoverBrowsePolicy.hasDiscoverCategory(type: "venue", sourceCategory: nil))
        XCTAssertTrue(NativeDiscoverBrowsePolicy.hasDiscoverCategory(type: "dining", sourceCategory: "Dining"))
        XCTAssertTrue(NativeDiscoverBrowsePolicy.hasDiscoverCategory(type: "venue", sourceCategory: "museum"))
        for card in [NativeTabContentStore.rideHandoffCard] {
            XCTAssertTrue(NativeDiscoverBrowsePolicy.hasDiscoverCategory(type: card.type, sourceCategory: card.categoryLabel), card.id)
        }
    }

    func testDiscoverMoreNearbyUsesLocationReadingsUpToFifteenMinutesOld() {
        let now = Date()
        func reading(age: TimeInterval, accuracy: CLLocationAccuracy = 20) -> CLLocation {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: 33.7838, longitude: -84.383), altitude: 0,
                       horizontalAccuracy: accuracy, verticalAccuracy: 10, timestamp: now.addingTimeInterval(-age))
        }
        XCTAssertNotNil(NativeDiscoverMoreNearbyPolicy.origin(location: reading(age: 5 * 60), authorized: true, now: now))
        XCTAssertNotNil(NativeDiscoverMoreNearbyPolicy.origin(location: reading(age: 15 * 60), authorized: true, now: now))
        XCTAssertNil(NativeDiscoverMoreNearbyPolicy.origin(location: reading(age: 15 * 60 + 1), authorized: true, now: now))
        XCTAssertNil(NativeDiscoverMoreNearbyPolicy.origin(location: reading(age: 60), authorized: false, now: now))
        XCTAssertNil(NativeDiscoverMoreNearbyPolicy.origin(location: reading(age: 60, accuracy: 900), authorized: true, now: now))
        XCTAssertNil(NativeVenueVisitLocation.freshCoordinate(location: reading(age: 5 * 60), authorized: true, now: now))
    }

    func testDiscoverRefreshesLocationWithinTheCheckInFreshnessLimit() {
        XCTAssertGreaterThan(NativeDiscoverMoreNearbyPolicy.locationRefreshInterval, 0)
        XCTAssertLessThan(NativeDiscoverMoreNearbyPolicy.locationRefreshInterval, NativeLocationStore.rideBookingMaximumLocationAge)
    }

    func testMapPanelHandleDragSnapsToTheClosestHeightAndFlicksOneStep() {
        let available: CGFloat = 700
        XCTAssertEqual(NativeMapPanelDetent.snapped(from: .half, translation: -20, predictedTranslation: -30, available: available), .half)
        XCTAssertEqual(NativeMapPanelDetent.snapped(from: .half, translation: -40, predictedTranslation: -300, available: available), .nearFull)
        XCTAssertEqual(NativeMapPanelDetent.snapped(from: .half, translation: 40, predictedTranslation: 300, available: available), .peek)
        XCTAssertEqual(NativeMapPanelDetent.snapped(from: .peek, translation: -30, predictedTranslation: -150, available: available), .half)
        XCTAssertEqual(NativeMapPanelDetent.snapped(from: .nearFull, translation: 20, predictedTranslation: 150, available: available), .half)
        XCTAssertEqual(NativeMapPanelDetent.snapped(from: .peek, translation: 30, predictedTranslation: 200, available: available), .peek)
        XCTAssertEqual(NativeMapPanelDetent.snapped(from: .nearFull, translation: -30, predictedTranslation: -200, available: available), .nearFull)
        XCTAssertEqual(NativeMapPanelDetent.liveHeight(from: .nearFull, translation: -500, available: available), NativeMapPanelDetent.nearFull.height(available: available))
        XCTAssertEqual(NativeMapPanelDetent.liveHeight(from: .peek, translation: 500, available: available), NativeMapPanelDetent.peek.height(available: available))
        XCTAssertEqual(NativeMapPanelDetent.half.larger, .nearFull)
        XCTAssertEqual(NativeMapPanelDetent.nearFull.larger, .nearFull)
        XCTAssertEqual(NativeMapPanelDetent.peek.smaller, .peek)
    }

    func testPrivateSaleSellerRulesMatchTheServer() throws {
        XCTAssertEqual(NativePrivateSalePolicy.normalizedHandle(.paypal, "https://www.paypal.me/JaneDoe/10"), "JaneDoe")
        XCTAssertEqual(NativePrivateSalePolicy.normalizedHandle(.cashapp, "$jane_doe"), "jane_doe")
        XCTAssertEqual(NativePrivateSalePolicy.normalizedHandle(.cashapp, "cash.app/$jane"), "jane")
        XCTAssertNil(NativePrivateSalePolicy.normalizedHandle(.cashapp, "$12345"), "A cashtag needs a letter.")
        XCTAssertEqual(NativePrivateSalePolicy.normalizedHandle(.venmo, "@Jane-Doe"), "Jane-Doe")
        XCTAssertEqual(NativePrivateSalePolicy.normalizedHandle(.venmo, "venmo.com/u/Jane-Doe"), "Jane-Doe")
        XCTAssertNil(NativePrivateSalePolicy.normalizedHandle(.venmo, "@jd"))
        XCTAssertNil(NativePrivateSalePolicy.normalizedHandle(.paypal, "jane doe"))
        XCTAssertEqual(NativePrivateSalePolicy.handleURL(.cashapp, "jane"), URL(string: "https://cash.app/$jane"))
        XCTAssertEqual(NativePrivateSalePolicy.handleURL(.venmo, "Jane-Doe"), URL(string: "https://venmo.com/u/Jane-Doe"))

        XCTAssertEqual(NativePrivateSalePolicy.priceCents(from: "$1,200"), 120_000)
        XCTAssertEqual(NativePrivateSalePolicy.priceCents(from: "12.5"), 1250)
        XCTAssertEqual(NativePrivateSalePolicy.priceCents(from: "0"), 0)
        XCTAssertNil(NativePrivateSalePolicy.priceCents(from: "12.345"))
        XCTAssertNil(NativePrivateSalePolicy.priceCents(from: "abc"))
        XCTAssertNil(NativePrivateSalePolicy.priceCents(from: "100001"))

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(NativePrivateSalePolicy.windowProblem(start: now.addingTimeInterval(3600), end: now.addingTimeInterval(4 * 3600 + 3600), now: now))
        XCTAssertNotNil(NativePrivateSalePolicy.windowProblem(start: now.addingTimeInterval(-600), end: now.addingTimeInterval(600), now: now))
        XCTAssertNotNil(NativePrivateSalePolicy.windowProblem(start: now.addingTimeInterval(8 * 86_400), end: now.addingTimeInterval(8 * 86_400 + 600), now: now))
        XCTAssertNotNil(NativePrivateSalePolicy.windowProblem(start: now.addingTimeInterval(600), end: now.addingTimeInterval(600), now: now))
        XCTAssertNotNil(NativePrivateSalePolicy.windowProblem(start: now, end: now.addingTimeInterval(4 * 3600 + 1), now: now))
        let start = NativePrivateSalePolicy.defaultStart(now: now)
        XCTAssertGreaterThanOrEqual(start.timeIntervalSince(now), 3600)
        XCTAssertEqual(start.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 900), 0)
        XCTAssertTrue(NativePrivateSalePolicy.windowLengths.allSatisfy { NativePrivateSalePolicy.windowProblem(start: start, end: start.addingTimeInterval(TimeInterval($0 * 60)), now: now) == nil })

        XCTAssertEqual(NativePrivateSalePolicy.areaLabel(fromAddress: "123 Peachtree St, Atlanta, GA 30303"), "Atlanta")
        XCTAssertNil(NativePrivateSalePolicy.areaLabel(fromAddress: "Atlanta, GA"))

        let list = try JSONDecoder().decode(NativeOwnSaleList.self, from: Data("""
        {"limits":{"tier":"green","openSales":1,"buyersPerSale":1},"sales":[{"saleId":"s1","title":"Bike","priceCents":12000,"state":"open","shareUrl":"https://bytspot.app/sale/s1","meetPoint":{"lat":33.78,"lng":-84.38,"placeName":"Cafe","areaLabel":null},"windowStart":"2026-10-10T18:00:00.000Z","windowEnd":"2026-10-10T19:00:00.000Z","buyerLimit":1,"providers":["venmo"],"requests":[{"requestId":"r1","buyerName":"Sam","status":"pending","arrivedAt":null,"createdAt":"2026-10-09T18:00:00.000Z"}]}]}
        """.utf8))
        XCTAssertEqual(list.sales[0].shareURL, URL(string: "https://bytspot.app/sale/s1"))
        XCTAssertEqual(list.sales[0].pendingCount, 1)
        XCTAssertNotNil(list.sales[0].windowStartDate)
        XCTAssertFalse(NativePrivateSalePolicy.canOpenAnother(limits: list.limits, sales: list.sales), "Green allows 1 open sale.")
        XCTAssertEqual(NativePrivateSalePolicy.buyerLimitRange(list.limits), 1...1)
        let black = NativeSaleLimits(tier: "black", openSales: nil, buyersPerSale: 5)
        XCTAssertTrue(NativePrivateSalePolicy.canOpenAnother(limits: black, sales: list.sales))
        XCTAssertEqual(NativePrivateSalePolicy.buyerLimitRange(black), 1...5)
        XCTAssertEqual(NativePrivateSalePolicy.priceLabel(cents: 12000), "$120")

        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("App/NativeShellView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("NativePrivateSalesCard(requestAuthentication: beginAuthentication)"))
        XCTAssertFalse(source.contains("native-host-studio-launch"), "Host Studio lives in the tab bar, not again in Hosting.")
    }

    func testMapPanelOpensAllTheWayScrollsAtNearFullAndKeepsAMapStrip() throws {
        XCTAssertFalse(NativeMapPanelDetent.contentScrolls(at: .peek), "Below near-full a swipe on a card resizes the panel.")
        XCTAssertFalse(NativeMapPanelDetent.contentScrolls(at: .half))
        XCTAssertTrue(NativeMapPanelDetent.contentScrolls(at: .nearFull), "Every card is reachable by scrolling at near-full.")

        let chrome = NativePolish.mapSheetInnerTopPadding + NativePolish.mapSheetInnerBottomPadding + NativePolish.mapSheetBottomInset
        for available: CGFloat in [300, 520, 700, 852, 1100] {
            let strip = available - NativeMapPanelDetent.nearFull.height(available: available) - chrome
            XCTAssertGreaterThanOrEqual(strip, NativePolish.mapSearchHeight + 40,
                                        "A strip of map with the legal label stays visible at near-full (\(available) pt).")
        }

        // A flick carries its speed into the snap; a slow release or a reversal starts from rest.
        let flick = NativeMapPanelDetent.releaseVelocity(translation: -60, predictedTranslation: -260, liveHeight: 400, targetHeight: 600)
        XCTAssertEqual(flick, 4, accuracy: 1e-9)
        XCTAssertEqual(NativeMapPanelDetent.releaseVelocity(translation: -60, predictedTranslation: -60, liveHeight: 400, targetHeight: 600), 0)
        XCTAssertEqual(NativeMapPanelDetent.releaseVelocity(translation: -60, predictedTranslation: 200, liveHeight: 400, targetHeight: 600), 0)
        XCTAssertEqual(NativeMapPanelDetent.releaseVelocity(translation: 0, predictedTranslation: -4000, liveHeight: 400, targetHeight: 410), 12)
        XCTAssertEqual(NativeMapPanelDetent.releaseVelocity(translation: 0, predictedTranslation: -400, liveHeight: 400, targetHeight: 400.5), 0)

        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("App/NativeShellView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains(".modifier(NativeMapPanelContentDrag(contentScrolls: NativeMapPanelDetent.contentScrolls(at: restingMapPanelDetent),"))
        XCTAssertTrue(source.contains(".simultaneousGesture(resize, including: contentScrolls ? .subviews : .all)"))
    }

    func testRegionalMapFocusHandoffExpiresOutsideItsOriginWhileExplicitFocusRemainsValid() {
        let suiteName = "NativeRegionalMapFocusHandoffTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else { return XCTFail("Could not create isolated defaults") }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let atlanta = NativeLocationCoordinate.verifiedMidtown
        let seattle = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)
        let parking = NativeParkingSummary(totalAvailable: 18, priceLabel: "$8/hr")
        let venue = NativeVenueSummary(id: "midtown-deck", name: "Midtown Deck", category: "parking", address: "Atlanta", distance: "0.2 mi", rating: 4.8, latitude: 33.7866, longitude: -84.3833, crowd: nil, parking: parking, verifiedPatchId: nil, imageUrl: nil)

        NativeMapFocusHandoff.store(venue: venue, locationScopeOrigin: atlanta, defaults: defaults)
        XCTAssertTrue(NativeMapFocusHandoff.isLocationScoped(in: defaults))
        XCTAssertFalse(NativeMapFocusHandoff.requestID(in: defaults).isEmpty)
        XCTAssertTrue(NativeMapFocusHandoff.canConsume(at: atlanta, defaults: defaults))
        XCTAssertFalse(NativeMapFocusHandoff.canConsume(at: seattle, defaults: defaults))
        XCTAssertFalse(NativeMapFocusHandoff.canConsume(at: .midtown, defaults: defaults))

        NativeMapFocusHandoff.store(venue: venue, defaults: defaults)
        XCTAssertFalse(NativeMapFocusHandoff.isLocationScoped(in: defaults))
        XCTAssertEqual(defaults.string(forKey: NativeMapFocusHandoff.sourceKey), NativeMapFocusHandoff.explicitSource)
        XCTAssertTrue(NativeMapFocusHandoff.canConsume(at: seattle, defaults: defaults))

        // A Discover Route tap is direct user intent, so it remains usable
        // while the Map screen is mounting rather than being treated as a
        // location-scoped regional recommendation.
        NativeMapFocusHandoff.store(venue: venue, modeOverride: "Route", defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: NativeMapFocusHandoff.sourceKey), NativeMapFocusHandoff.explicitSource)
        XCTAssertFalse(NativeMapFocusHandoff.isLocationScoped(in: defaults))
        XCTAssertTrue(NativeMapFocusHandoff.canConsume(at: seattle, defaults: defaults))
        NativeMapFocusHandoff.store(venue: venue, locationScopeOrigin: .midtown, defaults: defaults)
        XCTAssertFalse(NativeMapFocusHandoff.hasPendingFocus(in: defaults))
    }

    @MainActor
    func testDiscoverRouteHandoffKeepsTheExplicitVenueUntilMapConsumesIt() throws {
        let venue = NativeVenueSummary(id: "route-cafe", name: "Route Cafe", category: "coffee", address: "1 Route St", distance: "0.3 mi", rating: 4.8, latitude: 33.7870, longitude: -84.3830, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "—"), verifiedPatchId: nil, imageUrl: nil)
        let handoff = NativeDirectMapRouteStore()

        handoff.stageRoute(to: venue)

        XCTAssertTrue(handoff.hasPendingRoute)
        XCTAssertEqual(try XCTUnwrap(handoff.consumeRoute()).venue.id, venue.id)
        XCTAssertFalse(handoff.hasPendingRoute)
    }

    func testDirectRoutePrecedenceDiscardsLatePersistedFocusWithoutResettingTheRoute() {
        let directID = "route-cafe"

        XCTAssertTrue(NativeMapHandoffPrecedencePolicy.directRouteIsActive(directRoutePinID: directID, selectedMode: "Route", selectedPinID: directID, routeFocusedPinID: directID, activeRoutePinID: directID))
        XCTAssertEqual(NativeMapHandoffPrecedencePolicy.persistedFocusDisposition(directRoutePinID: directID, selectedMode: "Route", selectedPinID: directID, routeFocusedPinID: directID, activeRoutePinID: directID), .discard)
        XCTAssertTrue(NativeMapHandoffPrecedencePolicy.hasMatchingRequestID("fresh-request", storedRequestID: "fresh-request"))
        XCTAssertFalse(NativeMapHandoffPrecedencePolicy.hasMatchingRequestID("", storedRequestID: "fresh-request"))
        XCTAssertFalse(NativeMapHandoffPrecedencePolicy.hasMatchingRequestID("stale-request", storedRequestID: "fresh-request"))

        XCTAssertEqual(NativeMapHandoffPrecedencePolicy.persistedFocusDisposition(directRoutePinID: directID, selectedMode: "Nearby", selectedPinID: nil, routeFocusedPinID: nil, activeRoutePinID: nil), .apply)
    }

    func testLegacyMapFocusHandoffWithoutPositiveProvenanceFailsClosed() {
        let suiteName = "NativeLegacyMapFocusHandoffTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else { return XCTFail("Could not create isolated defaults") }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("legacy-midtown", forKey: NativeMapFocusHandoff.idKey)
        defaults.set("Legacy Midtown Recommendation", forKey: NativeMapFocusHandoff.titleKey)
        defaults.set(33.7866, forKey: NativeMapFocusHandoff.latitudeKey)
        defaults.set(-84.3833, forKey: NativeMapFocusHandoff.longitudeKey)

        XCTAssertTrue(NativeMapFocusHandoff.hasPendingFocus(in: defaults))
        XCTAssertFalse(NativeMapFocusHandoff.canConsume(at: .verifiedMidtown, defaults: defaults))
        XCTAssertFalse(NativeMapFocusHandoff.canConsume(at: NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false), defaults: defaults))
        XCTAssertFalse(NativeMapFocusHandoff.canConsume(at: .midtown, defaults: defaults))
    }

    func testOnboardingCopyRequiresVerifiedAtlantaLocationForAtlantaAndMidtownLabels() {
        let seattle = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)
        for location in [NativeLocationCoordinate.midtown, seattle] {
            let copy = ([NativeIntroStep.line]
                + NativeIntroStep.allCases.flatMap { $0.bubbles.map(\.title) }
                + [NativeLaunchQuizContext.day.line(for: location), NativeLaunchQuizContext.evening.line(for: location), NativeLaunchQuizContext.lateNight.line(for: location)])
                .joined(separator: " ")
            XCTAssertFalse(copy.localizedCaseInsensitiveContains("Atlanta"))
            XCTAssertFalse(copy.localizedCaseInsensitiveContains("Midtown"))
            XCTAssertTrue(copy.localizedCaseInsensitiveContains("near you") || copy.localizedCaseInsensitiveContains("nearby"))
        }

        let atlantaCopy = NativeLaunchQuizContext.evening.line(for: .verifiedMidtown)
        XCTAssertTrue(atlantaCopy.localizedCaseInsensitiveContains("Midtown"))
    }

    func testPlacesNearbyUsesTRPCQueryTransport() throws {
        let path = try BytspotAPIClient.trpcQueryPath(NativeLiveContentV2Contract.placesNearbySearchRoute, input: ["lat": 33.7866, "lng": -84.3833, "type": "parking", "maxResults": 8])
        let request = try BytspotAPIClient().makeRequest(path: path)
        let components = URLComponents(string: path)
        let rawInput = try XCTUnwrap(components?.queryItems?.first(where: { $0.name == "input" })?.value)
        let data = try XCTUnwrap(rawInput.data(using: .utf8))
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertTrue(path.hasPrefix("/trpc/places.nearbySearch?input="))
        XCTAssertEqual(decoded["lat"] as? Double, 33.7866)
        XCTAssertEqual(decoded["lng"] as? Double, -84.3833)
        XCTAssertEqual(decoded["type"] as? String, "parking")
        XCTAssertEqual(decoded["maxResults"] as? Int, 8)
    }

    func testPlacesTextSearchUsesTRPCQueryTransport() throws {
        let query = "bars & clubs = late"
        let path = try BytspotAPIClient.trpcQueryPath(NativeLiveContentV2Contract.placesTextSearchRoute, input: ["query": query, "lat": 33.7866, "lng": -84.3833, "maxResults": 5])
        let request = try BytspotAPIClient().makeRequest(path: path)
        let components = URLComponents(string: path)
        let rawInput = try XCTUnwrap(components?.queryItems?.first(where: { $0.name == "input" })?.value)
        let data = try XCTUnwrap(rawInput.data(using: .utf8))
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertTrue(path.hasPrefix("/trpc/places.textSearch?input="))
        XCTAssertEqual(decoded["query"] as? String, query)
    }

    func testDiscoverCategoryNormalizerMapsNightlifeAliases() {
        let nightlifeAliases = ["bar", "bars", "club", "night_club", "cocktail lounge", "strip club", "adult entertainment", "pub", "rooftop bar", "speakeasy", "wine lounge", "karaoke"]

        for alias in nightlifeAliases {
            XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: alias), "nightlife", "\(alias) should appear under Nightlife in native Discover.")
        }
    }

    func testDiscoverCategoryNormalizerMapsExpandedNightlifeUniverse() {
        let categories = ["EDM club", "hip-hop club", "Latin club", "LGBTQ club", "sports bar", "cigar lounge", "hookah lounge", "jazz club", "blues club", "comedy club", "improv theater", "salsa club", "casino", "poker room", "cabaret", "burlesque", "gentlemen club", "VR gaming center", "esports lounge", "bowling alley", "billiards hall", "escape room", "axe throwing", "trivia night", "after-hours venue", "night spa", "thermal baths"]

        for category in categories {
            XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: category), "nightlife", "\(category) should be discoverable from Nightlife.")
        }
    }

    func testDiscoverCategoryNormalizerMapsExpandedEventUniverse() {
        let categories = ["concert", "music festival", "comedy show", "theater play", "musical", "opera", "ballet", "dance performance", "magic show", "circus", "movie screening", "outdoor cinema", "talent show", "open mic night", "karaoke event", "club night", "DJ set", "pool party", "beach party", "rooftop party", "yacht party", "house party", "silent disco", "after party", "cocktail event", "happy hour", "bar crawl", "singles mixer", "professional sports", "tournament", "marathon", "golf tournament", "boxing event", "MMA event", "conference", "trade show", "expo", "networking event", "seminar", "workshop", "product launch", "career fair", "startup pitch", "award ceremony", "lecture", "webinar", "panel discussion", "book talk", "science fair", "coding bootcamp", "art exhibition", "museum event", "gallery opening", "cultural festival", "poetry reading", "book signing", "film festival", "fashion show", "food festival", "wine tasting", "beer festival", "cooking class", "farmers market", "community festival", "charity event", "volunteer activity", "town hall", "kids workshop", "holiday celebration", "New Year's Eve party", "Pride celebration", "health fair", "meditation session", "spa event", "worship service", "prayer meeting", "hackathon", "LAN party", "gaming tournament", "VR experience", "car show", "racing event", "hiking trip", "fishing tournament", "flea market", "wedding", "birthday party", "graduation party", "campaign event", "debate", "virtual conference", "live stream", "hybrid conference", "anime convention", "comic convention", "pet show", "boat show", "maker faire", "cosplay event"]

        for category in categories {
            XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: category), "entertainment", "\(category) should appear under Events in native Discover.")
        }
    }

    func testDiscoverCategoryNormalizerMapsExpandedDiningUniverse() {
        let categories = ["fine dining", "family style", "fast casual", "QSR", "buffet", "food court", "ghost kitchen", "food truck", "diner", "bistro", "brasserie", "bakery", "patisserie", "ice cream shop", "juice bar", "wine bar", "gastropub", "brewpub", "taproom", "Southern", "soul food", "Cajun Creole", "BBQ", "Mexican", "Tex-Mex", "Latin American", "Caribbean", "Italian", "Greek", "Middle Eastern", "Lebanese", "Indian", "Chinese", "Japanese", "Korean", "Thai", "Vietnamese", "African", "Ethiopian", "Nigerian", "Brazilian", "Fusion", "seafood", "steakhouse", "sushi", "ramen", "pizza", "burger", "sandwich shop", "deli", "wings", "tacos", "hot dogs", "breakfast", "brunch", "salad bar", "vegan", "plant-based", "gluten-free", "halal", "kosher", "rooftop dining", "chef's table", "private dining", "dinner theater", "live music dining", "table service", "drive-thru", "curbside pickup", "late-night dining", "mocktail bar", "brewery restaurant", "distillery restaurant", "dinner show", "live music restaurant", "comedy dinner club", "sports restaurant", "karaoke restaurant", "tasting menu restaurant", "wine pairing experience", "airport restaurant", "hotel restaurant", "casino restaurant", "cruise ship dining"]

        for category in categories {
            XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: category), "dining", "\(category) should appear under Dining in native Discover.")
        }
    }

    func testDiscoverCategoryNormalizerMapsExpandedShoppingUniverse() {
        let categories = ["party supplies", "balloons", "decorations", "costumes", "invitations", "gift wrap", "wedding supplies", "gifts", "personalized gifts", "gift baskets", "flowers", "greeting cards", "souvenirs", "seasonal gifts", "designer fashion", "luxury watches", "fine jewelry", "luxury beauty", "premium home decor", "collectible art", "eco-friendly products", "handmade goods", "fair trade products", "vintage items", "antique items", "refurbished products", "local products", "department store", "discount store", "outlet store", "warehouse club", "convenience store", "specialty store", "supermarket", "hypermarket", "shopping mall", "boutique shop", "online marketplace", "pop-up shop"]

        for category in categories {
            XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: category), "shopping", "\(category) should appear under Shopping in native Discover.")
        }
    }

    func testDiscoverCategoryNormalizerMapsExpandedBoutiqueStayUniverse() {
        let categories = ["yoga retreat", "meditation retreat", "wellness retreat", "spiritual retreat", "detox retreat", "bed & breakfast", "B&B", "country inn", "boutique inn", "camping", "glamping", "RV park", "caravan park", "tiny house", "treehouse", "farm stay", "ranch stay", "safari lodge", "yurt", "dome stay", "castle hotel", "palace hotel", "floating hotel", "houseboat", "overwater bungalow", "ice hotel", "cave hotel", "lighthouse stay", "luxury tent", "beach resort", "mountain resort", "ski resort", "golf resort", "spa resort", "eco resort", "wellness resort", "family resort", "all-inclusive resort", "island resort", "vacation rental", "holiday home", "villa", "apartment rental", "condo rental", "serviced apartment", "townhouse rental", "cabin", "cottage", "chalet"]

        for category in categories {
            XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: category), "boutique_apartment", "\(category) should appear under Boutique Stay in native Discover.")
        }
    }

    func testDiscoverCategoryNormalizerMapsExpandedMobilityUniverse() {
        let categories = ["ATV rental", "UTV rental", "snowmobile rental", "jet ski rental", "luxury car rental", "exotic car rental", "off-road vehicle tours", "horseback riding", "marine transportation", "cruise ship", "yacht charter", "boat rental", "water shuttle", "sailboat charter", "kayak rental", "canoe rental", "commercial flights", "charter flights", "private jet", "helicopter charter", "air taxi", "seaplane", "hot air balloon", "chauffeur service", "limousine service"]

        for category in categories {
            XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: category), "mobility", "\(category) should appear under Mobility in native Discover.")
        }
    }

    func testDiscoverCategoryNormalizerMapsExpandedFitnessUniverse() {
        let categories = ["commercial gym", "boutique fitness studio", "personal training", "functional training", "strength training", "weightlifting", "powerlifting", "Olympic weightlifting", "CrossFit", "HIIT", "circuit training", "bootcamp", "group fitness classes", "running", "jogging", "walking clubs", "cycling", "spin classes", "indoor cycling", "rowing", "stair climbing", "swimming", "triathlon training", "yoga", "pilates", "barre", "tai chi", "qigong", "meditation", "breathwork", "stretching", "mobility training", "dance fitness", "Zumba", "hip-hop fitness", "salsa fitness", "boxing", "kickboxing", "Muay Thai", "Brazilian Jiu-Jitsu", "judo", "karate", "taekwondo", "Krav Maga", "MMA", "wrestling", "basketball training", "soccer training", "golf fitness", "trail running", "rock climbing", "bouldering", "mountain biking", "kayaking", "paddleboarding", "aqua aerobics", "lap swimming", "physical therapy", "sports massage", "cryotherapy", "infrared sauna", "cold plunge", "compression therapy", "recovery lounge", "senior fitness", "women's fitness", "kids fitness", "prenatal fitness", "corporate wellness", "nutrition coaching", "health club", "recreation center", "hotel gym", "outdoor fitness park", "climbing gym", "trampoline park", "ninja warrior gym"]

        for category in categories {
            XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: category), "fitness", "\(category) should appear under Fitness in native Discover.")
        }
    }

    func testDiscoverCategoryNormalizerMapsExpandedParkingUniverse() {
        let categories = ["public parking", "street parking", "public parking lot", "public parking garage", "municipal parking", "downtown parking", "event parking", "private parking lot", "residential parking", "apartment parking", "office parking", "hotel parking", "restaurant parking", "retail parking", "shopping mall parking", "airport parking", "train station parking", "bus station parking", "ferry terminal parking", "park-and-ride", "transit parking", "self-parking", "valet parking", "covered parking", "underground parking", "multi-level garage", "surface lot", "reserved parking", "assigned parking", "motorcycle parking", "bicycle parking", "RV parking", "bus parking", "truck parking", "EV parking", "accessible ADA parking", "family parking", "senior parking", "VIP parking", "visitor parking", "carpool parking", "EV charging stations", "Tesla Supercharger parking", "solar-powered parking", "gated parking", "secured parking", "CCTV-monitored parking", "24/7 parking", "free parking", "paid parking", "hourly parking", "monthly parking", "metered parking", "festival parking", "stadium parking", "concert parking", "convention center parking", "wedding parking", "shuttle parking", "airport long-term parking", "airport short-term parking", "hotel valet", "vehicle storage", "car wash while parked", "automated parking garage"]

        for category in categories {
            XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: category), "parking", "\(category) should appear under Parking in native Discover.")
        }
    }

    func testDiscoverCategoryNormalizerAvoidsNightlifeFalsePositives() {
        XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: "coffee bar"), "coffee")
        XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: "barber shop"), "shopping")
        XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: "restaurant bar"), "dining")
        XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: "dog park"), "venue")
        XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: "cruise ship dining"), "dining")
        XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: "kayak rental"), "mobility")
        XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: "kayaking"), "fitness")
        XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: "yacht party"), "entertainment")
    }

    func testNativeVenueDiscoverTypeUsesSharedNightlifeMapping() {
        let venue = venue(name: "Tongue & Groove", category: "club", address: "Atlanta nightlife")

        XCTAssertEqual(venue.discoverType, "nightlife")
        XCTAssertEqual(NativeTabContentStore.icon(for: venue.discoverType), "music.note")
    }

    func testNativeLocationCoordinateFormatsNearbyDistances() {
        let here = NativeLocationCoordinate(latitude: 33.7866, longitude: -84.3833, isFallback: false)

        XCTAssertEqual(here.displayName, "your location")
        XCTAssertEqual(here.distanceLabel(toLatitude: 33.7878, longitude: -84.3832), "Here")
        XCTAssertEqual(NativeLocationCoordinate.midtown.displayName, "your area")
        XCTAssertTrue(here.distanceLabel(toLatitude: 33.7900, longitude: -84.3890)?.hasSuffix("mi") == true)
    }

    func testLocalTravelEstimateDoesNotClaimGoogleRoutes() throws {
        let api = NativeLiveDiscoveryAPI(client: BytspotAPIClient())
        let estimate = try XCTUnwrap(api.localTravelEstimate(origin: .midtown, destinationLat: 33.7900, destinationLng: -84.3890))

        XCTAssertEqual(estimate.provider, "local_distance")
        XCTAssertTrue(estimate.distanceText.hasSuffix("mi"))
        XCTAssertTrue(estimate.durationText.hasPrefix("~"))
    }

    func testIntelligenceFunctionsAreAvailableToEveryTier() {
        // Green sees exactly what Black sees on the map; the tier changes nothing here.
        for tier in BytspotTier.allCases {
            XCTAssertTrue(BytspotMapFunctionCatalog.gatedFunctionTokens.isEmpty, "\(tier) must not face a gated map function.")
        }
    }

    func testIntelligenceFunctionEnumMatchesTheCatalogTokens() {
        XCTAssertEqual(Set(BytspotMapIntelligenceFunction.allCases.map(\.rawValue)), Set(BytspotMapFunctionCatalog.intelligenceFunctionTokens))
    }

    private func serviceHereContext(
        selectedKind: NativeServiceHerePinKind? = nil,
        selectedTitle: String? = nil,
        selectedSubtitle: String? = nil,
        bestValueTitle: String? = nil,
        bestValueSummary: String? = nil,
        isWithinVerifiedZone: Bool = false
    ) -> NativeServiceHereContext {
        NativeServiceHereContext(
            selectedKind: selectedKind,
            selectedTitle: selectedTitle,
            selectedSubtitle: selectedSubtitle,
            parkingTitle: selectedKind == .parking ? selectedTitle : "Midtown Smart Parking",
            parkingSubtitle: selectedKind == .parking ? selectedSubtitle : "22 spots · $8/hr",
            partnerTitle: selectedKind == .partner || selectedKind == .access ? selectedTitle : "Colony Square",
            partnerSubtitle: selectedKind == .partner || selectedKind == .access ? selectedSubtitle : "Verified Tap Zone · Active",
            bestValueTitle: bestValueTitle,
            bestValueSummary: bestValueSummary,
            isWithinVerifiedZone: isWithinVerifiedZone,
            isAuthenticated: false
        )
    }

    // MARK: - Live membership decode (NativeMembershipTierStore tRPC parity)

    func testMembershipDecodeToleratesPlainTRPCEnvelope() {
        let payload: [String: Any] = ["result": ["data": ["isPremium": true, "isVendorPremium": false]]]
        XCTAssertEqual(NativeMembershipTierStore.findBool(named: "isPremium", in: payload), true)
    }

    func testMembershipDecodeToleratesSuperjsonTRPCEnvelope() {
        let payload: [String: Any] = ["result": ["data": ["json": ["isPremium": false]]]]
        XCTAssertEqual(NativeMembershipTierStore.findBool(named: "isPremium", in: payload), false)
    }

    func testMembershipDecodePrefersExplicitBlackTier() {
        let payload: [String: Any] = ["result": ["data": ["json": ["membershipTier": "black", "isPremium": true]]]]
        XCTAssertEqual(NativeMembershipTierStore.findString(named: "membershipTier", in: payload), "black")
        XCTAssertEqual(BytspotTier(rawValue: NativeMembershipTierStore.findString(named: "membershipTier", in: payload) ?? ""), .black)
    }

    func testMembershipDecodeFailsSafeWhenKeyMissing() {
        let payload: [String: Any] = ["result": ["data": ["isVendorPremium": true]]]
        XCTAssertNil(NativeMembershipTierStore.findBool(named: "isPremium", in: payload))
    }

    func testMembershipRefreshRejectsStaleGenerationOrSession() {
        XCTAssertTrue(NativeMembershipTierStore.canApplyRefresh(
            generation: 2, currentGeneration: 2,
            expectedToken: "token-a", currentToken: "token-a",
            expectedUserID: "user-a", currentUserID: "user-a"
        ))
        XCTAssertFalse(NativeMembershipTierStore.canApplyRefresh(
            generation: 1, currentGeneration: 2,
            expectedToken: "token-a", currentToken: "token-a",
            expectedUserID: "user-a", currentUserID: "user-a"
        ))
        XCTAssertFalse(NativeMembershipTierStore.canApplyRefresh(
            generation: 2, currentGeneration: 2,
            expectedToken: "token-a", currentToken: nil,
            expectedUserID: "user-a", currentUserID: nil
        ))
    }

    func testPaidGuestListCountsOnlyTicketHoldersWhoStillHoldAccess() throws {
        // The wire shape Control actually receives, including a paid guest whose
        // access was revoked and a free RSVP.
        let json = """
        {"guests":[
          {"id":"g1","status":"ticketed","source":"ticket","ticketTierName":"First Drop","checkedInAt":null,"accessGranted":true,"person":{"userId":"u1","name":"Ada","profileImage":null}},
          {"id":"g2","status":"refund-required","source":"ticket","ticketTierName":"First Drop","checkedInAt":null,"accessGranted":false,"person":{"userId":"u2","name":"Kofi","profileImage":null}},
          {"id":"g3","status":"rsvp","source":"rsvp","ticketTierName":null,"checkedInAt":null,"accessGranted":true,"person":{"userId":"u3","name":"Lin","profileImage":null}},
          {"id":"g4","status":"checked-in","source":"ticket","ticketTierName":"First Drop","checkedInAt":"2026-08-10T21:00:00.000Z","accessGranted":true,"person":{"userId":"u4","name":"Sam","profileImage":null}}
        ]}
        """
        let list = try JSONDecoder().decode(NativePartyControlGuestList.self, from: Data(json.utf8))
        let paid = list.guests.filter(\.isPaidAndAdmitted).map(\.person.name)

        // A guest who paid and was then revoked is not holding a pass, and a
        // free RSVP never paid: neither belongs in a paid count.
        XCTAssertEqual(paid, ["Ada", "Sam"])
    }

    func testPaidGuestFallsBackToNoAccessWhenTheFieldIsAbsent() throws {
        // An older API that predates accessGranted must not read as admitted.
        let json = """
        {"guests":[{"id":"g1","status":"ticketed","source":"ticket","ticketTierName":"First Drop","checkedInAt":null,"person":{"userId":"u1","name":"Ada","profileImage":null}}]}
        """
        let list = try JSONDecoder().decode(NativePartyControlGuestList.self, from: Data(json.utf8))
        XCTAssertEqual(list.guests.count, 1)
        XCTAssertFalse(list.guests[0].isPaidAndAdmitted)
    }
}

final class NativeProfileDataAPITests: XCTestCase {

    func testSignInThatCancelledADeletionSaysSoInTheWelcome() {
        // Signing in silently undoes a deletion server-side. The member must be
        // told, not just greeted.
        XCTAssertEqual(NativeSignedInIdentity.welcomeMessage(displayName: "Ama Boateng", accountRestored: true), "Welcome back, Ama. Your account deletion was cancelled.")
        XCTAssertEqual(NativeSignedInIdentity.welcomeMessage(displayName: nil, accountRestored: true), "Welcome back. Your account deletion was cancelled.")
        XCTAssertEqual(NativeSignedInIdentity.welcomeMessage(displayName: "Ama Boateng", accountRestored: false), "Welcome, Ama")
    }

    func testAuthResponseDecodesTheDeletionCancelledFlag() throws {
        let cancelled = try JSONDecoder().decode(NativeAuthResponse.self, from: Data(#"{"token":"t","user":{"id":"u1"},"deletionCancelled":true}"#.utf8))
        XCTAssertEqual(cancelled.deletionCancelled, true)
        // Signup and provider responses omit the field entirely.
        let plain = try JSONDecoder().decode(NativeAuthResponse.self, from: Data(#"{"token":"t","user":{"id":"u1"}}"#.utf8))
        XCTAssertNil(plain.deletionCancelled)
    }

    func testAuthResponseDecodesEmailVerified() throws {
        let unverified = try JSONDecoder().decode(NativeAuthResponse.self, from: Data(#"{"token":"t","user":{"id":"u1"},"emailVerified":false}"#.utf8))
        XCTAssertEqual(unverified.emailVerified, false)
        // An older server omits the field; that must not read as unverified.
        let older = try JSONDecoder().decode(NativeAuthResponse.self, from: Data(#"{"token":"t","user":{"id":"u1"}}"#.utf8))
        XCTAssertNil(older.emailVerified)
    }

    func testEmailCodeResponsesDecode() throws {
        let sent = try JSONDecoder().decode(NativeEmailCodeResponse.self, from: Data(#"{"alreadyVerified":false,"challengeId":"chal_1","expiresInSecs":600,"resendInSecs":60}"#.utf8))
        XCTAssertEqual(sent, NativeEmailCodeResponse(alreadyVerified: false, challengeId: "chal_1", expiresInSecs: 600, resendInSecs: 60))
        let verified = try JSONDecoder().decode(NativeEmailCodeResponse.self, from: Data(#"{"alreadyVerified":true}"#.utf8))
        XCTAssertTrue(verified.alreadyVerified)
        XCTAssertNil(verified.challengeId)
        let me = try JSONDecoder().decode(NativeAuthMeResponse.self, from: Data(#"{"user":{"id":"u1","email":"a@b.co","emailVerified":true},"referralCount":0}"#.utf8))
        XCTAssertEqual(me.user?.emailVerified, true)
    }

    func testEmailCodeIsDigitsOnlyAndCappedAtSix() {
        XCTAssertEqual(NativeEmailVerificationContract.sanitizedCode("12 34-56"), "123456")
        XCTAssertEqual(NativeEmailVerificationContract.sanitizedCode("1234567"), "123456")
        XCTAssertEqual(NativeEmailVerificationContract.sanitizedCode("abc"), "")
    }

    @MainActor
    func testEmailVerificationMarkerBelongsToOneAccount() throws {
        let suiteName = "bytspot.email.verification.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let state = NativeEmailVerificationState(defaults: defaults)

        state.record(emailVerified: false, userID: "u1")
        XCTAssertTrue(state.needsVerification(userID: "u1"))
        // A different member on the same device never sees the prompt.
        XCTAssertFalse(state.needsVerification(userID: "u2"))
        XCTAssertFalse(state.needsVerification(userID: nil))
        // The marker survives a relaunch.
        XCTAssertTrue(NativeEmailVerificationState(defaults: defaults).needsVerification(userID: "u1"))

        // An older server's missing flag changes nothing.
        state.record(emailVerified: nil, userID: "u1")
        XCTAssertTrue(state.needsVerification(userID: "u1"))

        state.record(emailVerified: true, userID: "u1")
        XCTAssertFalse(state.needsVerification(userID: "u1"))
        XCTAssertNil(defaults.string(forKey: NativeEmailVerificationState.unverifiedAccountKey))
    }

    func testEmailVerificationMarkerIsPurgedWithTheAccount() {
        XCTAssertTrue(NativeAccountLocalData.isAccountScoped(NativeEmailVerificationState.unverifiedAccountKey))
    }

    func testEmailCodeErrorsReadAsPlainCopy() {
        let wrong = BytspotAPIClient.APIError.server(status: 400, body: #"{"error":{"message":"That code isn't right. Check the email and try again."}}"#)
        XCTAssertEqual(NativeAuthDataAPI.emailCodeMessage(for: wrong), "That code isn't right. Check the email and try again.")
        let cooldown = BytspotAPIClient.APIError.server(status: 429, body: #"{"error":{"message":"Wait 42 seconds before asking for another code"}}"#)
        XCTAssertEqual(NativeAuthDataAPI.emailCodeMessage(for: cooldown), "Wait 42 seconds before asking for another code")
        // The generic limiter names an internal label; members never see it.
        let limited = BytspotAPIClient.APIError.server(status: 429, body: #"{"error":{"message":"Rate limit exceeded for auth:verify-email. Try again later."}}"#)
        XCTAssertEqual(NativeAuthDataAPI.emailCodeMessage(for: limited), "Too many attempts. Wait a moment and try again.")
        let validation = BytspotAPIClient.APIError.server(status: 400, body: #"{"error":{"message":"[{\"code\":\"too_small\"}]"}}"#)
        XCTAssertEqual(NativeAuthDataAPI.emailCodeMessage(for: validation), "We couldn't send your code. Please try again.")
        XCTAssertEqual(NativeAuthDataAPI.emailCodeMessage(for: BytspotAPIClient.APIError.server(status: 401, body: "")), "Your sign-in expired. Sign in again to confirm your email.")
    }

    func testPasswordResetResponsesDecode() throws {
        let sent = try JSONDecoder().decode(NativePasswordResetCodeResponse.self, from: Data(#"{"challengeId":"chal_1","expiresInSecs":600,"resendInSecs":60}"#.utf8))
        XCTAssertEqual(sent, NativePasswordResetCodeResponse(challengeId: "chal_1", expiresInSecs: 600, resendInSecs: 60))
        // A reset signs the member in with the same shape as auth.login.
        let signedIn = try JSONDecoder().decode(NativeAuthResponse.self, from: Data(#"{"token":"t","user":{"id":"u1","email":"a@b.co","name":"Ama"},"emailVerified":true,"deletionCancelled":false}"#.utf8))
        XCTAssertEqual(signedIn.emailVerified, true)
        XCTAssertEqual(signedIn.deletionCancelled, false)
    }

    func testPasswordResetMatchesTheServerRules() {
        XCTAssertEqual(NativeEmailVerificationContract.newPasswordMinimum, 8)
        XCTAssertEqual(NativeEmailVerificationContract.requestPasswordResetRoute, "auth.requestPasswordReset")
        XCTAssertEqual(NativeEmailVerificationContract.resetPasswordRoute, "auth.resetPassword")
    }

    func testPasswordResetErrorsReadAsPlainCopy() {
        let fallback = "We couldn't reset your password. Please try again."
        let wrong = BytspotAPIClient.APIError.server(status: 400, body: #"{"error":{"message":"That code isn't right. Check the email and try again."}}"#)
        XCTAssertEqual(NativeAuthDataAPI.emailCodeMessage(for: wrong, fallback: fallback), "That code isn't right. Check the email and try again.")
        let validation = BytspotAPIClient.APIError.server(status: 400, body: #"{"error":{"message":"[{\"code\":\"too_small\"}]"}}"#)
        XCTAssertEqual(NativeAuthDataAPI.emailCodeMessage(for: validation, fallback: fallback), fallback)
        let limited = BytspotAPIClient.APIError.server(status: 429, body: #"{"error":{"message":"Too many attempts. Try again later."}}"#)
        XCTAssertEqual(NativeAuthDataAPI.emailCodeMessage(for: limited, fallback: fallback), "Too many attempts. Wait a moment and try again.")
    }

    private func sessionJWT(issuedAt: Date, expiresAt: Date) -> String {
        let payload = try! JSONSerialization.data(withJSONObject: ["userId": "u1", "iat": Int(issuedAt.timeIntervalSince1970), "exp": Int(expiresAt.timeIntervalSince1970)])
        let body = payload.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "eyJhbGciOiJIUzI1NiJ9.\(body).signature"
    }

    @MainActor
    private func renewalStore(accessToken: String?, refreshToken: String?) -> BytspotSessionStore {
        let store = BytspotSessionStore(account: "native_session_renewal_\(UUID().uuidString)", service: "com.bytspot.session-renewal-tests")
        if let accessToken { store.updateSession(token: accessToken, userID: "u1", refreshToken: refreshToken) }
        return store
    }

    func testSessionTokenClaimsReadIssuedAtAndExpiry() {
        let issued = Date(timeIntervalSince1970: 1_790_000_000)
        let claims = NativeSessionRenewalContract.claims(of: sessionJWT(issuedAt: issued, expiresAt: issued.addingTimeInterval(7 * 86_400)))
        XCTAssertEqual(claims.issuedAt, issued)
        XCTAssertEqual(claims.expiresAt, issued.addingTimeInterval(7 * 86_400))
        // Not a JWT: nothing to time renewal by.
        XCTAssertEqual(NativeSessionRenewalContract.claims(of: "guest_session"), NativeSessionRenewalContract.Claims())
    }

    func testAuthResponseDecodesTheRefreshToken() throws {
        let signedIn = try JSONDecoder().decode(NativeAuthResponse.self, from: Data(#"{"token":"t","refreshToken":"r","user":{"id":"u1"}}"#.utf8))
        XCTAssertEqual(signedIn.refreshToken, "r")
        let older = try JSONDecoder().decode(NativeAuthResponse.self, from: Data(#"{"token":"t","user":{"id":"u1"}}"#.utf8))
        XCTAssertNil(older.refreshToken)
        let renewed = try JSONDecoder().decode(NativeSessionRefreshResponse.self, from: Data(#"{"token":"t2","refreshToken":"r2"}"#.utf8))
        XCTAssertEqual(renewed, NativeSessionRefreshResponse(token: "t2", refreshToken: "r2"))
    }

    func testBearerTokenIsReadFromTheRequest() throws {
        let signedIn = try BytspotAPIClient(tokenProvider: { "abc" }).makeRequest(path: "/trpc/auth.me")
        XCTAssertEqual(BytspotAPIClient.bearerToken(in: signedIn), "abc")
        XCTAssertNil(BytspotAPIClient.bearerToken(in: try BytspotAPIClient().makeRequest(path: "/trpc/auth.login")))
    }

    @MainActor
    func testRenewalStoresTheNewPairForTheSameAccount() async {
        let now = Date()
        let old = sessionJWT(issuedAt: now.addingTimeInterval(-3 * 86_400), expiresAt: now.addingTimeInterval(4 * 86_400))
        let store = renewalStore(accessToken: old, refreshToken: "r1")
        defer { store.updateToken(nil) }
        let renewer = NativeSessionRenewer()
        renewer.sessionStore = store
        renewer.refresh = { presented in
            XCTAssertEqual(presented, "r1")
            return NativeSessionRefreshResponse(token: "new-access", refreshToken: "r2")
        }

        let retryWith = await renewer.renew(refusedToken: old, now: now)

        XCTAssertEqual(retryWith, "new-access")
        XCTAssertEqual(store.token, "new-access")
        XCTAssertEqual(store.refreshToken, "r2")
        XCTAssertEqual(store.authenticatedUserID, "u1")
        XCTAssertFalse(store.signInAgainRequired)
    }

    @MainActor
    func testARefusedRenewalEndsTheSessionWithOnePrompt() async {
        let now = Date()
        let old = sessionJWT(issuedAt: now.addingTimeInterval(-8 * 86_400), expiresAt: now.addingTimeInterval(-86_400))
        let store = renewalStore(accessToken: old, refreshToken: "r1")
        let renewer = NativeSessionRenewer()
        renewer.sessionStore = store
        renewer.refresh = { _ in throw BytspotAPIClient.APIError.server(status: 401, body: "") }

        let retryWith = await renewer.renew(refusedToken: old, now: now)
        XCTAssertNil(retryWith)
        XCTAssertFalse(store.isAuthenticated)
        XCTAssertNil(store.refreshToken)
        XCTAssertTrue(store.signInAgainRequired)
        store.acknowledgeSignInAgain()
        XCTAssertFalse(store.signInAgainRequired)
    }

    @MainActor
    func testATransientRenewalFailureKeepsTheSession() async {
        let now = Date()
        let old = sessionJWT(issuedAt: now.addingTimeInterval(-3 * 86_400), expiresAt: now.addingTimeInterval(4 * 86_400))
        let store = renewalStore(accessToken: old, refreshToken: "r1")
        defer { store.updateToken(nil) }
        let renewer = NativeSessionRenewer()
        renewer.sessionStore = store
        renewer.refresh = { _ in throw URLError(.notConnectedToInternet) }

        let retryWith = await renewer.renew(refusedToken: old, now: now)
        XCTAssertNil(retryWith)
        XCTAssertEqual(store.token, old)
        XCTAssertEqual(store.refreshToken, "r1")
        XCTAssertFalse(store.signInAgainRequired)
    }

    @MainActor
    func testConcurrentRefusalsSpendTheRefreshTokenOnce() async {
        // A refresh token is single use; spending it twice would revoke the sign-in.
        let now = Date()
        let old = sessionJWT(issuedAt: now.addingTimeInterval(-3 * 86_400), expiresAt: now.addingTimeInterval(4 * 86_400))
        let store = renewalStore(accessToken: old, refreshToken: "r1")
        defer { store.updateToken(nil) }
        let renewer = NativeSessionRenewer()
        renewer.sessionStore = store
        var calls = 0
        renewer.refresh = { _ in
            calls += 1
            try await Task.sleep(nanoseconds: 50_000_000)
            return NativeSessionRefreshResponse(token: "new-access", refreshToken: "r2")
        }

        async let first = renewer.renew(refusedToken: old, now: now)
        async let second = renewer.renew(refusedToken: old, now: now)
        let results = await [first, second]

        XCTAssertEqual(results, ["new-access", "new-access"])
        XCTAssertEqual(calls, 1)
    }

    @MainActor
    func testAFreshTokenThatIsRefusedIsNotRenewed() async {
        let now = Date()
        let fresh = sessionJWT(issuedAt: now.addingTimeInterval(-10), expiresAt: now.addingTimeInterval(7 * 86_400))
        let store = renewalStore(accessToken: fresh, refreshToken: "r1")
        defer { store.updateToken(nil) }
        let renewer = NativeSessionRenewer()
        renewer.sessionStore = store
        renewer.refresh = { _ in XCTFail("a refusal of a brand-new token is not about its age"); throw URLError(.cancelled) }

        let retryWith = await renewer.renew(refusedToken: fresh, now: now)
        XCTAssertNil(retryWith)
        XCTAssertEqual(store.token, fresh)
    }

    @MainActor
    func testASessionFromBeforeRefreshTokensEndsOnlyOnceItHasLapsed() async {
        let now = Date()
        let live = sessionJWT(issuedAt: now.addingTimeInterval(-3 * 86_400), expiresAt: now.addingTimeInterval(4 * 86_400))
        let store = renewalStore(accessToken: live, refreshToken: nil)
        let renewer = NativeSessionRenewer()
        renewer.sessionStore = store

        // Some other 401 on a token with time left: left to the screen.
        let retryLive = await renewer.renew(refusedToken: live, now: now)
        XCTAssertNil(retryLive)
        XCTAssertTrue(store.isAuthenticated)
        XCTAssertFalse(store.signInAgainRequired)

        let lapsed = sessionJWT(issuedAt: now.addingTimeInterval(-8 * 86_400), expiresAt: now.addingTimeInterval(-60))
        store.updateSession(token: lapsed, userID: "u1")
        let retryLapsed = await renewer.renew(refusedToken: lapsed, now: now)
        XCTAssertNil(retryLapsed)
        XCTAssertFalse(store.isAuthenticated)
        XCTAssertTrue(store.signInAgainRequired)
    }

    @MainActor
    func testRenewalRunsAheadOfExpiryOnlyWhenItIsClose() async {
        let now = Date()
        let distant = sessionJWT(issuedAt: now.addingTimeInterval(-86_400), expiresAt: now.addingTimeInterval(6 * 86_400))
        let store = renewalStore(accessToken: distant, refreshToken: "r1")
        defer { store.updateToken(nil) }
        let renewer = NativeSessionRenewer()
        renewer.sessionStore = store
        var calls = 0
        renewer.refresh = { _ in calls += 1; return NativeSessionRefreshResponse(token: "new-access", refreshToken: "r2") }

        await renewer.renewIfExpiringSoon(now: now)
        XCTAssertEqual(calls, 0)

        let close = sessionJWT(issuedAt: now.addingTimeInterval(-6 * 86_400), expiresAt: now.addingTimeInterval(86_400))
        store.updateSession(token: close, userID: "u1", refreshToken: "r1")
        await renewer.renewIfExpiringSoon(now: now)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(store.token, "new-access")
    }

    @MainActor
    func testSigningOutForgetsTheRefreshToken() {
        let store = renewalStore(accessToken: "access", refreshToken: "r1")
        XCTAssertEqual(store.refreshToken, "r1")
        store.updateToken(nil)
        XCTAssertNil(store.refreshToken)
        XCTAssertFalse(store.signInAgainRequired)
    }

    func testDeletionPurgesCachedProfileAndVehicleValuesButKeepsDeviceSettings() {
        let defaults = UserDefaults(suiteName: "bytspot.deletion.purge.tests")!
        defaults.removePersistentDomain(forName: "bytspot.deletion.purge.tests")
        defaults.set("Ama Boateng", forKey: "bytspot_profile_display_name")
        defaults.set("ama@example.com", forKey: "bytspot_profile_email")
        defaults.set("BYT-424", forKey: "bytspot_vehicle_plate_hint")
        defaults.set(true, forKey: "bytspot_vibe_learning_enabled")
        defaults.set("dark", forKey: "bytspot_native_appearance_mode")
        defaults.set("token", forKey: "bytspot_apns_device_token")
        defaults.set("unrelated", forKey: "some_other_app_key")

        NativeAccountLocalData.purge(defaults)

        // Account-derived values must not survive a deletion, including on a
        // shared device where the next person can open Profile.
        XCTAssertNil(defaults.string(forKey: "bytspot_profile_display_name"))
        XCTAssertNil(defaults.string(forKey: "bytspot_profile_email"))
        XCTAssertNil(defaults.string(forKey: "bytspot_vehicle_plate_hint"))
        XCTAssertNil(defaults.object(forKey: "bytspot_vibe_learning_enabled"))
        // Device-scoped settings are not the member's data.
        XCTAssertEqual(defaults.string(forKey: "bytspot_native_appearance_mode"), "dark")
        XCTAssertEqual(defaults.string(forKey: "bytspot_apns_device_token"), "token")
        XCTAssertEqual(defaults.string(forKey: "some_other_app_key"), "unrelated")
        defaults.removePersistentDomain(forName: "bytspot.deletion.purge.tests")
    }

    func testAccountScopedKeyClassificationFailsTowardsDeleting() {
        // An account-scoped key added later is purged without anyone
        // remembering to list it.
        XCTAssertTrue(NativeAccountLocalData.isAccountScoped("bytspot_some_future_member_field"))
        XCTAssertFalse(NativeAccountLocalData.isAccountScoped("bytspot_native_appearance_mode"))
        XCTAssertFalse(NativeAccountLocalData.isAccountScoped("bytspot_debug_party_publish_failure_stage"))
        XCTAssertFalse(NativeAccountLocalData.isAccountScoped("unrelated_key"))
    }

    func testRestoredBannerIsScopedToTheAccountThatWasRestored() {
        NativeSignedInIdentity.recordRestoration(true, userID: "usr_ama")
        // A different member signing in on a shared device must not be told
        // someone else's deletion was cancelled.
        XCTAssertFalse(NativeSignedInIdentity.consumeAccountRestored(userID: "usr_kwame"))
        // The stale marker is discarded rather than left to fire later.
        XCTAssertFalse(NativeSignedInIdentity.consumeAccountRestored(userID: "usr_ama"))

        NativeSignedInIdentity.recordRestoration(true, userID: "usr_ama")
        XCTAssertTrue(NativeSignedInIdentity.consumeAccountRestored(userID: "usr_ama"))
        XCTAssertFalse(NativeSignedInIdentity.consumeAccountRestored(userID: "usr_ama"), "the banner is one-shot")
    }

    func testAccountNameRefreshUpdatesTheHeaderWithoutAnnouncingASignIn() {
        NativeSignedInIdentity.clear()
        defer { NativeSignedInIdentity.clear() }
        NativeSignedInIdentity.refresh(displayName: "  Ama Boateng ")
        XCTAssertEqual(NativeSignedInIdentity.displayName, "Ama Boateng")
        XCTAssertFalse(NativeSignedInIdentity.consumePendingWelcome(), "a profile refresh is not a sign-in")
        NativeSignedInIdentity.refresh(displayName: "   ")
        NativeSignedInIdentity.refresh(displayName: nil)
        XCTAssertEqual(NativeSignedInIdentity.displayName, "Ama Boateng", "an account without a name never erases the one shown")
    }

    func testANamelessAccountIsAskedOncePerAccountOnThisDevice() {
        NativeSignedInIdentity.clear()
        defer { NativeSignedInIdentity.clear() }
        XCTAssertTrue(NativeSignedInIdentity.shouldPromptForName(profileName: nil, userID: "usr_ama"))
        XCTAssertTrue(NativeSignedInIdentity.shouldPromptForName(profileName: "  ", userID: "usr_ama"))
        XCTAssertFalse(NativeSignedInIdentity.shouldPromptForName(profileName: "Ama", userID: "usr_ama"))
        XCTAssertFalse(NativeSignedInIdentity.shouldPromptForName(profileName: nil, userID: nil))

        NativeSignedInIdentity.dismissNamePrompt(userID: "usr_ama")
        XCTAssertFalse(NativeSignedInIdentity.shouldPromptForName(profileName: nil, userID: "usr_ama"))
        // "Not now" on a shared device belongs to the account that said it.
        XCTAssertTrue(NativeSignedInIdentity.shouldPromptForName(profileName: nil, userID: "usr_kwame"))
        NativeSignedInIdentity.clear()
        XCTAssertTrue(NativeSignedInIdentity.shouldPromptForName(profileName: nil, userID: "usr_ama"), "signing out resets the choice")
    }

    func testAFriendIsAddedByAccountIDWithoutACircle() {
        XCTAssertTrue(NativeNetworkFriendPolicy.canAddFriend(relationship: nil))
        XCTAssertTrue(NativeNetworkFriendPolicy.canAddFriend(relationship: "suggested"))
        for settled in ["connected", "invite_sent", "invite_received"] {
            XCTAssertFalse(NativeNetworkFriendPolicy.canAddFriend(relationship: settled), settled)
        }
        XCTAssertEqual(NativeNetworkFriendPolicy.addFriendTitle(relationship: "suggested"), "Add friend")
        XCTAssertEqual(NativeNetworkFriendPolicy.addFriendTitle(relationship: "connected"), "Connected")

        XCTAssertEqual(NativeNetworkFriendPolicy.cleanID("  cmh3x9k2p0001  ", ownID: "usr_ama"), "cmh3x9k2p0001")
        XCTAssertNil(NativeNetworkFriendPolicy.cleanID("usr_ama", ownID: " usr_ama "), "you can't add yourself")
        XCTAssertNil(NativeNetworkFriendPolicy.cleanID("", ownID: nil))
        XCTAssertNil(NativeNetworkFriendPolicy.cleanID("ama@example.com", ownID: nil), "an email is not an account ID")
        XCTAssertNil(NativeNetworkFriendPolicy.cleanID("a/b", ownID: nil))

        let missing = BytspotAPIClient.APIError.server(status: 404, body: #"{"error":{"message":"That member was not found.","data":{"code":"NOT_FOUND"}}}"#)
        XCTAssertEqual(NativeNetworkFriendPolicy.failureMessage(missing), "No Bytspot member has that code. Check it and try again.")
        XCTAssertEqual(NativeNetworkFriendPolicy.failureMessage(URLError(.notConnectedToInternet)), "Couldn't reach Bytspot. Try again.")
    }

    func testAFriendIsAddedByInviteCodeInAnyLetterCase() {
        let target = { (raw: String) in NativeNetworkFriendPolicy.target(raw, ownCode: "MYCDE2", ownID: "usr_ama") }
        XCTAssertEqual(target(" ama7k2 "), .code("AMA7K2"))
        XCTAssertNil(target("mycde2"), "you can't add yourself")
        XCTAssertNil(target("ama7"), "an unfinished code is not an account ID")
        XCTAssertNil(target("AMA0K1"), "codes never use 0 or 1")
        XCTAssertNil(target(""))
        // IDs shared from an older version of the app still work.
        XCTAssertEqual(target("cmh3x9k2p0001"), .account("cmh3x9k2p0001"))
        XCTAssertNil(target("usr_ama"))
        XCTAssertEqual(NativeFriendTarget.code("AMA7K2").type, "inviteCode")
        XCTAssertEqual(NativeFriendTarget.account("cmh3x9k2p0001").type, "user")
    }

    func testAnAnsweredFriendRequestSaysWhatHappened() {
        func message(_ status: String) -> String {
            NativeNetworkFriendPolicy.sentMessage(for: NativeSocialInvitation(id: "i", direction: "outgoing", status: status, personID: "p", personName: "Kofi"))
        }
        XCTAssertEqual(message("pending"), "Friend request sent to Kofi.")
        XCTAssertEqual(message("accepted"), "You're already connected with Kofi.")
        XCTAssertTrue(message("declined").contains("wasn't sent"))
    }

    func testFriendsAndWaitingRequestsComeFromTheServerRows() {
        let friends = NativeFriendSuggestion.friends(from: ["friends": [["userId": "2", "name": "Nia"], ["userId": "1", "name": "ama"], ["name": "No id"]]])
        XCTAssertEqual(friends.map(\.name), ["ama", "Nia"])
        XCTAssertTrue(friends.allSatisfy { $0.relationshipStatus == "connected" })

        let row = { (id: String, direction: String, status: String) in
            NativeSocialInvitation(id: id, direction: direction, status: status, personID: id, personName: id)
        }
        let waiting = NativeSocialInvitation.awaitingAnswer([row("a", "incoming", "pending"), row("b", "outgoing", "pending"), row("c", "incoming", "accepted")])
        XCTAssertEqual(waiting.map(\.id), ["a"])
    }

    func testNetworkSaysWhyContactsFoundNobody() {
        XCTAssertEqual(NativeContactSyncNotice.notice(phase: .denied, matches: 0), .accessOff)
        XCTAssertEqual(NativeContactSyncNotice.notice(phase: .failed, matches: 3), .failed)
        XCTAssertEqual(NativeContactSyncNotice.notice(phase: .done, matches: 0), .nobodyFound)
        XCTAssertNil(NativeContactSyncNotice.notice(phase: .done, matches: 1))
        XCTAssertNil(NativeContactSyncNotice.notice(phase: .syncing, matches: 0))
    }

    @MainActor
    func testAFriendPushOpensNetwork() throws {
        for link in ["https://bytspot.app/profile/network", "bytspot://profile/network"] {
            let coordinator = NativeNavigationCoordinator()
            let url = try XCTUnwrap(NativePushURLPolicy.routeURL(from: ["url": link]))
            XCTAssertTrue(coordinator.handle(url: url), link)
            XCTAssertTrue(coordinator.networkRequested, link)
            XCTAssertNil(coordinator.requestedDestination, link)
        }
    }

    func testASignInThatDidNotRestoreClearsAnyStaleMarker() {
        NativeSignedInIdentity.recordRestoration(true, userID: "usr_ama")
        NativeSignedInIdentity.recordRestoration(false, userID: "usr_ama")
        XCTAssertFalse(NativeSignedInIdentity.consumeAccountRestored(userID: "usr_ama"))
    }

    func testProviderSignInCarriesTheRestoredFlag() throws {
        let restored = try JSONDecoder().decode(NativeAuthResponse.self, from: Data(#"{"token":"t","user":{"id":"u1"},"isNewUser":false,"deletionCancelled":true}"#.utf8))
        let result = NativeAuthAdapterResult(provider: .apple, token: "t", userID: "u1", displayName: "Ama", deletionCancelled: restored.deletionCancelled == true)
        XCTAssertTrue(result.deletionCancelled)
        // Apple and Google accounts get the same restoration notice as email.
        XCTAssertEqual(NativeAuthAdapterResult(provider: .google, token: "t", userID: "u1", displayName: nil).deletionCancelled, false)
    }

    func testAccountDeletionInputOmitsAnEmptyReason() {
        XCTAssertTrue(NativeProfileDataAPI.accountDeletionInput(reason: nil).isEmpty)
        XCTAssertTrue(NativeProfileDataAPI.accountDeletionInput(reason: "   ").isEmpty)
        XCTAssertEqual(NativeProfileDataAPI.accountDeletionInput(reason: "  moving city ") as? [String: String], ["reason": "moving city"])
    }

    func testAccountDeletionStatusDecodesTheGraceWindow() throws {
        let pending = try JSONDecoder().decode(NativeAccountDeletionStatus.self, from: Data(#"{"pendingDeletion":true,"purgeAfter":"2026-09-20T00:00:00.000Z","graceDays":30}"#.utf8))
        XCTAssertTrue(pending.pendingDeletion)
        XCTAssertEqual(pending.graceDays, 30)
        XCTAssertNotNil(pending.purgeDate)

        let inactive = try JSONDecoder().decode(NativeAccountDeletionStatus.self, from: Data(#"{"pendingDeletion":false,"purgeAfter":null,"graceDays":30}"#.utf8))
        XCTAssertFalse(inactive.pendingDeletion)
        XCTAssertNil(inactive.purgeDate)
    }

    func testDeletionCountdownRoundsUpSoAPartialDayIsNeverZero() {
        let now = Date()
        // Twelve hours left is still "1 day": rounding down would tell a member
        // they are out of time while they can still restore.
        XCTAssertEqual(NativeAccountDeletionFormat.daysRemaining(until: now.addingTimeInterval(12 * 3600), now: now), 1)
        XCTAssertEqual(NativeAccountDeletionFormat.daysRemaining(until: now.addingTimeInterval(30 * 86_400), now: now), 30)
        XCTAssertEqual(NativeAccountDeletionFormat.daysRemaining(until: now.addingTimeInterval(-3600), now: now), 0)
    }

    func testDeletionCountdownCopyMatchesTheRemainingWindow() {
        let now = Date()
        XCTAssertEqual(NativeAccountDeletionFormat.countdown(until: now.addingTimeInterval(5 * 86_400), now: now), "5 days left to restore your account.")
        XCTAssertEqual(NativeAccountDeletionFormat.countdown(until: now.addingTimeInterval(3600), now: now), "1 day left to restore your account.")
        XCTAssertEqual(NativeAccountDeletionFormat.countdown(until: now.addingTimeInterval(-60), now: now), "Your account is being deleted now.")
    }

    func testTRPCDecodeUnwrapsSuperjsonProfileEnvelope() throws {
        let envelope: [String: Any] = ["result": ["data": ["json": ["id": "user_1", "email": "member@example.com", "name": "Test Member", "phone": "+1 555 0100", "address": "Example City", "birthday": "1994-04-03"]]]]
        let record = try decode(NativeUserProfileRecord.self, from: envelope)
        XCTAssertEqual(record.email, "member@example.com")
        XCTAssertEqual(record.name, "Test Member")
    }

    func testTRPCDecodeUnwrapsVehicleArrayEnvelope() throws {
        let vehicle: [String: Any] = ["id": "veh_1", "type": "sedan", "make": "Tesla", "model": "Model 3", "year": 2026, "color": "Midnight Blue", "licensePlate": "BYT-424", "transmissionType": "automatic", "trunkCategory": "full"]
        let records = try decode([NativeVehicleRecord].self, from: ["result": ["data": ["json": [vehicle]]]])
        XCTAssertEqual(records.first?.title, "2026 Tesla Model 3")
        XCTAssertEqual(records.first?.licensePlate, "BYT-424")
    }

    func testMobilityRideDecodeNormalizesDriverAndPlateTemplate() throws {
        let ride: [String: Any] = [
            "id": "ride_1",
            "providerBookingId": "ELF-123",
            "status": "driver matching",
            "driver": ["name": "Kwame Mensah"],
            "vehicle": ["color": "Black", "makeModel": "Tesla Model Y", "licensePlate": "ATL-4821"],
            "tracking": ["url": "https://track.example/ELF-123"]
        ]
        let record = try decode(NativeMobilityRideRecord.self, from: ["result": ["data": ["json": ride]]])
        XCTAssertEqual(record.normalizedProviderReservationId, "ELF-123")
        XCTAssertEqual(record.normalizedStatus, "driver_matching")
        XCTAssertEqual(record.normalizedDriverName, "Kwame Mensah")
        XCTAssertEqual(record.normalizedPlateLabel, "ATL-4821")
        XCTAssertEqual(record.normalizedVehicleLine, "Black Tesla Model Y")
        XCTAssertEqual(record.normalizedTrackingURL?.absoluteString, "https://track.example/ELF-123")
    }

    func testTRPCDecodeUnwrapsPlainPaymentEnvelope() throws {
        let envelope: [String: Any] = ["result": ["data": ["id": "pm_1", "type": "card", "brand": "visa", "last4": "4242", "expiryMonth": "04", "expiryYear": "30", "isDefault": true]]]
        let record = try decode(NativePaymentMethodRecord.self, from: envelope)
        XCTAssertEqual(record.label, "Visa •••• 4242")
        XCTAssertEqual(record.detail, "04/30")
        XCTAssertTrue(record.isDefault)
    }

    func testPaymentSetupSessionAllowsOnlyApprovedSecureHosts() {
        XCTAssertEqual(NativePaymentSetupSession(url: "https://billing.stripe.com/p/session_123").safeSetupURLString, "https://billing.stripe.com/p/session_123")
        XCTAssertEqual(NativePaymentSetupSession(url: "https://bytspot.app/payments/setup").safeSetupURLString, "https://bytspot.app/payments/setup")
        XCTAssertNil(NativePaymentSetupSession(url: "javascript:alert(1)").safeSetupURLString)
        XCTAssertNil(NativePaymentSetupSession(url: "http://checkout.stripe.com/insecure").safeSetupURLString)
        XCTAssertNil(NativePaymentSetupSession(url: "https://stripe.evil.example/setup").safeSetupURLString)
    }

    func testNativePushTokenNormalizationAndRejection() {
        let uppercaseToken = String(repeating: "AB", count: 32)
        let normalizedToken = String(repeating: "ab", count: 32)
        XCTAssertEqual(NativePushService.normalizedToken(" \(uppercaseToken) "), normalizedToken)
        XCTAssertEqual(NativePushService.normalizedToken(Data(repeating: 0xAB, count: 32)), normalizedToken)
        XCTAssertNil(NativePushService.normalizedToken(""))
        XCTAssertNil(NativePushService.normalizedToken(String(repeating: "a", count: 63)))
        XCTAssertNil(NativePushService.normalizedToken(Data(repeating: 0xAB, count: 31)))
        XCTAssertNil(NativePushService.normalizedToken("aa bb"))
        XCTAssertNil(NativePushService.normalizedToken(String(repeating: "z", count: 64)))
    }

    @MainActor
    func testNativePushPayloadAcceptsOnlyBytspotRoutes() {
        let partyURL = NativePushURLPolicy.routeURL(from: ["deepLink": "bytspot://party/party_123"])
        XCTAssertEqual(partyURL?.absoluteString, "bytspot://party/party_123")
        XCTAssertEqual(NativePushURLPolicy.routeURL(from: ["url": "https://bytspot.app/party/party_123"])?.host, "bytspot.app")
        let navigation = NativeNavigationCoordinator()
        XCTAssertTrue(navigation.handle(url: try! XCTUnwrap(partyURL)))
        XCTAssertEqual(navigation.requestedDestination?.id, "party-party_123")
        XCTAssertNil(NativePushURLPolicy.routeURL(from: ["url": "https://app.bytspot.app/party/party_123"]))
        XCTAssertNil(NativePushURLPolicy.routeURL(from: ["url": "https://bytspot.app.evil.example/party/party_123"]))
        XCTAssertNil(NativePushURLPolicy.routeURL(from: ["url": "http://bytspot.app/party/party_123"]))
        XCTAssertNil(NativePushURLPolicy.routeURL(from: ["url": "bytspot://evil/redirect"]))
        XCTAssertNil(NativePushURLPolicy.routeURL(from: ["redirect": "bytspot://party/party_123"]))
    }

    func testNativePushRegistrationInputMatchesProductionContract() throws {
        XCTAssertEqual(NativePushDeviceAPI.registerPath, "/trpc/push.registerIosDevice")
        XCTAssertEqual(NativePushDeviceAPI.unregisterPath, "/trpc/push.unregisterIosDevice")
        let uppercaseToken = String(repeating: "AB", count: 32)
        let normalizedToken = String(repeating: "ab", count: 32)
        let registration = try XCTUnwrap(NativePushDeviceRegistration.production(token: uppercaseToken))
        XCTAssertEqual(registration.input["token"] as? String, normalizedToken)
        XCTAssertEqual(registration.input["environment"] as? String, "production")
        XCTAssertEqual(registration.input["bundleId"] as? String, "com.bytspot.app")

        let body = try BytspotAPIClient.trpcMutationBody(registration.input)
        let input = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(input["environment"] as? String, "production")
    }

    func testTRPCDecodeUnwrapsNotificationPreferenceEnvelope() throws {
        let prefs: [String: Any] = ["push": ["reservations": true, "promotions": true, "reminders": true, "insider": true, "nearby": false], "email": ["reservations": true, "promotions": false, "newsletter": true, "receipts": true], "sms": ["reservations": true, "reminders": true, "emergencies": true]]
        let record = try decode(NativeNotificationPreferences.self, from: ["result": ["data": ["json": prefs]]])
        XCTAssertEqual(record, .webDefaults)
        XCTAssertFalse(record.push.nearby)
        XCTAssertFalse(record.push.vibe)
        XCTAssertTrue(record.push.reservations)
        XCTAssertTrue(record.push.promotions)
        XCTAssertTrue(record.push.reminders)
        XCTAssertTrue(record.push.insider)
        XCTAssertFalse(record.email.promotions)
    }

    func testVibeMatchPreferenceStaysOffUnlessTheMemberTurnsItOn() throws {
        let legacy: [String: Any] = [
            "push": ["reservations": true, "promotions": true, "reminders": true, "insider": true, "nearby": false, "party": true] as [String: Any],
            "email": ["reservations": true, "promotions": false, "newsletter": true, "receipts": true] as [String: Any],
            "sms": ["reservations": true, "reminders": true, "emergencies": true] as [String: Any]
        ]
        let missing = try decode(NativeNotificationPreferences.self, from: ["result": ["data": ["json": legacy]]])
        XCTAssertEqual(missing, .webDefaults, "A row saved before push.vibe existed stays off, and party is left to the server")
        XCTAssertFalse(missing.push.vibe)

        var nonBoolean = legacy
        var push = nonBoolean["push"] as! [String: Any]
        push["vibe"] = "yes"
        nonBoolean["push"] = push
        XCTAssertFalse(try decode(NativeNotificationPreferences.self, from: ["result": ["data": ["json": nonBoolean]]]).push.vibe)

        push["vibe"] = true
        nonBoolean["push"] = push
        let optedIn = try decode(NativeNotificationPreferences.self, from: ["result": ["data": ["json": nonBoolean]]])
        XCTAssertTrue(optedIn.push.vibe)
        XCTAssertFalse(optedIn.push.nearby, "Turning vibe matches on does not change the other push defaults")

        let saved = NativeProfileDataAPI.notificationInput(optedIn)
        let savedPush = try XCTUnwrap(saved["push"] as? [String: Bool])
        XCTAssertEqual(savedPush["vibe"], true)
        XCTAssertNil(savedPush["party"], "An update omits party so a stored party choice is kept")
        XCTAssertEqual(savedPush["reservations"], true)
        XCTAssertEqual(savedPush["nearby"], false)
    }

    func testFiveNotificationSwitchesWriteTheKeptKeysAndForceTheRemovedOnes() {
        let server = NativeNotificationPreferences.webDefaults
        let shown = NativeNotificationSettingsMapping.switches(from: server)
        XCTAssertEqual(shown, .init(bookings: true, reminders: true, vibeMatches: false, emailsFromBytspot: false, textAlerts: true))
        let saved = NativeNotificationSettingsMapping.preferences(from: shown)
        XCTAssertFalse(saved.push.promotions, "Promotions & Deals is removed and must not stay on")
        XCTAssertFalse(saved.push.insider)
        XCTAssertFalse(saved.push.nearby)
        XCTAssertTrue(saved.email.reservations)
        XCTAssertTrue(saved.email.receipts)
        XCTAssertFalse(saved.email.promotions)
        XCTAssertFalse(saved.email.newsletter)
        XCTAssertEqual(saved.push.reservations, true)
        XCTAssertEqual(saved.push.reminders, true)
        XCTAssertFalse(saved.push.vibe)

        var mixed = server
        mixed.email.promotions = true
        mixed.email.newsletter = false
        mixed.sms.reminders = false
        XCTAssertFalse(NativeNotificationSettingsMapping.switches(from: mixed).emailsFromBytspot)
        XCTAssertFalse(NativeNotificationSettingsMapping.switches(from: mixed).textAlerts)
        var emailsOn = server
        emailsOn.email.promotions = true
        emailsOn.email.newsletter = true
        let both = NativeNotificationSettingsMapping.preferences(from: NativeNotificationSettingsMapping.switches(from: emailsOn))
        XCTAssertTrue(both.email.promotions)
        XCTAssertTrue(both.email.newsletter)
        XCTAssertTrue(both.email.reservations)
        XCTAssertTrue(both.email.receipts)
    }

    func testTRPCDecodeUnwrapsUserPreferenceEnvelope() throws {
        let prefs: [String: Any] = ["vibes": ["drinks"], "parking": ["covered": true, "evCharging": true, "security": "premium"]]
        let record = try decode(NativeUserPreferencesRecord.self, from: ["result": ["data": ["json": prefs]]])
        XCTAssertEqual(record.vibes, ["drinks"])
        XCTAssertEqual(record.parking?.covered, true)
        XCTAssertEqual(record.parking?.security, "premium")
    }

    func testPreferenceMutationInputsMirrorReactContracts() throws {
        let notificationInput = NativeProfileDataAPI.notificationInput(.webDefaults)
        XCTAssertEqual((notificationInput["push"] as? [String: Bool])?["reservations"], true)
        XCTAssertEqual((notificationInput["push"] as? [String: Bool])?["nearby"], false)
        XCTAssertEqual((notificationInput["push"] as? [String: Bool])?["vibe"], false)
        XCTAssertNil((notificationInput["push"] as? [String: Bool])?["party"])

        let mapped = NativeProfileDataAPI.notificationInput(NativeNotificationSettingsMapping.preferences(from: .localDefaults))
        let mappedPush = try XCTUnwrap(mapped["push"] as? [String: Bool])
        XCTAssertEqual(mappedPush["reservations"], true)
        XCTAssertEqual(mappedPush["reminders"], true)
        XCTAssertEqual(mappedPush["vibe"], false)
        XCTAssertEqual(mappedPush["promotions"], false)
        XCTAssertEqual(mappedPush["insider"], false)
        XCTAssertEqual(mappedPush["nearby"], false)
        XCTAssertNil(mappedPush["party"])
        let mappedEmail = try XCTUnwrap(mapped["email"] as? [String: Bool])
        XCTAssertEqual(mappedEmail["reservations"], true)
        XCTAssertEqual(mappedEmail["receipts"], true)
        XCTAssertEqual(mappedEmail["promotions"], false)
        XCTAssertEqual(mappedEmail["newsletter"], false)
        let mappedSMS = try XCTUnwrap(mapped["sms"] as? [String: Bool])
        XCTAssertEqual(mappedSMS, ["reservations": true, "reminders": true, "emergencies": true])
        XCTAssertEqual((notificationInput["email"] as? [String: Bool])?["promotions"], false)

        let parking = NativeUserPreferencesRecord.Parking(covered: true, evCharging: true, security: "premium")
        let userInput = NativeProfileDataAPI.userPreferencesInput(vibeToken: "drinks", parking: parking)
        XCTAssertEqual(userInput["vibes"] as? [String], ["drinks"])
        XCTAssertEqual((userInput["parking"] as? [String: Any])?["covered"] as? Bool, true)
        XCTAssertEqual((userInput["parking"] as? [String: Any])?["security"] as? String, "premium")
        XCTAssertNil(userInput["avoid"], "Vibe-only saves leave the saved filter alone")

        let filterInput = NativeProfileDataAPI.userPreferencesInput(filter: NativePreferenceFilter(avoid: ["bars", "busy"], priceCeiling: 2))
        XCTAssertEqual(filterInput["avoid"] as? [String], ["bars", "busy"])
        XCTAssertEqual(filterInput["priceCeiling"] as? Int, 2)
        let cleared = NativeProfileDataAPI.userPreferencesInput(filter: .empty)
        XCTAssertEqual(cleared["avoid"] as? [String], [])
        XCTAssertTrue(cleared["priceCeiling"] is NSNull, "A cleared ceiling is sent as null so the saved one is removed")
    }

    func testProfileSaveSendsClearedFieldsButNeverABlankName() {
        let input = NativeProfileDataAPI.profileInput(name: nil, phone: "", address: "Midtown", birthday: "")
        XCTAssertNil(input["name"])
        XCTAssertEqual(input["phone"] as? String, "")
        XCTAssertEqual(input["address"] as? String, "Midtown")
        XCTAssertEqual(input["birthday"] as? String, "")
        XCTAssertTrue(NativeProfileDataAPI.profileInput(name: nil, phone: nil, address: nil, birthday: nil).isEmpty,
                      "The name prompt saves the name alone")
    }

    func testAccountFilterWinsUnlessItIsEmptyAndTheIPhoneHasChoices() {
        let account = NativePreferenceFilter(avoid: ["bars"], priceCeiling: 2)
        let iPhone = NativePreferenceFilter(avoid: ["busy"], priceCeiling: 1)
        XCTAssertEqual(NativePreferenceFilterSync.loaded(account: account, iPhone: iPhone), account)
        XCTAssertEqual(NativePreferenceFilterSync.loaded(account: .empty, iPhone: iPhone), iPhone, "Choices made before signing in survive it")
        XCTAssertEqual(NativePreferenceFilterSync.loaded(account: .empty, iPhone: .empty), .empty)
        XCTAssertEqual(NativePreferenceFilterSync.comparable(NativePreferenceFilter(avoid: ["busy", "bars"], priceCeiling: 2)),
                       NativePreferenceFilterSync.comparable(NativePreferenceFilter(avoid: ["bars", "busy"], priceCeiling: 2)))
    }

    func testOnlyASignedInEditAgainstLoadedAccountValuesIsUnsaved() {
        XCTAssertFalse(NativeProfileUnsavedChanges.differs(2, from: 1, signedIn: false), "A guest's choices live on the iPhone")
        XCTAssertFalse(NativeProfileUnsavedChanges.differs(2, from: nil, signedIn: true), "Nothing to compare before the account loads")
        XCTAssertFalse(NativeProfileUnsavedChanges.differs(1, from: 1, signedIn: true))
        XCTAssertTrue(NativeProfileUnsavedChanges.differs(2, from: 1, signedIn: true))
    }

    @MainActor
    func testClosingWithUnsavedChangesSavesOrDiscardsThem() async {
        let unsaved = NativeProfileUnsavedChanges()
        var saves = 0
        var discards = 0
        var saveSucceeds = false
        unsaved.track(true, save: { saves += 1; return saveSucceeds }, discard: { discards += 1 })
        XCTAssertTrue(unsaved.hasChanges)
        let failed = await unsaved.saveChanges()
        XCTAssertFalse(failed, "A failed save keeps the panel open")
        saveSucceeds = true
        let saved = await unsaved.saveChanges()
        XCTAssertTrue(saved)
        XCTAssertEqual(saves, 2)
        unsaved.discardChanges()
        XCTAssertEqual(discards, 1)
        XCTAssertFalse(unsaved.hasChanges)
        let nothingToSave = await unsaved.saveChanges()
        XCTAssertTrue(nothingToSave)
        XCTAssertEqual(saves, 2)
    }

    func testRemindersAndParkingCopyDescribeWhatTheyDo() {
        XCTAssertFalse(NativeNotificationCopy.reminders.lowercased().contains("parking"))
        XCTAssertTrue(NativeNotificationCopy.reminders.contains("Plan"))
        XCTAssertTrue(NativeParkingPreferenceCopy.notice.contains("don't use these choices yet"))
    }

    func testPreferenceFilterKeepsKnownTagsAndAOneToFourCeiling() throws {
        let filter = NativePreferenceFilter(storedAvoid: " bars,loud,,busy,bars ", storedPriceCeiling: 3)
        XCTAssertEqual(filter.avoid, ["bars", "busy"])
        XCTAssertEqual(filter.priceCeiling, 3)
        XCTAssertEqual(NativePreferenceFilter.storedAvoid(filter.avoid), "bars,busy")
        XCTAssertNil(NativePreferenceFilter(storedAvoid: "", storedPriceCeiling: 0).priceCeiling, "0 means no ceiling")
        XCTAssertNil(NativePreferenceFilter(avoid: [], priceCeiling: 5).priceCeiling)
        XCTAssertTrue(NativePreferenceFilter(storedAvoid: "loud", storedPriceCeiling: 0).isEmpty)
        XCTAssertEqual(filter.input["avoid"] as? [String], ["bars", "busy"])
        XCTAssertEqual(filter.input["priceCeiling"] as? Int, 3)
        XCTAssertNil(NativePreferenceFilter(avoid: ["bars"], priceCeiling: nil).input["priceCeiling"])
        XCTAssertNotEqual(filter.requestKey, NativePreferenceFilter.empty.requestKey, "Changing the filter re-asks for Home picks")

        let noClubs = NativePreferenceFilter(avoid: ["nightclubs", "busy"], priceCeiling: 1)
        XCTAssertTrue(noClubs.leavesOut(category: "club", crowdLevel: nil))
        XCTAssertTrue(noClubs.leavesOut(category: "Nightlife", crowdLevel: 1))
        XCTAssertTrue(noClubs.leavesOut(category: "restaurant", crowdLevel: 3), "Busy uses the crowd reading")
        XCTAssertFalse(noClubs.leavesOut(category: "restaurant", crowdLevel: 2))
        XCTAssertFalse(NativePreferenceFilter(avoid: ["bars"], priceCeiling: nil).leavesOut(category: "barbecue", crowdLevel: nil), "Whole words only")
        XCTAssertTrue(NativePreferenceFilter(avoid: ["bars"], priceCeiling: nil).leavesOut(category: "cocktail_lounge", crowdLevel: nil))
        XCTAssertFalse(NativePreferenceFilter.empty.leavesOut(category: "club", crowdLevel: 4))

        let record = try decode(NativeUserPreferencesRecord.self, from: ["result": ["data": ["json": ["vibes": ["food"], "avoid": ["nightclubs"], "priceCeiling": 2]]]])
        XCTAssertEqual(record.avoid, ["nightclubs"])
        XCTAssertEqual(record.priceCeiling, 2)
        let older = try decode(NativeUserPreferencesRecord.self, from: ["result": ["data": ["json": ["vibes": ["food"]]]]])
        XCTAssertNil(older.avoid, "A server without the filter leaves the saved one on this iPhone alone")
    }

    func testNetworkUsesSocialCircleAndInvitationRoutes() throws {
        XCTAssertEqual(NativeLiveContentV2Contract.socialGroupsListRoute, "/trpc/social.groups.list")
        XCTAssertEqual(NativeLiveContentV2Contract.socialGroupsCreateRoute, "/trpc/social.groups.create")
        XCTAssertEqual(NativeLiveContentV2Contract.socialGroupsDeleteRoute, "/trpc/social.groups.delete")
        XCTAssertEqual(NativeLiveContentV2Contract.socialGroupsMembersAddRoute, "/trpc/social.groups.members.add")
        XCTAssertEqual(NativeLiveContentV2Contract.socialInvitesListRoute, "/trpc/social.invites.list")
        XCTAssertEqual(NativeLiveContentV2Contract.socialInvitesCreateRoute, "/trpc/social.invites.create")
        XCTAssertEqual(NativeLiveContentV2Contract.socialInvitesRespondRoute, "/trpc/social.invites.respond")
        XCTAssertEqual(NativeLiveContentV2Contract.socialInvitesCancelRoute, "/trpc/social.invites.cancel")
        XCTAssertEqual(NativeLiveContentV2Contract.partyDraftDeleteRoute, "/trpc/events.drafts.delete")
        XCTAssertEqual(NativeLiveContentV2Contract.socialPeopleMetOptInRoute, "/trpc/social.peopleMet.optIn")
        XCTAssertEqual(NativeLiveContentV2Contract.socialPeopleMetOptOutRoute, "/trpc/social.peopleMet.optOut")
        XCTAssertEqual(NativeLiveContentV2Contract.socialPeopleMetStatusRoute, "/trpc/social.peopleMet.status")
        XCTAssertEqual(NativeLiveContentV2Contract.socialPeopleMetListRoute, "/trpc/social.peopleMet.list")
        XCTAssertEqual(NativeProfileDataAPI.socialCircleListInput()["surface"] as? String, "network")

        let path = try BytspotAPIClient.trpcQueryPath(NativeLiveContentV2Contract.socialGroupsListRoute, input: NativeProfileDataAPI.socialCircleListInput())
        let components = URLComponents(string: path)
        let rawInput = try XCTUnwrap(components?.queryItems?.first(where: { $0.name == "input" })?.value)
        let data = try XCTUnwrap(rawInput.data(using: .utf8))
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(decoded["surface"] as? String, "network")
    }

    func testNetworkSwipePolicyOnlyEnablesRealDeleteCancelAndDismissPaths() {
        XCTAssertTrue(NativeNetworkSwipePolicy.canDeleteRoom())
        XCTAssertTrue(NativeNetworkSwipePolicy.canDeleteCircle(role: "owner"))
        XCTAssertFalse(NativeNetworkSwipePolicy.canDeleteCircle(role: "member"))
        XCTAssertFalse(NativeNetworkSwipePolicy.canDeleteCircle(role: "admin"))
        XCTAssertTrue(NativeNetworkSwipePolicy.canCancelInvitation(direction: "outgoing", status: "pending"))
        XCTAssertFalse(NativeNetworkSwipePolicy.canCancelInvitation(direction: "incoming", status: "pending"))
        XCTAssertFalse(NativeNetworkSwipePolicy.canCancelInvitation(direction: "outgoing", status: "accepted"))
        XCTAssertTrue(NativeNetworkSwipePolicy.canDismissContact())
        XCTAssertEqual(NativeNetworkDismissedContacts.storageKey(userID: "user-1"), "bytspot.network.dismissed-contacts.user-1")
        XCTAssertEqual(NativeNetworkDismissedContacts.storageKey(userID: "  "), "bytspot.network.dismissed-contacts.signed-out")
    }

    func testNetworkSwipeRevealRequiresAHorizontalThresholdAndDoesNotToggleOnSmallDrags() {
        XCTAssertFalse(NativeNetworkSwipeReveal.isRevealed(translation: -18, currentlyRevealed: false))
        XCTAssertTrue(NativeNetworkSwipeReveal.isRevealed(translation: -40, currentlyRevealed: false))
        XCTAssertTrue(NativeNetworkSwipeReveal.isRevealed(translation: 12, currentlyRevealed: true))
        XCTAssertFalse(NativeNetworkSwipeReveal.isRevealed(translation: 40, currentlyRevealed: true))
        XCTAssertEqual(NativeNetworkSwipeReveal.width, 84)
    }

    func testNetworkAuthenticationContinuationUsesTheStandardSignInIntent() {
        XCTAssertEqual(NativePostAuthIntent.network.rawValue, "network")
        XCTAssertEqual(NativePostAuthIntent.network.authMode, .login)
        XCTAssertEqual(NativePostAuthIntent.allCases.map(\.rawValue), ["explorePicks", "mapPicks", "savePicks", "network"])
    }

    func testSocialNormalizationSupportsCirclesAndInvitations() throws {
        let payload: [String: Any] = ["groups": [
            ["id": "circle-1", "name": "Trust Crew", "ownerUserId": "user-1", "memberCount": 12, "memberIDs": ["user-2", ["userId": "user-3"]], "role": "owner"],
            ["groupId": "circle-2", "title": "Family", "membersCount": "4"]
        ]]

        let groups = NativeSocialCircle.normalizeSocialCircles(payload)

        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.first?.id, "circle-1")
        XCTAssertEqual(groups.first?.name, "Trust Crew")
        XCTAssertEqual(groups.first?.memberCount, 12)
        XCTAssertEqual(groups.first?.memberIDs, ["user-2", "user-3"])
        XCTAssertEqual(groups.last?.id, "circle-2")
        XCTAssertEqual(groups.last?.name, "Family")
        XCTAssertEqual(groups.last?.memberCount, 4)

        let invites = NativeSocialInvitation.normalizeList(["invitations": [
            ["inviteId": "invite-in", "incoming": true, "status": "pending", "sender": ["id": "sender-1", "displayName": "Ama"], "groupId": "circle-1", "groupName": "Trust Crew"],
            ["id": "invite-out", "direction": "OUTGOING", "status": "ACCEPTED", "recipient": ["userId": "recipient-1", "name": "Kojo"], "circle": ["id": "circle-2", "name": "Family"]]
        ]])
        XCTAssertEqual(invites.map(\.direction), ["incoming", "outgoing"])
        XCTAssertEqual(invites.first?.personName, "Ama")
        XCTAssertEqual(invites.first?.circleID, "circle-1")
        XCTAssertEqual(invites.last?.status, "accepted")
        XCTAssertEqual(invites.last?.circleName, "Family")
    }

    func testPeopleMetNormalizationFailsClosedAndSupportsInviteStatus() {
        let people = NativePeopleMetPerson.normalizeList(["people": [
            ["userId": "user-1", "name": "Ama", "inviteStatus": "PENDING"],
            ["id": "user-2", "displayName": "Kojo"],
            ["name": "No ID row must be dropped"],
            ["userId": "   "]
        ]])

        XCTAssertEqual(people.map(\.userId), ["user-1", "user-2"])
        XCTAssertEqual(people.first?.inviteStatus, "pending")
        XCTAssertEqual(people.first?.inviteStatusLabel, "Invite sent")
        XCTAssertFalse(people.first?.canSendInvite ?? true)
        XCTAssertEqual(people.last?.name, "Kojo")
        XCTAssertNil(people.last?.inviteStatus)
        XCTAssertTrue(people.last?.canSendInvite ?? false)
        XCTAssertEqual(people.last?.inviteStatusLabel, "Met at this party")

        XCTAssertTrue(NativePeopleMetPerson.normalizeList(["unexpected": "shape"]).isEmpty)
    }

    func testPeopleMetOptInStatusDecodesConsentFirst() {
        XCTAssertTrue(NativePeopleMetPerson.normalizeOptInStatus(["optedIn": true]))
        XCTAssertFalse(NativePeopleMetPerson.normalizeOptInStatus(["optedIn": false]))
        XCTAssertFalse(NativePeopleMetPerson.normalizeOptInStatus([:]))
        XCTAssertFalse(NativePeopleMetPerson.normalizeOptInStatus("not a dictionary"))

        XCTAssertEqual(NativePeopleMetPerson.normalizedPartyID("  party-1  "), "party-1")
        XCTAssertNil(NativePeopleMetPerson.normalizedPartyID("   "))
        XCTAssertEqual(NativePeopleMetPerson.normalizedPartyID("https://bytspot.app/party/party-9"), "party-9")
        XCTAssertEqual(NativePeopleMetPerson.normalizedPartyID("https://www.bytspot.com/party/party-9"), "party-9")
        XCTAssertNil(NativePeopleMetPerson.normalizedPartyID("https://evil.example/party/party-9"))
        XCTAssertNil(NativePeopleMetPerson.normalizedPartyID("https://bytspot.app/other/party-9"))
    }

    func testPassportShowsTheMembershipTierLabelOnlyForSignedInMembers() {
        XCTAssertEqual(NativeProfileWireframeGuard.membershipTierLabels, ["Black", "Platinum", "Green"])
        XCTAssertEqual(NativeProfileWireframeGuard.passportTierLabel(isAuthenticated: true, tier: .green), "Green")
        XCTAssertEqual(NativeProfileWireframeGuard.passportTierLabel(isAuthenticated: true, tier: .platinum), "Platinum")
        XCTAssertEqual(NativeProfileWireframeGuard.passportTierLabel(isAuthenticated: true, tier: .black), "Black")
        // A guest holds no membership, so no tier may be implied for them.
        for tier in BytspotTier.allCases {
            XCTAssertNil(NativeProfileWireframeGuard.passportTierLabel(isAuthenticated: false, tier: tier))
        }
    }

    func testPassportCarriesExactlyOneStatusChip() {
        // The tier replaces the old "Signed in" chip rather than stacking beside it.
        XCTAssertEqual(NativeProfileWireframeGuard.passportStatusChip(isAuthenticated: true, tier: .green), "Green")
        XCTAssertEqual(NativeProfileWireframeGuard.passportStatusChip(isAuthenticated: true, tier: .platinum), "Platinum")
        XCTAssertEqual(NativeProfileWireframeGuard.passportStatusChip(isAuthenticated: true, tier: .black), "Black")
        XCTAssertEqual(NativeProfileWireframeGuard.passportStatusChip(isAuthenticated: false, tier: .green), "Guest")
        XCTAssertFalse(NativeProfileWireframeGuard.membershipTierLabels.contains("Signed in"))
    }

    func testHomeHeaderPresenceStatesItsScopeAndWithholdsWhatItCannotKnow() {
        // The home count is the area, so who a member knows never renders here;
        // that belongs on their profile next to connections.
        XCTAssertNil(NativePresenceSummary(scope: "circle", count: 3, windowMs: nil, area: nil).chipLabel)
        // Area counts state both the place and the window. A cell we have no
        // catalog for is still counted, but it is not ours to name.
        XCTAssertEqual(NativePresenceSummary(scope: "area", count: 42, windowMs: 86400000, area: "Midtown").chipLabel, "42 in Midtown today")
        XCTAssertEqual(NativePresenceSummary(scope: "area", count: 42, windowMs: 86400000, area: nil).chipLabel, "42 in your area today")
        // Accounts are a different claim and say so.
        XCTAssertEqual(NativePresenceSummary(scope: "members", count: 64, windowMs: nil, area: nil).chipLabel, "64 on Bytspot")
        XCTAssertEqual(NativePresenceSummary(scope: "members", count: 1, windowMs: nil, area: nil).chipLabel, "1 on Bytspot")
        // A signup total must not claim presence, by word or by glyph.
        XCTAssertFalse(NativePresenceSummary(scope: "members", count: 64, windowMs: nil, area: nil).showsPresenceGlyphs)
        XCTAssertTrue(NativePresenceSummary(scope: "area", count: 42, windowMs: 86400000, area: "Midtown").showsPresenceGlyphs)
        for label in ["member", "active", "now", "live"] {
            XCTAssertFalse(
                NativePresenceSummary(scope: "members", count: 64, windowMs: nil, area: nil).chipLabel?.lowercased().contains(label) ?? true,
                "signup count must not imply presence via \(label)",
            )
        }
        XCTAssertNil(NativePresenceSummary(scope: "members", count: 0, windowMs: nil, area: nil).chipLabel)
        // Withheld and zero both render nothing; the header falls back instead.
        XCTAssertNil(NativePresenceSummary.none.chipLabel)
        XCTAssertNil(NativePresenceSummary(scope: "area", count: 0, windowMs: 86400000, area: "Midtown").chipLabel)
        XCTAssertFalse(NativePresenceSummary(scope: "area", count: 42, windowMs: 86400000, area: "Midtown").chipLabel?.lowercased().contains("live") ?? true)
    }

    func testPassportOffersNoUpgradeWhileNothingCanCompleteAPurchase() {
        // The tier is stated, never sold: no surface in the app can take payment,
        // so an upgrade CTA would promise what it cannot deliver.
        XCTAssertFalse(NativeProfileWireframeGuard.offersMembershipUpgrade)
    }

    func testNativeNetworkHasExactlyPeopleCirclesInvitationsPeopleMetAndHosting() {
        // Places & Activity is folded into Saved in Phase 1; the landing
        // now surfaces Account, Preferences, App Settings, and Safety & Legal.
        XCTAssertEqual(NativeProfileWireframeGuard.menuSectionTitles, ["Account", "Preferences", "App Settings", "Safety & Legal"])
        XCTAssertEqual(NativeProfileWireframeGuard.networkSegments, ["People", "Social Circles", "Invitations", "People You Met", "Hosting"])
        // Hosting earned a segment because it was already on this screen,
        // rendering above the control on all four. Plans did not and still
        // does not: it lives in its own tab and would be a second home.
        XCTAssertFalse(NativeProfileWireframeGuard.networkSegments.contains("Plans"))
        XCTAssertEqual(NativeProfilePanel.allCases.count, Set(NativeProfilePanel.allCases.map(\.rawValue)).count)
    }

    func testNetworkOpensOnPeopleRatherThanHosting() {
        // The default segment is the social one. A guest opening their network
        // to find a hosting storefront is the layout this change removed.
        XCTAssertEqual(NativeNetworkSegment.allCases.first, .people)
        XCTAssertEqual(NativeNetworkSegment.allCases.last, .hosting)
        XCTAssertEqual(NativeNetworkSegment.hosting.rawValue, "Hosting")
        XCTAssertEqual(NativeNetworkSegment.hosting.icon, "sparkles")
    }

    func testHostStudioPresentationRenamesButDoesNotReorderTheFlow() {
        let steps = NativeHostStudioStep.allCases
        XCTAssertEqual(steps, [.spark, .build, .door, .invite])
        XCTAssertEqual(steps.map(\.rawValue), [0, 1, 2, 3])
        XCTAssertEqual(steps.map(\.title), ["Edition", "Details", "Access", "Review"])
        XCTAssertEqual(steps.map(\.primaryTitle), ["Continue to Details", "Continue to Access", "Continue to Review", "Publish party"])
        XCTAssertEqual(NativeHostStudioStep.spark.previous, .spark)
        XCTAssertEqual(NativeHostStudioStep.invite.next, .invite)
        for step in steps.dropLast() { XCTAssertEqual(step.next.previous, step) }
        for step in steps.dropFirst() { XCTAssertEqual(step.previous.next, step) }
    }

    func testHostStudioDetailsStillRequiresTrimmedTitleAndVenue() {
        func message(_ title: String, _ venue: String) -> String? {
            NativeHostStudioStep.build.validationMessage(title: title, venue: venue, draftMessage: nil, identityMessage: nil)
        }
        XCTAssertNotNil(message("", "The Loft"))
        XCTAssertNotNil(message(" ab \n", "The Loft"))
        XCTAssertNotNil(message("A party", " \n\t"))
        XCTAssertNil(message(" abc \n", " The Loft "))
        // Edition remains selectable before the essentials have been entered.
        XCTAssertNil(NativeHostStudioStep.spark.validationMessage(title: "", venue: "", draftMessage: "Incomplete", identityMessage: nil))
    }

    func testHostStudioAccessAndReviewKeepTheirValidationBoundaries() throws {
        let unpaid = partyDraft(priceCents: 0)
        let paidMessage = try XCTUnwrap(unpaid.validationMessage)
        XCTAssertEqual(NativeHostStudioStep.door.validationMessage(title: unpaid.title, venue: unpaid.venueName, draftMessage: paidMessage, identityMessage: nil), paidMessage)
        let valid = partyDraft()
        XCTAssertNil(NativeHostStudioStep.door.validationMessage(title: valid.title, venue: valid.venueName, draftMessage: valid.validationMessage, identityMessage: nil))
        let invalidIdentity = NativeHostIdentity(handle: "", destinations: [NativeHostIdentityDestination(kind: .music, value: "http://music.example.com", primary: false)])
        let identityMessage = try XCTUnwrap(invalidIdentity.validationMessage)
        XCTAssertEqual(NativeHostStudioStep.invite.validationMessage(title: valid.title, venue: valid.venueName, draftMessage: nil, identityMessage: identityMessage), identityMessage)
        XCTAssertNil(NativeHostStudioStep.invite.validationMessage(title: valid.title, venue: valid.venueName, draftMessage: nil, identityMessage: NativeHostIdentity.empty.validationMessage))
    }

    func testHostStudioRequiredPrinterFieldsCannotBecomeOptional() {
        for template in NativePartyTemplateID.allCases {
            XCTAssertEqual(NativeHostStudioPresentation.requiresReleaseTitle(for: template), template == .releaseParty)
        }
        XCTAssertNil(NativeHostStudioPresentation.animation(reduceMotion: true))
        XCTAssertNotNil(NativeHostStudioPresentation.animation(reduceMotion: false))
    }

    func testHostStudioVisibleReleaseTitleStillUsesPrinterValidation() {
        let release = NativePartyDraftInput(templateID: .releaseParty, title: "The Drop", tagline: "Tonight", startsAt: Date(), venueName: "The Loft", capacity: 40, accessMode: .freeRSVP, requiredMembershipTier: .green, audienceCircleIDs: [], itinerary: [], ticketTiers: [], cohosts: [], templateConfiguration: .releaseParty(.mix, ""))
        XCTAssertTrue(NativeHostStudioPresentation.requiresReleaseTitle(for: release.templateID))
        XCTAssertEqual(NativeHostStudioStep.door.validationMessage(title: release.title, venue: release.venueName, draftMessage: release.validationMessage, identityMessage: nil), "Add the release title.")
    }

    func testShellNavigationReservesOneSafeAreaRelativeRow() {
        XCTAssertEqual(NativeNavigationLayout.controlSize, 44)
        XCTAssertEqual(NativeNavigationLayout.horizontalInset, 16)
        XCTAssertEqual(NativeNavigationLayout.topPadding, 8)
        XCTAssertEqual(NativeNavigationLayout.contentGap, 12)
        XCTAssertEqual(NativeNavigationLayout.rowHeight, 64)
        XCTAssertEqual(NativePolish.mapSearchLeadingInset, NativeNavigationLayout.horizontalInset)
        XCTAssertEqual(NativePolish.mapSearchTrailingInset, NativeNavigationLayout.horizontalInset)
        XCTAssertEqual(NativePolish.mapSearchTopInset, 0, "The shell already reserves navigation clearance.")
        XCTAssertGreaterThanOrEqual(NativePolish.mapActionTopInset, NativePolish.mapSearchHeight + NativeNavigationLayout.contentGap)
    }

    func testNativeHostStudioContractCoversPartyOperatingSystem() {
        XCTAssertEqual(NativePartyTemplate.catalog.map(\.id), [.listeningParty, .comedyNight, .premiere, .privateParty, .fanMeetup, .releaseParty, .popUp])
        XCTAssertEqual(NativeHostCategory.allCases.map(\.rawValue), ["party", "nightlife", "music", "sports", "food-drink", "social", "culture", "cars", "outdoor", "community"])
        XCTAssertEqual(NativeHostTaxonomySelection.recommendedCapacity, 20)
        XCTAssertEqual(Set(NativeHostType.catalog.map(\.printer)), Set(NativePartyTemplateID.allCases))
        XCTAssertTrue(NativeHostCategory.allCases.allSatisfy { !NativeHostType.types(in: $0).isEmpty })
        XCTAssertTrue(NativeHostType.catalog.allSatisfy { item in NativeHostType.types(in: item.category).contains(where: { type in type.id == item.id }) })

        // Editions keep distinct names/artwork within the shared brand palette.
        XCTAssertEqual(NativeHostCategory.allCases.map(\.edition), Array(1...NativeHostCategory.allCases.count))
        XCTAssertEqual(NativeHostCategory.party.edition, 1)
        XCTAssertEqual(NativeHostCategory.community.edition, 10)
        XCTAssertEqual(Set(NativeHostCategory.allCases.map(\.bandHex)), Set([NativeTheme.cyanHex, NativeTheme.purpleHex, NativeTheme.pinkHex]))
        XCTAssertFalse(BytspotNativeShellView.showsGlobalHeaderControls(for: .host))
        XCTAssertFalse(BytspotNativeShellView.showsGlobalHeaderControls(for: .map))
        XCTAssertTrue(BytspotNativeShellView.showsGlobalHeaderControls(for: .profile), "Profile must retain the top-left Map shortcut.")
        for tab in [BytspotNativeTab.home, .plan, .discover, .concierge, .profile] {
            XCTAssertTrue(BytspotNativeShellView.showsGlobalHeaderControls(for: tab))
        }
        // The avatar is the entry to Profile, so it is not drawn on Profile.
        // The row itself stays for the Map shortcut, which nothing replaces.
        XCTAssertFalse(BytspotNativeShellView.showsGlobalProfileAvatar(for: .profile))
        for tab in [BytspotNativeTab.home, .plan, .discover, .concierge] {
            XCTAssertTrue(BytspotNativeShellView.showsGlobalProfileAvatar(for: tab), "\(tab.title) must keep the way into Profile.")
        }
        XCTAssertFalse(BytspotNativeShellView.showsGlobalProfileAvatar(for: .host))
        XCTAssertFalse(BytspotNativeShellView.showsGlobalProfileAvatar(for: .map))
        XCTAssertTrue(NativeHostCategory.allCases.allSatisfy { $0.bandHex > 0 && $0.bandHex <= 0xFFFFFF })
        XCTAssertEqual(NativeHostCategory.allCases.map(\.illustrationAsset), NativeHostCategory.allCases.map { "HostEditions/\($0.rawValue)" })
        XCTAssertTrue(NativeHostCategory.allCases.allSatisfy { UIImage(named: $0.illustrationAsset) != nil })
        XCTAssertTrue(NativeHostCategory.allCases.allSatisfy { !$0.hook.isEmpty && !$0.title.isEmpty })
        XCTAssertEqual(NativeHostType.type(id: "afrobeats")?.printer, .popUp)
        XCTAssertEqual(NativeHostType.type(id: "afrobeats")?.category, .nightlife)
        XCTAssertEqual(NativeHostType.type(id: "watch-party")?.printer, .premiere)
        XCTAssertEqual(NativeHostType.type(id: "house")?.printer, .privateParty)
        XCTAssertEqual(NativeLiveContentV2Contract.partyDraftCreateRoute, "/trpc/events.drafts.create")
        XCTAssertEqual(NativeLiveContentV2Contract.partyPublishRoute, "/trpc/events.publish")
        XCTAssertEqual(NativeLiveContentV2Contract.partyMediaUploadRoute, "/trpc/events.media.upload")
        XCTAssertEqual(NativeLiveContentV2Contract.partyMediaResetRoute, "/trpc/events.media.reset")
        XCTAssertEqual(NativeLiveContentV2Contract.partyRSVPRoute, "/trpc/events.rsvp.create")
        XCTAssertEqual(NativeLiveContentV2Contract.partyTicketCheckoutRoute, "/trpc/events.tickets.createCheckout")
        XCTAssertEqual(NativeLiveContentV2Contract.partyItineraryRoute, "/trpc/events.itinerary.upsert")
        XCTAssertEqual(NativeLiveContentV2Contract.partyRoleAssignRoute, "/trpc/events.roles.assign")
        XCTAssertEqual(NativeLiveContentV2Contract.partyAudienceAttachRoute, "/trpc/events.audiences.attach")
        XCTAssertEqual(NativeLiveContentV2Contract.partyControlHostedRoute, "/trpc/events.control.hosted")
    }

    func testHostedPartyListDecodesControlReentryShape() throws {
        let list = try JSONDecoder().decode(NativeHostedPartyList.self, from: Data("""
        {"parties":[{"id":"party-1","title":"First Listen","venueName":"The Basement","startsAt":"2026-08-16T00:00:00.000Z","endsAt":null,"admissionPaused":false,"shareLinkExpiresAt":"2026-08-16T06:00:00.000Z","shareLinkExpired":false,"capacity":80}]}
        """.utf8))
        XCTAssertEqual(list.parties.count, 1)
        XCTAssertEqual(list.parties[0].id, "party-1")
        XCTAssertEqual(list.parties[0].title, "First Listen")
        XCTAssertEqual(list.parties[0].venueName, "The Basement")
        XCTAssertFalse(list.parties[0].admissionPaused)
        XCTAssertFalse(list.parties[0].shareLinkExpired)
        XCTAssertNotNil(list.parties[0].startsAtDate)
        XCTAssertNil(list.parties[0].shareUrl)
        XCTAssertNil(list.parties[0].passCode)
        XCTAssertEqual(list.parties[0].retrievedShareURL, URL(string: "https://bytspot.app/party/party-1"))

        let withShare = try JSONDecoder().decode(NativeHostedPartyList.self, from: Data("""
        {"parties":[{"id":"party-1","title":"First Listen","venueName":"The Basement","startsAt":"2026-08-16T00:00:00.000Z","endsAt":null,"admissionPaused":false,"shareUrl":"https://bytspot.app/party/party-1","passCode":"BYT-EXISTING","shareLinkExpiresAt":"2026-08-16T06:00:00.000Z","shareLinkExpired":false,"capacity":80}]}
        """.utf8))
        XCTAssertEqual(withShare.parties[0].retrievedPassCode, "BYT-EXISTING")
        XCTAssertEqual(withShare.parties[0].retrievedShareURL, URL(string: "https://bytspot.app/party/party-1"))
        XCTAssertEqual(NativePartyShareLink.url(for: "party-1"), URL(string: "https://bytspot.app/party/party-1"))
        XCTAssertNil(NativePartyShareLink.url(for: "https://evil.example/party/x"))
        XCTAssertNil(NativePartyShareLink.url(from: "http://bytspot.app/party/party-1"))
        // A server that predates room closing omits the field; that must read
        // as "still open", never as an undecodable room.
        XCTAssertNil(list.parties[0].closedAt)
    }

    func testAttendedRoomAdvertisesARecapOnlyWhenTheServerSaysItIsReadable() throws {
        let rooms = try JSONDecoder().decode(NativeAttendedRoomList.self, from: Data("""
        {"rooms":[
          {"id":"party-1","title":"First Listen","locationLabel":"The Basement","locationDisclosure":"public","startsAt":"2026-08-16T00:00:00.000Z","endsAt":"2026-08-16T06:00:00.000Z","status":"rsvp","attended":true,"recapAvailable":true,"recapPhotoCount":4},
          {"id":"party-2","title":"Second Listen","locationLabel":null,"locationDisclosure":"withheld","startsAt":"2026-08-10T00:00:00.000Z","endsAt":null,"status":"ticketed","attended":false,"recapAvailable":false,"recapPhotoCount":0}
        ]}
        """.utf8)).rooms

        XCTAssertEqual(rooms.count, 2)
        // The list that leads back to a room says exactly what the pass says
        // about where it was. A withheld room stays unplaced here too.
        XCTAssertEqual(rooms[0].safeLocationLabel, "The Basement")
        XCTAssertEqual(rooms[1].safeLocationLabel, "Location withheld by host")

        // A label the server should not have sent is not trusted on arrival:
        // the disclosure decides, not the presence of a string.
        let leaked = try JSONDecoder().decode(NativeAttendedRoomList.self, from: Data("""
        {"rooms":[{"id":"party-3","title":"Third Listen","locationLabel":"The Vault","locationDisclosure":"after-approval","startsAt":"2026-08-01T00:00:00.000Z","endsAt":null,"status":"rsvp","attended":false,"recapAvailable":false,"recapPhotoCount":0}]}
        """.utf8)).rooms
        XCTAssertEqual(leaked[0].safeLocationLabel, "Location shared after approval")

        // An older server that omits both fields must not invent a place.
        let older = try JSONDecoder().decode(NativeAttendedRoomList.self, from: Data("""
        {"rooms":[{"id":"party-4","title":"Fourth Listen","startsAt":"2026-07-01T00:00:00.000Z","endsAt":null,"status":"rsvp","attended":false,"recapAvailable":false,"recapPhotoCount":0}]}
        """.utf8)).rooms
        XCTAssertEqual(older[0].safeLocationLabel, "Location shared after approval")

        XCTAssertTrue(rooms[0].recapAvailable)
        XCTAssertEqual(rooms[0].recapPhotoCount, 4)

        // A guest who never came through the door still holds the room, so
        // reachability must not be read off `attended`.
        XCTAssertFalse(rooms[1].attended)
        XCTAssertEqual(rooms[1].id, "party-2")
        XCTAssertFalse(rooms[1].recapAvailable)

        // The room is reachable as a route, which is the whole point of the
        // list: the pass is the only surface a recap is readable on.
        let url = try XCTUnwrap(URL(string: "bytspot://party/\(rooms[0].id)"))
        XCTAssertEqual(NativePartyPassRoute(url: url)?.partyID, "party-1")
    }

    func testClosedRoomSeparatesAStagedRecapFromAPublishedOne() throws {
        func room(_ recapFields: String) throws -> NativeHostedParty {
            try JSONDecoder().decode(NativeHostedPartyList.self, from: Data("""
            {"parties":[{"id":"party-9","title":"Last Listen","venueName":"The Basement","startsAt":"2026-08-16T00:00:00.000Z","endsAt":null,"admissionPaused":false,"shareLinkExpiresAt":"2026-08-16T06:00:00.000Z","shareLinkExpired":true,"closedAt":"2026-08-17T06:00:00.000Z","capacity":80\(recapFields)}]}
            """.utf8)).parties[0]
        }

        // A server that has never heard of a recap reads as no recap, never as
        // an unpublished one.
        XCTAssertEqual(try room("").recapState, .none)
        XCTAssertEqual(try room(",\"recapPhotoCount\":0,\"recapPublished\":false").recapState, .none)

        // Uploading is not publishing, and the host is told so.
        XCTAssertEqual(try room(",\"recapPhotoCount\":3,\"recapPublished\":false").recapState, .staged(3))
        XCTAssertEqual(try room(",\"recapPhotoCount\":3,\"recapPublished\":true").recapState, .published(3))

        // A count without the flag must not read as live.
        XCTAssertEqual(try room(",\"recapPhotoCount\":2").recapState, .staged(2))
        // A flag without photos is not an album.
        XCTAssertEqual(try room(",\"recapPublished\":true").recapState, .none)
    }

    func testClosedRoomDecodesAndSummaryCarriesTheCloseState() throws {
        let closed = try JSONDecoder().decode(NativeHostedPartyList.self, from: Data("""
        {"parties":[{"id":"party-9","title":"Last Listen","venueName":"The Basement","startsAt":"2026-08-16T00:00:00.000Z","endsAt":null,"admissionPaused":false,"shareLinkExpiresAt":"2026-08-16T06:00:00.000Z","shareLinkExpired":true,"closedAt":"2026-08-17T06:00:00.000Z","capacity":80}]}
        """.utf8))
        XCTAssertEqual(closed.parties[0].closedAt, "2026-08-17T06:00:00.000Z")
        XCTAssertTrue(closed.parties[0].shareLinkExpired)
        // Closing keeps the room reachable: the pass code and share URL are
        // still resolvable so the host can reopen Party Control on it.
        XCTAssertEqual(closed.parties[0].retrievedShareURL, URL(string: "https://bytspot.app/party/party-9"))

        let open = try JSONDecoder().decode(NativePartyControlSummary.self, from: Data("""
        {"partyId":"party-1","title":"First Listen","admissionPaused":false,"capacity":80,"confirmed":1,"spacesRemaining":79,"pending":0,"checkedIn":0,"closedAt":null}
        """.utf8))
        XCTAssertNil(open.closedAt)

        let omitted = try JSONDecoder().decode(NativePartyControlSummary.self, from: Data("""
        {"partyId":"party-1","title":"First Listen","admissionPaused":false,"capacity":80,"confirmed":1,"spacesRemaining":79,"pending":0,"checkedIn":0}
        """.utf8))
        XCTAssertNil(omitted.closedAt)

        let shut = try JSONDecoder().decode(NativePartyControlSummary.self, from: Data("""
        {"partyId":"party-1","title":"First Listen","admissionPaused":false,"capacity":80,"confirmed":1,"spacesRemaining":79,"pending":0,"checkedIn":0,"closedAt":"2026-08-17T06:00:00.000Z"}
        """.utf8))
        XCTAssertEqual(shut.closedAt, "2026-08-17T06:00:00.000Z")
    }

    func testPartyVenueCoordinateBelongsToThePickedPlaceNotTheTypedText() {
        let picked = NativeLocationCoordinate(latitude: 33.7866, longitude: -84.3833, isFallback: false)

        // The picked place's own name keeps its coordinate, and neither
        // trailing whitespace nor capitalisation counts as an edit.
        XCTAssertEqual(NativeHostStudioPresentation.retainedVenueCoordinate(typed: "Aster Room", pickedName: "Aster Room", picked: picked), picked)
        XCTAssertEqual(NativeHostStudioPresentation.retainedVenueCoordinate(typed: "  aster room ", pickedName: "Aster Room", picked: picked), picked)

        // Editing the name away from the picked place drops the coordinate:
        // it no longer describes the venue being published.
        XCTAssertNil(NativeHostStudioPresentation.retainedVenueCoordinate(typed: "Aster Rooftop", pickedName: "Aster Room", picked: picked))
        XCTAssertNil(NativeHostStudioPresentation.retainedVenueCoordinate(typed: "", pickedName: "Aster Room", picked: picked))

        // Typed text alone is never geocoded into a location.
        XCTAssertNil(NativeHostStudioPresentation.retainedVenueCoordinate(typed: "Aster Room", pickedName: nil, picked: nil))
    }

    func testPartyDraftShipsCoordinatesOnlyAsAValidPair() {
        // No pick, no location: the Party publishes and simply reaches no
        // geographic surface.
        XCTAssertNil(partyDraft().rpcInput["lat"])
        XCTAssertNil(partyDraft().rpcInput["lng"])

        let located = partyDraft(latitude: 33.7866, longitude: -84.3833)
        XCTAssertEqual(located.rpcInput["lat"] as? Double, 33.7866)
        XCTAssertEqual(located.rpcInput["lng"] as? Double, -84.3833)

        // Half a coordinate, the 0/0 placeholder, and off-Earth values are
        // withheld rather than sent for the API to refuse.
        XCTAssertNil(partyDraft(latitude: 33.7866, longitude: nil).rpcInput["lat"])
        XCTAssertNil(partyDraft(latitude: nil, longitude: -84.3833).rpcInput["lng"])
        XCTAssertNil(partyDraft(latitude: 0, longitude: 0).rpcInput["lat"])
        XCTAssertNil(partyDraft(latitude: 91, longitude: 0.5).rpcInput["lat"])
        XCTAssertNil(partyDraft(latitude: 33.7866, longitude: 181).rpcInput["lng"])
    }

    func testNativeHostStudioRolesAreCapabilityScoped() {
        XCTAssertTrue(NativePartyRoleContract.can(.owner, .payouts))
        XCTAssertTrue(NativePartyRoleContract.can(.cohost, .invite))
        XCTAssertTrue(NativePartyRoleContract.can(.door, .checkIn))
        XCTAssertFalse(NativePartyRoleContract.can(.door, .edit))
        XCTAssertTrue(NativePartyRoleContract.can(.finance, .refund))
        XCTAssertFalse(NativePartyRoleContract.can(.finance, .checkIn))
    }

    func testNativeHostStudioDraftCarriesTierCirclesTicketsItineraryAndRoles() throws {
        let draft = partyDraft()
        XCTAssertNil(draft.validationMessage)
        XCTAssertEqual(draft.rpcInput["source"] as? String, "host-studio")
        XCTAssertEqual(draft.rpcInput["requiredMembershipTier"] as? String, "platinum")
        XCTAssertEqual(draft.rpcInput["audienceCircleIds"] as? [String], ["circle-1"])
        XCTAssertEqual((draft.rpcInput["ticketTiers"] as? [[String: Any]])?.first?["priceCents"] as? Int, 3_500)
        XCTAssertEqual((draft.rpcInput["itinerary"] as? [[String: Any]])?.last?["offsetMinutes"] as? Int, 120)
        XCTAssertEqual((draft.rpcInput["cohosts"] as? [[String: Any]])?.first?["role"] as? String, "door")
        XCTAssertEqual((draft.rpcInput["templateConfig"] as? [String: Any])?["kind"] as? String, "standard")
        XCTAssertEqual(draft.rpcInput["locationDisclosure"] as? String, "public")
        XCTAssertEqual(NativePartyStudioAPI.draftCreateInput(draft, idempotencyKey: "moment-1")["idempotencyKey"] as? String, "moment-1")
        XCTAssertEqual(NativePartyStudioAPI.publishInput(partyID: "party-1", idempotencyKey: "moment-1")["idempotencyKey"] as? String, "moment-1")
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: draft.rpcInput))
    }

    func testNativeHostStudioMapsOnlyCanonicalOfficialDestinations() {
        let destinations = NativePartyHostDestinations(musicURL: "https://music.example.com/host", merchURL: "https://shop.example.com/host", websiteURL: "https://host.example.com", primarySocialPlatform: .instagram, primarySocialURL: "https://instagram.com/host")
        let draft = NativePartyDraftInput(templateID: .comedyNight, title: "No Cameras Comedy", tagline: "One room.", startsAt: Date(), venueName: "Aster Room", locationDisclosure: .withheld, capacity: 80, accessMode: .paidTicket, requiredMembershipTier: .green, hostDestinations: destinations, audienceCircleIDs: [], itinerary: [], ticketTiers: [NativePartyTicketTier(name: "First Drop", priceCents: 2500, quantity: 80, requiredMembershipTier: .green)], cohosts: [], templateConfiguration: .standard)
        let payload = draft.rpcInput["hostDestinations"] as? [String: Any]
        XCTAssertNil(draft.validationMessage)
        XCTAssertEqual(draft.rpcInput["locationDisclosure"] as? String, "withheld")
        XCTAssertEqual(payload?["musicUrl"] as? String, "https://music.example.com/host")
        XCTAssertEqual((payload?["primarySocial"] as? [String: Any])?["platform"] as? String, "Instagram")
        XCTAssertEqual(NativePartyHostDestinations(musicURL: "http://not-secure.example.com", merchURL: "", websiteURL: "", primarySocialPlatform: .instagram, primarySocialURL: "https://instagram.com/host").validationMessage, "Music links must use HTTPS.")
        // Empty legacy destinations are valid: new drafts omit them entirely
        // and rely on the publish-time Official Host identity snapshot.
        XCTAssertNil(NativePartyHostDestinations.empty.validationMessage)
        XCTAssertEqual(NativePartyHostDestinations(musicURL: "https://music.example.com", merchURL: "", websiteURL: "", primarySocialPlatform: .instagram, primarySocialURL: "").validationMessage, "Add one primary social link.")
        XCTAssertNil(NativePartyDraftInput(templateID: .comedyNight, title: "No Cameras Comedy", tagline: "One room.", startsAt: Date(), venueName: "Aster Room", capacity: 80, accessMode: .freeRSVP, requiredMembershipTier: .green, audienceCircleIDs: [], itinerary: [], ticketTiers: [], cohosts: [], templateConfiguration: .standard).rpcInput["hostDestinations"])
    }

    /// A 4K photo arrives from the picker as 1280x720 points at scale 3. The
    /// old points-based cap saw 1280 < 1400, skipped resizing, and let the
    /// renderer's default screen scale emit the full 3840x2160.
    @MainActor
    func testPartyMediaDownscalesUsingPixelsNotPoints() throws {
        let fourK = NativePartyPendingImageTestSupport.image(pixelWidth: 3840, pixelHeight: 2160, scale: 3)
        let prepared = try XCTUnwrap(NativePartyPendingImage(image: fourK))
        let longEdge = max(prepared.preview.size.width * prepared.preview.scale, prepared.preview.size.height * prepared.preview.scale)

        XCTAssertEqual(prepared.preview.scale, 1, "the renderer must not reintroduce the screen scale")
        XCTAssertLessThanOrEqual(longEdge, NativePartyPendingImage.maxPixelDimension)
        XCTAssertEqual(prepared.preview.size.width / prepared.preview.size.height, 16.0 / 9.0, accuracy: 0.01)
    }

    @MainActor
    func testPartyMediaLeavesSmallImagesAloneAndStaysUnderTheByteCeiling() throws {
        let small = NativePartyPendingImageTestSupport.image(pixelWidth: 600, pixelHeight: 400, scale: 2)
        let prepared = try XCTUnwrap(NativePartyPendingImage(image: small))

        // 600x400 pixels is already under the ceiling, so it must not be
        // upscaled to fill it — that would inflate bytes for no visible gain.
        XCTAssertEqual(prepared.preview.size.width * prepared.preview.scale, 600)
        XCTAssertEqual(prepared.preview.size.height * prepared.preview.scale, 400)

        let base64 = try XCTUnwrap(prepared.dataURI.components(separatedBy: "base64,").last)
        XCTAssertLessThanOrEqual(try XCTUnwrap(Data(base64Encoded: base64)).count, NativePartyPendingImage.maxByteCount)
        XCTAssertTrue(prepared.dataURI.hasPrefix("data:image/jpeg;base64,"))
    }

    /// Covers are no longer centre-cropped: every shape a host picks reaches
    /// the guest whole, scaled only so the long edge fits the pixel ceiling.
    @MainActor
    func testPartyCoverKeepsItsOwnShapeUnderTheLongEdgeCeiling() throws {
        let cases: [(width: Int, height: Int, scale: CGFloat)] = [
            (2400, 1600, 1),  // 3:2
            (2900, 1000, 1),  // 2.9:1 panorama
            (1080, 1350, 1),  // 4:5 flyer
            (1080, 1920, 1),  // 9:16 story flyer
            (3840, 2160, 3),  // 4K, points-scaled like PHPicker
            (400, 267, 1)     // small legacy cover
        ]
        for source in cases {
            let image = NativePartyPendingImageTestSupport.image(pixelWidth: source.width, pixelHeight: source.height, scale: source.scale)
            let prepared = try XCTUnwrap(NativePartyPendingImage(image: image, shape: .cover))
            let pixels = CGSize(width: prepared.preview.size.width * prepared.preview.scale,
                                height: prepared.preview.size.height * prepared.preview.scale)
            let label = "\(source.width)x\(source.height)"

            XCTAssertEqual(prepared.preview.scale, 1, label)
            XCTAssertEqual(pixels.width / pixels.height, CGFloat(source.width) / CGFloat(source.height), accuracy: 0.01, label)
            XCTAssertLessThanOrEqual(max(pixels.width, pixels.height), NativePartyPendingImage.maxPixelDimension, label)
            let expectedLongEdge = min(CGFloat(max(source.width, source.height)), NativePartyPendingImage.maxPixelDimension)
            XCTAssertEqual(max(pixels.width, pixels.height), expectedLongEdge, accuracy: 1, "\(label) must be neither cropped nor upscaled")
        }
    }

    /// High-detail noise is the worst case for JPEG. A tall cover that is over
    /// the byte cap at the first quality must be stepped down under it, not
    /// cropped to fit and not shipped over the cap.
    @MainActor
    func testPartyCoverStaysUnderTheByteCapForDetailedImages() throws {
        let noisy = NativePartyPendingImageTestSupport.noiseImage(pixelWidth: 900, pixelHeight: 1600)
        XCTAssertGreaterThan(try XCTUnwrap(noisy.jpegData(compressionQuality: 0.82)).count, NativePartyPendingImage.maxByteCount, "the fixture must exercise the quality loop")
        let prepared = try XCTUnwrap(NativePartyPendingImage(image: noisy, shape: .cover))
        let base64 = try XCTUnwrap(prepared.dataURI.components(separatedBy: "base64,").last)
        XCTAssertLessThanOrEqual(try XCTUnwrap(Data(base64Encoded: base64)).count, NativePartyPendingImage.maxByteCount)
        XCTAssertEqual(prepared.preview.size.width, 900, accuracy: 1)
        XCTAssertEqual(prepared.preview.size.height, 1600, accuracy: 1)
    }

    @MainActor
    func testPartyThumbnailCanCropEitherEndWithoutChangingThePoster() throws {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 300), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
            UIColor.blue.setFill()
            context.fill(CGRect(x: 300, y: 0, width: 300, height: 300))
        }
        let cover = try XCTUnwrap(NativePartyPendingImage(image: image, shape: .cover))
        XCTAssertEqual(cover.thumbnail(at: 0).size, CGSize(width: 240, height: 240))
        XCTAssertNotEqual(cover.thumbnail(at: 0).pngData(), cover.thumbnail(at: 1).pngData())
        XCTAssertEqual(cover.preview.size, image.size)
    }

    /// The editor tile previews the box the App Clip hero draws.
    func testPartyCoverBoxIsTheCoverShapeClampedBetweenFourFiveAndThreeTwo() {
        func box(_ width: CGFloat, _ height: CGFloat) -> CGFloat { NativePartyPendingImage.coverBoxAspectRatio(for: CGSize(width: width, height: height)) }
        XCTAssertEqual(box(1600, 1067), 1600.0 / 1067.0, accuracy: 0.0001)
        XCTAssertEqual(box(2900, 1000), 3.0 / 2.0, accuracy: 0.0001)
        XCTAssertEqual(box(1080, 1350), 4.0 / 5.0, accuracy: 0.0001)
        XCTAssertEqual(box(1080, 1920), 4.0 / 5.0, accuracy: 0.0001)
        XCTAssertEqual(box(1000, 1000), 1, accuracy: 0.0001)
        XCTAssertEqual(box(0, 0), 3.0 / 2.0, accuracy: 0.0001)
    }

    /// Album and recap photos are the host's own composition and keep it.
    @MainActor
    func testAlbumPhotosKeepTheirOwnShape() throws {
        let portrait = NativePartyPendingImageTestSupport.image(pixelWidth: 900, pixelHeight: 1200, scale: 1)
        let prepared = try XCTUnwrap(NativePartyPendingImage(image: portrait))

        XCTAssertEqual(prepared.preview.size.width * prepared.preview.scale, 900, accuracy: 1)
        XCTAssertEqual(prepared.preview.size.height * prepared.preview.scale, 1200, accuracy: 1)
    }

    func testPhotoAndMotionCoversSendTheSelectedPosterAndCropTogether() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativePartyURLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        defer { NativePartyURLProtocolStub.handler = nil; session.invalidateAndCancel() }
        let api = NativePartyStudioAPI(client: BytspotAPIClient(baseURL: URL(string: "https://party.test")!, urlSession: session))
        for video in [nil, Data([1, 2, 3])] {
            NativePartyURLProtocolStub.handler = { request in
                XCTAssertEqual(request.url?.path, "/trpc/events.media.cover")
                XCTAssertEqual(request.httpMethod, "POST")
                let data = try XCTUnwrap(NativePartyURLProtocolStub.bodyData(for: request))
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
                XCTAssertEqual(body["poster"], "frame")
                XCTAssertEqual(body["thumbnail"], "crop")
                XCTAssertEqual(body["motion"], video?.base64EncodedString())
                return (200, Data(#"{"result":{"data":{"status":"ready"}}}"#.utf8))
            }
            try await api.uploadCover(partyID: "party-1", poster: "frame", thumbnail: "crop", motion: video)
        }
    }

    func testNativeHostStudioUploadsCompressedPartyMediaThroughAuthenticatedRoute() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativePartyURLProtocolStub.self]
        var paths: [String] = []
        NativePartyURLProtocolStub.handler = { request in
            paths.append(request.url?.path ?? "")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer host-token")
            let bodyData = try XCTUnwrap(NativePartyURLProtocolStub.bodyData(for: request))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            XCTAssertEqual(body["partyId"] as? String, "party-1")
            if request.url?.path == NativeLiveContentV2Contract.partyMediaResetRoute {
                return (200, try JSONSerialization.data(withJSONObject: ["result": ["data": ["json": ["status": "ready"]]]]))
            }
            XCTAssertEqual(body["kind"] as? String, "album")
            XCTAssertEqual(body["index"] as? Int, 0)
            XCTAssertTrue((body["dataUri"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)
            return (200, try JSONSerialization.data(withJSONObject: ["result": ["data": ["json": ["url": "https://res.cloudinary.com/bytspot/image/upload/album-0.jpg"]]]]))
        }
        defer { NativePartyURLProtocolStub.handler = nil }
        let client = BytspotAPIClient(baseURL: URL(string: "https://party.test")!, tokenProvider: { "host-token" }, urlSession: URLSession(configuration: configuration))
        let api = NativePartyStudioAPI(client: client)
        try await api.resetMedia(partyID: "party-1")
        let url = try await api.uploadMedia(partyID: "party-1", kind: .album, index: 0, dataURI: "data:image/jpeg;base64,QUJD")
        XCTAssertEqual(url.host, "res.cloudinary.com")
        XCTAssertEqual(paths, [NativeLiveContentV2Contract.partyMediaResetRoute, NativeLiveContentV2Contract.partyMediaUploadRoute])
    }

    func testNativeHostStudioExecutesDraftThenPublishThroughURLSession() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativePartyURLProtocolStub.self]
        var paths: [String] = []
        NativePartyURLProtocolStub.handler = { request in
            paths.append(request.url?.path ?? "")
            let bodyData = try XCTUnwrap(NativePartyURLProtocolStub.bodyData(for: request))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            XCTAssertEqual(body["idempotencyKey"] as? String, "moment-1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer host-token")
            let payload: [String: Any] = request.url?.path == NativeLiveContentV2Contract.partyDraftCreateRoute
                ? ["result": ["data": ["json": ["id": "party-1"]]]]
                : ["result": ["data": ["json": ["id": "party-1", "shareUrl": "https://bytspot.app/party/party-1", "passCode": "LAUGH26"]]]]
            return (200, try JSONSerialization.data(withJSONObject: payload))
        }
        defer { NativePartyURLProtocolStub.handler = nil }
        let client = BytspotAPIClient(baseURL: URL(string: "https://party.test")!, tokenProvider: { "host-token" }, urlSession: URLSession(configuration: configuration))
        let api = NativePartyStudioAPI(client: client)

        let partyID = try await api.createDraft(partyDraft(), idempotencyKey: "moment-1")
        let party = try await api.publish(partyID: partyID, draft: partyDraft(), idempotencyKey: "moment-1")

        XCTAssertEqual(paths, [NativeLiveContentV2Contract.partyDraftCreateRoute, NativeLiveContentV2Contract.partyPublishRoute])
        XCTAssertEqual(party.passCode, "LAUGH26")
    }

    func testNativePartyDoorModeSendsExactCredentialContract() async throws {
        let credential = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativePartyURLProtocolStub.self]
        NativePartyURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/trpc/events.control.checkIn")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer host-token")
            let data = try XCTUnwrap(NativePartyURLProtocolStub.bodyData(for: request))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["partyId"] as? String, "party-1")
            XCTAssertEqual(body["attendeeCredential"] as? String, credential)
            XCTAssertNil(body["attendeePassSecret"])
            return (200, try JSONSerialization.data(withJSONObject: ["result": ["data": ["json": ["status": "checked-in", "guestName": "Ada"]]]]))
        }
        defer { NativePartyURLProtocolStub.handler = nil }

        let client = BytspotAPIClient(baseURL: URL(string: "https://party.test")!, tokenProvider: { "host-token" }, urlSession: URLSession(configuration: configuration))
        let result = try await NativePartyControlAPI(client: client).checkIn("party-1", attendeeCredential: credential)
        XCTAssertEqual(result, NativePartyCheckInResult(status: "checked-in", guestName: "Ada"))
    }

    func testNativePartyDoorModeRejectsUnexpectedCheckInStatus() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativePartyURLProtocolStub.self]
        NativePartyURLProtocolStub.handler = { _ in
            return (200, try JSONSerialization.data(withJSONObject: ["result": ["data": ["json": ["status": "pending", "guestName": "Ada"]]]]))
        }
        defer { NativePartyURLProtocolStub.handler = nil }

        let client = BytspotAPIClient(baseURL: URL(string: "https://party.test")!, tokenProvider: { "host-token" }, urlSession: URLSession(configuration: configuration))
        do {
            _ = try await NativePartyControlAPI(client: client).checkIn("party-1", attendeeCredential: "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde")
            XCTFail("Unexpected check-in status must fail closed.")
        } catch {
            // Expected: only the documented checked-in status is accepted.
        }
    }

    func testNativePartyDoorModeAcceptsOnlyTrimmedOpaqueCredential() {
        let credential = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde"
        XCTAssertEqual(NativePartyDoorPassInput.normalized(" \n\(credential)\t "), credential)
        XCTAssertNil(NativePartyDoorPassInput.normalized(" \n\t "))
        XCTAssertNil(NativePartyDoorPassInput.normalized("raw/opaque-pass"))
        XCTAssertNil(NativePartyDoorPassInput.normalized("https://bytspot.app/party/pass"))
        XCTAssertNotNil(NativePartyDoorPassInput.normalized(String(repeating: "x", count: 43)))
        XCTAssertNil(NativePartyDoorPassInput.normalized(String(repeating: "x", count: 42) + "/"))
        XCTAssertNil(NativePartyDoorPassInput.normalized(String(repeating: "A", count: 44)))
    }

    func testDoorModeChecksInOnScanAndAsksForTheCameraFirst() throws {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/NativePartyControlView.swift")
        let control = try String(contentsOf: path, encoding: .utf8)
        // A scan checks the guest in; it does not only fill the text box.
        XCTAssertTrue(control.contains("onCode: { value in passText = value; scanning = false; Task { await checkIn(value) } }"))
        // Permission is asked before the session is built, and a refusal says where to fix it.
        XCTAssertTrue(control.contains("AVCaptureDevice.requestAccess(for: .video)"))
        XCTAssertTrue(control.contains("Turn on Camera for Bytspot in Settings"))
        // One QR is delivered once, so a held phone does not check in twice.
        XCTAssertTrue(control.contains("guard !delivered,"))
    }

    func testNativePartyPassInviteFailsClosedForMissingLocationDisclosure() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativePartyURLProtocolStub.self]
        NativePartyURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/trpc/events.invite")
            let payload: [String: Any] = ["result": ["data": ["json": [
                "id": "party-1", "source": "host-studio-party", "title": "Secret Drop",
                "scheduledDate": "2026-08-10T20:00:00Z", "locationLabel": "Secret rooftop",
                "accessMode": "private-approval", "tier": "green"
            ]]]]
            return (200, try JSONSerialization.data(withJSONObject: payload))
        }
        defer { NativePartyURLProtocolStub.handler = nil }

        let client = BytspotAPIClient(baseURL: URL(string: "https://party.test")!, urlSession: URLSession(configuration: configuration))
        let party = try await NativePartyPassAPI(client: client).invite(partyID: "party-1")

        XCTAssertTrue(party.isLocationWithheld)
        XCTAssertEqual(party.locationLabel, "Location shared after approval")
    }

    func testPartyPassOffersARecapOnlyWhenTheServerReportsBothFacts() async throws {
        // The pass is told existence and a count, never recap URLs. Both have to
        // agree: a count with no availability is not an album, and availability
        // with no count would offer a guest an empty grid.
        func invite(_ recap: [String: Any]) async throws -> NativePartyPassRecord {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [NativePartyURLProtocolStub.self]
            NativePartyURLProtocolStub.handler = { _ in
                var row: [String: Any] = [
                    "id": "party-1", "source": "host-studio-party", "title": "First Listen",
                    "scheduledDate": "2026-08-10T20:00:00Z", "locationLabel": "The rooftop",
                    "locationDisclosure": "public", "accessMode": "free-rsvp", "tier": "green",
                ]
                row.merge(recap) { _, new in new }
                return (200, try JSONSerialization.data(withJSONObject: ["result": ["data": ["json": row]]]))
            }
            defer { NativePartyURLProtocolStub.handler = nil }
            let client = BytspotAPIClient(baseURL: URL(string: "https://party.test")!, urlSession: URLSession(configuration: configuration))
            return try await NativePartyPassAPI(client: client).invite(partyID: "party-1")
        }

        let published = try await invite(["recapAvailable": true, "recapPhotoCount": 6])
        XCTAssertTrue(published.recapAvailable)
        XCTAssertEqual(published.recapPhotoCount, 6)

        // A stranger, or a guest the door never admitted, is told nothing: the
        // server reports these only to someone it would hand the bytes to.
        let notAdmitted = try await invite(["recapAvailable": false, "recapPhotoCount": 0])
        XCTAssertFalse(notAdmitted.recapAvailable)
        XCTAssertEqual(notAdmitted.recapPhotoCount, 0)

        // A server that predates the recap surface says neither.
        let legacy = try await invite([:])
        XCTAssertFalse(legacy.recapAvailable)
        XCTAssertEqual(legacy.recapPhotoCount, 0)

        // Disagreement fails closed rather than offering an album that cannot
        // open, in either direction.
        let availableButEmpty = try await invite(["recapAvailable": true, "recapPhotoCount": 0])
        XCTAssertFalse(availableButEmpty.recapAvailable)
        XCTAssertEqual(availableButEmpty.recapPhotoCount, 0)
        let countedButUnavailable = try await invite(["recapAvailable": false, "recapPhotoCount": 4])
        XCTAssertFalse(countedButUnavailable.recapAvailable)

        // A count that cannot be a number of photographs is not one.
        let negativeCount = try await invite(["recapAvailable": true, "recapPhotoCount": -3])
        XCTAssertFalse(negativeCount.recapAvailable)
        XCTAssertEqual(negativeCount.recapPhotoCount, 0)

        // A non-boolean claim is not a claim.
        let malformed = try await invite(["recapAvailable": "yes", "recapPhotoCount": 3])
        XCTAssertFalse(malformed.recapAvailable)
    }

    func testNativePartyPassInviteDecodesServerRedactedWithheldLocation() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativePartyURLProtocolStub.self]
        NativePartyURLProtocolStub.handler = { _ in
            let payload: [String: Any] = ["result": ["data": ["json": [
                "id": "party-1", "source": "host-studio-party", "title": "Secret Drop",
                "scheduledDate": "2026-08-10T20:00:00Z", "locationLabel": NSNull(), "locationDisclosure": "withheld",
                "accessMode": "private-approval", "tier": "green"
            ]]]]
            return (200, try JSONSerialization.data(withJSONObject: payload))
        }
        defer { NativePartyURLProtocolStub.handler = nil }

        let client = BytspotAPIClient(baseURL: URL(string: "https://party.test")!, urlSession: URLSession(configuration: configuration))
        let party = try await NativePartyPassAPI(client: client).invite(partyID: "party-1")

        XCTAssertTrue(party.isLocationWithheld)
        XCTAssertEqual(party.locationDisclosure, "withheld")
        XCTAssertEqual(party.locationLabel, "Location withheld by host")
    }

    func testNativeHostStudioFailsClosedWithoutValidPaidTicketOrPartyPass() throws {
        let unpaid = partyDraft(priceCents: 0)
        XCTAssertEqual(unpaid.validationMessage, "Paid parties need a ticket price.")
        XCTAssertEqual(NativePartyStudioAPI.partyID(from: ["party": ["partyId": "party-1"]]), "party-1")

        let published = try XCTUnwrap(NativePartyStudioAPI.publishedParty(from: ["party": ["id": "party-1", "shareUrl": "https://bytspot.com/party/party-1", "passCode": "LAUGH26"]], fallbackID: "fallback", draft: partyDraft()))
        XCTAssertEqual(published.id, "party-1")
        XCTAssertEqual(published.passCode, "LAUGH26")
        XCTAssertNil(NativePartyStudioAPI.publishedParty(from: ["shareUrl": "javascript:alert(1)", "passCode": "BAD"], fallbackID: "party-1", draft: partyDraft()))
        XCTAssertNil(NativePartyStudioAPI.publishedParty(from: ["shareUrl": "https://evil.example/party/1", "passCode": "BAD"], fallbackID: "party-1", draft: partyDraft()))
    }

    func testNativeHostStudioPublishFailuresGiveActionableSafeMessages() {
        let expired = BytspotAPIClient.APIError.server(status: 401, body: "")
        let invalidDraft = BytspotAPIClient.APIError.server(status: 422, body: "")
        let limited = BytspotAPIClient.APIError.server(status: 429, body: "")

        XCTAssertEqual(NativePartyStudioError.publishUserMessage(for: expired), "Your sign-in session expired. Sign in again before publishing.")
        XCTAssertEqual(NativePartyStudioError.publishUserMessage(for: invalidDraft), "Review the party setup and try again.")
        XCTAssertEqual(NativePartyStudioError.publishUserMessage(for: limited), "Too many publish attempts. Wait a moment and try again.")
    }

    func testNativeHostStudioDetectsEmailConfirmationRefusal() {
        func forbidden(_ status: Int, _ message: String) -> Error {
            BytspotAPIClient.APIError.server(status: status, body: #"{"error":{"message":"\#(message)","code":-32003,"data":{"code":"FORBIDDEN","httpStatus":403}}}"#)
        }
        let unconfirmed = forbidden(403, "Confirm your email to host a party.")
        let unconfirmedByCode = forbidden(400, "Confirm your email to host a party.")
        let suspended = forbidden(403, "This account has been suspended.")
        let otherForbidden = forbidden(403, "Not allowed")

        XCTAssertTrue(NativePartyStudioError.needsEmailConfirmation(unconfirmed))
        XCTAssertTrue(NativePartyStudioError.needsEmailConfirmation(unconfirmedByCode))
        XCTAssertEqual(NativePartyStudioError.publishUserMessage(for: unconfirmed), "Confirm your email to host a party.")

        XCTAssertFalse(NativePartyStudioError.needsEmailConfirmation(suspended))
        XCTAssertFalse(NativePartyStudioError.needsEmailConfirmation(otherForbidden))
        XCTAssertFalse(NativePartyStudioError.needsEmailConfirmation(BytspotAPIClient.APIError.server(status: 403, body: "")))
        XCTAssertEqual(NativePartyStudioError.publishUserMessage(for: suspended), "This account is not allowed to publish this party.")
        XCTAssertEqual(NativePartyStudioError.publishUserMessage(for: otherForbidden), "This account is not allowed to publish this party.")

        XCTAssertFalse(NativePartyStudioError.needsEmailConfirmation(BytspotAPIClient.APIError.server(status: 422, body: #"{"error":{"message":"Confirm your email to host a party."}}"#)))
        XCTAssertFalse(NativePartyStudioError.needsEmailConfirmation(URLError(.notConnectedToInternet)))
        XCTAssertFalse(NativePartyStudioError.needsEmailConfirmation(NativePartyStudioError.validation("Confirm your email to host a party.")))
    }

    func testNativeHostStudioTemplateConfigurationRequiresMatchingSecureFormat() {
        let destinations = NativePartyHostDestinations(musicURL: "", merchURL: "", websiteURL: "", primarySocialPlatform: .instagram, primarySocialURL: "https://instagram.com/host")
        let release = NativePartyDraftInput(templateID: .releaseParty, title: "The Drop", tagline: "Tonight", startsAt: Date(), venueName: "The Loft", capacity: 40, accessMode: .freeRSVP, requiredMembershipTier: .green, hostDestinations: destinations, audienceCircleIDs: [], itinerary: [], ticketTiers: [], cohosts: [], templateConfiguration: .releaseParty(.mix, ""))
        XCTAssertEqual(release.validationMessage, "Add the release title.")

        let hiddenPopUp = NativePartyDraftInput(templateID: .popUp, title: "Secret Drop", tagline: "Tonight", startsAt: Date(), venueName: "The Loft", capacity: 40, accessMode: .freeRSVP, requiredMembershipTier: .green, hostDestinations: destinations, audienceCircleIDs: [], itinerary: [], ticketTiers: [], cohosts: [], templateConfiguration: .popUp(.afterApproval))
        XCTAssertEqual(hiddenPopUp.validationMessage, "Hidden Pop-Up hides the venue until you approve a guest, so the door must be Private Approval. Change the format, or switch the door to Private Approval.")

        let privateParty = NativePartyDraftInput(templateID: .privateParty, title: "After Hours", tagline: "Tonight", startsAt: Date(), venueName: "The Loft", capacity: 12, accessMode: .privateApproval, requiredMembershipTier: .green, hostDestinations: destinations, audienceCircleIDs: [], itinerary: [], ticketTiers: [], cohosts: [], templateConfiguration: .privateParty(.namedGuestsPlusOne))
        XCTAssertNil(privateParty.validationMessage)
        XCTAssertEqual((privateParty.rpcInput["templateConfig"] as? [String: Any])?["guestPolicy"] as? String, "named-guests-plus-one")
    }

    func testPaidTicketBlockedByAfterApprovalNamesTheControlAndTheFix() {
        // The host picks Paid Ticket on the door step while the disclosure was
        // set two steps earlier. The old message said only "require host
        // approval", naming neither the control nor a way out.
        let destinations = NativePartyHostDestinations(musicURL: "", merchURL: "", websiteURL: "", primarySocialPlatform: .instagram, primarySocialURL: "https://instagram.com/host")
        let paidAfterApproval = NativePartyDraftInput(templateID: .listeningParty, title: "Champagne pop", tagline: "One moment.", startsAt: Date(), venueName: "The Roof", locationDisclosure: .afterApproval, capacity: 20, accessMode: .paidTicket, requiredMembershipTier: .green, hostDestinations: destinations, audienceCircleIDs: [], itinerary: [], ticketTiers: [NativePartyTicketTier(name: "First Drop", priceCents: 2500, quantity: 20, requiredMembershipTier: .green)], cohosts: [], templateConfiguration: .listeningParty(.listeningSession))
        let message = paidAfterApproval.validationMessage
        XCTAssertNotNil(message)
        XCTAssertTrue(message?.contains("Location on Party Pass") == true, "names the control the host must change")
        XCTAssertTrue(message?.contains("Public") == true, "offers the fix that keeps the ticket price")

        // Setting the disclosure public clears it without touching the price.
        let paidPublic = NativePartyDraftInput(templateID: .listeningParty, title: "Champagne pop", tagline: "One moment.", startsAt: Date(), venueName: "The Roof", locationDisclosure: .public, capacity: 20, accessMode: .paidTicket, requiredMembershipTier: .green, hostDestinations: destinations, audienceCircleIDs: [], itinerary: [], ticketTiers: [NativePartyTicketTier(name: "First Drop", priceCents: 2500, quantity: 20, requiredMembershipTier: .green)], cohosts: [], templateConfiguration: .listeningParty(.listeningSession))
        XCTAssertNil(paidPublic.validationMessage)
    }

    func testHostTaxonomyTagsRideOnExistingTemplateConfigWithoutChangingKind() {
        var taxonomy = NativeHostTaxonomySelection.default
        taxonomy.select(category: .nightlife)
        taxonomy.select(type: NativeHostType.type(id: "afrobeats")!)
        taxonomy.format = .rooftop
        taxonomy.age = .twentyOnePlus
        XCTAssertEqual(taxonomy.type.printer, .popUp)
        XCTAssertEqual(taxonomy.rpcTags["hostCategory"], "nightlife")
        XCTAssertEqual(taxonomy.rpcTags["hostType"], "afrobeats")
        XCTAssertEqual(taxonomy.rpcTags["hostFormat"], "rooftop")
        XCTAssertEqual(taxonomy.rpcTags["hostAge"], "21-plus")

        let destinations = NativePartyHostDestinations(musicURL: "", merchURL: "", websiteURL: "", primarySocialPlatform: .instagram, primarySocialURL: "https://instagram.com/host")
        let draft = NativePartyDraftInput(
            templateID: taxonomy.type.printer,
            title: "Afrobeats rooftop",
            tagline: "One room.",
            startsAt: Date(),
            venueName: "Colony Square",
            capacity: NativeHostTaxonomySelection.recommendedCapacity,
            accessMode: .freeRSVP,
            requiredMembershipTier: .green,
            hostDestinations: destinations,
            audienceCircleIDs: [],
            itinerary: [],
            ticketTiers: [],
            cohosts: [],
            templateConfiguration: .popUp(.public),
            taxonomy: taxonomy
        )
        XCTAssertNil(draft.validationMessage)
        let config = draft.rpcInput["templateConfig"] as? [String: Any]
        XCTAssertEqual(config?["kind"] as? String, "pop-up")
        XCTAssertEqual(config?["hostCategory"] as? String, "nightlife")
        XCTAssertEqual(config?["hostType"] as? String, "afrobeats")
        XCTAssertEqual(config?["hostFormat"] as? String, "rooftop")
        XCTAssertEqual(draft.rpcInput["capacity"] as? Int, 20)
        XCTAssertEqual(draft.rpcInput["templateId"] as? String, "pop-up")
    }

    func testPartyShareQRRendersConcreteImageWithDarkModules() throws {
        let image = NativePartyShareQR.image("https://bytspot.app/party/party-1")
        let cgImage = try XCTUnwrap(image.cgImage)
        XCTAssertGreaterThan(cgImage.width, 0)
        XCTAssertGreaterThan(cgImage.height, 0)

        let width = 64
        let height = 64
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }

        XCTAssertTrue(rendered)
        let hasDarkModule = stride(from: 0, to: pixels.count, by: 4).contains { index in
            pixels[index] < 64 && pixels[index + 1] < 64 && pixels[index + 2] < 64
        }
        XCTAssertTrue(hasDarkModule, "The Party share QR must contain visible scannable modules.")
    }

    func testSuccessfulPartyPublishClearsProgressBeforePartyPassIsShown() {
        let party = NativePublishedParty(
            id: "party-1",
            shareURL: URL(string: "https://bytspot.app/party/party-1")!,
            passCode: "BYT-1234",
            draft: partyDraft()
        )
        var presentation = NativePartyPassPresentation()
        presentation.message = "Preparing Party media…"

        presentation.completePublish(with: party)

        XCTAssertTrue(presentation.isPartyPassVisible)
        XCTAssertEqual(presentation.party, party)
        XCTAssertEqual(presentation.message, "")
    }

    func testArrivalLookupFailureAfterPublishKeepsPartyPassAndClearStatus() {
        let party = NativePublishedParty(
            id: "party-1",
            shareURL: URL(string: "https://bytspot.app/party/party-1")!,
            passCode: "BYT-1234",
            draft: partyDraft()
        )
        var presentation = NativePartyPassPresentation()
        presentation.message = "Preparing Party media…"
        presentation.completePublish(with: party)

        presentation.completeArrivalLookupFailure()

        XCTAssertTrue(presentation.isPartyPassVisible)
        XCTAssertEqual(presentation.party, party)
        XCTAssertEqual(presentation.message, "")
    }

    func testHostIdentityValidatesHandlesAndDecodesProfilePayloadInOrder() {
        // Socials take handles, links take HTTPS, handle rules enforced.
        XCTAssertNil(NativeHostIdentityDestination(kind: .instagram, value: "@MidtownJohn", primary: true).validationMessage)
        XCTAssertNotNil(NativeHostIdentityDestination(kind: .instagram, value: "https://instagram.com/host", primary: false).validationMessage)
        XCTAssertNil(NativeHostIdentityDestination(kind: .music, value: "https://music.example.com", primary: false).validationMessage)
        XCTAssertNotNil(NativeHostIdentityDestination(kind: .music, value: "http://insecure.example.com", primary: false).validationMessage)
        XCTAssertNotNil(NativeHostIdentity(handle: "x", destinations: []).validationMessage)
        XCTAssertNil(NativeHostIdentity(handle: "@midtownjohn", destinations: []).validationMessage)

        // Payload decode preserves the host's order and the primary flag.
        let payload: [String: Any] = ["handle": "midtownjohn", "destinations": [
            ["kind": "tiktok", "value": "@midtownjohn", "primary": true],
            ["kind": "music", "value": "https://music.example.com/host"],
            ["kind": "unknown", "value": "x"],
        ]]
        let identity = NativeHostIdentity.fromPayload(payload)
        XCTAssertEqual(identity.handle, "@midtownjohn")
        XCTAssertEqual(identity.destinations.map(\.kind), [.tiktok, .music])
        XCTAssertEqual(identity.destinations.first?.primary, true)
        XCTAssertEqual(NativeHostIdentity.fromPayload([String: Any]()), .empty)

        // Round-trip: rpcInput carries order and only flags the primary.
        let rpc = identity.rpcInput
        XCTAssertEqual(rpc["handle"] as? String, "@midtownjohn")
        let entries = rpc["destinations"] as? [[String: Any]]
        XCTAssertEqual(entries?.map { $0["kind"] as? String }, ["tiktok", "music"])
        XCTAssertEqual(entries?.first?["primary"] as? Bool, true)
        XCTAssertNil(entries?.last?["primary"])

        // A cleared editor is still a persistable identity: save must send
        // destinations: [] so publish cannot snapshot a stale profile.
        let cleared = NativeHostIdentity.empty.rpcInput
        XCTAssertEqual((cleared["destinations"] as? [[String: Any]])?.isEmpty, true)
        XCTAssertNil(cleared["handle"])
        XCTAssertTrue(NativeHostIdentity.empty == NativeHostIdentity(handle: "", destinations: []))
    }

    func testRunOfShowClockMathRollsToNextDayAndDerivesNowWithFallback() {
        let calendar = Calendar(identifier: .gregorian)
        let start = calendar.date(from: DateComponents(year: 2026, month: 8, day: 10, hour: 20, minute: 0))!

        // Same-evening beat: simple positive offset.
        let tenPM = calendar.date(from: DateComponents(year: 2026, month: 8, day: 10, hour: 22, minute: 0))!
        XCTAssertEqual(NativeRunOfShowSchedule.offsetMinutes(pickedTime: tenPM, startsAt: start, calendar: calendar), 120)
        // A beat "earlier" than the start rolls to the next day (all-day model).
        let oneAM = calendar.date(from: DateComponents(year: 2026, month: 8, day: 10, hour: 1, minute: 30))!
        XCTAssertEqual(NativeRunOfShowSchedule.offsetMinutes(pickedTime: oneAM, startsAt: start, calendar: calendar), 330)
        XCTAssertEqual(NativeRunOfShowSchedule.beatDate(offsetMinutes: 330, startsAt: start), start.addingTimeInterval(330 * 60))

        // "Now" selection: latest beat at-or-before now while the party runs.
        let beats = [start, start.addingTimeInterval(2 * 3600)]
        XCTAssertNil(NativeRunOfShowSchedule.currentBeatIndex(beats: beats, endsAt: nil, now: start.addingTimeInterval(-60)))
        XCTAssertEqual(NativeRunOfShowSchedule.currentBeatIndex(beats: beats, endsAt: nil, now: start.addingTimeInterval(3600)), 0)
        XCTAssertEqual(NativeRunOfShowSchedule.currentBeatIndex(beats: beats, endsAt: nil, now: start.addingTimeInterval(2 * 3600 + 60)), 1)
        // Fallback close: no endsAt → last beat + 60m ends the show.
        XCTAssertNil(NativeRunOfShowSchedule.currentBeatIndex(beats: beats, endsAt: nil, now: start.addingTimeInterval(3 * 3600 + 60)))
        // Host end wins over the fallback.
        XCTAssertNil(NativeRunOfShowSchedule.currentBeatIndex(beats: beats, endsAt: start.addingTimeInterval(2 * 3600 + 30 * 60), now: start.addingTimeInterval(2 * 3600 + 45 * 60)))
    }

    func testNativePartyPassDecodesScheduledBeatsSortedAndFailsClosedPerBeat() {
        let row: [String: Any] = ["runOfShow": [
            ["title": "Headliner", "scheduledAt": "2026-08-10T22:00:00.000Z"],
            ["title": "Doors open", "scheduledAt": "2026-08-10T20:00:00.000Z"],
            ["title": "Broken beat"],
        ]]
        let beats = NativePartyPassAPI.beats(from: row)
        XCTAssertEqual(beats.map(\.title), ["Doors open", "Headliner"])
        XCTAssertEqual(NativePartyPassAPI.beats(from: [:]), [])
    }

    // ─── The floor a Party sells beyond its door ─────────────────────────

    private func sessionRow(_ over: [String: Any] = [:]) -> [String: Any] {
        var row: [String: Any] = [
            "id": "session-1", "name": "Front Table", "kind": "table",
            "startsAt": "2026-08-10T23:00:00.000Z", "endsAt": "2026-08-11T03:00:00.000Z",
            "venueName": NSNull(), "latitude": NSNull(), "longitude": NSNull(),
            "bottleCount": 4, "bottleTerms": "included", "priceCents": 90000,
            "remaining": 2, "state": "open",
        ]
        over.forEach { row[$0.key] = $0.value }
        return row
    }

    func testPartySessionPriceNeverAppearsWithoutItsTerms() {
        // $200 under a minimum is not $200: bottles are bought on top, so the
        // bare number would quote a price nobody can pay. $900 all-in is the
        // whole bill and stands alone.
        let floor = NativePartyPassAPI.sessions(from: ["sessions": [
            sessionRow(),
            sessionRow(["id": "session-2", "bottleTerms": "minimum", "priceCents": 20000, "bottleCount": 2]),
        ]])

        XCTAssertEqual(floor.map(\.priceLabel), ["$900", "$200 + bottles"])
        XCTAssertEqual(floor.map(\.bottleLabel), ["4 bottles included", "2 bottles minimum"])
    }

    func testPartySessionDroppedRatherThanGuessedWhenTermsOrPriceAreMissing() {
        // Defaulting terms to `included` would turn a minimum into a whole
        // price, which is the exact lie the terms exist to prevent.
        let floor = NativePartyPassAPI.sessions(from: ["sessions": [
            sessionRow(["id": "no-terms", "bottleTerms": NSNull()]),
            sessionRow(["id": "unknown-terms", "bottleTerms": "on-request"]),
            sessionRow(["id": "no-price", "priceCents": NSNull()]),
            sessionRow(["id": "no-state", "state": NSNull()]),
            sessionRow(["id": "kept"]),
        ]])

        XCTAssertEqual(floor.map(\.id), ["kept"])
        XCTAssertEqual(NativePartyPassAPI.sessions(from: [:]), [])
    }

    func testPartySessionStatesFullAndPassedAsDifferentFacts() {
        // One says come back for the next one; the other says this already
        // happened. Collapsing them would send a guest to a door that shut.
        let floor = NativePartyPassAPI.sessions(from: ["sessions": [
            sessionRow(["id": "open", "remaining": 1, "state": "open"]),
            sessionRow(["id": "full", "remaining": 0, "state": "full"]),
            sessionRow(["id": "passed", "remaining": 3, "state": "passed"]),
        ]])

        XCTAssertEqual(floor.map(\.availabilityLabel), ["1 left", "Full", "Passed"])
        XCTAssertEqual(floor.map(\.isTakeable), [true, false, false])
    }

    func testPartySessionPassedNeverShowsAUnitCount() {
        // Units remain on a session that already started, and printing them
        // beside a passed session would read as availability.
        let passed = NativePartyPassAPI.sessions(from: ["sessions": [sessionRow(["state": "passed", "remaining": 3])]])
        XCTAssertEqual(passed.first?.availabilityLabel, "Passed")
        XCTAssertFalse(passed.first?.availabilityLabel.contains("3") ?? true)
    }

    func testAfterHoursSessionCarriesItsOwnAddressAndSilenceMeansThePartys() {
        let floor = NativePartyPassAPI.sessions(from: ["sessions": [
            sessionRow(),
            sessionRow([
                "id": "session-2", "name": "After Hours", "kind": "after-hours",
                "startsAt": "2026-08-11T03:30:00.000Z", "endsAt": "2026-08-11T07:00:00.000Z",
                "venueName": "The Annex", "latitude": 33.77, "longitude": -84.36,
            ]),
        ]])

        XCTAssertFalse(floor[0].isElsewhere)
        XCTAssertNil(floor[0].venueName)
        XCTAssertTrue(floor[1].isElsewhere)
        XCTAssertTrue(floor[1].isAfterHours)
        XCTAssertEqual(floor[1].venueName, "The Annex")
        // And it begins after the Party's own end, which is the point of it.
        XCTAssertGreaterThan(floor[1].startsAt, floor[0].endsAt ?? .distantPast)
    }

    func testPartySessionStatesBothCoordinatesOrNeither() {
        // Half an address cannot be put on a map.
        let floor = NativePartyPassAPI.sessions(from: ["sessions": [
            sessionRow(["venueName": "The Annex", "latitude": 33.77, "longitude": NSNull()]),
        ]])
        XCTAssertNil(floor.first?.latitude)
        XCTAssertNil(floor.first?.longitude)
        // The name survives: a guest can still be told where to go.
        XCTAssertEqual(floor.first?.venueName, "The Annex")
    }

    func testFreeDoorStillCarriesAPricedFloor() {
        // Bottles are charged on top of admission, never instead of it, so a
        // free-entry Party saying only "RSVP" tells the cheaper half.
        let row: [String: Any] = [
            "source": "host-studio-party", "id": "party-1", "title": "First Listen",
            "scheduledDate": "Sat, Aug 10", "accessMode": "free-rsvp", "tier": "green",
            "locationDisclosure": "public", "locationLabel": "The Basement",
            "sessions": [sessionRow()],
        ]
        let record = NativePartyPassAPI.sessions(from: row)
        XCTAssertEqual(record.count, 1)
        XCTAssertEqual(record.first?.priceLabel, "$900")
    }

    func testPartySessionSpeaksItsWholeOfferToVoiceOver() {
        let session = NativePartyPassAPI.sessions(from: ["sessions": [
            sessionRow(["bottleTerms": "minimum", "priceCents": 20000, "bottleCount": 2, "venueName": "The Annex"]),
        ]]).first
        XCTAssertEqual(session?.priceLabel, "$200 + bottles")
        XCTAssertEqual(session?.bottleLabel, "2 bottles minimum")
        XCTAssertEqual(session?.availabilityLabel, "2 left")
    }

    func testNativePartyPassProjectsOnlyCanonicalOfficialHostDestinations() {
        // New ordered identity list: order preserved, primary flagged, and a
        // raw URL can never render as a label.
        let identityRow: [String: Any] = ["host": [
            "handle": "midtownjohn",
            "destinationList": [
                ["kind": "instagram", "label": "@MidtownJohn", "url": "https://instagram.com/MidtownJohn", "primary": true],
                ["kind": "music", "label": "Music", "url": "https://music.example.com/host"],
                ["kind": "merch", "label": "https://leaky.example.com", "url": "https://leaky.example.com"],
                ["kind": "website", "label": "Website", "url": "http://insecure.example.com"],
            ],
        ]]
        let identityDestinations = NativePartyPassAPI.destinations(from: identityRow)
        XCTAssertEqual(identityDestinations.map(\.kind), [.instagram, .music])
        XCTAssertEqual(identityDestinations.first?.label, "@MidtownJohn")
        XCTAssertEqual(identityDestinations.first?.primary, true)
        XCTAssertEqual(NativePartyPassAPI.hostHandle(from: identityRow), "@midtownjohn")

        // Legacy object fallback still projects for already-published parties.
        let legacyRow: [String: Any] = [
            "musicUrl": "https://music.example.com/root-alias",
            "host": ["destinations": [
                "musicUrl": "https://music.example.com/host",
                "merchUrl": "http://insecure.example.com",
                "primarySocial": ["platform": "Instagram", "url": "https://instagram.com/host"],
            ]],
        ]
        let destinations = NativePartyPassAPI.destinations(from: legacyRow)
        XCTAssertEqual(destinations.map(\.kind), [.music, .instagram])
        XCTAssertEqual(destinations.last?.label, "Instagram")
        XCTAssertNil(NativePartyPassAPI.hostHandle(from: legacyRow))
        // A crafted URL as the legacy platform never renders as public text.
        let leakyLegacy: [String: Any] = ["host": ["destinations": ["primarySocial": ["platform": "https://evil.example.com", "url": "https://instagram.com/host"]]]]
        XCTAssertEqual(NativePartyPassAPI.destinations(from: leakyLegacy).map(\.label), ["Social"])
        // Root-level aliases and non-HTTPS links never reach recipients.
        XCTAssertEqual(NativePartyPassAPI.destinations(from: ["musicUrl": "https://music.example.com/root-alias"]), [])
    }

    @MainActor
    func testCheckInSendsCoordinateOnlyForARealFixAndPromisesPointsAccordingly() {
        let venue = NativeVenueSummary(id: "v1", name: "Bar Marilou", category: "bar", address: "1 Peachtree", distance: "0.1 mi", rating: 4.5, latitude: 33.7866, longitude: -84.3833, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: ""), verifiedPatchId: nil, imageUrl: nil)

        // No fix: no coordinate on the wire, so the server can only record a
        // self-reported tap - and the copy must not promise points for it.
        let bare = NativeVenueDetailContract.checkinInput(venueID: venue.id, idempotencyKey: "k", coordinate: nil)
        XCTAssertNil(bare["lat"])
        XCTAssertNil(bare["lng"])
        XCTAssertFalse(NativeVenueDetailPresentation.isAtVenue(nil, venue: venue))

        // A fallback coordinate is not a fix. Sending it would claim a member
        // is standing somewhere the device never reported.
        XCTAssertNil(NativeVenueDetailContract.checkinInput(venueID: venue.id, idempotencyKey: "k", coordinate: .midtown)["lat"])
        XCTAssertFalse(NativeVenueDetailPresentation.isAtVenue(.midtown, venue: venue))

        // A real fix at the door travels, and is inside the fence.
        let atDoor = NativeLocationCoordinate(latitude: 33.7868, longitude: -84.3835, isFallback: false)
        let sent = NativeVenueDetailContract.checkinInput(venueID: venue.id, idempotencyKey: "k", coordinate: atDoor)
        XCTAssertEqual(sent["lat"] as? Double, 33.7868)
        XCTAssertEqual(sent["lng"] as? Double, -84.3835)
        XCTAssertTrue(NativeVenueDetailPresentation.isAtVenue(atDoor, venue: venue))

        // A real fix a kilometre away still travels - the server records the
        // distance - but it is not at the venue.
        XCTAssertFalse(NativeVenueDetailPresentation.isAtVenue(NativeLocationCoordinate(latitude: 33.7960, longitude: -84.3833, isFallback: false), venue: venue))
    }

    func testCheckInCoordinateRejectsStaleAndInaccurateFixes() {
        let now = Date()
        let here = CLLocationCoordinate2D(latitude: 33.7866, longitude: -84.3833)
        let fresh = CLLocation(coordinate: here, altitude: 0, horizontalAccuracy: 12, verticalAccuracy: 12, timestamp: now)
        XCTAssertNotNil(NativeLocationStore.coordinateForCheckIn(location: fresh, now: now))

        // A check-in claims "I am here now". An hour-old fix cannot support it.
        let stale = CLLocation(coordinate: here, altitude: 0, horizontalAccuracy: 12, verticalAccuracy: 12, timestamp: now.addingTimeInterval(-3600))
        XCTAssertNil(NativeLocationStore.coordinateForCheckIn(location: stale, now: now))

        // An accuracy wider than the fence cannot decide the fence.
        let vague = CLLocation(coordinate: here, altitude: 0, horizontalAccuracy: 900, verticalAccuracy: 12, timestamp: now)
        XCTAssertNil(NativeLocationStore.coordinateForCheckIn(location: vague, now: now))
        XCTAssertNil(NativeLocationStore.coordinateForCheckIn(location: nil, now: now))
    }

    func testUnverifiedCheckInPromisesNoPoints() {
        let venue = NativeVenueSummary(id: "v1", name: "Bar Marilou", category: "bar", address: "1 Peachtree", distance: "0.1 mi", rating: nil, latitude: 33.7866, longitude: -84.3833, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: ""), verifiedPatchId: nil, imageUrl: nil)
        let unproven = NativeManualCheckInRecord.manual(venue: venue, idempotencyKey: "k", atVenue: false)
        XCTAssertEqual(unproven.pointsAwarded, 0)
        XCTAssertEqual(unproven.pointsLine, "No points · unverified")
        XCTAssertEqual(unproven.trustLabel, "Self-reported")

        let proven = NativeManualCheckInRecord.manual(venue: venue, idempotencyKey: "k", atVenue: true)
        XCTAssertEqual(proven.pointsAwarded, 10)
        XCTAssertEqual(proven.pointsLine, "+10 pending points")
        XCTAssertEqual(proven.trustLabel, "Location checked")
    }

    func testDisclosureAttributesTheDoorItWroteAndOnlyThatDoor() {
        // Choosing "after approval" from a public door moves the door, and that
        // move is the host's to be told about.
        let moved = NativeHostDoorAttribution.applyDisclosure(
            .afterApproval,
            to: .init(accessMode: .freeRSVP, owner: .host),
        )
        XCTAssertEqual(moved.accessMode, .privateApproval)
        XCTAssertEqual(moved.owner, .disclosure)
        XCTAssertTrue(NativeHostDoorAttribution.showsAttribution(moved))

        // A host already on Private Approval had nothing written for them, so
        // there is nothing to attribute.
        let untouched = NativeHostDoorAttribution.applyDisclosure(
            .afterApproval,
            to: .init(accessMode: .privateApproval, owner: .host),
        )
        XCTAssertEqual(untouched.accessMode, .privateApproval)
        XCTAssertFalse(NativeHostDoorAttribution.showsAttribution(untouched))
    }

    func testAttributionClearsWhenTheHostTakesTheDoorBack() {
        let auto = NativeHostDoorAttribution.applyDisclosure(
            .afterApproval,
            to: .init(accessMode: .freeRSVP, owner: .host),
        )
        XCTAssertTrue(NativeHostDoorAttribution.showsAttribution(auto))

        // Re-picking the same door by hand makes it the host's choice, so the
        // note must stop claiming the app made it.
        let owned = NativeHostDoorAttribution.applyHostChoice(.privateApproval)
        XCTAssertEqual(owned.accessMode, .privateApproval)
        XCTAssertEqual(owned.owner, .host)
        XCTAssertFalse(NativeHostDoorAttribution.showsAttribution(owned))

        // Moving disclosure off after-approval also ends the attribution, even
        // though the door it wrote stays put.
        let released = NativeHostDoorAttribution.applyDisclosure(
            .public,
            to: .init(accessMode: .privateApproval, owner: .disclosure),
        )
        XCTAssertEqual(released.accessMode, .privateApproval)
        XCTAssertEqual(released.owner, .host)
        XCTAssertFalse(NativeHostDoorAttribution.showsAttribution(released))

        // Disclosure hands back only a door it took. A type-owned door stays
        // type-owned so a later type switch can still release it.
        let typeOwned = NativeHostDoorAttribution.applyDisclosure(
            .public,
            to: .init(accessMode: .privateApproval, owner: .type),
        )
        XCTAssertEqual(typeOwned.owner, .type)
    }

    func testNightlifeAndPublicMeetTypesCanReachTicketAndRSVPDoors() {
        // The private-party printer allows exactly one door, so any type wearing
        // it is locked out of Ticket and RSVP. Nightlife runs on a venue door.
        for id in ["afrobeats", "club", "lounge", "after-hours", "cruise"] {
            XCTAssertNotEqual(NativeHostType.type(id: id)?.printer, .privateParty, id)
        }

        // A house, a birthday, and a garage are genuinely private and keep it.
        for id in ["house", "rooftop-party", "pool", "birthday", "garage-meet"] {
            XCTAssertEqual(NativeHostType.type(id: id)?.printer, .privateParty, id)
        }

        // Nightlife exists to sell a door: no type in it may be private-only.
        let nightlife = NativeHostType.types(in: .nightlife)
        XCTAssertEqual(nightlife.count, 4)
        XCTAssertTrue(nightlife.allSatisfy { $0.printer != .privateParty })
    }

    func testTypeHandsTheDoorBackWhenTheHostLeavesAnApprovalOnlyFormat() {
        let house = NativeHostType.type(id: "house")
        let club = NativeHostType.type(id: "club")
        XCTAssertEqual(house?.door.allowedDoors, [.privateApproval])
        XCTAssertEqual(club?.door.allowedDoors.count, 3)

        // An approval-only type takes the door and is recorded as its owner.
        let locked = NativeHostDoorAttribution.applyType(
            allowedDoors: [.privateApproval],
            openingDoor: .privateApproval,
            to: .init(accessMode: .freeRSVP, owner: .host)
        )
        XCTAssertEqual(locked.accessMode, .privateApproval)
        XCTAssertEqual(locked.owner, .type)

        // Switching to a public-capable type must release that lock, or
        // Nightlife inherits the House party door and Ticket stays unreachable.
        let released = NativeHostDoorAttribution.applyType(
            allowedDoors: NativePartyAccessMode.allCases,
            openingDoor: .freeRSVP,
            to: .init(accessMode: .privateApproval, owner: .type)
        )
        XCTAssertEqual(released.accessMode, .freeRSVP)
        XCTAssertEqual(released.owner, .type)

        // A Private Approval door the host picked is theirs and must survive a
        // type switch untouched.
        let hostOwned = NativeHostDoorAttribution.applyType(
            allowedDoors: NativePartyAccessMode.allCases,
            openingDoor: .freeRSVP,
            to: .init(accessMode: .privateApproval, owner: .host)
        )
        XCTAssertEqual(hostOwned.accessMode, .privateApproval)
        XCTAssertEqual(hostOwned.owner, .host)

        // A paid door the host chose survives a switch between public types.
        let paid = NativeHostDoorAttribution.applyType(
            allowedDoors: NativePartyAccessMode.allCases,
            openingDoor: .freeRSVP,
            to: .init(accessMode: .paidTicket, owner: .host)
        )
        XCTAssertEqual(paid.accessMode, .paidTicket)
    }

    func testDoorPolicyLeadsWithTicketButNeverPreselectsAMoneyRail() {
        // Nightlife reads Ticket first, because that is the format's business.
        XCTAssertEqual(NativeHostDoorPolicy.ticketedDoor.allowedDoors.first, .paidTicket)
        XCTAssertEqual(NativeHostDoorPolicy.openDoor.allowedDoors.first, .freeRSVP)

        // This build pays hosts by hand, so no type may preselect Paid Ticket.
        for policy in [NativeHostDoorPolicy.approvalOnly, .openDoor, .ticketedDoor] {
            XCTAssertNotEqual(policy.defaultDoor, .paidTicket)
            XCTAssertTrue(policy.allowedDoors.contains(policy.defaultDoor))
        }
        XCTAssertEqual(NativeHostDoorPolicy.approvalOnly.defaultDoor, .privateApproval)
        XCTAssertNotNil(NativeHostDoorPolicy.approvalOnly.singleDoorExplanation)
        XCTAssertNil(NativeHostDoorPolicy.ticketedDoor.singleDoorExplanation)
    }

    func testEveryTypeOffersAtLeastOneDoorItsPrinterCanExpress() {
        for type in NativeHostType.catalog {
            let configuration: NativePartyTemplateConfiguration = type.printer == .privateParty
                ? .privateParty(.namedGuests)
                : .popUp(.public)
            let doors = type.availableDoors(for: configuration)
            XCTAssertFalse(doors.isEmpty, type.id)
            XCTAssertTrue(doors.contains(type.openingDoor(for: configuration)), type.id)
            // The private-party printer has one legal door, so only approval-only
            // types may wear it.
            if type.printer == .privateParty { XCTAssertEqual(type.door, .approvalOnly, type.id) }
        }
    }

    func testFormatChipsAreScopedToTheSelectedCategoryAndClearedOnSwitch() {
        for category in NativeHostCategory.allCases {
            XCTAssertFalse(category.formats.isEmpty, category.rawValue)
        }
        XCTAssertTrue(NativeHostCategory.cars.formats.contains(.garage))
        XCTAssertFalse(NativeHostCategory.food.formats.contains(.garage))

        // A format that does not survive the new category must not ride along.
        var taxonomy = NativeHostTaxonomySelection.default
        taxonomy.format = .house
        if let club = NativeHostType.type(id: "club") { taxonomy.select(type: club) }
        XCTAssertEqual(taxonomy.category, .nightlife)
        XCTAssertNil(taxonomy.format)
        XCTAssertNil(taxonomy.rpcTags["hostFormat"])
    }

    @MainActor
    func testPartySharePresentationAnchorsPopoverToPresenterView() throws {
        let presenter = UIViewController()
        presenter.view = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))

        let activity = NativePartySharePresentation.activityController(
            for: try XCTUnwrap(URL(string: "https://bytspot.app/party/party-1")),
            presenter: presenter
        )
        let popover = try XCTUnwrap(activity.popoverPresentationController)

        XCTAssertTrue(popover.sourceView === presenter.view)
        XCTAssertEqual(popover.sourceRect, presenter.view.bounds)
        XCTAssertEqual(popover.permittedArrowDirections, [])
    }

    @MainActor
    func testPartyShareTopPresenterWalksToDeepestPresentedController() throws {
        // The share sheet must present from the topmost presented controller;
        // presenting from the window root fails silently when Host Studio is
        // already shown inside a sheet.
        //
        // The window must be built against a live window scene: under the
        // explicit scene manifest a `UIWindow(frame:)` has no `windowScene`,
        // so it never appears in `scene.windows` and `topPresenter()` cannot
        // reach it.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let root = UIViewController()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        window.rootViewController = root
        window.makeKeyAndVisible()
        let sheet = UIViewController()
        root.present(sheet, animated: false)

        let presenter = NativePartySharePresentation.topPresenter()
        XCTAssertTrue(presenter === sheet)
        window.isHidden = true
    }

    func testFindDecoderReadsProvenanceAndHoldsTheDetailsLock() {
        let payload: [String: Any] = ["results": [
            ["origin": "index", "id": "v1", "slug": "the-basement", "googlePlaceId": "gp-A", "name": "The Basement", "address": "123 Edgewood", "lat": 33.75, "lng": -84.37, "category": "club", "imageUrl": "https://img/1", "capability": "details"],
            ["origin": "resolved", "id": "gp:gp-B", "slug": NSNull(), "googlePlaceId": "gp-B", "name": "Highland Bakery", "address": "644 N Highland", "lat": 33.77, "lng": -84.35, "category": "bakery", "capability": "details"],
        ], "source": "index+resolved"]
        let rows = NativeFindDecoder.rows(from: payload)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].origin, .index)
        XCTAssertEqual(rows[0].slug, "the-basement")
        XCTAssertEqual(NativeFindPresentation.provenanceBadge(for: rows[0]), "In Bytspot")
        XCTAssertEqual(rows[1].origin, .resolved)
        XCTAssertNil(rows[1].slug)
        XCTAssertEqual(rows[1].id, "gp:gp-B")
        XCTAssertEqual(NativeFindPresentation.provenanceBadge(for: rows[1]), "From the web")
        // The lock: no Find row — index or resolved — ever offers Book/Request.
        XCTAssertFalse(NativeFindPresentation.showsBookOrRequest(for: rows[0]))
        XCTAssertFalse(NativeFindPresentation.showsBookOrRequest(for: rows[1]))
        XCTAssertEqual(NativeFindPresentation.actionLabel(for: rows[1]), "Details")
    }

    func testFindDecoderSkipsRowsMissingIdentity() {
        let payload: [String: Any] = ["results": [
            ["origin": "resolved", "name": "No id"],
            ["origin": "index", "id": "v1"],
            ["origin": "index", "id": "v2", "name": "Kept"],
        ]]
        let rows = NativeFindDecoder.rows(from: payload)
        XCTAssertEqual(rows.map(\.id), ["v2"])
    }

    // MARK: - Find → Map staging (Find polish)

    func testFindResultToVenueSummaryStagesWithUnknownParkingMarker() {
        let result = NativeFindResult(origin: .resolved, id: "gp-1", slug: nil, googlePlaceId: "ChIJ", name: "Ponce City Market", address: "675 Ponce De Leon Ave", latitude: 33.7726, longitude: -84.3654, category: "dining", imageURL: nil, capability: "details")
        let venue = result.toVenueSummary()
        XCTAssertNotNil(venue)
        XCTAssertEqual(venue?.name, "Ponce City Market")
        XCTAssertEqual(venue?.category, "dining")
        XCTAssertFalse(venue?.parking.isKnown ?? true, "Find-derived venue must carry isKnown=false")
        XCTAssertEqual(venue?.latitude, 33.7726)
    }

    func testFindResultWithoutCoordinatesReturnsNilVenue() {
        let noCoords = NativeFindResult(origin: .resolved, id: "gp-2", slug: nil, googlePlaceId: nil, name: "Nowhere", address: "Unknown", latitude: nil, longitude: nil, category: nil, imageURL: nil, capability: "details")
        XCTAssertNil(noCoords.toVenueSummary())
        let zeroCoords = NativeFindResult(origin: .resolved, id: "gp-3", slug: nil, googlePlaceId: nil, name: "Origin", address: "0,0", latitude: 0, longitude: 0, category: nil, imageURL: nil, capability: "details")
        XCTAssertNil(zeroCoords.toVenueSummary(), "(0,0) is not a valid venue coordinate")
    }

    func testParkingSummaryUnknownMarkerDefaultsToKnown() {
        let known = NativeParkingSummary(totalAvailable: 14, priceLabel: "$8/hr")
        XCTAssertTrue(known.isKnown, "Existing callers that omit isKnown must default to true")
        XCTAssertEqual(known.totalAvailable, 14)

        let unknown = NativeParkingSummary(totalAvailable: 0, priceLabel: "Check nearby", isKnown: false)
        XCTAssertFalse(unknown.isKnown)
        // Read sites must not display totalAvailable when isKnown is false.
        // unresolvedVenue uses this path.
        let unresolved = NativeLocationAwareUIContent.unresolvedVenue(id: "x", name: "X", category: "dining", address: "Addr", distance: "0.5 mi", imageURL: nil)
        XCTAssertFalse(unresolved.parking.isKnown, "unresolvedVenue must mark parking unknown")
    }

    func testVenueParkingCountsOnlyWhenServerSaysLive() {
        let spots: [[String: Any]] = [["name": "Deck A", "type": "garage", "available": 12, "total": 40, "pricePerHr": 6]]
        let live = NativeParkingSummary.fromVenuePayload(["freshness": "live", "totalAvailable": 12, "spots": spots])
        XCTAssertTrue(live.isKnown)
        XCTAssertEqual(live.totalAvailable, 12)
        XCTAssertEqual(live.priceLabel, "$6/hr")
        XCTAssertEqual(NativeParkingSummary.fromVenuePayload(["freshness": "live", "totalAvailable": 3, "spots": [["pricePerHr": 2.5]]]).priceLabel, "$2.50/hr")

        for payload: [String: Any]? in [nil, ["totalAvailable": 12, "spots": spots], ["freshness": "stale", "totalAvailable": 12, "spots": spots], ["freshness": "unknown", "totalAvailable": 0, "spots": []]] {
            let parking = NativeParkingSummary.fromVenuePayload(payload)
            XCTAssertFalse(parking.isKnown, "\(String(describing: payload))")
            XCTAssertEqual(parking.totalAvailable, 0)
            XCTAssertEqual(parking.priceLabel, "—")
        }
        XCTAssertEqual(NativeParkingSummary.fromVenuePayload(nil, fallbackPriceLabel: "$20").priceLabel, "$20")
    }

    private func decodeRecap(_ json: String) throws -> NativePartyRecap {
        try JSONDecoder().decode(NativePartyRecap.self, from: Data(json.utf8))
    }

    func testRecapTakedownNamesThePhotoNotTheSlot() throws {
        // Slot 1 was removed, so slots and array indices no longer agree and the
        // hole will be reused by the next upload. A takedown that named a slot
        // could take down whatever replaced what the host is looking at, so the
        // photo carries its own identity.
        let recap = try decodeRecap("""
        {"publishedAt":"2026-08-11T04:00:00Z","photoURLs":["https://api.test/media/parties/a","https://api.test/media/parties/b"],
         "photos":[{"id":"recap-a","position":0,"url":"https://api.test/media/parties/a"},
                   {"id":"recap-b","position":2,"url":"https://api.test/media/parties/b"}]}
        """)
        XCTAssertTrue(recap.isPublished)
        XCTAssertTrue(recap.isEditable)
        XCTAssertEqual(recap.addressablePhotos.map(\.position), [0, 2])
        // The second photo on screen is recap-b whatever slot it sits in.
        XCTAssertEqual(recap.addressablePhotos[1].id, "recap-b")
    }

    func testRecapWithoutPositionsStaysViewableButNotEditable() throws {
        // A server that predates positions can still be read. Keeping the
        // viewer and dropping the editor is the safe half to keep.
        let recap = try decodeRecap("""
        {"publishedAt":null,"photoURLs":["https://api.test/media/parties/a"]}
        """)
        XCTAssertFalse(recap.isPublished)
        XCTAssertFalse(recap.isEditable)
        XCTAssertTrue(recap.addressablePhotos.isEmpty)
        XCTAssertEqual(recap.photoURLs.count, 1)
    }

    // MARK: - Plans panel (Phase 1 iOS surface)

    private func decodePlan(_ json: String) throws -> NativePlan {
        try JSONDecoder().decode(NativePlan.self, from: Data(json.utf8))
    }

    func testPlanRowSubtitleAlwaysCarriesReadinessBesideStatus() {
        // A confirmed Plan whose only response was the host's is still not a
        // headcount. The row must say so out loud, because the whole rule
        // Plan is under is that a state chip never travels alone.
        let readiness = NativePlan.Readiness(going: 2, maybe: 0, pending: 1, declined: 0, total: 3)
        XCTAssertEqual(NativePlanDisplay.rowSubtitle(state: "confirmed", readiness: readiness), "Confirmed · 2 going · 1 pending")
        // Proposed and expired render the same shape; a Plan that ran out of
        // time is a real state and must not be printed as its lifecycle.
        let empty = NativePlan.Readiness(going: 1, maybe: 0, pending: 0, declined: 0, total: 1)
        XCTAssertEqual(NativePlanDisplay.rowSubtitle(state: "expired", readiness: empty), "Expired · 1 going")
    }

    func testPlanCapabilityLabelDoesNotPromoteAReference() {
        // A `details` item exists because Bytspot cannot settle it. The chip
        // must say Listed, never Book, or a Plan row would promise fulfilment
        // the app is structurally unable to deliver. Unknown server values
        // coerce to Listed too, so a future "reserve" or "book_now" cannot
        // render as a settlement chip until this client learns to honour it.
        XCTAssertEqual(NativePlanDisplay.capabilityLabel("details"), "Listed")
        XCTAssertEqual(NativePlanDisplay.capabilityLabel("book"), "Book")
        XCTAssertEqual(NativePlanDisplay.capabilityLabel("order"), "Order")
        XCTAssertEqual(NativePlanDisplay.capabilityLabel("request"), "Request")
        XCTAssertEqual(NativePlanDisplay.capabilityLabel("reserve"), "Listed")
        XCTAssertEqual(NativePlanDisplay.capabilityLabel("book_now"), "Listed")
        XCTAssertEqual(NativePlanDisplay.capabilityLabel(""), "Listed")
        // The plan row may not keep a private vocabulary.
        for capability in NativeDiscoverBookableCapability.displayOrder where capability != .redirect {
            XCTAssertEqual(NativePlanDisplay.capabilityLabel(capability.rawValue), capability.statusLabel)
        }
    }

    func testPlanNeedRoutesOnlyToSurfacesThatCanFillIt() {
        // Browsable supply goes to Discover under its own category token;
        // parking is map-native. "stay" has no destination today, so it must
        // return nil and stay a plain checklist line rather than a button
        // that goes nowhere.
        XCTAssertEqual(NativePlanDisplay.needDestination("coffee"), .discover("coffee"))
        XCTAssertEqual(NativePlanDisplay.needDestination("dining"), .discover("dining"))
        XCTAssertEqual(NativePlanDisplay.needDestination("nightlife"), .discover("nightlife"))
        XCTAssertEqual(NativePlanDisplay.needDestination("mobility"), .discover("mobility"))
        XCTAssertEqual(NativePlanDisplay.needDestination("parking"), .map)
        XCTAssertNil(NativePlanDisplay.needDestination("stay"))
        XCTAssertNil(NativePlanDisplay.needDestination("unknown"))
        XCTAssertEqual(NativePlanDisplay.needDestinationHint("coffee"), "Find in Discover")
        XCTAssertEqual(NativePlanDisplay.needDestinationHint("parking"), "See on Map")
        XCTAssertNil(NativePlanDisplay.needDestinationHint("stay"))
    }

    func testPlanTemplatesOnlyPrefillNeedsTheCreateSheetCanShow() {
        // A quick-start idea must never prefill a need token outside
        // selectableNeeds, or the create sheet would carry a chip it cannot
        // render and the router could reject the form.
        XCTAssertFalse(NativePlanDisplay.planTemplates.isEmpty)
        let valid = Set(NativePlanDisplay.selectableNeeds)
        for template in NativePlanDisplay.planTemplates {
            XCTAssertFalse(template.title.isEmpty, "template \(template.id) has no title")
            XCTAssertFalse(template.intent.isEmpty, "template \(template.id) has no intent")
            XCTAssertFalse(template.needs.isEmpty, "template \(template.id) has no needs")
            for need in template.needs {
                XCTAssertTrue(valid.contains(need), "template \(template.id) prefills unknown need \(need)")
            }
        }
    }

    func testPlanPeopleListResolvesNamesAndInvitableConnections() {
        let me = NativePlan.Participant(userId: "u-me", role: "creator", status: "accepted")
        let friend = NativePlan.Participant(userId: "u-friend", role: "guest", status: "invited")
        let gone = NativePlan.Participant(userId: "u-gone", role: "guest", status: "removed")
        let conns = [NativePlanConnection(id: "u-friend", name: "Ada"), NativePlanConnection(id: "u-new", name: "Grace")]

        // Removed seats drop out of the People list rather than lingering as a
        // "Removed" row.
        XCTAssertEqual(NativePlanDisplay.visibleParticipants([me, friend, gone]).map(\.userId), ["u-me", "u-friend"])
        // Self is "You"; a known connection shows their name; anyone else is a
        // plain member — a raw userId is never printed at another person.
        XCTAssertEqual(NativePlanDisplay.participantDisplayName(me, selfUserId: "u-me", connections: conns), "You")
        XCTAssertEqual(NativePlanDisplay.participantDisplayName(friend, selfUserId: "u-me", connections: conns), "Ada")
        let stranger = NativePlan.Participant(userId: "u-stranger", role: "guest", status: "invited")
        XCTAssertEqual(NativePlanDisplay.participantDisplayName(stranger, selfUserId: "u-me", connections: conns), "Bytspot member")
        // Invitable = connections not already a live participant; a removed
        // seat does not keep its slot taken.
        XCTAssertEqual(NativePlanDisplay.invitableConnections(conns, participants: [me, friend, gone]).map(\.id), ["u-new"])
    }

    func testPlanInviteByTextCopyIsHonestAndLinksToTheLandingPage() {
        let message = NativePlanDisplay.inviteMessage(title: "Rooftop then dinner")
        // Carries the plan title and reads as an invite, never a confirmation.
        XCTAssertTrue(message.contains("Rooftop then dinner"))
        XCTAssertTrue(message.contains("say if you're in"))
        XCTAssertFalse(message.lowercased().contains("confirmed"))
        // The link is the server-rendered /plan landing, not a bare app link.
        XCTAssertEqual(NativePlanDisplay.inviteLink(planId: "plan-1")?.absoluteString, "https://bytspot.app/plan/plan-1")
    }

    func testPlanBudgetCountsSharedOnceAndOnlyIncludesActiveOffers() {
        var budget = NativePlanBudget()
        budget.limit = "4000"
        budget.shared = "1200"
        budget.each = "600,00"
        XCTAssertTrue(budget.summary(size: 4).contains("Estimated so far: $3,600.00 · about $900.00 each"))
        XCTAssertTrue(budget.summary(size: 3).contains("Estimated so far: $3,000.00 · about $1,000.00 each"))
        XCTAssertTrue(budget.summary(size: nil).contains("Set a group size to calculate shares."))
        func item(_ status: String, _ price: Int?) -> NativePlan.Item {
            .init(id: UUID().uuidString, needKind: "dining", title: "Table", partyId: nil, coffeeReservationId: nil,
                  capability: "book", status: status, reservation: nil, offerPriceCents: price)
        }
        let lines = budget.summary(size: 4, items: [item("booked", 0), item("booked", 20000), item("cancelled", 1000), item("available", nil)])
        XCTAssertTrue(lines.contains("Accepted offers: $200.00 per person"))
        XCTAssertTrue(lines.contains("$400.00 over budget"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("Stops without an offer price: 1.") })
        for invalid in ["-1", "1.234", "100000.01", "1e3", "bad"] { XCTAssertNil(NativePlanBudget.cents(invalid)) }
        XCTAssertEqual(NativePlanBudget.cents("10.1"), 1010)
    }

    func testMultiDayPlanPreservesDatesAndBudgetAcrossWrites() throws {
        let start = "2027-03-14T00:00:00Z", end = "2027-03-15T12:00:00Z"
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let label = NativePlanDisplay.whenLabel(startsAt: start, endsAt: end, timeZone: zone, device: zone)
        XCTAssertTrue(label.contains("Mar 13"))
        XCTAssertTrue(label.contains("Mar 15"))
        let saved = try JSONDecoder().decode(NativePlan.self, from: Data("""
        {"id":"p","title":"Miami","intent":"Trip","creatorUserId":"u","startsAt":"\(start)","endsAt":"\(end)",
         "partySize":4,"needs":[],"lifecycle":"proposed","state":"proposed","timeZone":"America/New_York",
         "readiness":{"going":1,"maybe":0,"pending":0,"declined":0,"total":1},"openNeeds":[],"participants":[],"items":[],
         "budgetCents":400000,"sharedEstimateCents":120001,"eachEstimateCents":0}
        """.utf8))
        let dinner = try JSONDecoder().decode(NativePlanItinerary.Stop.self, from: Data("""
        {"itemId":"d","title":"Dinner","arriveAt":"2027-03-14T23:00:00Z","leaveAt":"2027-03-15T01:00:00Z"}
        """.utf8))
        XCTAssertEqual(NativePlanTimelineDisplay.clockRange(dinner, timeZone: zone, plan: saved), "Sun Mar 14 · 7:00 PM - 9:00 PM")
        XCTAssertEqual(NativePlanTimelineDisplay.clockRange(dinner, timeZone: zone), "7:00 PM – 9:00 PM")
        var dates = NativePlanDates(plan: saved)
        var budget = NativePlanBudget(plan: saved)
        let now = Date(timeIntervalSince1970: 0)
        XCTAssertNil(dates.problem(now: now))
        for selections: [NativePlanBookableSelection] in [[], [.init(sourceKind: .party, sourceId: "party")]] {
            let request = NativePlanContract.createRequest(idempotencyKey: "k", title: "Miami", intent: "Trip", startsAt: dates.startsAt,
                partySize: 4, needs: [], bookableSelections: selections, endsAt: dates.endsAt, budget: budget)
            XCTAssertEqual(request.input["startsAt"] as? String, start)
            XCTAssertEqual(request.input["endsAt"] as? String, end)
            XCTAssertEqual(request.input["budgetCents"] as? Int, 400000)
            XCTAssertEqual(request.input["sharedEstimateCents"] as? Int, 120001)
            XCTAssertEqual(request.input["eachEstimateCents"] as? Int, 0)
        }
        func changes() -> [String: Any] {
            NativePlanContract.updateInput(planID: saved.id, original: saved, startsAt: dates.startsAt, partySize: 4,
                                           place: nil, endsAt: dates.endsAt, budget: budget)
        }
        XCTAssertEqual(changes().keys.sorted(), ["planId"])
        dates.changeZone(to: TimeZone(identifier: "America/Los_Angeles"))
        XCTAssertEqual(changes()["startsAt"] as? String, "2027-03-14T03:00:00Z")
        XCTAssertEqual(changes()["endsAt"] as? String, "2027-03-15T15:00:00Z")
        dates.end = dates.start
        XCTAssertNotNil(dates.problem(now: now))
        dates.enabled = false
        budget.shared = ""
        XCTAssertTrue(changes()["startsAt"] is NSNull)
        XCTAssertTrue(changes()["endsAt"] is NSNull)
        XCTAssertTrue(changes()["sharedEstimateCents"] is NSNull)
    }

    func testPlanWhenLabelDoesNotFabricateATimeThatWasNotSet() {
        // A Proposed Plan may have no start yet; that is a real state, not a
        // gap to hide with today's date.
        XCTAssertEqual(NativePlanDisplay.whenLabel(startsAt: nil, endsAt: nil), "When TBD")
    }

    func testPlanInAnotherCityReadsInThatCitysTime() throws {
        let eastern = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let pacific = NativePlanTimeZone.zone("America/Los_Angeles")
        // 2026-10-03T02:00Z is Fri 7:00 PM in Los Angeles and Fri 10:00 PM in Atlanta.
        XCTAssertEqual(NativePlanDisplay.whenLabel(startsAt: "2026-10-03T02:00:00.000Z", endsAt: nil, timeZone: pacific, device: eastern),
                       "Fri Oct 2 · 7:00 PM PDT")
        XCTAssertEqual(NativePlanDisplay.whenLabel(startsAt: "2026-10-03T02:00:00.000Z", endsAt: nil, timeZone: eastern, device: eastern),
                       "Fri Oct 2 · 10:00 PM", "the guest's own zone needs no suffix")
        XCTAssertEqual(NativePlanDisplay.whenLabel(startsAt: "2026-10-03T02:00:00.000Z", endsAt: nil, timeZone: nil, device: eastern),
                       "Fri Oct 2 · 10:00 PM", "unknown zone falls back to the device")
        let date = try XCTUnwrap(ISO8601DateFormatter.partyControlDate(from: "2026-10-03T02:00:00.000Z"))
        XCTAssertEqual(NativePlanTimeZone.note(pacific, at: date, device: eastern), "Times are Los Angeles time (PDT).")
        XCTAssertNil(NativePlanTimeZone.note(eastern, at: date, device: eastern))
        XCTAssertNil(NativePlanTimeZone.zone("Not/AZone"))
    }

    func testChoosingAPlaceInAnotherZoneKeepsThePickedClockTime() throws {
        let eastern = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let pacific = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        // 7:00 PM on Fri 2 Oct, picked on an Atlanta phone before choosing Los Angeles.
        let picked = try XCTUnwrap(ISO8601DateFormatter.partyControlDate(from: "2026-10-02T23:00:00.000Z"))
        let moved = NativePlanTimeZone.sameWallTime(picked, from: eastern, to: pacific)
        XCTAssertEqual(moved, try XCTUnwrap(ISO8601DateFormatter.partyControlDate(from: "2026-10-03T02:00:00.000Z")), "7 PM there, not 4 PM")
        XCTAssertEqual(NativePlanTimeZone.sameWallTime(moved, from: pacific, to: eastern), picked)
        XCTAssertEqual(NativePlanTimeZone.sameWallTime(picked, from: eastern, to: eastern), picked)
    }

    func testAddToCalendarPrefillsThePlanWithoutItsJoinToken() throws {
        func stop(_ id: String, _ title: String, status: String = "available") -> NativePlan.Item {
            .init(id: id, needKind: "dining", title: title, partyId: nil, coffeeReservationId: nil, capability: "details", status: status, reservation: nil)
        }
        func plan(startsAt: String?, endsAt: String? = nil, area: String? = "Columbus, OH") -> NativePlan {
            NativePlan(id: "plan-9", title: "Dinner out", intent: "Dinner", creatorUserId: "creator", startsAt: startsAt, endsAt: endsAt,
                       areaLabel: area, partySize: 4, needs: [], lifecycle: "proposed", state: "proposed",
                       readiness: .init(going: 1, maybe: 0, pending: 0, declined: 0, total: 1), openNeeds: [], participants: [],
                       items: [stop("a", "Lucian"), stop("b", "Gone", status: "cancelled"), stop("c", "Rooftop")],
                       joinToken: "join-secret", timeZone: "America/New_York")
        }
        XCTAssertNil(NativePlanCalendarEvent(plan: plan(startsAt: nil)), "a Plan with no time has nothing to put on a calendar")
        let event = try XCTUnwrap(NativePlanCalendarEvent(plan: plan(startsAt: "2026-10-02T23:00:00.000Z")))
        XCTAssertEqual(event.title, "Dinner out")
        XCTAssertEqual(event.end.timeIntervalSince(event.start), 2 * 60 * 60)
        XCTAssertEqual(event.timeZone?.identifier, "America/New_York")
        XCTAssertEqual(event.location, "Columbus, OH")
        XCTAssertEqual(event.url?.absoluteString, "https://bytspot.app/plan/plan-9")
        XCTAssertEqual(event.notes, "Stops:\n1. Lucian\n2. Rooftop\nOpen in Bytspot: https://bytspot.app/plan/plan-9")
        XCTAssertFalse(event.notes.contains("join-secret"))
        let ended = try XCTUnwrap(NativePlanCalendarEvent(plan: plan(startsAt: "2026-10-02T23:00:00.000Z", endsAt: "2026-10-03T03:30:00.000Z", area: "Near me")))
        XCTAssertEqual(ended.end.timeIntervalSince(ended.start), 4.5 * 60 * 60)
        XCTAssertNil(ended.location, "\"Near me\" is not an address")
        let backwards = try XCTUnwrap(NativePlanCalendarEvent(plan: plan(startsAt: "2026-10-02T23:00:00.000Z", endsAt: "2026-10-02T22:00:00.000Z")))
        XCTAssertEqual(backwards.end.timeIntervalSince(backwards.start), 2 * 60 * 60)
    }

    func testPlanDecodesTheServerShape() throws {
        // Pin the wire shape the router serializes so a rename on either
        // side surfaces in tests, not on a device.
        let plan = try decodePlan("""
        {"id":"pl-1","title":"Friday Night","intent":"Dinner then rooftop","creatorUserId":"u-1",
         "startsAt":null,"endsAt":null,"areaLabel":"Midtown","partySize":4,
         "needs":["dining","nightlife"],"lifecycle":"proposed","state":"proposed",
         "readiness":{"going":1,"maybe":0,"pending":2,"declined":0,"total":3},
         "openNeeds":["dining","nightlife"],
         "participants":[{"userId":"u-1","role":"creator","status":"accepted"},
                         {"userId":"u-2","role":"guest","status":"invited"}],
         "items":[{"id":"it-1","needKind":"nightlife","title":"Basement RSVP",
                   "partyId":"party-1","capability":"request","status":"pending"}]}
        """)
        XCTAssertEqual(plan.state, "proposed")
        XCTAssertEqual(plan.readiness.pending, 2)
        XCTAssertEqual(plan.openNeeds, ["dining", "nightlife"])
        XCTAssertEqual(plan.participants.first?.role, "creator")
        XCTAssertNil(plan.timeZone, "older servers send no zone")
        let la = try decodePlan("""
        {"id":"pl-2","title":"LA","intent":"Dinner","creatorUserId":"u-1","startsAt":null,"endsAt":null,"areaLabel":"LA",
         "partySize":null,"needs":[],"lifecycle":"proposed","state":"proposed",
         "readiness":{"going":1,"maybe":0,"pending":0,"declined":0,"total":1},"openNeeds":[],
         "participants":[],"items":[],"timeZone":"America/Los_Angeles"}
        """)
        XCTAssertEqual(la.timeZone, "America/Los_Angeles")
        // Item shape is exercised so a rename on any of the four fields
        // fails here rather than on a device.
        let item = try XCTUnwrap(plan.items.first)
        XCTAssertEqual(item.id, "it-1")
        XCTAssertEqual(item.needKind, "nightlife")
        XCTAssertEqual(item.partyId, "party-1")
        XCTAssertEqual(item.capability, "request")
        XCTAssertEqual(item.status, "pending")
        // A room-backed item carries no reservation summary, and a payload
        // predating the Phase 2 fields still decodes rather than throwing.
        XCTAssertNil(item.coffeeReservationId)
        XCTAssertNil(item.reservation)
    }

    // MARK: - Prime Path display (C3)

    func testCandidateFulfillmentMapsCapabilityToTier() {
        let book = NativePrimePathCandidate(id: "c1", label: "Venue A", capability: "book", ownInventory: true, seats: 10, discovered: false, minParty: 1, confirmableNow: true, travelMinutes: nil, reliability: 0, continuationValue: 0, startLabel: nil)
        let request = NativePrimePathCandidate(id: "c2", label: "Venue B", capability: "request", ownInventory: true, seats: 5, discovered: true, minParty: 1, confirmableNow: true, travelMinutes: nil, reliability: 0, continuationValue: 0, startLabel: nil)
        let details = NativePrimePathCandidate(id: "c3", label: "Venue C", capability: "details", ownInventory: false, seats: 0, discovered: nil, minParty: 1, confirmableNow: false, travelMinutes: nil, reliability: 0, continuationValue: 0, startLabel: nil)
        XCTAssertEqual(NativePlanDisplay.candidateFulfillment(book), .book)
        XCTAssertEqual(NativePlanDisplay.candidateFulfillment(request), .request)
        XCTAssertEqual(NativePlanDisplay.candidateFulfillment(details), .details)
    }

    func testSeatsLabelShowsHonestAvailability() {
        let open = NativePrimePathCandidate(id: "c1", label: "X", capability: "book", ownInventory: true, seats: 4, discovered: false, minParty: 1, confirmableNow: true, travelMinutes: nil, reliability: 0, continuationValue: 0, startLabel: nil)
        XCTAssertEqual(NativePlanDisplay.seatsLabel(open), "4 spots open")
        let single = NativePrimePathCandidate(id: "c2", label: "X", capability: "book", ownInventory: true, seats: 1, discovered: false, minParty: 1, confirmableNow: true, travelMinutes: nil, reliability: 0, continuationValue: 0, startLabel: nil)
        XCTAssertEqual(NativePlanDisplay.seatsLabel(single), "1 spot open")
        let unavailable = NativePrimePathCandidate(id: "c3", label: "X", capability: "book", ownInventory: true, seats: 10, discovered: false, minParty: 1, confirmableNow: false, travelMinutes: nil, reliability: 0, continuationValue: 0, startLabel: nil)
        XCTAssertEqual(NativePlanDisplay.seatsLabel(unavailable), "Not available right now")
        let full = NativePrimePathCandidate(id: "c4", label: "X", capability: "book", ownInventory: true, seats: 0, discovered: false, minParty: 1, confirmableNow: false, travelMinutes: nil, reliability: 0, continuationValue: 0, startLabel: nil)
        XCTAssertEqual(NativePlanDisplay.seatsLabel(full), "Not available right now")
    }

    func testSourceBadgeDistinguishesDiscoveredFromAttached() {
        let discovered = NativePrimePathCandidate(id: "d1", label: "X", capability: "request", ownInventory: true, seats: 5, discovered: true, minParty: 1, confirmableNow: true, travelMinutes: nil, reliability: 0, continuationValue: 0, startLabel: nil)
        let attached = NativePrimePathCandidate(id: "a1", label: "X", capability: "book", ownInventory: true, seats: 5, discovered: false, minParty: 1, confirmableNow: true, travelMinutes: nil, reliability: 0, continuationValue: 0, startLabel: nil)
        XCTAssertEqual(NativePlanDisplay.sourceBadge(discovered), "Suggestion")
        XCTAssertEqual(NativePlanDisplay.sourceBadge(attached), "Your plan")
    }

    func testPrimePathCTAShowsAddToPlanForDiscoveredAndFulfillmentForAttached() {
        let discovered = NativePrimePathCandidate(id: "d1", label: "X", capability: "book", ownInventory: true, seats: 5, discovered: true, minParty: 1, confirmableNow: true, travelMinutes: nil, reliability: 0, continuationValue: 0, startLabel: nil)
        XCTAssertEqual(NativePlanDisplay.primePathCTA(discovered), "Add to Plan")
        let book = NativePrimePathCandidate(id: "a1", label: "X", capability: "book", ownInventory: true, seats: 5, discovered: false, minParty: 1, confirmableNow: true, travelMinutes: nil, reliability: 0, continuationValue: 0, startLabel: nil)
        XCTAssertEqual(NativePlanDisplay.primePathCTA(book), "Book on Bytspot")
        let request = NativePrimePathCandidate(id: "a2", label: "X", capability: "request", ownInventory: true, seats: 5, discovered: false, minParty: 1, confirmableNow: true, travelMinutes: nil, reliability: 0, continuationValue: 0, startLabel: nil)
        XCTAssertEqual(NativePlanDisplay.primePathCTA(request), "Request")
        let details = NativePrimePathCandidate(id: "a3", label: "X", capability: "details", ownInventory: false, seats: 0, discovered: nil, minParty: 1, confirmableNow: false, travelMinutes: nil, reliability: 0, continuationValue: 0, startLabel: nil)
        XCTAssertEqual(NativePlanDisplay.primePathCTA(details), "Details")
    }

    // MARK: - Plan invite link + join (Phase 2a)

    func testPlanCreatorPayloadCarriesJoinTokenAndGuestCopyDoesNot() throws {
        // The creator's copy carries the bearer link secret; a guest's copy of
        // the same Plan omits it, so a guest cannot silently reshare a seat.
        let creatorCopy = try decodePlan("""
        {"id":"pl-1","title":"Friday","intent":"Out","creatorUserId":"u-1","startsAt":null,"endsAt":null,
         "areaLabel":null,"partySize":null,"needs":[],"lifecycle":"proposed","state":"proposed",
         "readiness":{"going":1,"maybe":0,"pending":0,"declined":0,"total":1},"openNeeds":[],
         "participants":[{"userId":"u-1","role":"creator","status":"accepted"}],"items":[],
         "joinToken":"tok-abc"}
        """)
        XCTAssertEqual(creatorCopy.joinToken, "tok-abc")

        let guestCopy = try decodePlan("""
        {"id":"pl-1","title":"Friday","intent":"Out","creatorUserId":"u-1","startsAt":null,"endsAt":null,
         "areaLabel":null,"partySize":null,"needs":[],"lifecycle":"proposed","state":"proposed",
         "readiness":{"going":1,"maybe":0,"pending":0,"declined":0,"total":1},"openNeeds":[],
         "participants":[{"userId":"u-1","role":"creator","status":"accepted"}],"items":[]}
        """)
        XCTAssertNil(guestCopy.joinToken)
    }

    func testPlanInviteLinkCarriesBearerTokenOnlyWhenPresent() throws {
        // With a token the link is a join link; without one it is a preview link.
        XCTAssertEqual(
            NativePlanDisplay.inviteLink(planId: "pl-1", token: "tok-abc")?.absoluteString,
            "https://bytspot.app/plan/pl-1?t=tok-abc"
        )
        XCTAssertEqual(
            NativePlanDisplay.inviteLink(planId: "pl-1", token: nil)?.absoluteString,
            "https://bytspot.app/plan/pl-1"
        )
        XCTAssertEqual(
            NativePlanDisplay.inviteLink(planId: "pl-1", token: "   ")?.absoluteString,
            "https://bytspot.app/plan/pl-1"
        )
    }

    func testPlanRouteParsesTokenAndRejectsForeignHosts() throws {
        let universal = try XCTUnwrap(NativePlanRoute(url: try XCTUnwrap(URL(string: "https://bytspot.app/plan/pl-1?t=tok-abc"))))
        XCTAssertEqual(universal.planID, "pl-1")
        XCTAssertEqual(universal.token, "tok-abc")

        // Custom scheme resolves identically.
        let deepLink = try XCTUnwrap(NativePlanRoute(url: try XCTUnwrap(URL(string: "bytspot://plan/pl-1?t=tok-abc"))))
        XCTAssertEqual(deepLink.planID, "pl-1")
        XCTAssertEqual(deepLink.token, "tok-abc")

        // A token-less link is valid; the token is simply absent.
        XCTAssertNil(try XCTUnwrap(NativePlanRoute(url: try XCTUnwrap(URL(string: "https://bytspot.app/plan/pl-1")))).token)

        // Foreign host and non-plan path are not Plan routes.
        XCTAssertNil(NativePlanRoute(url: try XCTUnwrap(URL(string: "https://example.com/plan/pl-1?t=tok"))))
        XCTAssertNil(NativePlanRoute(url: try XCTUnwrap(URL(string: "https://bytspot.app/party/party-1"))))
    }

    @MainActor
    func testPlanInviteUniversalLinkRoutesToPlanJoin() throws {
        let coordinator = NativeNavigationCoordinator()
        XCTAssertTrue(coordinator.handle(url: try XCTUnwrap(URL(string: "https://bytspot.app/plan/pl-1?t=tok-abc"))))
        XCTAssertEqual(coordinator.requestedTab, .plan)
        guard case .plan(let planId, let token) = coordinator.requestedDestination else { return XCTFail("Expected Plan destination") }
        XCTAssertEqual(planId, "pl-1")
        XCTAssertEqual(token, "tok-abc")
    }

    func testPlanInviteLinkBypassesLaunchSuppressionSoAColdStartPresents() {
        XCTAssertTrue(BytspotNativeShellView.destinationBypassesLaunchSuppression(.plan(planId: "pl-1", token: "tok")))
        XCTAssertTrue(NativeAuthLaunchContract.bypassesLaunchFlow(for: .plan(planId: "pl-1", token: "tok")))
    }

    @MainActor
    func testPrivateSaleLinkOpensTheSaleOverTheCurrentTab() throws {
        for raw in ["https://bytspot.app/sale/sale-1", "bytspot://sale/sale-1"] {
            let coordinator = NativeNavigationCoordinator()
            XCTAssertTrue(coordinator.handle(url: try XCTUnwrap(URL(string: raw))), raw)
            XCTAssertNil(coordinator.requestedTab, raw)
            XCTAssertEqual(coordinator.requestedDestination, .sale(saleID: "sale-1"), raw)
        }
        for raw in ["https://bytspot.app/sale", "https://bytspot.app/sale/a/b", "https://example.com/sale/x",
                    "https://bytspot.app/sale/" + String(repeating: "x", count: 65)] {
            XCTAssertNil(NativePrivateSaleRoute(url: try XCTUnwrap(URL(string: raw))), raw)
        }
        XCTAssertTrue(BytspotNativeShellView.destinationBypassesLaunchSuppression(.sale(saleID: "sale-1")))
        XCTAssertTrue(NativeAuthLaunchContract.bypassesLaunchFlow(for: .sale(saleID: "sale-1")))
    }

    @MainActor
    func testBusinessCodeLinkOpensTheScannedPatch() throws {
        for raw in ["https://bytspot.app/at/k7m2qx9p", "bytspot://at/K7M2QX9P"] {
            let coordinator = NativeNavigationCoordinator()
            XCTAssertTrue(coordinator.handle(url: try XCTUnwrap(URL(string: raw))), raw)
            XCTAssertEqual(coordinator.requestedTab, .discover, raw)
            XCTAssertEqual(coordinator.requestedDestination, .vendorPatch(code: "K7M2QX9P"), raw)
        }
        for raw in ["https://bytspot.app/at", "https://bytspot.app/at/a/b", "https://example.com/at/K7M2QX9P",
                    "https://bytspot.app/at/abc", "https://bytspot.app/at/" + String(repeating: "x", count: 21)] {
            XCTAssertNil(NativeVendorPatchRoute(url: try XCTUnwrap(URL(string: raw))), raw)
        }
        XCTAssertNil(BytspotPatchRoute(url: try XCTUnwrap(URL(string: "https://bytspot.app/at/K7M2QX9P"))), "a business code is not a band")
        XCTAssertTrue(BytspotNativeShellView.destinationBypassesLaunchSuppression(.vendorPatch(code: "K7M2QX9P")))
        XCTAssertTrue(NativeAuthLaunchContract.bypassesLaunchFlow(for: .vendorPatch(code: "K7M2QX9P")))
    }

    func testPrivateSaleBuyerSeesOnlyWhatTheServerSends() throws {
        let listing = try JSONDecoder().decode(NativeSaleListing.self, from: Data("""
        {"saleId":"s1","title":"Desk lamp","priceCents":2500,"sellerName":"Ada","windowStart":"2026-10-09T18:00:00.000Z",
         "windowEnd":"2026-10-09T19:00:00.000Z","areaLabel":null,"isSeller":false,"myRequest":null}
        """.utf8))
        XCTAssertNil(listing.areaLabel)
        XCTAssertNotNil(listing.windowStartDate)
        func makeListing(seller: Bool = false, request: String?) -> NativeSaleListing {
            NativeSaleListing(saleId: "s1", title: "t", priceCents: 1, sellerName: "Ada", windowStart: "", windowEnd: "",
                              areaLabel: nil, isSeller: seller, myRequest: request)
        }
        XCTAssertEqual(NativePrivateSalePolicy.buyerStage(signedIn: false, listing: makeListing(request: "approved")), .signedOut)
        XCTAssertEqual(NativePrivateSalePolicy.buyerStage(signedIn: true, listing: makeListing(seller: true, request: nil)), .ownSale)
        XCTAssertEqual(NativePrivateSalePolicy.buyerStage(signedIn: true, listing: makeListing(request: nil)), .canAsk)
        XCTAssertEqual(NativePrivateSalePolicy.buyerStage(signedIn: true, listing: makeListing(request: "pending")), .waiting)
        XCTAssertEqual(NativePrivateSalePolicy.buyerStage(signedIn: true, listing: makeListing(request: "approved")), .approved)
        XCTAssertEqual(NativePrivateSalePolicy.buyerStage(signedIn: true, listing: makeListing(request: "declined")), .declined)

        let card = try JSONDecoder().decode(NativeSaleBuyerCard.self, from: Data("""
        {"saleId":"s1","title":"Desk lamp","priceCents":2500,"sellerName":"Ada",
         "meetPoint":{"lat":33.757,"lng":-84.364,"placeName":"Krog Street Market","areaLabel":"Inman Park"},
         "windowStart":"2026-10-09T18:00:00.000Z","windowEnd":"2026-10-09T19:00:00.000Z","arrivedAt":null,
         "pay":[{"provider":"venmo","handle":"Ada-L","displayName":"Ada","confirmedAt":"2026-10-01T00:00:00.000Z",
                 "url":"https://venmo.com/u/Ada-L","label":"Seller-confirmed handle","reminder":"Pay only after you see the item."}]}
        """.utf8))
        XCTAssertEqual(card.meetName, "Krog Street Market")
        XCTAssertEqual(card.pay.map(\.provider), [.venmo])
        XCTAssertEqual(NativePrivateSalePolicy.reminders(card.pay + card.pay), ["Pay only after you see the item."])
        let point = try XCTUnwrap(card.meetRoutePoint)
        let meet = try XCTUnwrap(NativeAppleMapsHandoff.mapItem(name: card.meetName, latitude: point.latitude, longitude: point.longitude))
        XCTAssertEqual(meet.placemark.coordinate.latitude, 33.757)
        XCTAssertEqual(meet.placemark.coordinate.longitude, -84.364)
        XCTAssertEqual(meet.name, "Krog Street Market")

        let start = try XCTUnwrap(card.windowStartDate), end = try XCTUnwrap(card.windowEndDate)
        XCTAssertFalse(NativePrivateSalePolicy.canSayArrived(start: start, end: end, now: start.addingTimeInterval(-31 * 60)))
        XCTAssertTrue(NativePrivateSalePolicy.canSayArrived(start: start, end: end, now: start.addingTimeInterval(-29 * 60)))
        XCTAssertFalse(NativePrivateSalePolicy.canSayArrived(start: start, end: end, now: end))
        XCTAssertTrue(NativePrivateSalePolicy.isUnavailable(BytspotAPIClient.APIError.server(status: 404, body: "")))
        XCTAssertFalse(NativePrivateSalePolicy.isUnavailable(BytspotAPIClient.APIError.server(status: 500, body: "")))
    }

    @MainActor
    func testPrivateSaleMeetStaysInMemoryAndNeedsAMeetPoint() throws {
        let store = NativePrivateSaleMeetStore()
        let card = NativeSaleBuyerCard(saleId: "s1", title: "t", priceCents: 1, sellerName: "Ada",
                                       meetPoint: NativeSaleMeetPoint(lat: 33.757, lng: -84.364, placeName: nil, areaLabel: "Inman Park"),
                                       windowStart: "", windowEnd: "", arrivedAt: nil, pay: [])
        store.show(card)
        XCTAssertEqual(store.card, card)
        XCTAssertEqual(card.meetName, "Inman Park")
        store.show(NativeSaleBuyerCard(saleId: "s2", title: "t", priceCents: 1, sellerName: "Ada",
                                       meetPoint: NativeSaleMeetPoint(lat: 0, lng: 0, placeName: nil, areaLabel: nil),
                                       windowStart: "", windowEnd: "", arrivedAt: nil, pay: []))
        XCTAssertNil(store.card, "No usable meet point, nothing on the Map.")
        store.show(card); store.clear()
        XCTAssertNil(store.card)

        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/NativePrivateSales.swift"), encoding: .utf8)
        let storeStart = try XCTUnwrap(source.range(of: "final class NativePrivateSaleMeetStore"))
        let storeSource = String(source[storeStart.lowerBound...].prefix(600))
        XCTAssertFalse(storeSource.contains("UserDefaults"))
        XCTAssertFalse(storeSource.contains("AppStorage"))
    }

    func testPrivateSaleMissingStepsNameOnlyWhatIsMissing() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let start = now.addingTimeInterval(3600), end = start.addingTimeInterval(3600)
        func steps(title: String = "Desk lamp", price: String = "25", meet: Bool = true,
                   start: Date = start, end: Date = end, providers: Int = 1) -> [String] {
            NativePrivateSalePolicy.missingSteps(title: title, priceText: price, hasMeetPoint: meet,
                                                 start: start, end: end, chosenProviders: providers, now: now)
        }
        XCTAssertEqual(steps(), [])
        XCTAssertEqual(steps(title: " ab "), ["Add a name for the item (3–80 characters)"])
        XCTAssertEqual(steps(title: String(repeating: "a", count: 81)), ["Add a name for the item (3–80 characters)"])
        XCTAssertEqual(steps(price: ""), ["Enter a price"])
        XCTAssertEqual(steps(price: "12.345"), ["Enter a price"])
        XCTAssertEqual(steps(meet: false), ["Pick the meet point from the search results"])
        XCTAssertEqual(steps(start: now.addingTimeInterval(-600), end: now.addingTimeInterval(600)), ["Fix the meet window"])
        XCTAssertEqual(steps(providers: 0), ["Add a payment handle and turn it on"])
        XCTAssertEqual(steps(title: "", price: "", meet: false, end: start, providers: 0), [
            "Add a name for the item (3–80 characters)", "Enter a price", "Pick the meet point from the search results",
            "Fix the meet window", "Add a payment handle and turn it on",
        ])
    }

    func testPrivateSalePhotoIsOptionalOnTheWire() throws {
        let decoder = JSONDecoder()
        let ownJSON = """
        {"saleId":"s1","title":"Desk lamp","priceCents":2500,"state":"open","shareUrl":"https://bytspot.com/s/s1",
         "meetPoint":null,"windowStart":"2026-10-09T18:00:00.000Z","windowEnd":"2026-10-09T19:00:00.000Z",
         "buyerLimit":1,"providers":["venmo"],"requests":[]%@}
        """
        let listingJSON = """
        {"saleId":"s1","title":"Desk lamp","priceCents":2500,"sellerName":"Ada","windowStart":"2026-10-09T18:00:00.000Z",
         "windowEnd":"2026-10-09T19:00:00.000Z","areaLabel":null,"isSeller":false,"myRequest":null%@}
        """
        let cardJSON = """
        {"saleId":"s1","title":"Desk lamp","priceCents":2500,"sellerName":"Ada",
         "meetPoint":{"lat":33.757,"lng":-84.364,"placeName":null,"areaLabel":null},
         "windowStart":"2026-10-09T18:00:00.000Z","windowEnd":"2026-10-09T19:00:00.000Z","arrivedAt":null,"pay":[]%@}
        """
        let createdJSON = #"{"saleId":"s1","shareUrl":"https://bytspot.com/s/s1"%@}"#
        let photo = "https://bytspot-api.onrender.com/media/sales/s1"
        func data(_ template: String, _ extra: String) -> Data { Data(String(format: template, extra).utf8) }

        for extra in ["", #","photoUrl":null"#] {
            XCTAssertNil(try decoder.decode(NativeOwnSale.self, from: data(ownJSON, extra)).photoURL)
            XCTAssertNil(try decoder.decode(NativeSaleListing.self, from: data(listingJSON, extra)).photoURL)
            XCTAssertNil(try decoder.decode(NativeSaleBuyerCard.self, from: data(cardJSON, extra)).photoURL)
            XCTAssertNil(try decoder.decode(NativeSaleCreated.self, from: data(createdJSON, extra)).photoUrl)
        }
        let withPhoto = ",\"photoUrl\":\"\(photo)\""
        XCTAssertEqual(try decoder.decode(NativeOwnSale.self, from: data(ownJSON, withPhoto)).photoURL?.absoluteString, photo)
        XCTAssertEqual(try decoder.decode(NativeSaleListing.self, from: data(listingJSON, withPhoto)).photoURL?.absoluteString, photo)
        XCTAssertEqual(try decoder.decode(NativeSaleBuyerCard.self, from: data(cardJSON, withPhoto)).photoURL?.absoluteString, photo)
        XCTAssertEqual(try decoder.decode(NativeSaleCreated.self, from: data(createdJSON, withPhoto)).photoUrl, photo)
        XCTAssertNil(NativePrivateSalePolicy.photoURL("http://example.com/a.jpg"), "Only https photos load.")
        XCTAssertNil(NativePrivateSalePolicy.photoURL("data:image/jpeg;base64,AAAA"))

        let place = NativePlaceSearchResult(id: "p1", name: "Krog Street Market", address: "99 Krog St NE, Atlanta, GA 30307",
                                            category: "market", latitude: 33.757, longitude: -84.364, rating: nil, photoUrl: nil, provider: "google_places")
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func input(photo: String?) -> [String: Any] {
            NativePrivateSalesAPI.createInput(title: "Desk lamp", priceCents: 2500, place: place, latitude: 33.757, longitude: -84.364,
                                              start: start, end: start.addingTimeInterval(3600), buyerLimit: 1, providers: [.venmo], photo: photo)
        }
        XCTAssertNil(input(photo: nil)["photo"], "No photo key, so a server without photos still accepts the sale.")
        XCTAssertEqual(input(photo: "data:image/jpeg;base64,AAAA")["photo"] as? String, "data:image/jpeg;base64,AAAA")
        XCTAssertEqual(input(photo: nil)["providers"] as? [String], ["venmo"])

        let set = NativePrivateSalesAPI.setPhotoInput(saleID: "s1", dataURI: "data:image/jpeg;base64,AAAA")
        XCTAssertEqual(set["saleId"] as? String, "s1")
        XCTAssertEqual(set["photo"] as? String, "data:image/jpeg;base64,AAAA")
        let removal = NativePrivateSalesAPI.setPhotoInput(saleID: "s1", dataURI: nil)
        XCTAssertTrue(removal["photo"] is NSNull)
        let body = try JSONSerialization.jsonObject(with: BytspotAPIClient.trpcMutationBody(removal)) as? [String: Any]
        XCTAssertTrue(body?["photo"] is NSNull, "Removal sends photo: null.")
        XCTAssertEqual(body?.count, 2)
    }

    // MARK: - Coffee (Phase 2 iOS surface)

    func testCoffeeSpotDecodesOnlyWhatACardMayRender() throws {
        // Owner, coordinates, and hold internals are not on the wire. The
        // hold length is, because it is the entire promise the card makes.
        let list = try JSONDecoder().decode(NativeCoffeeSpotList.self, from: Data("""
        {"spots":[{"id":"cs-1","name":"Highland Bakery","areaLabel":"Old Fourth Ward","holdMinutes":30},
                  {"id":"cs-2","name":"Chrome Yellow","areaLabel":null,"holdMinutes":20}]}
        """.utf8))
        XCTAssertEqual(list.spots.count, 2)
        XCTAssertEqual(list.spots.first?.holdMinutes, 30)
        XCTAssertNil(list.spots.last?.areaLabel)
        // A spot with no area still states the hold; it never pads the line
        // with a place name it does not have.
        XCTAssertEqual(NativeCoffeeDisplay.spotSubtitle(areaLabel: "Old Fourth Ward", holdMinutes: 30), "Old Fourth Ward \u{b7} Holds a table 30 min")
        XCTAssertEqual(NativeCoffeeDisplay.spotSubtitle(areaLabel: nil, holdMinutes: 20), "Holds a table 20 min")
        XCTAssertEqual(NativeCoffeeDisplay.spotSubtitle(areaLabel: "", holdMinutes: 20), "Holds a table 20 min")
    }

    func testCoffeeReservationDecodesTheServerShape() throws {
        let reservation = try JSONDecoder().decode(NativeCoffeeReservation.self, from: Data("""
        {"id":"cr-1","coffeeSpotId":"cs-1","status":"pending",
         "holdExpiresAt":"2026-09-04T18:30:00.000Z","requestedFor":"2026-09-04T19:00:00.000Z","partySize":2}
        """.utf8))
        XCTAssertEqual(reservation.id, "cr-1")
        XCTAssertEqual(reservation.status, "pending")
        XCTAssertEqual(reservation.partySize, 2)
    }

    func testCoffeeHoldCountdownNeverRunsPastZeroOrInventsATime() {
        let expiry = "2026-09-04T18:30:00.000Z"
        let at = { (raw: String) in ISO8601DateFormatter.partyControlDate(from: raw)! }
        XCTAssertEqual(NativeCoffeeDisplay.holdCountdown(holdExpiresAt: expiry, now: at("2026-09-04T18:00:00.000Z")), "Hold expires in 30 min")
        XCTAssertEqual(NativeCoffeeDisplay.holdCountdown(holdExpiresAt: expiry, now: at("2026-09-04T16:30:00.000Z")), "Hold expires in 2h")
        XCTAssertEqual(NativeCoffeeDisplay.holdCountdown(holdExpiresAt: expiry, now: at("2026-09-04T16:15:00.000Z")), "Hold expires in 2h 15m")
        XCTAssertEqual(NativeCoffeeDisplay.holdCountdown(holdExpiresAt: expiry, now: at("2026-09-04T18:29:30.000Z")), "Hold expires in under a minute")
        // Past the window it says so rather than counting into negatives.
        XCTAssertEqual(NativeCoffeeDisplay.holdCountdown(holdExpiresAt: expiry, now: at("2026-09-04T18:30:00.000Z")), "Hold expired")
        XCTAssertEqual(NativeCoffeeDisplay.holdCountdown(holdExpiresAt: expiry, now: at("2026-09-04T19:00:00.000Z")), "Hold expired")
        // No instant, or one this client cannot parse, renders nothing.
        XCTAssertNil(NativeCoffeeDisplay.holdCountdown(holdExpiresAt: nil, now: at(expiry)))
        XCTAssertNil(NativeCoffeeDisplay.holdCountdown(holdExpiresAt: "soon", now: at(expiry)))
    }

    func testCoffeeStatusNeverPromisesATableThatWasNotGiven() {
        // `pending` is the spot not having answered yet. Calling it Reserved
        // would promise a table Bytspot has not been handed, so it does not.
        XCTAssertEqual(NativeCoffeeDisplay.statusLabel("pending"), "Hold requested")
        XCTAssertEqual(NativeCoffeeDisplay.statusLabel("confirmed"), "Table held")
        XCTAssertEqual(NativeCoffeeDisplay.statusLabel("declined"), "Not available")
        XCTAssertEqual(NativeCoffeeDisplay.statusLabel("cancelled"), "Cancelled")
        XCTAssertEqual(NativeCoffeeDisplay.statusLabel("expired"), "Hold expired")
        // An unknown server status coerces to the least-claiming label.
        XCTAssertEqual(NativeCoffeeDisplay.statusLabel("settled"), "Hold requested")
        XCTAssertTrue(NativeCoffeeDisplay.isTerminal("declined"))
        XCTAssertFalse(NativeCoffeeDisplay.isTerminal("pending"))
    }

    func testCoffeeItemFootnoteCountsDownOnlyWhileTheHoldIsLive() {
        let expiry = "2026-09-04T18:30:00.000Z"
        let now = ISO8601DateFormatter.partyControlDate(from: "2026-09-04T18:00:00.000Z")!
        XCTAssertEqual(NativeCoffeeDisplay.itemFootnote(status: "pending", holdExpiresAt: expiry, now: now), "Hold requested \u{b7} Hold expires in 30 min")
        // A terminal hold has nothing left to count down; the state stands alone.
        XCTAssertEqual(NativeCoffeeDisplay.itemFootnote(status: "cancelled", holdExpiresAt: expiry, now: now), "Cancelled")
        // A room-backed or reference item has no reservation, so no line.
        XCTAssertNil(NativeCoffeeDisplay.itemFootnote(status: nil, holdExpiresAt: nil, now: now))
    }

    func testCoffeeReservationRequestSendsAnInstantAndNoCapability() {
        let requestedFor = ISO8601DateFormatter.partyControlDate(from: "2026-09-04T19:00:00.000Z")!
        let input = NativeCoffeeContract.createInput(spotID: "cs-1", idempotencyKey: "1D9F0C1E-0000-4000-8000-00000000000A", partySize: 2, requestedFor: requestedFor)
        XCTAssertEqual(input["coffeeSpotId"] as? String, "cs-1")
        XCTAssertEqual(input["partySize"] as? Int, 2)
        XCTAssertEqual(input["requestedFor"] as? String, "2026-09-04T19:00:00Z")
        // The client never states the hold window or the capability; both are
        // the server's to derive, and sending either would let a build claim
        // a promise the router did not make.
        XCTAssertNil(input["holdExpiresAt"])
        XCTAssertNil(input["capability"])
        XCTAssertNil(input["status"])
    }

    func testCoffeeItemDecodesTheReservationSummaryTheRouterAttaches() throws {
        let plan = try decodePlan("""
        {"id":"pl-2","title":"Saturday","intent":"Coffee","creatorUserId":"u-1",
         "startsAt":null,"endsAt":null,"areaLabel":null,"partySize":2,
         "needs":["coffee"],"lifecycle":"proposed","state":"proposed",
         "readiness":{"going":1,"maybe":0,"pending":0,"declined":0,"total":1},
         "openNeeds":[],"participants":[{"userId":"u-1","role":"creator","status":"accepted"}],
         "items":[{"id":"it-2","needKind":"coffee","title":"Highland Bakery","partyId":null,
                   "coffeeReservationId":"cr-1","capability":"request","status":"pending",
                   "reservation":{"holdExpiresAt":"2026-09-04T18:30:00.000Z","status":"pending"}}]}
        """)
        let item = try XCTUnwrap(plan.items.first)
        XCTAssertEqual(item.coffeeReservationId, "cr-1")
        XCTAssertEqual(item.reservation?.status, "pending")
        XCTAssertEqual(item.reservation?.holdExpiresAt, "2026-09-04T18:30:00.000Z")
        // A hold ask is never promoted to a settlement chip.
        XCTAssertEqual(NativePlanDisplay.capabilityLabel(item.capability), "Request")
    }

    func testCoffeeFailureCopyIsAppAuthoredRatherThanEchoedFromTheServer() {
        // Server wording changes must not rewrite what a Bytspot surface
        // promises, so the message is chosen from the status, not the body.
        let refused = BytspotAPIClient.APIError.server(status: 409, body: "{\"error\":{\"message\":\"You already have a live hold on this spot.\"}}")
        XCTAssertEqual(NativeCoffeeDisplay.failureMessage(for: refused), "You already have a live hold here.")
        XCTAssertEqual(NativeCoffeeDisplay.failureMessage(for: BytspotAPIClient.APIError.server(status: 404, body: "")), "That spot isn\u{2019}t taking holds right now.")
        XCTAssertEqual(NativeCoffeeDisplay.failureMessage(for: BytspotAPIClient.APIError.server(status: 400, body: "")), "Pick a time in the next few weeks.")
        XCTAssertEqual(NativeCoffeeDisplay.failureMessage(for: BytspotAPIClient.APIError.server(status: 429, body: "")), "Too many requests. Wait a moment and try again.")
        XCTAssertEqual(NativeCoffeeDisplay.failureMessage(for: BytspotAPIClient.APIError.server(status: 500, body: "")), "That didn\u{2019}t go through.")
        XCTAssertEqual(NativeCoffeeDisplay.failureMessage(for: URLError(.notConnectedToInternet)), "We couldn\u{2019}t connect. Check your internet and try again.")
    }

    func testPlansPanelIsAFirstClassProfileSurface() {
        // The Plans tile lives in the top-level enum and reads consistently
        // wherever the panel opens; the accompanying NativeAccountParitySelfTests
        // preconditions pin the tile grid at boot.
        XCTAssertEqual(NativeProfilePanel.plans.title, "My Plans")
        XCTAssertEqual(NativeProfilePanel.plans.eyebrow, "MY PLANS")
        XCTAssertEqual(NativeProfilePanel.plans.icon, "calendar")
        // Places I've Been stays reachable even though the section that used
        // to expose it on the landing is gone.
        XCTAssertTrue(NativeProfilePanel.p2SocialActivityPanels.contains(.placesVisited))
        XCTAssertTrue(NativeProfilePanel.p2SocialActivityPanels.contains(.savedSpots))
    }

    func testProfileOffersGuestsSignInInsteadOfADestructiveAction() throws {
        let guest = NativeProfileSessionAction.resolve(isAuthenticated: false)
        XCTAssertEqual(guest, .signIn)
        XCTAssertEqual(guest.title, "Sign In")
        XCTAssertFalse(guest.isDestructive)
        let account = NativeProfileSessionAction.resolve(isAuthenticated: true)
        XCTAssertEqual(account, .logOut)
        XCTAssertEqual(account.title, "Log Out")
        XCTAssertTrue(account.isDestructive)

        let sourceURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/NativeShellView.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private struct NativeProfileLogoutButton: View {"))
        let end = try XCTUnwrap(source.range(of: "private struct NativeProfileVersionLabel", range: start.upperBound..<source.endIndex))
        let button = String(source[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(button.contains("case .signIn: showSignIn = true"))
        XCTAssertTrue(button.contains("NativeAuthenticationScreen(mode: .login"))
        XCTAssertFalse(button.contains(".continueAsGuest"))
    }

    func testRecapKnowsWhenTheAlbumIsFull() throws {
        let photos = (0..<NativePartyRecap.maxPhotos).map { "{\"id\":\"r\($0)\",\"position\":\($0),\"url\":\"https://api.test/media/parties/p\($0)\"}" }
        let recap = try decodeRecap("{\"publishedAt\":null,\"photoURLs\":[],\"photos\":[\(photos.joined(separator: ","))]}")
        XCTAssertEqual(recap.addressablePhotos.count, 12)
        XCTAssertTrue(recap.isFull)
    }

    @MainActor
    func testRecapLoaderSendsTheCurrentTokenAndKeepsNothingOnDisk() async throws {
        // Recap bytes are the one image surface authorized per read, so the
        // loader has to carry the bearer token, must read it fresh rather than
        // capture it, and must not persist photographs of identifiable people.
        var token: String? = "first-token"
        NativeRecapStubProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.protocolClasses = [NativeRecapStubProtocol.self]
        let client = BytspotAPIClient(tokenProvider: { token }, urlSession: URLSession(configuration: configuration))
        let store = NativeAuthenticatedImageStore(client: client)
        let url = "https://api.test/media/parties/a"

        await store.load(url)
        XCTAssertNotNil(store.images[url])
        XCTAssertEqual(NativeRecapStubProtocol.observedAuthorization, "Bearer first-token")

        // A removed photo leaves with its bytes rather than lingering under a
        // URL the server now refuses.
        store.forget(url)
        XCTAssertNil(store.images[url])

        // Sign-out or an account switch changes what the next read sends: the
        // token is not baked into the store.
        token = "second-token"
        await store.load(url)
        XCTAssertEqual(NativeRecapStubProtocol.observedAuthorization, "Bearer second-token")

        store.forgetAll()
        XCTAssertTrue(store.images.isEmpty)
    }

    @MainActor
    func testRecapClearInvalidatesReadsAlreadyInFlight() async throws {
        // Clearing the store is how sign-out, an account switch, leaving the
        // screen, and revalidation all drop recap bytes. If it only removed
        // what had already arrived, the next response to land would undo it
        // and put a photograph back on a screen no longer allowed to show one.
        NativeRecapStubProtocol.reset()
        NativeRecapStubProtocol.holdsUntilReleased = true
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.protocolClasses = [NativeRecapStubProtocol.self]
        let store = NativeAuthenticatedImageStore(client: BytspotAPIClient(tokenProvider: { "held-token" }, urlSession: URLSession(configuration: configuration)))
        let url = "https://api.test/media/parties/held"

        let inFlight = Task { await store.load(url) }
        guard await NativeRecapStubProtocol.waitForServer() else {
            return XCTFail("the held read never reached the stub server")
        }

        store.invalidate()
        NativeRecapStubProtocol.releaseHeld()
        await inFlight.value

        XCTAssertNil(store.images[url], "a read in flight when the store was cleared must not write its bytes back")
        XCTAssertTrue(store.images.isEmpty)

        // The store still works afterwards: invalidation drops the round trip,
        // it does not wedge the loader.
        NativeRecapStubProtocol.reset()
        await store.load(url)
        XCTAssertNotNil(store.images[url])
    }

    @MainActor
    func testRecapReloadIsNotBlockedByAReadStillDrainingFromAClearedEpoch() async throws {
        // Revalidation clears the store and immediately asks again. If the
        // cleared read is still in the air, its own in-flight bookkeeping must
        // not suppress the authorized read that replaces it: the store has
        // already promised never to accept the old bytes, so a cell waiting on
        // them would stay a placeholder for as long as the screen is open.
        NativeRecapStubProtocol.reset()
        NativeRecapStubProtocol.holdsUntilReleased = true
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.protocolClasses = [NativeRecapStubProtocol.self]
        let store = NativeAuthenticatedImageStore(client: BytspotAPIClient(tokenProvider: { "held-token" }, urlSession: URLSession(configuration: configuration)))
        let url = "https://api.test/media/parties/overtaken"

        let stale = Task { await store.load(url) }
        guard await NativeRecapStubProtocol.waitForServer() else {
            return XCTFail("the held read never reached the stub server")
        }

        // The clear invalidates the held read; the reload is issued while that
        // read is still parked in the server, which is the race being pinned.
        XCTAssertEqual(NativeRecapStubProtocol.requestCount, 1)
        store.invalidate()
        NativeRecapStubProtocol.holdsUntilReleased = false
        await store.load(url)

        XCTAssertEqual(NativeRecapStubProtocol.requestCount, 2, "the reload must reach the server rather than being de-duplicated against the cleared read")
        XCTAssertNotNil(store.images[url], "a reload after a clear must not be blocked by the cleared read still draining")

        NativeRecapStubProtocol.releaseHeld()
        await stale.value
        XCTAssertNotNil(store.images[url], "the stale read draining must not remove the photograph the reload authorized")
    }

    @MainActor
    func testRecapLoaderUsesASessionThatCannotCacheToDisk() {
        let session = NativeAuthenticatedImageStore.ephemeralSession()
        XCTAssertNil(session.configuration.urlCache)
        XCTAssertEqual(session.configuration.requestCachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
        // Not the shared session, whose URLCache is shared with every other
        // request the app makes.
        XCTAssertFalse(session === URLSession.shared)
    }

    @MainActor
    func testRecapLoaderKeepsNoImageWhenTheServerRefuses() async {
        // A guest whose access was withdrawn gets 404 on the bytes, and the
        // screen must end up with no photo rather than a stale one.
        NativeRecapStubProtocol.reset()
        NativeRecapStubProtocol.status = 404
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativeRecapStubProtocol.self]
        let store = NativeAuthenticatedImageStore(client: BytspotAPIClient(tokenProvider: { "token" }, urlSession: URLSession(configuration: configuration)))
        await store.load("https://api.test/media/parties/a")
        XCTAssertTrue(store.images.isEmpty)
    }

    func testCrowdSummaryOnlyTreatsAFreshDoorHostOrSensorAsLive() {
        let now = Date()
        let fresh = now.addingTimeInterval(-5 * 60)
        let stale = now.addingTimeInterval(-31 * 60)
        let typical = NativeCrowdSummary(level: 3, label: "Busy", waitMins: 12, source: "typical", recordedAt: fresh)
        let missing = NativeCrowdSummary(level: 3, label: "Busy", waitMins: 12)
        let leftoverSim = NativeCrowdSummary(level: 4, label: "Packed", waitMins: 20, source: "simulation", recordedAt: fresh)
        let door = NativeCrowdSummary(level: 4, label: "Packed", waitMins: 8, source: "bytspot", recordedAt: fresh)
        let report = NativeCrowdSummary(level: 2, label: "Active", waitMins: 5, source: "user_report", recordedAt: fresh)
        let undatedDoor = NativeCrowdSummary(level: 4, label: "Packed", waitMins: 8, source: "bytspot")
        let staleSensor = NativeCrowdSummary(level: 4, label: "Packed", waitMins: 8, source: "sensor", recordedAt: stale)
        XCTAssertFalse(typical.isLiveOccupancy)
        XCTAssertFalse(missing.isLiveOccupancy)
        XCTAssertFalse(leftoverSim.isLiveOccupancy)
        XCTAssertFalse(undatedDoor.isLiveOccupancy)
        XCTAssertFalse(staleSensor.isLiveOccupancy)
        XCTAssertTrue(door.isLiveOccupancy)
        XCTAssertTrue(report.isLiveOccupancy)
        XCTAssertEqual(NativeCollapseInstrument.venueAvailabilityLabel(source: "typical", waitMins: 12, level: 2, availability: nil), "typically ~12m wait")
        XCTAssertEqual(NativeCollapseInstrument.venueAvailabilityLabel(source: "bytspot", waitMins: 12, level: 4, availability: nil, recordedAt: fresh, now: now), "~12m wait")
        XCTAssertEqual(NativeCollapseInstrument.venueAvailabilityLabel(source: "sensor", waitMins: 12, level: 4, availability: nil, recordedAt: stale, now: now), "typically ~12m wait")
    }

    func testPartyControlSummaryDecodesWithAndWithoutShareLinkExpiry() throws {
        let legacy = try JSONDecoder().decode(NativePartyControlSummary.self, from: Data("""
        {"partyId":"party-1","title":"First Listen","admissionPaused":false,"capacity":80,"confirmed":41,"spacesRemaining":39,"pending":6,"checkedIn":12}
        """.utf8))
        XCTAssertNil(legacy.shareLinkExpiresAt)
        XCTAssertNil(legacy.shareLinkExpired)

        let current = try JSONDecoder().decode(NativePartyControlSummary.self, from: Data("""
        {"partyId":"party-1","title":"First Listen","admissionPaused":false,"capacity":80,"confirmed":41,"spacesRemaining":39,"pending":6,"checkedIn":12,"shareLinkExpiresAt":"2026-08-16T04:00:00.000Z","shareLinkExpired":false,"shareLinkExpiryIsDefault":true}
        """.utf8))
        XCTAssertEqual(current.shareLinkExpiresAt, "2026-08-16T04:00:00.000Z")
        XCTAssertEqual(current.shareLinkExpired, false)
        XCTAssertEqual(current.shareLinkExpiryIsDefault, true)
        XCTAssertNil(legacy.shareUrl)
        XCTAssertNil(legacy.passCode)
        XCTAssertEqual(legacy.retrievedShareURL, URL(string: "https://bytspot.app/party/party-1"))

        let retrieved = try JSONDecoder().decode(NativePartyControlSummary.self, from: Data("""
        {"partyId":"party-1","title":"First Listen","admissionPaused":false,"capacity":80,"confirmed":41,"spacesRemaining":39,"pending":6,"checkedIn":12,"shareUrl":"https://bytspot.app/party/party-1","passCode":"BYT-EXISTING","shareLinkExpiresAt":"2026-08-16T04:00:00.000Z","shareLinkExpired":false,"shareLinkExpiryIsDefault":true}
        """.utf8))
        XCTAssertEqual(retrieved.retrievedPassCode, "BYT-EXISTING")
        XCTAssertEqual(retrieved.retrievedShareURL, URL(string: "https://bytspot.app/party/party-1"))
    }

    func testPartyControlInstantParsingAcceptsServerMillisecondTimestamps() {
        XCTAssertNotNil(ISO8601DateFormatter.partyControlDate(from: "2026-08-16T04:00:00.000Z"))
        XCTAssertNotNil(ISO8601DateFormatter.partyControlDate(from: "2026-08-16T04:00:00Z"))
        XCTAssertNil(ISO8601DateFormatter.partyControlDate(from: "not-a-date"))
    }

    func testAuthenticatedFixtureContractIsNonSecretAndSafeForSmoke() {
        XCTAssertEqual(NativeProfileDataAPI.fixtureEnvironmentKey, "BYT_NATIVE_PROFILE_DATA_FIXTURES")
        XCTAssertEqual(NativeProfileDataAPI.fixtureProfile.email, "member@example.com")
        XCTAssertEqual(NativeProfileDataAPI.fixtureVehicles.first?.licensePlate, "BYT-424")
        XCTAssertEqual(NativeProfileDataAPI.fixturePaymentMethods.first?.last4, "4242")
        XCTAssertEqual(NativeProfileDataAPI.fixtureNotificationPreferences, .webDefaults)
        XCTAssertEqual(NativeProfileDataAPI.fixtureUserPreferences.vibes, ["drinks"])
        XCTAssertEqual(NativeProfileDataAPI.fixtureSocialCircles.first?.memberCount, 8)
        let fixtureStrings = [NativeProfileDataAPI.fixtureProfile.email, NativeProfileDataAPI.fixtureVehicles.first?.licensePlate, NativeProfileDataAPI.fixturePaymentMethods.first?.last4, NativeProfileDataAPI.fixturePaymentMethods.first?.brand].compactMap { $0 }
        XCTAssertFalse(fixtureStrings.contains { $0.contains("sk_") || $0.contains("pk_live") || $0.contains("Bearer ") })
    }

    func testRequestAttachesBearerOnlyWhenProviderReturnsToken() throws {
        let authed = BytspotAPIClient(tokenProvider: { "fixture-token" })
        XCTAssertEqual(try authed.makeRequest(path: "/health").value(forHTTPHeaderField: "Authorization"), "Bearer fixture-token")

        let guest = BytspotAPIClient(tokenProvider: { nil })
        XCTAssertNil(try guest.makeRequest(path: "/health").value(forHTTPHeaderField: "Authorization"))
    }

    private func partyDraft(priceCents: Int = 3_500, latitude: Double? = nil, longitude: Double? = nil) -> NativePartyDraftInput {
        NativePartyDraftInput(
            templateID: .comedyNight, title: "No Cameras Comedy", tagline: "One room. One inside joke.", startsAt: Date(timeIntervalSince1970: 1_800_000_000), venueName: "Aster Room", latitude: latitude, longitude: longitude, capacity: 80, accessMode: .paidTicket, requiredMembershipTier: .platinum, hostDestinations: NativePartyHostDestinations(musicURL: "", merchURL: "", websiteURL: "", primarySocialPlatform: .instagram, primarySocialURL: "https://instagram.com/host"), audienceCircleIDs: ["circle-1"],
            itinerary: [NativePartyItineraryItem(title: "Doors open", offsetMinutes: 0), NativePartyItineraryItem(title: "Warm-up set", offsetMinutes: 60), NativePartyItineraryItem(title: "Headliner", offsetMinutes: 120)],
            ticketTiers: [NativePartyTicketTier(name: "First Drop", priceCents: priceCents, quantity: 80, requiredMembershipTier: .platinum)],
            cohosts: [NativePartyHostAssignment(email: "door@example.com", role: .door)], templateConfiguration: .standard
        )
    }

    private func decode<T: Decodable>(_ type: T.Type, from envelope: Any) throws -> T {
        let payload = BytspotAPIClient.unwrapTRPCData(envelope)
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(T.self, from: data)
    }
}

final class NativeAuthLaunchInputTests: XCTestCase {
    private struct KeychainAppleAdapter: AppleAuthAdapter {
        func signIn() async throws -> NativeAuthAdapterResult {
            NativeAuthAdapterResult(provider: .apple, token: "keychain_apple_test_token", userID: "apple-user-id", displayName: "Apple Test")
        }
    }

    private struct KeychainGoogleAdapter: GoogleAuthAdapter {
        func signIn() async throws -> NativeAuthAdapterResult {
            NativeAuthAdapterResult(provider: .google, token: "keychain_google_test_token", userID: "google-user-id", displayName: "Google Test")
        }
    }

    private struct FailingAppleAdapter: AppleAuthAdapter {
        func signIn() async throws -> NativeAuthAdapterResult {
            throw NativeAuthAdapterError.mockedFailure(provider: .apple)
        }
    }

    private struct FailingGoogleAdapter: GoogleAuthAdapter {
        func signIn() async throws -> NativeAuthAdapterResult {
            throw NativeAuthAdapterError.mockedFailure(provider: .google)
        }
    }

    func testSignupValidationMatchesTheServersEightCharacterRule() {
        XCTAssertFalse(NativeAuthInputValidator.canSubmit(mode: .signup, name: "Avery", email: "member@example.com", password: "abcdefg"))
        XCTAssertTrue(NativeAuthInputValidator.canSubmit(mode: .signup, name: "Avery", email: "member@example.com", password: "abcdefgh"))
        XCTAssertEqual(NativeAuthLaunchContract.signupPasswordValidationMessage, "Use at least 8 characters.")
        XCTAssertTrue(NativeAuthInputValidator.submitValidationMessage(mode: .signup).contains("at least 8 characters"))
    }

    func testLoginValidationRequiresEmailAndNonEmptyPasswordOnly() {
        XCTAssertFalse(NativeAuthInputValidator.canSubmit(mode: .login, name: "", email: "bad", password: "pw"))
        XCTAssertFalse(NativeAuthInputValidator.canSubmit(mode: .login, name: "", email: "member@example.com", password: ""))
        XCTAssertTrue(NativeAuthInputValidator.canSubmit(mode: .login, name: "", email: "member@example.com", password: "p"))
        XCTAssertEqual(NativeAuthInputValidator.submitValidationMessage(mode: .login), "Please enter a valid email address and password.")
    }

    func testAuthMutationInputsTrimAndNormalizeWithoutLoggingSecrets() {
        let signup = NativeAuthDataAPI.signupInput(email: " member@example.com ", password: "12345678", name: " Test Member ", ref: " ab12 ")
        XCTAssertEqual(signup["email"] as? String, "member@example.com")
        XCTAssertEqual(signup["name"] as? String, "Test Member")
        XCTAssertEqual(signup["ref"] as? String, "AB12")

        let login = NativeAuthDataAPI.loginInput(email: " member@example.com ", password: "pw")
        XCTAssertEqual(login["email"] as? String, "member@example.com")
        XCTAssertEqual(login["password"] as? String, "pw")
    }

    func testSignupCarriesAnAppAttestProofOnlyWhenTheDeviceMadeOne() {
        let attestation = Data([0xA3, 0x01, 0x02])
        let proof = NativeAppAttest.input(keyID: "a2V5", attestation: attestation, challenge: "123.abc.sig")
        XCTAssertEqual(proof, ["keyId": "a2V5", "attestation": attestation.base64EncodedString(), "challenge": "123.abc.sig"])
        let attested = NativeAuthDataAPI.signupInput(email: "member@example.com", password: "signup-test-pass-1", name: "Ama", ref: nil, appAttest: proof)
        XCTAssertEqual(attested["appAttest"] as? [String: String], proof)
        let plain = NativeAuthDataAPI.signupInput(email: "member@example.com", password: "signup-test-pass-1", name: "Ama", ref: nil)
        XCTAssertNil(plain["appAttest"], "a device that cannot attest still signs up")
        // The server hashes the challenge's UTF-8 bytes the same way.
        XCTAssertEqual(NativeAppAttest.clientDataHash(for: "abc").map { String(format: "%02x", $0) }.joined(),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testMutationBodyMatchesTheWorkingWebClient() throws {
        let body = try BytspotAPIClient.trpcMutationBody(["email": "member@example.com", "name": "Avery"])
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])

        XCTAssertEqual(Set(root.keys), ["email", "name"])
        XCTAssertNil(root["json"])
    }

    func testAccountErrorsGiveClearNextSteps() {
        let existing = BytspotAPIClient.APIError.server(status: 409, body: #"{"error":{"json":{"message":"Email already registered"}}}"#)
        let incorrect = BytspotAPIClient.APIError.server(status: 401, body: #"{"error":{"json":{"message":"Invalid credentials"}}}"#)
        let busy = BytspotAPIClient.APIError.server(status: 429, body: "")

        XCTAssertEqual(NativeAuthDataAPI.userMessage(for: existing, mode: .signup), "An account already exists for this email. Log in, use Apple or Google, or reset your password.")
        XCTAssertEqual(NativeAuthDataAPI.userMessage(for: incorrect, mode: .login), "The email or password is incorrect.")
        XCTAssertEqual(NativeAuthDataAPI.userMessage(for: busy, mode: .login), "Too many attempts. Wait a moment and try again.")
    }

    func testProviderSignInSurfacesExistingAccountConflict() {
        let conflictByStatus = BytspotAPIClient.APIError.server(status: 409, body: "")
        let conflictByMessage = BytspotAPIClient.APIError.server(
            status: 400,
            body: #"{"error":{"json":{"message":"An account already exists for this email. Sign in with its existing method first."}}}"#
        )
        let conflictByCode = BytspotAPIClient.APIError.server(
            status: 400,
            body: #"{"error":{"json":{"message":"Provider sign-in rejected","code":"CONFLICT"}}}"#
        )
        let verification = BytspotAPIClient.APIError.server(status: 401, body: #"{"error":{"json":{"message":"Apple sign-in could not be verified"}}}"#)
        let unrelatedConflictWording = BytspotAPIClient.APIError.server(status: 401, body: #"{"error":{"json":{"message":"token conflict detected"}}}"#)

        XCTAssertTrue(NativeAuthDataAPI.isAccountConflict(conflictByStatus))
        XCTAssertTrue(NativeAuthDataAPI.isAccountConflict(conflictByMessage))
        XCTAssertTrue(NativeAuthDataAPI.isAccountConflict(conflictByCode))
        XCTAssertFalse(NativeAuthDataAPI.isAccountConflict(verification))
        XCTAssertFalse(NativeAuthDataAPI.isAccountConflict(unrelatedConflictWording), "Generic 'conflict' wording on non-409 must not surface account-linking copy.")
        XCTAssertFalse(NativeAuthDataAPI.isAccountConflict(URLError(.timedOut)))

        XCTAssertEqual(
            NativeAuthAdapterError.accountConflict(provider: .apple).status,
            .failed(message: "A Bytspot account already exists for this email. Log in another way, then add Apple in Profile › Personal Information › Sign-in methods.")
        )
        XCTAssertEqual(
            NativeAuthAdapterError.accountConflict(provider: .google).status,
            .failed(message: "A Bytspot account already exists for this email. Log in another way, then add Google in Profile › Personal Information › Sign-in methods.")
        )
    }

    func testALinkingServersConflictCarriesTheEmailedCode() {
        let linking = BytspotAPIClient.APIError.server(
            status: 409,
            body: #"{"error":{"message":"An account already exists for this email.","code":-32009,"data":{"code":"CONFLICT","httpStatus":409,"link":{"challengeId":"chal_1","maskedEmail":"a••@bytspot.com","provider":"google"}}}}"#
        )
        let older = BytspotAPIClient.APIError.server(status: 409, body: #"{"error":{"json":{"message":"An account already exists for this email."}}}"#)
        let challenge = NativeProviderLinkChallenge(challengeId: "chal_1", maskedEmail: "a••@bytspot.com", provider: .google)

        XCTAssertEqual(NativeAuthDataAPI.linkChallenge(in: linking), challenge)
        XCTAssertEqual(NativeAuthAdapterError.fromBackend(linking, provider: .google), .linkRequired(challenge))
        // An older server sends no code: the plain conflict message, as before.
        XCTAssertNil(NativeAuthDataAPI.linkChallenge(in: older))
        XCTAssertEqual(NativeAuthAdapterError.fromBackend(older, provider: .apple), .accountConflict(provider: .apple))
        XCTAssertEqual(NativeAuthAdapterError.fromBackend(BytspotAPIClient.APIError.server(status: 429, body: ""), provider: .apple), .tooManyAttempts)
        XCTAssertEqual(NativeAuthAdapterError.fromBackend(URLError(.timedOut), provider: .google), .googleBackendVerificationFailed)
    }

    private struct LinkRequiredAppleAdapter: AppleAuthAdapter {
        func signIn() async throws -> NativeAuthAdapterResult {
            throw NativeAuthAdapterError.linkRequired(NativeProviderLinkChallenge(challengeId: "chal_1", maskedEmail: "a••@bytspot.com", provider: .apple))
        }
    }

    @MainActor
    func testTheEmailedCodeSignsInToTheExistingAccount() async throws {
        let store = BytspotSessionStore(account: "native_link_\(UUID().uuidString)", service: "com.bytspot.link-tests")
        defer { store.updateToken(nil); NativeSignedInIdentity.clear() }
        let coordinator = NativeAuthCoordinator(appleAdapter: LinkRequiredAppleAdapter(), googleAdapter: FailingGoogleAdapter())
        coordinator.handle(.signIn(.apple), sessionStore: store)
        for _ in 0..<50 where coordinator.pendingLink == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(coordinator.pendingLink?.maskedEmail, "a••@bytspot.com")
        XCTAssertEqual(coordinator.status, .ready, "a code to enter is not an error")

        coordinator.confirmLinkRequest = { _, _ in throw BytspotAPIClient.APIError.server(status: 400, body: #"{"error":{"message":"That code isn't right. Check the email and try again."}}"#) }
        let wrong = await coordinator.confirmLink(code: "000000", sessionStore: store)
        XCTAssertEqual(wrong, "That code isn't right. Check the email and try again.")
        XCTAssertFalse(store.isAuthenticated)
        XCTAssertNotNil(coordinator.pendingLink, "a wrong code keeps the screen open")

        coordinator.confirmLinkRequest = { challengeId, code in
            XCTAssertEqual(challengeId, "chal_1")
            XCTAssertEqual(code, "123456")
            return try JSONDecoder().decode(NativeAuthResponse.self, from: Data(#"{"token":"linked-access","refreshToken":"linked-refresh","user":{"id":"usr_link","name":"Ama"},"emailVerified":true,"linkedProvider":"apple"}"#.utf8))
        }
        let failure = await coordinator.confirmLink(code: "123456", sessionStore: store)
        XCTAssertNil(failure)
        XCTAssertEqual(store.token, "linked-access")
        XCTAssertEqual(store.refreshToken, "linked-refresh")
        XCTAssertEqual(store.authenticatedUserID, "usr_link")
        XCTAssertNil(coordinator.pendingLink)
        XCTAssertEqual(coordinator.status, .signedIn(provider: .apple, displayName: "Ama"))
    }

    func testSignInMethodsNeverOfferToRemoveTheLastWayIn() throws {
        let onlyApple = try JSONDecoder().decode(NativeSignInMethods.self, from: Data(#"{"password":false,"apple":true,"google":false}"#.utf8))
        XCTAssertTrue(onlyApple.isLinked(.apple))
        XCTAssertFalse(onlyApple.canRemove(.apple))
        XCTAssertFalse(onlyApple.canRemove(.google), "nothing to remove")

        let both = NativeSignInMethods(password: false, apple: true, google: true)
        XCTAssertTrue(both.canRemove(.apple))
        XCTAssertTrue(NativeSignInMethods(password: true, apple: true, google: false).canRemove(.apple))
    }

    func testAccountEmailsDecodeWithAndWithoutExtraEmails() throws {
        let payload = BytspotAPIClient.unwrapTRPCData(try JSONSerialization.jsonObject(with: Data(#"{"result":{"data":{"json":{"accountEmail":{"email":"ama@example.com","confirmed":true},"extraEmails":[{"email":"ama@work.com","addedAt":"2026-10-01T12:00:00.000Z"}],"maxExtraEmails":5}}}}"#.utf8)))
        let emails = try JSONDecoder().decode(NativeAccountEmails.self, from: JSONSerialization.data(withJSONObject: payload))
        XCTAssertEqual(emails.accountEmail, NativeAccountEmails.AccountEmail(email: "ama@example.com", confirmed: true))
        XCTAssertEqual(emails.extraEmails, [NativeAccountEmails.ExtraEmail(email: "ama@work.com", addedAt: "2026-10-01T12:00:00.000Z")])
        XCTAssertEqual(emails.extraEmails.first?.id, "ama@work.com")
        XCTAssertEqual(emails.maxExtraEmails, 5)

        let empty = try JSONDecoder().decode(NativeAccountEmails.self, from: Data(#"{"accountEmail":{"email":"new@example.com","confirmed":false},"extraEmails":[],"maxExtraEmails":5}"#.utf8))
        XCTAssertFalse(empty.accountEmail.confirmed)
        XCTAssertTrue(empty.extraEmails.isEmpty)
        XCTAssertFalse(empty.canAddEmail, "an unconfirmed account email can't add another")

        let challenge = try JSONDecoder().decode(NativeAddEmailChallenge.self, from: Data(#"{"challengeId":"chal_add","maskedEmail":"a***@work.com","expiresInSecs":600,"resendInSecs":60}"#.utf8))
        XCTAssertEqual(challenge, NativeAddEmailChallenge(challengeId: "chal_add", maskedEmail: "a***@work.com", expiresInSecs: 600, resendInSecs: 60))
    }

    func testAccountEmailRequestsUseServerRoutesAndBodies() throws {
        func body(_ request: NativeAccountEmailsContract.Request) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: BytspotAPIClient.trpcMutationBody(request.input)) as? [String: Any])
        }
        XCTAssertEqual(NativeAccountEmailsContract.listRoute, "auth.emails")

        let add = NativeAccountEmailsContract.addRequest(email: "  ama@work.com ", makeAccountEmail: false)
        XCTAssertEqual(add.path, "/trpc/auth.addEmail")
        let addBody = try body(add)
        XCTAssertEqual(Set(addBody.keys), ["email", "makeAccountEmail"])
        XCTAssertEqual(addBody["email"] as? String, "ama@work.com")
        XCTAssertEqual(addBody["makeAccountEmail"] as? Bool, false)
        XCTAssertEqual(try body(NativeAccountEmailsContract.addRequest(email: "ama@work.com", makeAccountEmail: true))["makeAccountEmail"] as? Bool, true)

        let confirm = NativeAccountEmailsContract.confirmRequest(challengeId: "chal_add", code: "123456")
        XCTAssertEqual(confirm.path, "/trpc/auth.confirmAddEmail")
        XCTAssertEqual(try body(confirm) as? [String: String], ["challengeId": "chal_add", "code": "123456"])

        let make = NativeAccountEmailsContract.makeAccountEmailRequest(email: "ama@work.com")
        XCTAssertEqual(make.path, "/trpc/auth.makeAccountEmail")
        XCTAssertEqual(try body(make) as? [String: String], ["email": "ama@work.com"])

        let remove = NativeAccountEmailsContract.removeRequest(email: "ama@work.com")
        XCTAssertEqual(remove.path, "/trpc/auth.removeEmail")
        XCTAssertEqual(try body(remove) as? [String: String], ["email": "ama@work.com"])
    }

    func testAddEmailShowsOnlyForConfirmedAccountEmailUnderTheLimit() {
        XCTAssertTrue(NativeAccountEmails.canAddEmail(accountEmailConfirmed: true, extraCount: 0, maxExtraEmails: 5))
        XCTAssertTrue(NativeAccountEmails.canAddEmail(accountEmailConfirmed: true, extraCount: 4, maxExtraEmails: 5))
        XCTAssertFalse(NativeAccountEmails.canAddEmail(accountEmailConfirmed: true, extraCount: 5, maxExtraEmails: 5))
        XCTAssertFalse(NativeAccountEmails.canAddEmail(accountEmailConfirmed: true, extraCount: 6, maxExtraEmails: 5))
        XCTAssertFalse(NativeAccountEmails.canAddEmail(accountEmailConfirmed: false, extraCount: 0, maxExtraEmails: 5))
    }

    func testIsHideMyEmailMatchesOnlyApplePrivateRelay() {
        XCTAssertTrue(NativeAccountEmails.isHideMyEmail("abc123@privaterelay.appleid.com"))
        XCTAssertTrue(NativeAccountEmails.isHideMyEmail("Abc123@PrivateRelay.AppleID.com"))
        XCTAssertTrue(NativeAccountEmails.isHideMyEmail("  abc123@privaterelay.appleid.com \n"))
        XCTAssertFalse(NativeAccountEmails.isHideMyEmail("ama@example.com"))
        XCTAssertFalse(NativeAccountEmails.isHideMyEmail("ama@icloud.com"))
        XCTAssertFalse(NativeAccountEmails.isHideMyEmail("privaterelay.appleid.com@example.com"))
    }

    func testAccountEmailsFixturesDriveTheRealEmailPrompt() {
        XCTAssertEqual(NativeAccountEmailsAPI.fixtureEnvironmentKey, "BYT_NATIVE_ACCOUNT_EMAILS_FIXTURE")
        XCTAssertTrue(NativeAccountEmailsAPI.hideMyEmailFixture.needsRealEmailPrompt)
        XCTAssertFalse(NativeAccountEmailsAPI.standardFixture.needsRealEmailPrompt)
        XCTAssertEqual(NativeAccountEmailsAPI.fixture(named: "hideMyEmail"), NativeAccountEmailsAPI.hideMyEmailFixture)
        XCTAssertEqual(NativeAccountEmailsAPI.fixture(named: nil), NativeAccountEmailsAPI.standardFixture)
    }

    func testRealEmailPromptShowsOnlyForHideMyEmailMembersWhoCanAddOne() {
        let relay = "abc123@privaterelay.appleid.com"
        func emails(account: String, extras: [String], max: Int = 5) -> NativeAccountEmails {
            NativeAccountEmails(
                accountEmail: .init(email: account, confirmed: true),
                extraEmails: extras.map { .init(email: $0, addedAt: "2026-10-01T12:00:00.000Z") },
                maxExtraEmails: max
            )
        }

        XCTAssertTrue(emails(account: relay, extras: []).needsRealEmailPrompt, "relay account with no extras")
        XCTAssertFalse(emails(account: relay, extras: ["ama@example.com"]).needsRealEmailPrompt, "a real extra email is findable")
        XCTAssertFalse(emails(account: "ama@example.com", extras: []).needsRealEmailPrompt, "a real account email is findable")
        XCTAssertTrue(emails(account: relay, extras: ["def456@privaterelay.appleid.com"]).needsRealEmailPrompt, "only relay extras")
        XCTAssertFalse(emails(account: relay, extras: ["d1@privaterelay.appleid.com", "d2@privaterelay.appleid.com"], max: 2).needsRealEmailPrompt, "no room to add at the limit")
    }

    func testSignedInIdentityStoresAndGreetsByFirstName() {
        defer { NativeSignedInIdentity.clear() }

        NativeSignedInIdentity.store(displayName: "  Avery Johnson  ")
        XCTAssertEqual(NativeSignedInIdentity.displayName, "Avery Johnson")
        XCTAssertTrue(NativeSignedInIdentity.consumePendingWelcome())
        XCTAssertFalse(NativeSignedInIdentity.consumePendingWelcome(), "Welcome must be one-shot per sign-in.")
        XCTAssertEqual(NativeSignedInIdentity.firstName(from: "Avery Johnson"), "Avery")
        XCTAssertEqual(NativeSignedInIdentity.welcomeMessage(displayName: "Avery Johnson"), "Welcome, Avery")

        NativeSignedInIdentity.store(displayName: nil)
        XCTAssertNil(NativeSignedInIdentity.displayName)
        XCTAssertTrue(NativeSignedInIdentity.consumePendingWelcome(), "Nameless providers still trigger the welcome moment.")
        XCTAssertEqual(NativeSignedInIdentity.welcomeMessage(displayName: nil), "Welcome to Bytspot")

        NativeSignedInIdentity.store(displayName: "Sam")
        NativeSignedInIdentity.clear()
        XCTAssertNil(NativeSignedInIdentity.displayName)
        XCTAssertFalse(NativeSignedInIdentity.consumePendingWelcome(), "Sign-out must clear the pending welcome.")
    }

    @MainActor
    func testSessionStoreSignOutAndGuestClearSignedInIdentity() {
        let store = BytspotSessionStore(account: "native_identity_cleanup_\(UUID().uuidString)", service: "com.bytspot.identity-cleanup-tests")

        NativeSignedInIdentity.store(displayName: "Avery")
        store.signOut()
        XCTAssertNil(NativeSignedInIdentity.displayName)
        XCTAssertFalse(NativeSignedInIdentity.consumePendingWelcome())

        NativeSignedInIdentity.store(displayName: "Avery")
        store.continueAsGuest()
        XCTAssertNil(NativeSignedInIdentity.displayName)
        XCTAssertFalse(NativeSignedInIdentity.consumePendingWelcome())
        store.signOut()
    }

    func testGoogleNativeOAuthAudienceConfigurationIsResolved() throws {
        let serverClientID = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "GIDServerClientID") as? String)
        XCTAssertFalse(serverClientID.isEmpty)
        XCTAssertFalse(serverClientID.hasPrefix("$("))

        let serviceURL = try XCTUnwrap(Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist"))
        let service = try XCTUnwrap(NSDictionary(contentsOf: serviceURL) as? [String: Any])
        let iosClientID = try XCTUnwrap(service["CLIENT_ID"] as? String)
        XCTAssertNotEqual(serverClientID, iosClientID)
    }

    func testGoogleSignInFailuresIdentifyTheirSafeBoundary() {
        XCTAssertEqual(
            NativeAuthAdapterError.googleConfigurationUnavailable.status,
            .failed(message: "Google Sign-In isn't configured in this app build. Use email or try again later.")
        )
        XCTAssertEqual(
            NativeAuthAdapterError.googleProviderFailed.status,
            .failed(message: "Google Sign-In didn't complete. Please try again.")
        )
        XCTAssertEqual(
            NativeAuthAdapterError.googleBackendVerificationFailed.status,
            .failed(message: "Google confirmed your account, but Bytspot couldn't verify this sign-in. Please try again.")
        )
    }

    func testAppleSignInFailuresIdentifyTheirSafeBoundary() {
        XCTAssertEqual(
            NativeAuthAdapterError.appleProviderFailed.status,
            .failed(message: "Apple Sign-In didn't complete. Confirm your Apple Account in Settings, then try again.")
        )
        XCTAssertEqual(
            NativeAuthAdapterError.appleBackendVerificationFailed.status,
            .failed(message: "Apple confirmed your account, but Bytspot couldn't verify this sign-in. Please try again.")
        )
    }

    func testExamplePhotosReplaceGoogleForTheirKindButNeverAnOwnPhoto() throws {
        func place(_ id: String, _ name: String, _ category: String, image: String?) -> NativeVenueSummary {
            NativeVenueSummary(id: id, name: name, category: category, address: "", distance: "", rating: nil, latitude: 33.7, longitude: -84.4,
                               crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "", isKnown: false),
                               verifiedPatchId: nil, imageUrl: image.flatMap(URL.init(string:)))
        }
        let google = "https://api.bytspot.app/places/photo?name=places%2Fx%2Fphotos%2Fy&w=800&exp=1&sig=s"
        let sunrise = place("gp:sunrise", "Sunrise Caribbean Fish, Meat & Grocery", "grocery_store", image: google)
        let choice = try XCTUnwrap(NativeExamplePhoto.choice(for: sunrise))
        XCTAssertTrue(choice.isExample, "a Caribbean shop's Google photo gives way to a Caribbean example")
        XCTAssertTrue(choice.assetName?.hasPrefix("ExamplePhotos/caribbean-") == true, "Caribbean before seafood")
        XCTAssertEqual(NativeExamplePhoto.choice(for: sunrise), choice, "the same place keeps the same example")

        let own = place("c1", "Island Kitchen Jerk", "dining", image: "https://cdn.bytspot.app/v/1.jpg")
        XCTAssertEqual(NativeExamplePhoto.choice(for: own), .own(URL(string: "https://cdn.bytspot.app/v/1.jpg")!))
        XCTAssertTrue(NativeExamplePhoto.choice(for: place("gp:j", "Pressed", "juice_shop", image: nil))?.assetName?.hasPrefix("ExamplePhotos/juice-") == true)
        XCTAssertEqual(NativeExamplePhoto.choice(for: place("gp:n", "Jollof House", "restaurant", image: nil))?.isExample, true)
        XCTAssertEqual(NativeExamplePhoto.choice(for: place("gp:p", "Corner Pizza", "pizza_restaurant", image: google)), .google(URL(string: google)!),
                       "other kinds keep Google's photo")
        XCTAssertNil(NativeExamplePhoto.choice(for: place("gp:q", "Corner Pizza", "pizza_restaurant", image: nil)))
        for kind in NativeExamplePhoto.kinds { for asset in kind.photos { XCTAssertNotNil(UIImage(named: asset), asset) } }
    }

    func testLeadCardsTakeTurnsByPartOfDayAndHoldStillWithinOne() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        func moment(_ day: Int, _ hour: Int, _ minute: Int = 0) -> NativeHomeMoment {
            NativeHomeMoment(now: calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!, calendar: calendar)
        }
        let turn = NativeLeadRotation.turn
        XCTAssertEqual(turn(moment(28, 18)), turn(moment(28, 21, 59)), "one part of the day, one turn")
        XCTAssertNotEqual(turn(moment(28, 12)), turn(moment(28, 18)))
        XCTAssertEqual(turn(moment(28, 23)), turn(moment(29, 2)), "the night does not change at midnight")
        XCTAssertNotEqual(turn(moment(28, 18)), turn(moment(29, 18)), "the same time tomorrow is a new turn")

        let deck = ["party", "a", "b", "c", "d", "e", "f", "g"]
        let rotated = NativeLeadRotation.rotated(deck, turn: 2, window: 6) { $0 == "party" }
        XCTAssertEqual(rotated, ["party", "c", "d", "e", "f", "a", "b", "g"])
        XCTAssertEqual(Set(rotated), Set(deck))
        XCTAssertEqual(NativeLeadRotation.rotated(["only"], turn: 3), ["only"])

        struct Pick { let id: String; let type: String; let closed: Bool }
        let picks = [Pick(id: "colony", type: "dining", closed: false), Pick(id: "bar", type: "nightlife", closed: false),
                     Pick(id: "cafe", type: "coffee", closed: false), Pick(id: "shut", type: "dining", closed: true)]
        var leads = Set<String>()
        for day in 20...27 {
            let chosen = NativeLeadRotation.homeChoice(picks, moment: moment(day, 18), type: \.type, isClosed: \.closed)
            XCTAssertNotEqual(chosen?.id, "shut", "a closed place sits out")
            XCTAssertNotEqual(chosen?.id, "cafe", "coffee does not lead dinner")
            leads.insert(chosen?.id ?? "")
        }
        XCTAssertEqual(leads, ["colony", "bar"], "the evening picks take turns instead of one place every day")
        XCTAssertNotEqual(NativeLeadRotation.homeChoice(picks, moment: moment(28, 8), type: \.type, isClosed: \.closed)?.id, "bar", "no bar leads the morning")
    }

    func testTheHomePickCardNamesThePlaceWhosePhotoItShows() {
        let picks = ["a", "b", "c", "d", "e"]
        // The rotated lead is named first, so its name, reason and photo agree, and the two rows under it are other places.
        XCTAssertEqual(NativeLeadRotation.leadFirst(picks, isLead: { $0 == "c" }), ["c", "a", "b"])
        XCTAssertEqual(NativeLeadRotation.leadFirst(picks, isLead: { $0 == "a" }), ["a", "b", "c"])
        XCTAssertEqual(NativeLeadRotation.leadFirst(picks, isLead: { $0 == "e" }), ["e", "a", "b"])
        XCTAssertEqual(NativeLeadRotation.leadFirst(picks, isLead: { _ in false }), ["a", "b", "c"], "no lead keeps the server's order")
        XCTAssertEqual(NativeLeadRotation.leadFirst(["a"], isLead: { $0 == "a" }), ["a"])
    }

    func testHomeFeaturedServiceAndPaceFollowTheClock() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        // 28 November 2026 is a Saturday, 25 November a Wednesday.
        func at(_ hour: Int, _ minute: Int = 0, day: Int = 28) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
        }
        func moment(_ date: Date, raining: Bool = false, city: String? = nil) -> NativeHomeMoment {
            NativeHomeMoment(now: date, calendar: calendar, isRaining: raining, city: city)
        }

        XCTAssertEqual(NativeHomePlanMoment.current(moment(at(5))), .morningCoffee)
        XCTAssertEqual(NativeHomePlanMoment.current(moment(at(11))), .lunch)
        XCTAssertEqual(NativeHomePlanMoment.current(moment(at(14, 29))), .lunch)
        XCTAssertEqual(NativeHomePlanMoment.current(moment(at(14, 30))), .coffeeBreak)
        XCTAssertEqual(NativeHomePlanMoment.current(moment(at(17))), .dinner)
        XCTAssertEqual(NativeHomePlanMoment.current(moment(at(22))), .night)
        XCTAssertEqual(NativeHomePlanMoment.current(moment(at(2))), .night)

        XCTAssertEqual(NativeHomePlanMoment.morningCoffee.title(moment(at(8, day: 25))), "Plan coffee before work")
        XCTAssertEqual(NativeHomePlanMoment.morningCoffee.title(moment(at(8))), "Plan a slow coffee")
        XCTAssertEqual(NativeHomePlanMoment.morningCoffee.title(moment(at(8), raining: true)), "Plan a cozy coffee")
        XCTAssertEqual(NativeHomePlanMoment.dinner.title(moment(at(19), city: "Atlanta")), "Plan dinner in Atlanta")
        XCTAssertEqual(NativeHomePlanMoment.dinner.title(moment(at(19))), "Plan dinner")
        XCTAssertEqual(NativeHomePlanMoment.night.title(moment(at(23))), "Plan the night")
        XCTAssertEqual(NativeHomePlanMoment.night.title(moment(at(23, day: 25))), "Plan a night out")
        XCTAssertEqual(NativeHomePlanMoment.dinner.planHandoff.tile, .eatDrink)
        XCTAssertEqual(NativeHomePlanMoment.dinner.planHandoff.template.id, "dinner")
        XCTAssertEqual(NativeHomePlanMoment.night.planHandoff.tile, .nightlife)

        // Even hours are the Plan card for the time of day, odd hours a Host card that suits the moment.
        XCTAssertEqual(NativeHomeFeature.current(moment(at(18))), .plan(.dinner))
        for hour in [9, 11, 13, 19, 23] {
            guard case .host(let category) = NativeHomeFeature.current(moment(at(hour))) else { return XCTFail("hour \(hour) should be a Host card") }
            XCTAssertTrue(NativeHomeFeature.suits(category, moment(at(hour))), "\(category) at \(hour)")
        }
        // Find a flight takes three hours a day, and only while the server offers it.
        for hour in 0..<24 {
            let offered = NativeHomeFeature.current(moment(at(hour)), offersFlight: true)
            XCTAssertEqual(offered == .flight, [10, 15, 20].contains(hour), "hour \(hour)")
            if offered != .flight { XCTAssertEqual(offered, NativeHomeFeature.current(moment(at(hour)))) }
            XCTAssertNotEqual(NativeHomeFeature.current(moment(at(hour))), .flight, "hidden until the server offers it")
        }
        XCTAssertNotNil(UIImage(named: NativeHomeFeature.flight.imageName))
        XCTAssertTrue(NativeDiscoverBookablePresentation.railTokens.contains(NativeFindFlightCard.rail))
        XCTAssertFalse(NativeHomeFeature.suits(.cars, moment(at(11), raining: true)))
        XCTAssertFalse(NativeHomeFeature.suits(.outdoor, moment(at(11), raining: true)))
        XCTAssertTrue(NativeHomeFeature.suits(.cars, moment(at(11))))
        XCTAssertFalse(NativeHomeFeature.suits(.cars, moment(at(11, day: 25))))
        XCTAssertFalse(NativeHomeFeature.pickHasTurn(moment(at(18, 39))))
        XCTAssertTrue(NativeHomeFeature.pickHasTurn(moment(at(18, 40))))

        let hostTitles = NativeHostCategory.allCases.map(NativeHomeFeature.hostTitle)
        XCTAssertEqual(Set(hostTitles).count, NativeHostCategory.allCases.count)
        XCTAssertEqual(NativeHomeFeature.hostTitle(.cars), "Host a car show")
        XCTAssertEqual(NativeHomeFeature.hostTitle(.party), "Host a party")
        XCTAssertEqual(Set(NativeHostCategory.allCases.map { NativeHomeFeature.host($0).imageName }).count, NativeHostCategory.allCases.count)
        let planCopy = NativeHomePlanMoment.allCases.flatMap { [$0.title(moment(at(12))), $0.subtitle] }
        XCTAssertFalse(NativeHomeCopyContract.containsUnprovenAvailabilityClaim(hostTitles + planCopy))

        // Start Plan has one tile per Discover rail pill, in the same order, and prefills only needs it can show.
        XCTAssertEqual(NativePlanRailTile.allCases.map(\.rawValue), NativeDiscoverBookablePresentation.railTokens)
        XCTAssertEqual(NativePlanRailTile.allCases.map(\.label), NativeDiscoverBookablePresentation.railLabels)
        for tile in NativePlanRailTile.allCases {
            XCTAssertTrue(Set(tile.template.needs).isSubset(of: NativePlanDisplay.selectableNeeds), tile.rawValue)
            XCTAssertFalse(tile.template.title.isEmpty || tile.template.intent.isEmpty, tile.rawValue)
        }

        XCTAssertEqual(NativeHomePace.visible(now: at(12), hasThingsToSee: true, calendar: calendar), [.freshAir])
        XCTAssertEqual(NativeHomePace.visible(now: at(12), hasThingsToSee: false, calendar: calendar), [])
        XCTAssertEqual(NativeHomePace.visible(now: at(18, 30), hasThingsToSee: true, calendar: calendar), [.freshAir, .afterHours])
        for (hour, minute) in [(17, 0), (21, 59), (22, 0), (23, 30), (0, 0), (1, 59)] {
            XCTAssertTrue(NativeHomePace.visible(now: at(hour, minute), hasThingsToSee: true, calendar: calendar).contains(.afterHours), "\(hour):\(minute)")
        }
        for (hour, minute) in [(2, 0), (5, 0), (16, 59)] {
            XCTAssertFalse(NativeHomePace.visible(now: at(hour, minute), hasThingsToSee: true, calendar: calendar).contains(.afterHours), "\(hour):\(minute)")
        }

        func place(_ id: String, _ category: String) -> NativeRecommendedPlace {
            NativeRecommendedPlace(id: id, isBytspotVenue: false, googlePlaceID: nil, name: id, address: "Atlanta", latitude: 33.785, longitude: -84.373, category: category, rating: nil, isOpen: nil, photoURL: nil, crowd: nil, reasons: [])
        }
        XCTAssertEqual(NativeHomePace.thingsToSee([place("park", "park"), place("museum", "museum"), place("garden", "botanical_garden")]).map(\.id), ["park", "garden", "museum"])

        func photo(width: CGFloat) -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: width, height: 10), format: format).image { _ in }
        }
        XCTAssertTrue(NativeHomePickPhoto.isSharp(photo(width: 1200)))
        XCTAssertTrue(NativeHomePickPhoto.isSharp(photo(width: 800)))
        XCTAssertFalse(NativeHomePickPhoto.isSharp(photo(width: 400)))
    }

    @MainActor
    func testHomeVisibleCopyAvoidsUnprovenAvailabilityClaims() {
        let lateNightHeader = NativeHomeRegionPresentation.contextualEyebrow(hour: 23, location: .verifiedMidtown)
        let visibleCopy = [NativeHomeCopyContract.boutiqueStayQuickActionSubtitle, lateNightHeader.0, lateNightHeader.1] + NativeHomeCopyContract.visibleSurfaceLabels
        XCTAssertFalse(NativeHomeCopyContract.containsUnprovenAvailabilityClaim(visibleCopy))
        XCTAssertEqual(NativeHomeCopyContract.boutiqueStayQuickActionSubtitle, "Find a stay")

        let unproven = NativeVenueSummary(id: "unproven", name: "Unproven Venue", category: "venue", address: "100 Neutral St", distance: "0.4 mi", rating: nil, latitude: 33.7865, longitude: -84.3830, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "—"), verifiedPatchId: nil, imageUrl: nil)
        let proven = NativeVenueSummary(id: "proven", name: "Proven Venue", category: "parking", address: "200 Live St", distance: "0.3 mi", rating: nil, latitude: 33.7866, longitude: -84.3831, crowd: NativeCrowdSummary(level: 1, label: "Open", waitMins: 0), parking: NativeParkingSummary(totalAvailable: 18, priceLabel: "$6/hr"), verifiedPatchId: nil, imageUrl: nil)
        XCTAssertEqual(NativeHomeRegionPresentation.nearbySubtitle(for: unproven), "100 Neutral St")
        XCTAssertEqual(NativeHomeRegionPresentation.nearbySubtitle(for: proven), "18 spots · Open")
        XCTAssertEqual(NativeHomeRegionPresentation.headerInventoryStat(for: [unproven])?.value, "1")
        XCTAssertEqual(NativeHomeRegionPresentation.headerInventoryStat(for: [unproven])?.label, "place")
        XCTAssertEqual(NativeHomeRegionPresentation.headerInventoryStat(for: [proven])?.value, "18")
        XCTAssertEqual(NativeHomeRegionPresentation.headerInventoryStat(for: [proven])?.label, "spots")
        // Nothing loaded is unknown, not zero.
        XCTAssertNil(NativeHomeRegionPresentation.headerInventoryStat(for: []))
    }

    @MainActor
    func testHeaderStatsNeverStateAnUnmeasuredZero() {
        let empty = NativeHomeRegionPresentation.headerStats(venues: [], discoverCardCount: 0, location: .verifiedMidtown)
        XCTAssertFalse(empty.contains { ($0.value ?? "").hasPrefix("0") }, "A header stat rendered an unmeasured zero: \(empty)")
        XCTAssertEqual(empty.map(\.id), ["coverage", "provenance"])
        XCTAssertEqual(empty.first { $0.id == "coverage" }?.value, "\(NativeAtlantaCorridor.catalogDoorCount)")
        XCTAssertEqual(empty.first { $0.id == "coverage" }?.label, "places · Midtown")
        XCTAssertEqual(empty.first { $0.id == "provenance" }?.label, "Typical, not guessed")

        // Coverage names the catalog town in both states: the label is a fact
        // about the catalog, so it does not change when the member moves.
        let awayFromCatalog = NativeHomeRegionPresentation.headerStats(venues: [], discoverCardCount: 0, location: NativeLocationCoordinate(latitude: 40.7128, longitude: -74.0060, isFallback: false))
        XCTAssertEqual(awayFromCatalog.map(\.id), ["coverage", "provenance"])
        XCTAssertEqual(awayFromCatalog.first { $0.id == "coverage" }?.label, "places · Midtown")

        // Measured counts take the slots back once they exist.
        let measured = NativeVenueSummary(id: "proven", name: "Proven Venue", category: "parking", address: "200 Live St", distance: "0.3 mi", rating: nil, latitude: 33.7866, longitude: -84.3831, crowd: NativeCrowdSummary(level: 1, label: "Open", waitMins: 0), parking: NativeParkingSummary(totalAvailable: 18, priceLabel: "$6/hr"), verifiedPatchId: nil, imageUrl: nil)
        let loaded = NativeHomeRegionPresentation.headerStats(venues: [measured], discoverCardCount: 4, location: .verifiedMidtown)
        XCTAssertEqual(loaded.map(\.id), ["inventory", "for-you", "coverage"])
        XCTAssertEqual(loaded.count, NativeHomeRegionPresentation.headerStatSlots)
        // Measured: the strip is always full when inventory shows, and it has
        // 4.7pt of slack — not the ~20pt " nearby" needs.
        XCTAssertEqual(loaded.first { $0.id == "inventory" }?.label, "spots")
        let noDiscoverCards = NativeHomeRegionPresentation.headerStats(venues: [measured], discoverCardCount: 0, location: .verifiedMidtown)
        XCTAssertEqual(noDiscoverCards.count, NativeHomeRegionPresentation.headerStatSlots)
        XCTAssertEqual(noDiscoverCards.first { $0.id == "inventory" }?.label, "spots")

        // Measured on device: the three-item strip closes its 330pt budget
        // exactly, so a longer label silently compresses the coverage text
        // rather than failing. This pins the width that measurement found.
        let inner = 362.0 - 32.0
        let spacerFloor = 8.0, dividers = 2.0
        func rounded(_ size: Double, _ weight: UIFont.Weight) -> UIFont {
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
            return UIFont(descriptor: descriptor, size: size)
        }
        func stripWidth(_ stats: [NativeHomeRegionPresentation.HeaderStat]) -> Double {
            let value = rounded(13.5, .black)
            let label = rounded(11, .semibold)
            return stats.reduce(0.0) { total, stat in
                let number = (stat.value.map { ($0 as NSString).size(withAttributes: [.font: value]).width } ?? 0)
                let words = (stat.label as NSString).size(withAttributes: [.font: label]).width
                return total + 13.0 + 5.0 + number + (stat.value == nil ? 0 : 5.0) + words
            }
        }
        // Inventory is live, so the budget is measured against the widest
        // counts the strip can carry rather than whatever the fixture emits.
        // A one-venue fixture reports two digits and hides 19pt of real width.
        let worstCase = loaded.map { stat -> NativeHomeRegionPresentation.HeaderStat in
            guard let value = stat.value else { return stat }
            let ceiling = String(repeating: "9", count: max(value.count, stat.id == "inventory" ? 3 : 2))
            return NativeHomeRegionPresentation.HeaderStat(id: stat.id, icon: stat.icon, value: ceiling, label: stat.label, tint: stat.tint)
        }
        let widest = stripWidth(worstCase) + dividers + spacerFloor * 4
        XCTAssertLessThanOrEqual(widest, inner, "The header stat strip no longer fits: \(widest)pt of content in \(inner)pt. A longer label or a wider count compresses the coverage text instead of failing.")

        let fallbackWeather = NativeHomeCopyContract.weatherPresentation(for: .fallback)
        XCTAssertEqual(fallbackWeather.headline, "Weather update unavailable")
        XCTAssertEqual(fallbackWeather.headerTemperature, "—")

        let completeWeather: [String: Any] = ["temperature_2m": 64.2, "apparent_temperature": 63.8, "relative_humidity_2m": 62, "precipitation": 0, "weather_code": 2, "wind_speed_10m": 7.4, "is_day": 1]
        let liveWeather = try? NativeLiveDiscoveryAPI.weatherSnapshot(from: completeWeather, updatedAt: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(liveWeather?.source, .live)
        XCTAssertEqual(liveWeather?.temperatureF, 64)

        var missingTemperature = completeWeather
        missingTemperature.removeValue(forKey: "temperature_2m")
        XCTAssertThrowsError(try NativeLiveDiscoveryAPI.weatherSnapshot(from: missingTemperature))
        let malformedPresentation = NativeHomeCopyContract.weatherPresentation(for: (try? NativeLiveDiscoveryAPI.weatherSnapshot(from: missingTemperature)) ?? .fallback)
        XCTAssertEqual(malformedPresentation.headline, "Weather update unavailable")
        XCTAssertEqual(malformedPresentation.headerTemperature, "—")
        XCTAssertNotEqual(malformedPresentation.badge, "LIVE")

        let decodedMissingCrowdLabel = NativeTabContentStore.venue(from: ["id": "missing-crowd-label", "name": "Missing Crowd Label", "lat": 33.7867, "lng": -84.3832, "crowd": ["level": 1]])
        XCTAssertNil(decodedMissingCrowdLabel?.crowd)
    }

    @MainActor
    func testAppleAndGoogleProviderSessionsPersistThroughKeychain() async {
        let account = "native_auth_persistence_\(UUID().uuidString)"
        let service = "com.bytspot.native-auth-persistence-tests"
        let store = BytspotSessionStore(account: account, service: service)
        defer { store.signOut(); NativeSignedInIdentity.clear() }

        let apple = NativeAuthCoordinator(appleAdapter: KeychainAppleAdapter(), googleAdapter: FailingGoogleAdapter())
        apple.handle(.signIn(.apple), sessionStore: store)
        await waitForToken("keychain_apple_test_token", in: store)
        XCTAssertEqual(apple.status, .signedIn(provider: .apple, displayName: "Apple Test"))
        let restoredApple = BytspotSessionStore(account: account, service: service)
        restoredApple.reloadFromKeychain()
        XCTAssertEqual(restoredApple.token, "keychain_apple_test_token")
        XCTAssertEqual(restoredApple.authenticatedUserID, "apple-user-id")

        XCTAssertTrue(store.updateSession(token: "refreshed_apple_test_token", userID: "apple-user-id"))
        let refreshedApple = BytspotSessionStore(account: account, service: service)
        XCTAssertEqual(refreshedApple.token, "refreshed_apple_test_token")
        XCTAssertEqual(refreshedApple.authenticatedUserID, "apple-user-id")

        store.signOut()
        let google = NativeAuthCoordinator(appleAdapter: FailingAppleAdapter(), googleAdapter: KeychainGoogleAdapter())
        google.handle(.signIn(.google), sessionStore: store)
        await waitForToken("keychain_google_test_token", in: store)
        XCTAssertEqual(google.status, .signedIn(provider: .google, displayName: "Google Test"))
        let restoredGoogle = BytspotSessionStore(account: account, service: service)
        restoredGoogle.reloadFromKeychain()
        XCTAssertEqual(restoredGoogle.token, "keychain_google_test_token")
        XCTAssertEqual(restoredGoogle.authenticatedUserID, "google-user-id")
    }

    @MainActor
    func testEmailAuthSessionPersistsStableIdentity() throws {
        let account = "native_email_auth_persistence_\(UUID().uuidString)"
        let service = "com.bytspot.native-email-auth-persistence-tests"
        let sessionStore = BytspotSessionStore(account: account, service: service)
        defer {
            sessionStore.signOut()
        }

        let response = NativeAuthResponse(token: "email_session_token", user: NativeAuthUserRecord(id: "email-user-id", email: "member@example.com", name: "Member"), isNewUser: false)
        XCTAssertTrue(NativeEmailAuthSessionPersistence.persist(response, in: sessionStore))

        let restoredSession = BytspotSessionStore(account: account, service: service)
        XCTAssertEqual(restoredSession.token, "email_session_token")
        XCTAssertEqual(restoredSession.authenticatedUserID, "email-user-id")
    }

    @MainActor
    func testEmailAuthSessionFailsClosedWithoutStableUserIdentity() {
        let account = "native_email_auth_missing_identity_\(UUID().uuidString)"
        let service = "com.bytspot.native-email-auth-missing-identity-tests"
        let sessionStore = BytspotSessionStore(account: account, service: service)
        defer { sessionStore.signOut() }
        XCTAssertTrue(sessionStore.updateSession(token: "old_token", userID: "old-user"))

        let missingIdentity = NativeAuthResponse(token: "new_token", user: NativeAuthUserRecord(id: nil, email: "member@example.com", name: "Member"), isNewUser: false)
        XCTAssertFalse(NativeEmailAuthSessionPersistence.persist(missingIdentity, in: sessionStore))
        XCTAssertNil(sessionStore.token)
        XCTAssertNil(sessionStore.authenticatedUserID)

        let restoredSession = BytspotSessionStore(account: account, service: service)
        XCTAssertNil(restoredSession.token)
        XCTAssertNil(restoredSession.authenticatedUserID)
    }

    @MainActor
    private func waitForToken(_ expected: String, in store: BytspotSessionStore) async {
        for _ in 0..<40 {
            if store.token == expected { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("Timed out waiting for the provider session token to reach Keychain storage.")
    }

    func testIntroOpeningStartsDarkHoldsTheLogoAndSettles() {
        let start = NativeIntroOpening.at(0)
        XCTAssertEqual(start.night, 1)
        XCTAssertEqual(start.markOpacity, 0)
        XCTAssertEqual(start.headline, 0)
        let hero = NativeIntroOpening.at(NativeIntroOpening.heroMoment)
        XCTAssertEqual([hero.night, hero.markOpacity, hero.wordOpacity, hero.actions], [1, 1, 1, 1])
        XCTAssertEqual([hero.markTravel, hero.wordTravel, hero.headline], [0, 0, 0], "The logo holds large before it moves")
        XCTAssertEqual(NativeIntroOpening.at(NativeIntroOpening.duration), .settled)
        XCTAssertEqual(NativeIntroOpening.settled.markTravel, 1)
        for tick in 0...27 {
            let frame = NativeIntroOpening.at(Double(tick) / 10)
            if frame.headline > 0 { XCTAssertGreaterThan(min(frame.markTravel, frame.wordTravel), 0.95, "The headline waits for the logo to pass") }
        }
    }

    func testIntroOpeningPlaysOnceAndNeverUnderReduceMotion() throws {
        let suite = "NativeIntroOpeningTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(NativeIntroOpening.shouldPlay(reduceMotion: false, defaults: defaults))
        XCTAssertFalse(NativeIntroOpening.shouldPlay(reduceMotion: true, defaults: defaults))
        defaults.set(true, forKey: NativeIntroOpening.seenKey)
        XCTAssertFalse(NativeIntroOpening.shouldPlay(reduceMotion: false, defaults: defaults))
    }

    func testIntroStepsCycleAndEveryBubbleFitsWithItsPhoto() {
        XCTAssertEqual(NativeIntroStep.line, "Find a spot nearby, make a plan,\nor throw a party.")
        XCTAssertEqual(NativeIntroStep.allCases.map(\.next), [.plan, .party, .nearby])
        for size in [CGSize(width: 320, height: 190), CGSize(width: 375, height: 260), CGSize(width: 430, height: 420)] {
            let diameter = NativeIntroStep.bubbleDiameter(in: size)
            for step in NativeIntroStep.allCases {
                // The photo with its caption, plus the 4pt it drifts.
                let frames = step.bubbles.map { CGRect(x: $0.x * size.width - max(diameter, 80) / 2, y: $0.y * size.height - diameter / 2, width: max(diameter, 80), height: diameter + 22) }
                for (index, frame) in frames.enumerated() {
                    XCTAssertTrue(CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 0).contains(frame), "\(step) \(index) at \(size)")
                    for other in frames[(index + 1)...] { XCTAssertFalse(frame.intersects(other), "\(step) \(index) at \(size)") }
                }
            }
        }
        for bubble in NativeIntroStep.allCases.flatMap(\.bubbles) { XCTAssertNotNil(UIImage(named: bubble.image), bubble.image) }
    }

    func testLaunchPersonalizationStorageKeysAndTokensAreStable() {
        XCTAssertEqual(NativeMigrationConfig.selfTestsEnvironmentKey, "BYT_NATIVE_SELF_TESTS")
        XCTAssertEqual(NativeAuthRouteContract.googleConsumerSurface, "parker")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.vibeKey, "bytspot_native_launch_vibe")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.walkKey, "bytspot_native_launch_walk")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.crewKey, "bytspot_native_launch_crew")
        XCTAssertEqual(NativeAuthLaunchContract.appFlow, ["intro", "main"])
        XCTAssertEqual(NativeLaunchStage.allCases, [.intro, .auth])
        XCTAssertEqual(BytspotNativeTab.allCases.map(\.rawValue), ["home", "plan", "host", "discover", "map", "concierge", "profile"])
        // Bottom bar carries five entries with Plan in the centre; Map is a
        // top-left destination and Profile the top-right avatar.
        XCTAssertEqual(BytspotNativeTab.barTabs.map(\.rawValue), ["home", "host", "plan", "discover", "concierge"])
        XCTAssertFalse(BytspotNativeTab.barTabs.contains(.map))
        XCTAssertFalse(BytspotNativeTab.barTabs.contains(.profile))
        // Every slot is a destination, so exactly one can hold the selection.
        XCTAssertEqual(BytspotNativeTab.barTabs.filter(\.isBarCenter), [.plan])
        XCTAssertEqual(BytspotNativeTab.barTabs.firstIndex(of: .plan), 2)
        XCTAssertEqual(BytspotNativeTab.barTabs.filter(\.requiresAuthentication), [.host])
        XCTAssertEqual(BytspotNativeTab.host.title, "Host")
        // The centre draws no caption -- the mark is the label -- but it still
        // names itself with its verb to VoiceOver, while every other surface
        // keeps the noun so back controls and diagnostics stay readable.
        XCTAssertEqual(BytspotNativeTab.plan.barTitle, "Start Plan")
        XCTAssertEqual(BytspotNativeTab.plan.title, "Plan")
        XCTAssertEqual(BytspotNativeTab.home.barTitle, "Home")
        XCTAssertEqual(BytspotNativeTab.plan.icon, "plus")
        // Map is the only surface without a bar, so it is the only one that
        // needs a back control.
        XCTAssertFalse(BytspotNativeShellView.tabBarIsVisible(for: .map))
        for tab in BytspotNativeTab.allCases where tab != .map {
            XCTAssertTrue(BytspotNativeShellView.tabBarIsVisible(for: tab), "\(tab.rawValue) should keep the bar")
        }
        // Back from Map returns to the previous tab, and fails closed to Home
        // rather than re-entering Map.
        XCTAssertEqual(BytspotNativeShellView.mapReturnTarget(from: .discover), .discover)
        XCTAssertEqual(BytspotNativeShellView.mapReturnTarget(from: .plan), .plan)
        XCTAssertEqual(BytspotNativeShellView.mapReturnTarget(from: .map), .home)
        // Host is a destination now, so Map must hand it back rather than
        // dropping the caller on Home.
        XCTAssertEqual(BytspotNativeShellView.mapReturnTarget(from: .host), .host)
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "🍸 Drinks"), "drinks")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "🚶‍♀️ 10 min"), "medium")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "👫 Date night"), "date_night")
    }

    func testHomeVibeCardVisibilityKeysOffVibeAndDismissalOnly() {
        XCTAssertTrue(NativeHomeVibeCard.isVisible(vibe: "", dismissed: false))
        XCTAssertTrue(NativeHomeVibeCard.isVisible(vibe: "  ", dismissed: false))
        XCTAssertFalse(NativeHomeVibeCard.isVisible(vibe: "", dismissed: true))
        XCTAssertFalse(NativeHomeVibeCard.isVisible(vibe: "drinks", dismissed: false))
        XCTAssertEqual(NativeHomeVibeCard.dismissedKey, "bytspot_native_home_vibe_card_dismissed")
        XCTAssertEqual(NativeHomeVibeCard.progressLabel(for: .vibe), "1 of 3")
        XCTAssertEqual(NativeHomeVibeCard.progressLabel(for: .crew), "3 of 3")
    }

    func testTodaysPickReasonPrefersSpecificServerReasons() {
        func place(_ reasons: [String]) -> NativeRecommendedPlace {
            NativeRecommendedPlace(id: "p1", isBytspotVenue: false, googlePlaceID: nil, name: "Spot", address: "1 Peachtree St", latitude: 33.78, longitude: -84.38, category: "bar", rating: nil, isOpen: nil, photoURL: nil, crowd: nil, reasons: reasons)
        }
        XCTAssertEqual(NativeHomeRegionPresentation.serverPickReason(place(["Fits drinks", "Open now", "0.3 mi"])), "Open now · 0.3 mi")
        XCTAssertEqual(NativeHomeRegionPresentation.serverPickReason(place(["Fits drinks"])), "Fits drinks")
        XCTAssertEqual(NativeHomeRegionPresentation.serverPickReason(place([])), NativeHomeRegionPresentation.serverRecommendationsWhy)
    }

    func testHomeVibeIsStoredOnlyWhenNotBlank() {
        XCTAssertFalse(NativeHomeVibeCard.hasVibe(" "))
        XCTAssertTrue(NativeHomeVibeCard.hasVibe("coffee"))
        XCTAssertFalse(NativeHomeVibeCard.hasVibe(""))
    }

    func testHomeVibeCardAnswersStoreTheLaunchQuizTokens() throws {
        let suiteName = "NativeHomeVibeCardTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(NativeHomeVibeCard.record("A good drink", for: .vibe, in: defaults), .walk)
        XCTAssertEqual(defaults.string(forKey: NativeLaunchPersonalizationStorage.vibeKey), NativeLaunchPersonalizationStorage.token(for: "A good drink"))
        XCTAssertFalse(defaults.bool(forKey: NativeLaunchPersonalizationStorage.completedKey))
        XCTAssertEqual(NativeHomeVibeCard.record("A short walk", for: .walk, in: defaults), .crew)
        XCTAssertEqual(defaults.string(forKey: NativeLaunchPersonalizationStorage.walkKey), "close")
        XCTAssertNil(NativeHomeVibeCard.record("Two of us", for: .crew, in: defaults))
        XCTAssertEqual(defaults.string(forKey: NativeLaunchPersonalizationStorage.crewKey), "date_night")
        XCTAssertTrue(defaults.bool(forKey: NativeLaunchPersonalizationStorage.completedKey))
        // The completed flag collapsing after sign-in must not bring the card back.
        defaults.set(false, forKey: NativeLaunchPersonalizationStorage.completedKey)
        XCTAssertFalse(NativeHomeVibeCard.isVisible(vibe: defaults.string(forKey: NativeLaunchPersonalizationStorage.vibeKey) ?? "", dismissed: false))
    }

    func testHomeFindFriendsCardShowsOnlyToMembersBeforeContactsAreAsked() {
        XCTAssertTrue(NativeHomeFindFriendsCard.isVisible(isAuthenticated: true, isGuest: false, contactsStatus: .notDetermined, dismissed: false))
        XCTAssertFalse(NativeHomeFindFriendsCard.isVisible(isAuthenticated: false, isGuest: false, contactsStatus: .notDetermined, dismissed: false))
        XCTAssertFalse(NativeHomeFindFriendsCard.isVisible(isAuthenticated: true, isGuest: true, contactsStatus: .notDetermined, dismissed: false))
        XCTAssertFalse(NativeHomeFindFriendsCard.isVisible(isAuthenticated: true, isGuest: false, contactsStatus: .notDetermined, dismissed: true))
        XCTAssertFalse(NativeHomeFindFriendsCard.isVisible(isAuthenticated: true, isGuest: false, contactsStatus: .authorized, dismissed: false))
        XCTAssertFalse(NativeHomeFindFriendsCard.isVisible(isAuthenticated: true, isGuest: false, contactsStatus: .denied, dismissed: false))
        XCTAssertEqual(NativeHomeFindFriendsCard.dismissedKey, "bytspot_native_home_find_friends_dismissed")
        XCTAssertEqual(NativeHomeFindFriendsCard.matchedLabel(count: 1), "1 of your contacts is on Bytspot")
        XCTAssertEqual(NativeHomeFindFriendsCard.matchedLabel(count: 4), "4 of your contacts are on Bytspot")
    }

    func testFriendInviteLinkCarriesThePercentEncodedReferrer() {
        XCTAssertEqual(NativeFriendInviteLink.url(forUserID: "user_123")?.absoluteString, "https://bytspot.app/?ref=user_123")
        XCTAssertEqual(NativeFriendInviteLink.url(forUserID: "  abc-9  ")?.absoluteString, "https://bytspot.app/?ref=abc-9")
        XCTAssertEqual(NativeFriendInviteLink.url(forUserID: "a b+c/d&e=f")?.absoluteString, "https://bytspot.app/?ref=a%20b%2Bc%2Fd%26e%3Df")
        XCTAssertNil(NativeFriendInviteLink.url(forUserID: nil))
        XCTAssertNil(NativeFriendInviteLink.url(forUserID: ""))
        XCTAssertNil(NativeFriendInviteLink.url(forUserID: "   "))
        XCTAssertNil(NativeFriendInviteLink.shareItems(forUserID: nil))
        let items = NativeFriendInviteLink.shareItems(forUserID: "user_123")
        XCTAssertEqual(items?.first as? String, "Join me on Bytspot")
        XCTAssertEqual((items?.last as? URL)?.absoluteString, "https://bytspot.app/?ref=user_123")
    }

    func testNativeInviteDecodesTheAuthInvitePayload() throws {
        let data = Data(#"{"code":"AMA7K2","link":"https://bytspot.app/?ref=AMA7K2","referralCount":3}"#.utf8)
        let invite = try JSONDecoder().decode(NativeInvite.self, from: data)
        XCTAssertEqual(invite, NativeInvite(code: "AMA7K2", link: "https://bytspot.app/?ref=AMA7K2", referralCount: 3))
    }

    func testPendingInviteCodeNormalizesAndValidates() {
        XCTAssertEqual(NativePendingInviteCode.normalized(" ama 7k2 "), "AMA7K2")
        XCTAssertTrue(NativePendingInviteCode.isValid("ama7k2"))
        XCTAssertFalse(NativePendingInviteCode.isValid("AMA7K"))
        XCTAssertFalse(NativePendingInviteCode.isValid("AMA7K22"))
        XCTAssertFalse(NativePendingInviteCode.isValid("AMO7K2"), "O is not in the invite alphabet")
        XCTAssertFalse(NativePendingInviteCode.isValid("AMA0K2"), "0 is not in the invite alphabet")
        XCTAssertFalse(NativePendingInviteCode.isValid("AMI1L2"))
        XCTAssertFalse(NativePendingInviteCode.isValid("AMA-K2"))
    }

    func testPendingInviteCodeStoreOnlyReturnsValidCodesAndClears() throws {
        let suite = "NativePendingInviteCodeTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(NativePendingInviteCode.storageKey, "bytspot_pending_invite_code")
        XCTAssertNil(NativePendingInviteCode.current(in: defaults))
        NativePendingInviteCode.save("ama7", in: defaults)
        XCTAssertNil(NativePendingInviteCode.current(in: defaults), "A partial code is never sent")
        NativePendingInviteCode.save("ama7k2", in: defaults)
        XCTAssertEqual(NativePendingInviteCode.current(in: defaults), "AMA7K2")
        NativePendingInviteCode.save("", in: defaults)
        XCTAssertNil(defaults.object(forKey: NativePendingInviteCode.storageKey))
        NativePendingInviteCode.save("AMA7K2", in: defaults)
        NativePendingInviteCode.clear(in: defaults)
        XCTAssertNil(NativePendingInviteCode.current(in: defaults))
    }

    @MainActor
    func testOpenedInviteLinksKeepTheCodeForSignUp() throws {
        NativePendingInviteCode.clear()
        defer { NativePendingInviteCode.clear() }
        for link in ["https://bytspot.app/?ref=AMA7K2", "https://bytspot.app?ref=ama7k2", "bytspot://home?ref=AMA7K2"] {
            NativePendingInviteCode.clear()
            let coordinator = NativeNavigationCoordinator()
            let captured = expectation(forNotification: NativePendingInviteCode.capturedNotification, object: nil)
            XCTAssertTrue(coordinator.handle(url: try XCTUnwrap(URL(string: link))), link)
            wait(for: [captured], timeout: 1)
            XCTAssertEqual(NativePendingInviteCode.current(), "AMA7K2", link)
            XCTAssertEqual(coordinator.requestedTab, .home)
            XCTAssertNil(coordinator.requestedDestination)
        }
        // A link without a usable code keeps the one already waiting.
        for link in ["https://bytspot.app/?ref=user_123", "bytspot://home", "https://bytspot.app/"] {
            _ = NativeNavigationCoordinator().handle(url: try XCTUnwrap(URL(string: link)))
            XCTAssertEqual(NativePendingInviteCode.current(), "AMA7K2", link)
        }
    }

    @MainActor
    func testATagLinkWithAReferrerStillOpensTheTag() throws {
        NativePendingInviteCode.clear()
        let coordinator = NativeNavigationCoordinator()
        XCTAssertTrue(coordinator.handle(url: try XCTUnwrap(URL(string: "https://bytspot.app/?patchId=BYT424-0301&ref=AMA7K2"))))
        guard case .patch = coordinator.requestedDestination else { return XCTFail("Expected the tag destination") }
        XCTAssertNil(NativePendingInviteCode.current())
    }

    func testReferralRewardIsShownOnlyWhenTheServerPaysIt() throws {
        let paying = try JSONDecoder().decode(NativeInvite.self, from: Data(#"{"code":"AMA7K2","link":"","referralCount":0,"pointsPerReferral":100}"#.utf8))
        XCTAssertEqual(NativeInviteShare.rewardLine(for: paying), "Earn 100 points when a friend joins with your link or code and confirms their email.")
        XCTAssertNil(NativeInviteShare.rewardLine(for: NativeInvite(code: "AMA7K2", link: "", referralCount: 0)))
    }

    func testSignInInputsCarryThePendingInviteCodeAsRef() {
        let apple = NativeAuthDataAPI.appleSignInInput(identityToken: "tok", email: nil, name: nil, pendingInviteCode: "AMA7K2")
        XCTAssertEqual(apple["ref"] as? String, "AMA7K2")
        let appleDefault = NativeAuthDataAPI.appleSignInInput(identityToken: "tok", email: " a@b.co ", name: nil, pendingInviteCode: nil)
        XCTAssertEqual(appleDefault["ref"] as? String, "native_ios")
        XCTAssertEqual(appleDefault["email"] as? String, "a@b.co")
        let google = NativeAuthDataAPI.googleSignInInput(idToken: "id", pendingInviteCode: "AMA7K2")
        XCTAssertEqual(google["ref"] as? String, "AMA7K2")
        XCTAssertEqual(google["surface"] as? String, NativeAuthRouteContract.googleConsumerSurface)
        XCTAssertNil(NativeAuthDataAPI.googleSignInInput(idToken: "id", pendingInviteCode: nil)["ref"])
    }

    @MainActor
    func testSignOutClearsThePendingInviteCode() {
        let store = BytspotSessionStore(account: "native_invite_cleanup_\(UUID().uuidString)", service: "com.bytspot.invite-cleanup-tests")
        NativePendingInviteCode.save("AMA7K2")
        defer { NativePendingInviteCode.clear() }
        store.signOut()
        XCTAssertNil(NativePendingInviteCode.current())
    }

    func testInviteShareUsesTheCodeAndLink() {
        let invite = NativeInvite(code: "AMA7K2", link: "https://bytspot.app/?ref=AMA7K2", referralCount: 0)
        let items = NativeInviteShare.shareItems(for: invite)
        XCTAssertEqual(items.first as? String, "Join me on Bytspot. My invite code is AMA7K2.")
        XCTAssertEqual((items.last as? URL)?.absoluteString, "https://bytspot.app/?ref=AMA7K2")
        XCTAssertEqual(NativeInviteShare.codeLine(for: invite), "Your invite code: AMA7K2")
        XCTAssertEqual(NativeInviteShare.codeLine(for: NativeInvite(code: "AMA7K2", link: "", referralCount: 2)), "Your invite code: AMA7K2 · 2 joined")
    }

    func testInviteShareFallsBackToTheUserIDLink() async {
        struct Unavailable: Error {}
        let loaded = NativeInvite(code: "AMA7K2", link: "https://bytspot.app/?ref=AMA7K2", referralCount: 1)
        let fromLoaded = await NativeInviteShare.resolveShareItems(loaded: loaded, userID: "user_123", fetch: { throw Unavailable() })
        XCTAssertEqual((fromLoaded?.last as? URL)?.absoluteString, "https://bytspot.app/?ref=AMA7K2")
        let fetched = await NativeInviteShare.resolveShareItems(loaded: nil, userID: "user_123", fetch: { loaded })
        XCTAssertEqual(fetched?.first as? String, "Join me on Bytspot. My invite code is AMA7K2.")
        let fallback = await NativeInviteShare.resolveShareItems(loaded: nil, userID: "user_123", fetch: { throw Unavailable() })
        XCTAssertEqual(fallback?.first as? String, "Join me on Bytspot")
        XCTAssertEqual((fallback?.last as? URL)?.absoluteString, "https://bytspot.app/?ref=user_123")
        let none = await NativeInviteShare.resolveShareItems(loaded: nil, userID: nil, fetch: { throw Unavailable() })
        XCTAssertNil(none)
    }

    func testSignOutClearsTheHomeCardDismissals() {
        UserDefaults.standard.set(true, forKey: NativeHomeVibeCard.dismissedKey)
        UserDefaults.standard.set(true, forKey: NativeHomeFindFriendsCard.dismissedKey)
        NativeSignedInIdentity.clear()
        XCTAssertNil(UserDefaults.standard.object(forKey: NativeHomeVibeCard.dismissedKey))
        XCTAssertNil(UserDefaults.standard.object(forKey: NativeHomeFindFriendsCard.dismissedKey))
        XCTAssertTrue(NativeAccountLocalData.isAccountScoped(NativeHomeVibeCard.dismissedKey))
        XCTAssertTrue(NativeAccountLocalData.isAccountScoped(NativeHomeFindFriendsCard.dismissedKey))
    }

    @MainActor
    func testHomeLaunchPicksRequireTrustworthyLiveVenueProvenance() {
        let liveVenue = NativeVenueSummary(id: "live-midtown-parking", name: "Live Midtown Parking", category: "parking", address: "1200 Peachtree St NE", distance: "0.3 mi", rating: 4.7, latitude: 33.7865, longitude: -84.3830, crowd: NativeCrowdSummary(level: 1, label: "Open", waitMins: 0), parking: NativeParkingSummary(totalAvailable: 18, priceLabel: "$6/hr"), verifiedPatchId: "LIVE-PARKING", imageUrl: nil)
        let providerCard = NativeDiscoverSummary(id: "provider-local-cafe", type: "coffee", title: "Local Cafe", subtitle: "Provider result", distance: "0.2 mi", rating: "4.8", icon: "cup.and.saucer.fill", verified: true, entryType: "free", cta: "View", imageUrl: nil, categoryLabel: "Coffee", badgeText: "APPLE MAPS", metadataLine: "Nearby", features: [], vibeScore: 8, availability: "Open", membershipRequired: false)
        let mixedFallback = NativeTabContentSnapshot(venues: NativeTabContentSnapshot.fallback.venues, discoverCards: [providerCard] + NativeTabContentSnapshot.fallback.discoverCards, events: NativeTabContentSnapshot.fallback.events, source: .mixed, lastUpdated: Date(), errorMessage: nil)
        let erroredLive = NativeTabContentSnapshot(venues: [liveVenue], discoverCards: [], events: [], source: .live, lastUpdated: Date(), errorMessage: "Refresh failed", hasLiveVenueInventory: true)
        let seededFixture = NativeVenueSummary(id: "seeded-smart-parking", name: "Midtown Smart Parking", category: "parking", address: "Parking garage", distance: "0.4 mi", rating: nil, latitude: 33.7900, longitude: -84.3890, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: ""), verifiedPatchId: nil, imageUrl: nil)
        XCTAssertTrue(NativeTabContentSnapshot.isFallbackVenueFixture(seededFixture), "A seeded copy of a retired fixture is not live inventory.")
        let colonySquare = NativeVenueSummary(id: "cmcolonysquare", name: "Colony Square", category: "market", address: "1197 Peachtree St NE", distance: "0.4 mi", rating: nil, latitude: 33.7878, longitude: -84.3832, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: ""), verifiedPatchId: nil, imageUrl: nil)
        XCTAssertFalse(NativeTabContentSnapshot.isFallbackVenueFixture(colonySquare), "Colony Square is a real listed venue, not a retired fixture.")
        let spoofedFallback = NativeTabContentSnapshot(venues: [seededFixture], discoverCards: [providerCard], events: [], source: .live, lastUpdated: Date(), errorMessage: nil, hasLiveVenueInventory: true)
        let venueCard = NativeDiscoverSummary(id: "venue-live-midtown-parking", type: "parking", title: "Live Midtown Parking", subtitle: "Live venue", distance: "0.3 mi", rating: "4.7", icon: "parkingsign.circle.fill", verified: true, entryType: "free", cta: "Route", imageUrl: nil, categoryLabel: "Parking", badgeText: "LIVE API", metadataLine: "18 spots", features: [], vibeScore: 8, availability: "Open", membershipRequired: false)
        let liveEvent = NativeEventSummary(id: "live-midtown-event", title: "Live Midtown Event", venue: "Live Hall", time: "Tonight", price: "Free", emoji: "🎟️", imageUrl: nil)
        let liveEventCard = NativeDiscoverSummary(id: "event-live-midtown-event", type: "entertainment", title: "Live Midtown Event", subtitle: "Live Hall", distance: "Tonight", rating: "Live", icon: "ticket.fill", verified: true, entryType: "free", cta: "View Event", imageUrl: nil, categoryLabel: "Events", badgeText: "LIVE EVENT", metadataLine: "Tonight", features: [], vibeScore: 8, availability: "Tonight", membershipRequired: false)
        let opaqueIDSpoof = NativeDiscoverSummary(id: "promo-venue-live-midtown-parking", type: "service", title: "Unproven Promotion", subtitle: "Opaque API card", distance: "0.1 mi", rating: "Live", icon: "sparkles", verified: true, entryType: "paid", cta: "Book", imageUrl: nil, categoryLabel: "Service", badgeText: "LIVE API", metadataLine: "Available now", features: [], vibeScore: 10, availability: "Available now", membershipRequired: false)
        let eventOnlyLive = NativeTabContentSnapshot(venues: [], discoverCards: [liveEventCard], events: [liveEvent], source: .live, lastUpdated: Date(), errorMessage: nil, hasLiveEventInventory: true)
        let trustedLive = NativeTabContentSnapshot(venues: [liveVenue], discoverCards: [venueCard, liveEventCard, opaqueIDSpoof] + NativeTabContentSnapshot.fallback.discoverCards, events: [liveEvent] + NativeTabContentSnapshot.fallback.events, source: .live, lastUpdated: Date(), errorMessage: nil, hasLiveVenueInventory: true, hasLiveEventInventory: true)
        XCTAssertFalse(mixedFallback.hasTrustworthyLiveVenueInventory)
        XCTAssertFalse(erroredLive.hasTrustworthyLiveVenueInventory)
        XCTAssertFalse(spoofedFallback.hasTrustworthyLiveVenueInventory)
        XCTAssertTrue(spoofedFallback.trustworthyLiveVenues.isEmpty)
        XCTAssertTrue(trustedLive.hasTrustworthyLiveVenueInventory)
        XCTAssertFalse(NativeHomeRegionPresentation.canPresentLaunchPicks(in: mixedFallback))
        XCTAssertFalse(NativeHomeRegionPresentation.hasTrustedLocalRecommendations(in: mixedFallback))
        XCTAssertEqual(NativeHomeRegionPresentation.trustedProviderCards(in: mixedFallback).map(\.id), ["provider-local-cafe"])
        XCTAssertTrue(NativeHomeRegionPresentation.venueRailVenues(in: mixedFallback).isEmpty)
        let providerOnlyHome = NativeHomeRegionPresentation.homeSafeSnapshot(mixedFallback)
        XCTAssertTrue(providerOnlyHome.venues.isEmpty)
        XCTAssertTrue(providerOnlyHome.discoverCards.isEmpty)
        XCTAssertTrue(providerOnlyHome.events.isEmpty)
        XCTAssertTrue(NativeHomeRegionPresentation.eventRailEvents(in: mixedFallback).isEmpty)
        XCTAssertTrue(NativeHomeRegionPresentation.hasTrustedLocalRecommendations(in: eventOnlyLive))
        XCTAssertTrue(NativeHomeRegionPresentation.venueRailVenues(in: spoofedFallback).isEmpty)
        XCTAssertTrue(NativeHomeRegionPresentation.canPresentLaunchPicks(in: trustedLive))
        XCTAssertTrue(NativeHomeRegionPresentation.hasTrustedLocalRecommendations(in: trustedLive))
        XCTAssertEqual(NativeHomeRegionPresentation.venueRailVenues(in: trustedLive).map(\.id), ["live-midtown-parking"])
        XCTAssertEqual(NativeHomeRegionPresentation.eventRailEvents(in: trustedLive).map(\.id), ["live-midtown-event"])
        let trustedHomeIDs = NativeHomeRegionPresentation.homeSafeSnapshot(trustedLive).discoverCards.map(\.id)
        XCTAssertTrue(trustedHomeIDs.contains("venue-live-midtown-parking"))
        XCTAssertTrue(trustedHomeIDs.contains("event-live-midtown-event"))
        XCTAssertFalse(trustedHomeIDs.contains("promo-venue-live-midtown-parking"))
    }
}

/// Uses the existing AppTests/XCTest baseline; no new target or toolchain.
final class NativePlanBookablesContractTests: XCTestCase {
    private func offering(_ id: String = "spot-1", kind: NativePlanBookableSelection.SourceKind = .coffeeSpot,
                          capability: String = "request", title: String = "Coffee spot") -> NativePlanBookableOffering {
        .init(id: "\(kind.rawValue):\(id)", sourceKind: kind, sourceId: id,
              category: kind == .coffeeSpot ? "coffee" : "party", title: title, subtitle: nil, capability: capability)
    }

    private func create(_ selections: [NativePlanBookableSelection] = [], title: String = "  Catch up  ") -> NativePlanWriteRequest {
        NativePlanContract.createRequest(idempotencyKey: "plan-draft-test", title: title, intent: "  Together  ",
                                         startsAt: nil, partySize: nil, needs: [], bookableSelections: selections)
    }

    private func item(_ overrides: [String: Any] = [:]) throws -> NativePlan.Item {
        var row: [String: Any] = ["id": "item-1", "needKind": "coffee", "title": "Coffee spot", "capability": "request", "status": "available"]
        row.merge(overrides) { _, new in new }
        return try JSONDecoder().decode(NativePlan.Item.self, from: JSONSerialization.data(withJSONObject: row))
    }

    private func plan(lifecycle: String = "proposed", state: String = "proposed") -> NativePlan {
        NativePlan(id: "plan-1", title: "Catch up", intent: "Together", creatorUserId: "creator", startsAt: nil,
                   endsAt: nil, areaLabel: nil, partySize: nil, needs: [], lifecycle: lifecycle, state: state,
                   readiness: .init(going: 1, maybe: 0, pending: 0, declined: 0, total: 1), openNeeds: [],
                   participants: [], items: [], joinToken: nil)
    }

    func testWindowAskOffersOnlyPlansTheGuestCanStillAddTo() {
        let open = plan()
        let cancelled = NativePlan(id: "plan-2", title: "Old", intent: "Together", creatorUserId: "creator", startsAt: nil,
                                   endsAt: nil, areaLabel: nil, partySize: nil, needs: [], lifecycle: "cancelled", state: "proposed",
                                   readiness: .init(going: 1, maybe: 0, pending: 0, declined: 0, total: 1), openNeeds: [],
                                   participants: [], items: [], joinToken: nil)
        XCTAssertEqual(NativeWindowAskPlanChoice.choices(from: [open, cancelled], userID: "creator"),
                       [NativeWindowAskPlanChoice(id: "plan-1", title: "Catch up")])
        XCTAssertEqual(NativeWindowAskPlanChoice.choices(from: [open], userID: "guest"), [],
                       "Only the creator can file an ask in a Plan.")
        XCTAssertEqual(NativeWindowAskPlanChoice.choices(from: [open], userID: nil), [])
    }

    func testPlanBookableCategoriesKeepCoffeeFirstAndCarryAnIcon() {
        let categories = NativePlanBookableCategories.bookables
        XCTAssertEqual(categories.first?.id, "coffee")
        XCTAssertEqual(Set(categories.map(\.id)).count, BookableDomainID.allCases.count)
        XCTAssertTrue(categories.allSatisfy { !$0.icon.isEmpty })
    }

    func testPlanPeopleReadLikeTheStoreCard() {
        typealias Seat = NativePlan.Participant
        let seats = [
            Seat(userId: "host", role: "creator", status: "accepted"),
            Seat(userId: "a", role: "guest", status: "accepted"),
            Seat(userId: "b", role: "guest", status: "invited"),
            Seat(userId: "c", role: "guest", status: "maybe"),
            Seat(userId: "d", role: "guest", status: "removed"),
        ]
        XCTAssertEqual(NativePlanDisplay.peopleSummary(seats), "3 invited · 1 going",
                       "The host is not counted as invited, and a removed seat is gone.")
        XCTAssertEqual(NativePlanDisplay.peopleSummary([seats[0], seats[2]]), "1 invited")
        XCTAssertEqual(NativePlanDisplay.peopleSummary([seats[0]]), "Just you so far")
        XCTAssertEqual(NativePlanDisplay.seatStatusLabel("accepted"), "Going")
        XCTAssertEqual(NativePlanDisplay.seatStatusLabel("invited"), "Invited")
        XCTAssertEqual(NativePlanDisplay.seatStatusLabel("maybe"), "Maybe")
        XCTAssertEqual(NativePlanDisplay.seatStatusLabel("declined"), "Can't go")
        XCTAssertEqual(NativePlanDisplay.initial(" kemi"), "K")
        XCTAssertEqual(NativePlanDisplay.initial(""), "?")
    }

    func testPlanCardNamesTheOtherPersonForTwoAndCountsForGroups() {
        typealias Seat = NativePlan.Participant
        let host = Seat(userId: "host", role: "creator", status: "accepted")
        let maya = Seat(userId: "maya", role: "guest", status: "invited")
        let connections = [NativePlanConnection(id: "maya", name: "Maya"), NativePlanConnection(id: "host", name: "Alex")]
        XCTAssertEqual(NativePlanDisplay.companionSummary([host, maya], selfUserId: "host", connections: connections), "With Maya · Invited")
        XCTAssertEqual(NativePlanDisplay.companionSummary([host, Seat(userId: "maya", role: "guest", status: "accepted")], selfUserId: "maya", connections: connections),
                       "With Alex · Going", "The guest sees the host, by name.")
        XCTAssertNil(NativePlanDisplay.companionSummary([host, maya], selfUserId: "someone-else", connections: connections),
                     "Only someone on the Plan reads it as 'with'.")
        XCTAssertNil(NativePlanDisplay.companionSummary([host, maya, Seat(userId: "sam", role: "guest", status: "maybe")], selfUserId: "host", connections: connections),
                     "Three or more is a group, counted instead.")
        XCTAssertNil(NativePlanDisplay.companionSummary([host], selfUserId: "host", connections: connections))
        XCTAssertNil(NativePlanDisplay.companionSummary([host, Seat(userId: "maya", role: "guest", status: "removed")], selfUserId: "host", connections: connections))
    }

    func testPlanStopsUseTheRealItemAndNeverPromiseABooking() {
        let item = NativePlan.Item(id: "i1", needKind: "dining", title: "Lucian", partyId: nil, coffeeReservationId: nil,
                                   capability: "details", status: "available", reservation: nil)
        XCTAssertEqual(NativePlanDisplay.stopDetail(item), "Dinner · Not booked")
        var booked = item
        booked.booked = true
        XCTAssertEqual(NativePlanDisplay.stopDetail(booked), "Dinner · Booked")
        XCTAssertEqual(NativePlanDisplay.emptyStopsLabel(canAddStop: true), "Add your first stop to start the itinerary.")
        XCTAssertEqual(NativePlanDisplay.emptyStopsLabel(canAddStop: false), "No stops have been added to this Plan.",
                       "A guest or the host of a closed Plan must not be told to use an unavailable action.")
    }

    func testPlanJoinAsksSignedOutHolderToSignInThenResumesTheJoin() {
        XCTAssertEqual(NativePlanJoinView.stateBeforeLoad(current: .loading, signedIn: false), .signedOut,
                       "A signed-out invitee must not be told the Plan is unavailable.")
        XCTAssertEqual(NativePlanJoinView.stateBeforeLoad(current: .signedOut, signedIn: true), .loading,
                       "Signing in resumes the join from the same link.")
        XCTAssertNil(NativePlanJoinView.stateBeforeLoad(current: .joined(plan()), signedIn: true), "A seated join is never resent.")
        XCTAssertNil(NativePlanJoinView.stateBeforeLoad(current: .unavailable, signedIn: true))
    }

    func testPlanJoinOpensThePlanItselfNotTheStartPlanForm() {
        XCTAssertEqual(NativePlanJoinView.stateAfterLoad(plan(), token: "tok-abc"), .joined(plan()))
        XCTAssertEqual(NativePlanJoinView.stateAfterLoad(plan(), token: nil), .open,
                       "A token-less link from a reminder opens the Plan detail directly.")
        XCTAssertEqual(NativePlanJoinView.stateAfterLoad(plan(), token: ""), .open)
    }

    func testDeleteRequiresCreatorAndExplicitServerPermission() throws {
        var value = plan()
        XCTAssertFalse(NativePlanDisplay.canDelete(value, userID: "creator"), "Old APIs fail closed.")
        value.canDelete = true
        XCTAssertTrue(NativePlanDisplay.canDelete(value, userID: "creator"))
        XCTAssertFalse(NativePlanDisplay.canDelete(value, userID: "guest"))
        XCTAssertFalse(NativePlanDisplay.canDelete(value, userID: nil))
        value.canDelete = false
        XCTAssertFalse(NativePlanDisplay.canDelete(value, userID: "creator"))
        let decoded = try JSONDecoder().decode(NativePlan.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(decoded.canDelete, false)
    }

    func testGetThereLeavesFromThePreviousStopOrFromWhereTheGuestIs() throws {
        let dinner = try item(["id": "a", "destination": ["name": "Peach Table", "address": "1 Peachtree St NE", "lat": 33.77, "lng": -84.39]])
        let hidden = try item(["id": "b"])
        let drinks = try item(["id": "c", "destination": ["name": "Rooftop & Co", "lat": 33.78, "lng": -84.38]])
        let items = [dinner, hidden, drinks]
        XCTAssertNil(hidden.destination, "A room that hides its place decodes with none, so no link renders.")
        XCTAssertNil(NativePlanRideLink.origin(for: dinner, in: items))
        XCTAssertEqual(NativePlanRideLink.origin(for: drinks, in: items)?.name, "Peach Table", "Skips a stop with no place.")

        let first = try XCTUnwrap(NativePlanRideLink.url(.uber, to: dinner.destination!, from: nil)).absoluteString
        XCTAssertTrue(first.hasPrefix("https://m.uber.com/ul/?action=setPickup&pickup=my_location"))
        XCTAssertTrue(first.contains("dropoff%5Blatitude%5D=33.770000") || first.contains("dropoff[latitude]=33.770000"))
        let next = try XCTUnwrap(NativePlanRideLink.url(.lyft, to: drinks.destination!, from: dinner.destination)).absoluteString
        XCTAssertTrue(next.hasPrefix("https://www.lyft.com/ride?id=lyft"))
        XCTAssertTrue(next.contains("33.770000") && next.contains("33.780000"))
        XCTAssertFalse(next.contains("my_location"))
    }

    func testIBookedItIsTheGuestsWordAndNeverBytspotsBooked() throws {
        let listed = try item(["id": "a", "capability": "details",
                               "tableBooking": ["provider": "resy", "label": "Resy", "url": "https://resy.com/cities/atl/example"]])
        XCTAssertEqual(NativePlanDisplay.tableBooking(listed)?.label, "Resy")
        XCTAssertEqual(NativePlanDisplay.itemStatusLabel(listed), "Not booked")

        let reported = try item(["id": "a", "capability": "details",
                                 "tableBooking": ["provider": "resy", "label": "Resy", "url": "https://resy.com/cities/atl/example"],
                                 "guestBooking": ["reportedAt": "2026-09-28T12:00:00.000Z", "bookedFor": "2026-10-02T23:30:00.000Z"]])
        XCTAssertEqual(NativePlanDisplay.itemStatusLabel(reported), "Booked (by you)")
        XCTAssertNotNil(NativePlanDisplay.guestBookingTimeLabel(reported))
        XCTAssertNotEqual(reported.booked, true)

        let cancelled = try item(["id": "a", "status": "cancelled",
                                  "tableBooking": ["provider": "resy", "label": "Resy", "url": "https://resy.com/cities/atl/example"],
                                  "guestBooking": ["reportedAt": "2026-09-28T12:00:00.000Z"]])
        XCTAssertNil(NativePlanDisplay.tableBooking(cancelled))
        XCTAssertEqual(NativePlanDisplay.itemStatusLabel(cancelled), "Cancelled")

        for (provider, url) in [("opentable", "https://resy.com/x"), ("resy", "http://resy.com/x"), ("resy", "https://resy.com.evil.example/x"),
                                ("yelp", "https://www.yelp.com/reservations/x"), ("fareharbor", "https://fareharbor.com.evil.example/x"),
                                ("blade", "https://evil.example/blade.com")] {
            let foreign = try item(["tableBooking": ["provider": provider, "label": "x", "url": url]])
            XCTAssertNil(NativePlanDisplay.tableBooking(foreign), url)
        }
        for (provider, url, label) in [("sevenrooms", "https://www.sevenrooms.com/reservations/x", "SevenRooms"),
                                       ("fareharbor", "https://fareharbor.com/embeds/book/x/", "FareHarbor"),
                                       ("vagaro", "https://www.vagaro.com/x", "Vagaro"),
                                       ("parkwhiz", "https://www.parkwhiz.com/p/x/", "ParkWhiz"),
                                       ("blade", "https://www.blade.com/airports/x", "Blade"),
                                       ("wheelsup", "https://wheelsup.com/", "Wheels Up"),
                                       ("airbnb", "https://www.airbnb.com/rooms/12345678", "Airbnb"),
                                       ("hipcamp", "https://www.hipcamp.com/en-US/land/x", "Hipcamp"),
                                       ("bookingcom", "https://www.booking.com/hotel/us/x.html", "Booking.com"),
                                       ("bookretreats", "https://bookretreats.com/r/x", "BookRetreats")] {
            let listed = try item(["tableBooking": ["provider": provider, "label": label, "url": url]])
            XCTAssertEqual(NativePlanDisplay.tableBooking(listed)?.label, label, url)
        }
        XCTAssertEqual(NativeBookingProviders.all.count, 22, "Same list as the API's services/bookingProviders.ts")
    }

    func testABookingTapNamesOnlyAnExactPlace() throws {
        let input = NativeTableBookingTapAPI.input(placeID: "ChIJ_example-1", surface: .plan)
        XCTAssertEqual(input?["placeId"] as? String, "ChIJ_example-1")
        XCTAssertEqual(input?["surface"] as? String, "plan")
        XCTAssertNil(NativeTableBookingTapAPI.input(placeID: "places/../x", surface: .venue))
        XCTAssertEqual(try item(["placeId": "ChIJ_example-1"]).placeId, "ChIJ_example-1")
        XCTAssertNil(try item().placeId)
    }

    func testAReferenceCarriesItsExactPlaceAndAnOfferingNeverDoes() {
        let reference = NativeDiscoverPlanSelection(title: "Example Grill", needKind: "dining", placeID: "ChIJ_example-1")
        XCTAssertEqual(reference.addRequest(planID: "plan-1").input["placeId"] as? String, "ChIJ_example-1")
        let malformed = NativeDiscoverPlanSelection(title: "Example Grill", needKind: "dining", placeID: "places/../x")
        XCTAssertNil(malformed.addRequest(planID: "plan-1").input["placeId"])
    }

    func testPlaceDetailsNameOnlyAHandCheckedTableBooking() {
        let payload: [String: Any] = ["result": ["data": ["place": [
            "placeId": "ChIJ_example-1", "websiteUri": "https://example.com",
            "booking": ["provider": "opentable", "label": "OpenTable", "url": "https://www.opentable.com/r/example"],
        ]]]]
        let details = NativeVenueDetailsDTO.placeDetails(from: payload, googlePlaceID: "ChIJ_example-1")
        XCTAssertEqual(details?.tableBookingURL?.absoluteString, "https://www.opentable.com/r/example")
        XCTAssertEqual(details?.tableBookingProvider, "OpenTable")
        let presentation = NativeDiscoverBookablePresentation(externalURL: details?.tableBookingURL, externalProvider: details?.tableBookingProvider)
        XCTAssertEqual(presentation.primaryActionTitle, "Open OpenTable ↗")

        let foreign: [String: Any] = ["result": ["data": ["place": [
            "placeId": "ChIJ_example-1", "websiteUri": "https://example.com",
            "booking": ["provider": "opentable", "url": "https://example.com/book"],
        ]]]]
        XCTAssertNil(NativeVenueDetailsDTO.placeDetails(from: foreign, googlePlaceID: "ChIJ_example-1")?.tableBookingURL)
    }

    func testTakeoutUsesOnlyTheCheckedOrderingPageAndAPhone() {
        func details(_ ordering: Any?) -> NativeVenueRichDetails? {
            var place: [String: Any] = ["placeId": "ChIJ_example-1", "phone": "(404) 555-0100", "websiteUri": "https://example.com"]
            place["ordering"] = ordering
            return NativeVenueDetailsDTO.placeDetails(from: ["result": ["data": ["place": place]]], googlePlaceID: "ChIJ_example-1")
        }
        let toast = details(["label": "Toast", "url": "https://order.toasttab.com/online/example"])
        XCTAssertEqual(toast?.orderingURL?.absoluteString, "https://order.toasttab.com/online/example")
        XCTAssertEqual(NativeTakeoutPolicy.orderTitle(provider: toast?.orderingProvider), "Order on Toast ↗")
        let own = details(["label": NSNull(), "url": "https://example.com/order"])
        XCTAssertEqual(NativeTakeoutPolicy.orderTitle(provider: own?.orderingProvider), "Order online ↗")
        for bad: Any? in [nil, NSNull(), ["label": "Toast", "url": "http://example.com"], ["label": "Toast", "url": "javascript:alert(1)"], ["label": "Toast"]] {
            XCTAssertNil(details(bad)?.orderingURL)
            XCTAssertNil(details(bad)?.orderingProvider, "a refused link leaves no provider behind")
        }
        XCTAssertNotNil(NativeVenueDetailsDTO.venueDetails(from: ["ordering": ["label": "Square", "url": "https://example.square.site/"]])?.orderingURL,
                        "a Bytspot partner gets its link from venues.list")
        XCTAssertEqual(NativeVenueRichDetails(description: "Own").supplementing(with: toast!).orderingProvider, "Toast")
    }

    func testTakeoutShowsForFoodAndSaysHowFarAwayOnlyWhenKnown() {
        XCTAssertTrue(NativeTakeoutPolicy.isOffered(discoverType: NativeDiscoverCategoryNormalizer.type(for: "restaurant"), hasOrderingPage: false, hasPhone: true))
        XCTAssertTrue(NativeTakeoutPolicy.isOffered(discoverType: NativeDiscoverCategoryNormalizer.type(for: "cafe"), hasOrderingPage: false, hasPhone: true))
        XCTAssertFalse(NativeTakeoutPolicy.isOffered(discoverType: "dining", hasOrderingPage: false, hasPhone: false))
        XCTAssertFalse(NativeTakeoutPolicy.isOffered(discoverType: "parking", hasOrderingPage: false, hasPhone: true))
        XCTAssertTrue(NativeTakeoutPolicy.isOffered(discoverType: "nightlife", hasOrderingPage: true, hasPhone: false))

        XCTAssertEqual(NativeTakeoutPolicy.awayLine(driveMinutes: 18, canCall: true), "You're about 18 minutes away by car. Tell them when they ask.")
        XCTAssertEqual(NativeTakeoutPolicy.awayLine(driveMinutes: 1, canCall: false), "You're about 1 minute away by car.")
        XCTAssertEqual(NativeTakeoutPolicy.awayLine(driveMinutes: 75, canCall: false), "You're about 1 hour 15 minutes away by car.")
        XCTAssertNil(NativeTakeoutPolicy.awayLine(driveMinutes: nil, canCall: true))
        XCTAssertNil(NativeTakeoutPolicy.awayLine(driveMinutes: 0, canCall: true))
    }

    func testTakeoutOrderIsKeptForThreeHoursAndForItsOwnAccount() throws {
        let suite = "NativeTakeoutStoreTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        func stored(_ place: String = "ven_1", user: String? = "u1", at date: Date) -> NativeTakeoutOrder? {
            NativeTakeoutStore.order(for: place, userID: user, now: date, defaults: defaults)
        }
        let order = NativeTakeoutOrder(stage: .ordered, orderName: "Ama", userID: "u1", startedAt: now)
        NativeTakeoutStore.save(order, for: "ven_1", now: now, defaults: defaults)
        XCTAssertEqual(stored(at: now.addingTimeInterval(60))?.orderName, "Ama")
        XCTAssertNil(stored("ven_2", at: now))
        XCTAssertNil(stored(user: "u2", at: now), "another account never sees it")
        XCTAssertNil(stored(user: nil, at: now))
        XCTAssertNil(stored(at: now.addingTimeInterval(NativeTakeoutOrder.lifetime)))
        NativeTakeoutStore.save(NativeTakeoutOrder(stage: .asking, orderName: "", userID: nil, startedAt: now), for: "ven_2", now: now, defaults: defaults)
        XCTAssertNotNil(stored("ven_2", at: now), "a guest who signs in keeps the order")
        NativeTakeoutStore.save(nil, for: "ven_1", now: now, defaults: defaults)
        XCTAssertNil(stored(at: now))
        XCTAssertNotNil(stored("ven_2", at: now))
    }

    func testHeadingOutTellsTheRestaurantOnlyWhenItReallyCan() {
        typealias Plan = NativeTakeoutHeadingOut
        XCTAssertEqual(Plan.plan(reach: .reachable, signedIn: true, driveMinutes: 18), .tellRestaurant(driveMinutes: 18))
        XCTAssertEqual(Plan.plan(reach: .reachable, signedIn: true, driveMinutes: 0), .tellRestaurant(driveMinutes: 1))
        XCTAssertEqual(Plan.plan(reach: .reachable, signedIn: true, driveMinutes: nil), .needsDriveTime)
        XCTAssertEqual(Plan.plan(reach: .reachable, signedIn: false, driveMinutes: 18), .needsSignIn)
        XCTAssertEqual(Plan.plan(reach: .unreachable, signedIn: true, driveMinutes: 18), .directionsOnly)
        XCTAssertEqual(Plan.plan(reach: .checking, signedIn: true, driveMinutes: 18), .checking)
        XCTAssertEqual(Plan.tellRestaurant(driveMinutes: 18).note(restaurant: "Example Grill"),
                       "Bytspot sends Example Grill this name and your arrival time, once. Never your location.")
        XCTAssertEqual(Plan.directionsOnly.note(restaurant: "Example Grill"),
                       "Example Grill doesn't get arrival messages from Bytspot. Call if they need to know when you'll be there.")
        XCTAssertEqual(Plan.cleanName("  Ama\n\u{7} "), "Ama")
        XCTAssertEqual(Plan.cleanName(String(repeating: "x", count: 60)).count, 40)

        var venue = NativeVenueSummary(id: "suggestion-1", name: "Example Grill", category: "restaurant", address: "", distance: "", rating: nil,
                                       latitude: 33.7, longitude: -84.3, crowd: nil,
                                       parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "", isKnown: false), verifiedPatchId: nil, imageUrl: nil)
        XCTAssertNil(NativeTakeoutPlace(venue: venue))
        venue.googlePlaceID = "ChIJ_1"
        XCTAssertEqual(NativeTakeoutPlace(venue: venue)?.input as? [String: String], ["placeId": "ChIJ_1"])
        venue.checkInVenueID = "ven_1"
        XCTAssertEqual(NativeTakeoutPlace(venue: venue)?.input as? [String: String], ["venueId": "ven_1"])
    }

    func testDerivedBookedFlagWinsOverUnbookedStoredStatus() throws {
        let booked = try item(["partyId": "party-1", "capability": "book", "booked": true])
        XCTAssertEqual(NativePlanDisplay.itemStatusLabel(booked), "Booked")
        XCTAssertEqual(NativePlanDisplay.itemStatusLabel(try item()), "Not booked")
    }

    func testDeletePermissionDoesNotExcludeUnbookedTerminalPlans() {
        for (lifecycle, state) in [("proposed", "proposed"), ("proposed", "expired"), ("confirmed", "confirmed"), ("confirmed", "completed"), ("cancelled", "cancelled")] {
            var value = plan(lifecycle: lifecycle, state: state)
            for permission in [nil, false, true] as [Bool?] {
                value.canDelete = permission
                XCTAssertEqual(NativePlanDisplay.canDelete(value, userID: "creator"), permission == true)
                XCTAssertFalse(NativePlanDisplay.canDelete(value, userID: "guest"))
                XCTAssertFalse(NativePlanDisplay.canDelete(value, userID: nil))
            }
        }
    }

    func testReservationUpgradeRetainsCatalogSelectionIdentity() throws {
        let upgraded = try item(["coffeeReservationId": "reservation-1", "selectionKey": "coffeeSpot:spot-1"])
        XCTAssertEqual(NativePlanDisplay.selectedSourceIDs(in: [upgraded]), ["coffeeSpot:spot-1"])
        XCTAssertNil(NativePlanDisplay.coffeeRequestSpotID(upgraded))
    }

    func testNoSelectionUsesExistingCreateAndOmitsOptionalFields() throws {
        let request = create()
        XCTAssertEqual(request.path, "/trpc/plans.create")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: BytspotAPIClient.trpcMutationBody(request.input)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), Set(["idempotencyKey", "title", "intent", "needs"]))
        XCTAssertEqual(body["title"] as? String, "Catch up")
        XCTAssertEqual(body["intent"] as? String, "Together")
        XCTAssertEqual(body["needs"] as? [String], [])
    }

    func testSelectedCreateIsOneAtomicPayloadWithOnlySourceReferences() throws {
        let coffee = offering().selection
        let party = offering("party-1", kind: .party, capability: "book").selection
        let request = NativePlanContract.createRequest(idempotencyKey: "atomic-test", title: "Plan", intent: "Together",
            startsAt: Date(timeIntervalSince1970: 2_000_000_000), partySize: 4, needs: ["coffee"], bookableSelections: [coffee, party, coffee])
        XCTAssertEqual(request.path, "/trpc/plans.createWithBookables")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: BytspotAPIClient.trpcMutationBody(request.input)) as? [String: Any])
        XCTAssertEqual(body["idempotencyKey"] as? String, "atomic-test")
        XCTAssertEqual(body["partySize"] as? Int, 4)
        XCTAssertNotNil(body["startsAt"] as? String)
        XCTAssertEqual(body["bookableSelections"] as? [[String: String]], [
            ["sourceKind": "coffeeSpot", "sourceId": "spot-1"], ["sourceKind": "party", "sourceId": "party-1"]
        ])
        XCTAssertNil(body["status"])
        XCTAssertNil(body["capability"])
        XCTAssertNil(body["bookableId"])
    }

    func testAddPayloadHasNoInventedKeyCapabilityOrPersistedCatalogID() throws {
        let request = NativePlanContract.addRequest(planID: "plan-1", selections: [offering().selection, offering().selection])
        XCTAssertEqual(request.path, "/trpc/plans.addBookables")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: BytspotAPIClient.trpcMutationBody(request.input)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), Set(["planId", "bookableSelections"]))
        XCTAssertEqual(body["planId"] as? String, "plan-1")
        XCTAssertEqual(body["bookableSelections"] as? [[String: String]], [["sourceKind": "coffeeSpot", "sourceId": "spot-1"]])
    }

    func testCatalogDecodesOptionalSubtitleAndPreservesSupplierCapabilities() throws {
        let rows: [[String: Any]] = [
            ["id": "coffeeSpot:c", "sourceKind": "coffeeSpot", "sourceId": "c", "category": "coffee", "title": "Cafe", "capability": "request"],
            ["id": "party:p", "sourceKind": "party", "sourceId": "p", "category": "party", "title": "Party", "subtitle": "Tonight", "capability": "book"],
            ["id": "party:r", "sourceKind": "party", "sourceId": "r", "category": "culture", "title": "Reference", "capability": "details"]
        ]
        let response = try JSONDecoder().decode(NativePlanBookables.self, from: JSONSerialization.data(withJSONObject: ["offerings": rows]))
        XCTAssertEqual(response.offerings.map(\.capability), ["request", "book", "details"])
        XCTAssertEqual(response.offerings.map(\.selection.id), ["coffeeSpot:c", "party:p", "party:r"])
        XCTAssertNil(response.offerings[0].subtitle)
        XCTAssertEqual(response.offerings[1].subtitle, "Tonight")
        XCTAssertThrowsError(try JSONDecoder().decode(NativePlanBookables.self, from: Data("{}".utf8)), "Malformed is an error, not empty.")
    }

    func testSelectedCoffeeDecodesAlongsideLegacyAndReservationItems() throws {
        let legacy = try item()
        XCTAssertNil(legacy.coffeeSpotId)
        XCTAssertNil(NativePlanDisplay.coffeeRequestSpotID(legacy))
        let selected = try item(["coffeeSpotId": "spot-1"])
        XCTAssertEqual(selected.coffeeSpotId, "spot-1")
        XCTAssertEqual(NativePlanDisplay.coffeeRequestSpotID(selected), "spot-1")
        XCTAssertEqual(NativePlanDisplay.itemStatusLabel(selected.status), "Not booked")
        let reserved = try item(["coffeeSpotId": "spot-1", "coffeeReservationId": "reservation-1", "status": "requested",
                                 "reservation": ["status": "held", "holdExpiresAt": "2030-01-01T00:00:00Z"]])
        XCTAssertNil(NativePlanDisplay.coffeeRequestSpotID(reserved))
        XCTAssertEqual(reserved.reservation?.status, "held")
        XCTAssertNotEqual(NativePlanDisplay.itemStatusLabel(reserved.status), "Not booked")
        XCTAssertNil(NativePlanDisplay.coffeeRequestSpotID(try item(["coffeeSpotId": "spot-1", "capability": "details"])))
        XCTAssertNil(NativePlanDisplay.coffeeRequestSpotID(try item(["coffeeSpotId": "", "capability": "request"])))
    }

    func testGetAndListDecodeSelectedItemsWithoutRequiringCoffeeSpotOnLegacyRows() throws {
        let selected = try item(["coffeeSpotId": "spot-1"])
        let legacy = try item()
        var row = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(plan())) as? [String: Any])
        row["items"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode([selected, legacy]))
        let detail = try JSONDecoder().decode(NativePlan.self, from: JSONSerialization.data(withJSONObject: row))
        let list = try JSONDecoder().decode(NativePlansList.self, from: JSONSerialization.data(withJSONObject: ["plans": [row]]))
        XCTAssertEqual(detail.items, [selected, legacy])
        XCTAssertEqual(list.plans.first?.items, detail.items)
        XCTAssertEqual(detail.items.first?.coffeeSpotId, "spot-1")
        XCTAssertNil(detail.items.last?.coffeeSpotId)
    }

    func testAvailablePartyIsUnbookedRegardlessOfCapability() throws {
        for capability in ["book", "request", "details"] {
            let selected = try item(["partyId": "party-1", "capability": capability])
            XCTAssertEqual(NativePlanDisplay.itemStatusLabel(selected.status), "Not booked")
            XCTAssertEqual(selected.capability, capability)
            XCTAssertNil(NativePlanDisplay.coffeeRequestSpotID(selected))
        }
    }

    func testExistingSelectionsReconcileBySourceNotItemID() throws {
        let items = [try item(["coffeeSpotId": "spot-1"]), try item(["partyId": "party-1"])]
        XCTAssertEqual(NativePlanDisplay.selectedSourceIDs(in: items), Set(["coffeeSpot:spot-1", "party:party-1"]))
        XCTAssertFalse(NativePlanDisplay.selectedSourceIDs(in: items).contains("item-1"))
    }

    func testDraftUsesStableIdentityDeduplicatesAndAllowsRemovalAtLimit() {
        var draft = NativePlanBookableDraft()
        for index in 0..<14 { draft.toggle(offering("\(index)")) }
        XCTAssertEqual(draft.offerings.count, 12)
        XCTAssertEqual(draft.selections.first?.id, "coffeeSpot:0")
        // Titles/capabilities can change across catalog loads, identity cannot.
        XCTAssertTrue(draft.contains(offering("0", capability: "details", title: "Renamed")))
        draft.toggle(offering("0", title: "Renamed"))
        XCTAssertEqual(draft.offerings.count, 11)
        draft.toggle(offering("13"))
        XCTAssertEqual(draft.offerings.count, 12)
        XCTAssertEqual(draft.selections.last?.id, "coffeeSpot:13")
        draft.remove("coffeeSpot:13")
        XCTAssertFalse(draft.selections.contains(offering("13").selection))
    }

    func testPayloadDedupIsStableAndBoundedAcrossSourceKinds() {
        let coffee = offering("same").selection
        let party = offering("same", kind: .party).selection
        let rows = NativePlanContract.selectionInput([coffee, coffee, party] + (0..<20).map { offering("\($0)").selection })
        XCTAssertEqual(rows.count, 12)
        XCTAssertEqual(rows[0], ["sourceKind": "coffeeSpot", "sourceId": "same"])
        XCTAssertEqual(rows[1], ["sourceKind": "party", "sourceId": "same"])
    }

    func testPickerDraftIsLocalUntilDoneAndCancelLeavesParentUnchanged() {
        let parent = NativePlanBookableDraft()
        var picker = parent
        picker.toggle(offering())
        XCTAssertTrue(parent.offerings.isEmpty)
        XCTAssertEqual(picker.offerings.count, 1)
        // Discarding the value performs no API operation or persistence.
        picker = parent
        XCTAssertTrue(picker.selections.isEmpty)
        XCTAssertNil(NativePlanWriteDraft().request)
    }

    func testRetryFreezesRoutePayloadAndKeyAndRejectsConcurrentSubmit() throws {
        for original in [create(), create([offering().selection]), NativePlanContract.addRequest(planID: "plan-1", selections: [offering().selection])] {
            var write = NativePlanWriteDraft()
            XCTAssertTrue(write.allowsEdits)
            let first = try XCTUnwrap(write.begin(original))
            XCTAssertTrue(write.isSaving)
            XCTAssertFalse(write.allowsEdits)
            XCTAssertNil(write.begin(create(title: "Duplicate tap")))
            write.finish() // Includes ambiguous timeout / lost-response failures.
            XCTAssertFalse(write.isSaving)
            XCTAssertFalse(write.allowsEdits)
            let retry = try XCTUnwrap(write.begin(create([offering("other").selection], title: "Changed")))
            XCTAssertEqual(retry.path, first.path)
            XCTAssertEqual(try JSONSerialization.data(withJSONObject: retry.input, options: [.sortedKeys]),
                           try JSONSerialization.data(withJSONObject: first.input, options: [.sortedKeys]))
        }
    }

    func testCategoryLoadRejectsStaleSuccessAndFailureAndDistinguishesEmpty() {
        var load = NativePlanBookableLoadState()
        let firstCoffee = load.begin()
        _ = load.begin() // Party
        let lastCoffee = load.begin()
        load.finish([offering("stale")], generation: firstCoffee)
        XCTAssertTrue(load.isLoading)
        XCTAssertTrue(load.offerings.isEmpty)
        load.finish(nil, generation: firstCoffee)
        XCTAssertFalse(load.failed)
        load.finish([], generation: lastCoffee)
        XCTAssertFalse(load.failed)
        XCTAssertFalse(load.isLoading)
        let retry = load.begin()
        load.finish(nil, generation: retry)
        XCTAssertTrue(load.failed)
        let recovered = load.begin()
        load.finish([offering(), offering(), offering("party", kind: .party)], generation: recovered)
        XCTAssertFalse(load.failed)
        XCTAssertEqual(load.offerings.count, 2)
    }

    func testOnlyCreatorOfMutablePlanCanAdd() {
        XCTAssertTrue(NativePlanDisplay.canAddBookables(plan(), userID: "creator"))
        XCTAssertFalse(NativePlanDisplay.canAddBookables(plan(), userID: "guest"))
        XCTAssertFalse(NativePlanDisplay.canAddBookables(plan(), userID: nil))
        for terminal in ["cancelled", "expired", "completed"] {
            XCTAssertFalse(NativePlanDisplay.canAddBookables(plan(state: terminal), userID: "creator"))
            XCTAssertFalse(NativePlanDisplay.canAddBookables(plan(lifecycle: terminal), userID: "creator"))
        }
    }

    func testPinnedPlanSubmissionDoesNotReplayARefusalUnderAnotherAccount() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativePartyURLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        let previousRenewer = BytspotAPIClient.sessionRenewer
        defer {
            BytspotAPIClient.sessionRenewer = previousRenewer
            NativePartyURLProtocolStub.handler = nil
            session.invalidateAndCancel()
        }
        let credential = UUID().uuidString
        let client = BytspotAPIClient(baseURL: URL(string: "https://party.test")!, urlSession: session).pinned(to: credential)
        BytspotAPIClient.sessionRenewer = { _ in XCTFail("A pinned write must not ask for a different credential"); return nil }
        var writes = 0
        NativePartyURLProtocolStub.handler = { request in
            writes += 1
            XCTAssertTrue(BytspotAPIClient.bearerToken(in: request) == credential)
            return (401, Data())
        }
        do {
            _ = try await NativePlanAPI(client: client).create(create())
            XCTFail("A refused create must not succeed")
        } catch BytspotAPIClient.APIError.server(let status, _) { XCTAssertEqual(status, 401) }
        XCTAssertEqual(writes, 1)
    }

    func testPlanStopsDecodeStillPhotosIndependentlyOfPlayback() throws {
        let stop = try JSONDecoder().decode(NativePlan.Item.self, from: Data(#"{"id":"stop","needKind":"nightlife","title":"Music","partyId":"party-1","status":"available","capability":"details","thumbnailURL":"https://api.example.com/square"}"#.utf8))
        XCTAssertEqual(stop.thumbnailURL, "https://api.example.com/square")
        let listing = try JSONDecoder().decode(NativePlanBookableOffering.self, from: Data(#"{"id":"listedPlace:1","sourceKind":"listedPlace","sourceId":"1","category":"coffee","title":"Cafe","capability":"details","googlePlaceId":"ChIJ_cafe"}"#.utf8))
        XCTAssertEqual(listing.googlePlaceId, "ChIJ_cafe")
        let facts = NativePlaceCardFacts.decode(["places": [["placeId": "ChIJ_cafe", "photoUrl": "https://api.example.com/photo", "photoAttribution": "Alex"]]])
        XCTAssertEqual(facts["ChIJ_cafe"]?.photoAttribution, "Alex")
        XCTAssertEqual(facts["ChIJ_cafe"]?.photoURL?.lastPathComponent, "photo")
    }

    func testStopDetailsOptsIntoManualListings() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativePartyURLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        defer { NativePartyURLProtocolStub.handler = nil; session.invalidateAndCancel() }
        let api = NativePlanAPI(client: BytspotAPIClient(baseURL: URL(string: "https://party.test")!, urlSession: session))
        NativePartyURLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/trpc/plans.stopDetails")
            let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
            let input = try XCTUnwrap(components.queryItems?.first { $0.name == "input" }?.value)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any])
            XCTAssertEqual(fields["planId"] as? String, "itinerary")
            XCTAssertEqual(fields["includeManualListings"] as? Bool, true)
            return (200, Data(#"{"result":{"data":{"stops":[{"itemId":"inn","placeId":null,"booking":{"kind":"website","label":"Book here","url":"https://inn.example"}}]}}}"#.utf8))
        }
        let details = try await api.stopDetails("itinerary")
        XCTAssertEqual(details.byItem["inn"]?.booking?.kind, "website")
    }

    func testAPIQueriesCatalogAndOnlyUsesPlanMutationsForSelections() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativePartyURLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        defer { NativePartyURLProtocolStub.handler = nil; session.invalidateAndCancel() }
        let api = NativePlanAPI(client: BytspotAPIClient(baseURL: URL(string: "https://party.test")!, urlSession: session))
        var paths: [String] = []
        NativePartyURLProtocolStub.handler = { request in
            let path = request.url?.path ?? ""
            paths.append(path)
            switch path {
            case "/trpc/plans.bookables":
                XCTAssertEqual(request.httpMethod, "GET")
                let components = try XCTUnwrap(URLComponents(url: request.url!, resolvingAgainstBaseURL: false))
                let input = try XCTUnwrap(components.queryItems?.first { $0.name == "input" }?.value)
                let query = try JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: String]
                XCTAssertEqual(query, ["category": "coffee"])
                return (200, Data("{\"result\":{\"data\":{\"offerings\":[{\"id\":\"coffeeSpot:spot-1\",\"sourceKind\":\"coffeeSpot\",\"sourceId\":\"spot-1\",\"category\":\"coffee\",\"title\":\"Coffee spot\",\"capability\":\"request\"}]}}}".utf8))
            case "/trpc/plans.create", "/trpc/plans.createWithBookables", "/trpc/plans.addBookables":
                XCTAssertEqual(request.httpMethod, "POST")
                let data = try XCTUnwrap(NativePartyURLProtocolStub.bodyData(for: request))
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                if path == "/trpc/plans.create" { XCTAssertNil(body["bookableSelections"]) }
                else {
                    XCTAssertEqual(body["bookableSelections"] as? [[String: String]], [["sourceKind": "coffeeSpot", "sourceId": "spot-1"]])
                }
                let response: [String: Any] = path == "/trpc/plans.addBookables" ? ["ids": ["item-1"]] : ["id": "plan-1"]
                return (200, try JSONSerialization.data(withJSONObject: ["result": ["data": response]]))
            default:
                XCTFail("Selecting a Bookable must not enter a reservation, RSVP, payment or pass route: \(path)")
                throw URLError(.unsupportedURL)
            }
        }
        let rows = try await api.bookables(category: "coffee")
        XCTAssertEqual(rows.map(\.selection), [offering().selection])
        let emptyPlanID = try await api.create(create())
        let selectedPlanID = try await api.create(create(rows.map(\.selection)))
        let ids = try await api.addBookables(NativePlanContract.addRequest(planID: selectedPlanID, selections: rows.map(\.selection)))
        XCTAssertEqual(emptyPlanID, "plan-1")
        XCTAssertEqual(selectedPlanID, "plan-1")
        XCTAssertEqual(ids, ["item-1"])
        XCTAssertEqual(paths, ["/trpc/plans.bookables", "/trpc/plans.create", "/trpc/plans.createWithBookables", "/trpc/plans.addBookables"])

        NativePartyURLProtocolStub.handler = { _ in (503, Data("{}".utf8)) }
        do {
            _ = try await api.bookables(category: "coffee")
            XCTFail("A failed request must throw, not become an empty catalog.")
        } catch { /* Expected: the picker displays its retryable failure state. */ }
        NativePartyURLProtocolStub.handler = { _ in (200, Data("{\"result\":{\"data\":{\"offerings\":[]}}}".utf8)) }
        let empty = try await api.bookables(category: "coffee")
        XCTAssertTrue(empty.isEmpty)
    }

    func testCategoriesReuseCanonicalDomainsWithCoffeeUnderBookables() {
        let bookables = NativePlanBookableCategories.bookables
        XCTAssertEqual(bookables.first?.id, BookableDomainID.coffee.rawValue)
        XCTAssertEqual(bookables.first?.title, "Coffee")
        XCTAssertEqual(Set(bookables.map(\.id)), Set(BookableDomainID.allCases.map(\.rawValue)))
        XCTAssertEqual(Set(bookables.map(\.id)).count, bookables.count)
        XCTAssertTrue(bookables.contains { $0.id == BookableDomainID.events.rawValue })
    }
}

final class NativePlanInviteRegressionTests: XCTestCase {
    private func invitation(_ id: String = "friend", status: String = "accepted", name: String = "Ada") -> NativeSocialInvitation {
        NativeSocialInvitation(id: "invite-\(id)", direction: "incoming", status: status,
                               personID: id, personName: name, circleID: nil, circleName: nil)
    }

    func testConnectionsDistinguishLoadingFailureEmptyAndRetrySuccess() {
        var state = NativePlanConnectionsState()
        XCTAssertEqual(state.phase, .loading)
        XCTAssertNil(state.emptyMessage(participants: []))
        let first = state.begin(userID: "me")
        state.finish(nil, generation: first)
        XCTAssertEqual(state.phase, .failed)
        XCTAssertNil(state.emptyMessage(participants: []), "A network failure must not say there are no connections.")
        let retry = state.begin(userID: "me")
        XCTAssertEqual(state.phase, .loading)
        state.finish([], generation: retry)
        XCTAssertEqual(state.phase, .loaded)
        XCTAssertTrue(state.emptyMessage(participants: [])?.contains("No connections yet") == true)
        let refresh = state.begin(userID: "me")
        state.finish([invitation()], generation: refresh)
        XCTAssertEqual(state.rows(for: "me").map(\.id), ["friend"])
        XCTAssertNil(state.emptyMessage(participants: []))
    }

    func testOnlyAcceptedDistinctOtherPeopleBecomeInviteTargets() {
        var state = NativePlanConnectionsState()
        let generation = state.begin(userID: "me")
        state.finish([invitation(), invitation(), invitation("me"), invitation(""),
                      invitation("pending", status: "pending"), invitation("declined", status: "declined")],
                     generation: generation)
        XCTAssertEqual(state.connections, [NativePlanConnection(id: "friend", name: "Ada")])
    }

    func testExistingParticipantsAreNotMistakenForNoConnections() {
        var state = NativePlanConnectionsState()
        let generation = state.begin(userID: "me")
        state.finish([invitation()], generation: generation)
        for status in ["invited", "accepted", "maybe", "declined"] {
            let seat = NativePlan.Participant(userId: "friend", role: "guest", status: status)
            XCTAssertEqual(state.emptyMessage(participants: [seat]), "All your connections are already invited or in this Plan.")
            XCTAssertTrue(NativePlanDisplay.invitableConnections(state.connections, participants: [seat]).isEmpty)
        }
        let removed = NativePlan.Participant(userId: "friend", role: "guest", status: "removed")
        XCTAssertNil(state.emptyMessage(participants: [removed]))
        XCTAssertEqual(NativePlanDisplay.invitableConnections(state.connections, participants: [removed]).count, 1)
    }

    func testOlderLoadsCannotOverwriteRetryOrAnotherAccountsConnections() {
        var state = NativePlanConnectionsState()
        let first = state.begin(userID: "me")
        let retry = state.begin(userID: "me")
        state.finish([invitation("stale")], generation: first)
        state.finish(nil, generation: first)
        XCTAssertEqual(state.phase, .loading)
        XCTAssertTrue(state.connections.isEmpty)
        state.finish([invitation()], generation: retry)
        XCTAssertTrue(state.rows(for: "other").isEmpty)
        XCTAssertTrue(state.rows(for: nil).isEmpty)
        let other = state.begin(userID: "other")
        state.finish([invitation("stale")], generation: retry)
        XCTAssertTrue(state.connections.isEmpty)
        state.finish([invitation("new-friend")], generation: other)
        XCTAssertEqual(state.rows(for: "other").map(\.id), ["new-friend"])
        _ = state.begin(userID: nil)
        state.finish([invitation()], generation: other)
        XCTAssertEqual(state.phase, .signedOut)
        XCTAssertTrue(state.connections.isEmpty)
    }

    func testInviteSheetOwnsItsGroundAndShowsRetryAndSendFailure() throws {
        let sourceURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/NativePlansPanel.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private struct NativePlanInviteSheet: View {"))
        let end = try XCTUnwrap(source.range(of: "enum NativePlanCreationStep:"))
        let sheet = String(source[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(sheet.contains(".background(NativeDeepSpaceGround())"), "White theme text needs its own ground in a Light Mode sheet.")
        for identifier in ["native-plan-connections-loading", "native-plan-connections-error", "native-plan-connections-retry",
                           "native-plan-connections-empty", "native-plan-invite-error", "native-plan-invite-by-text"] {
            XCTAssertTrue(sheet.contains(identifier), "Missing visible picker state/action: \(identifier)")
        }
        XCTAssertTrue(sheet.contains("await onRetry()"))
        XCTAssertTrue(sheet.contains("if let failure = await onInvite(person.id)"))
        XCTAssertTrue(sheet.contains("guard busyID == nil"))
        XCTAssertTrue(sheet.contains("participantIDs.contains(person.id)"))
        XCTAssertTrue(source.contains("showInvite = true"))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"native-plan-invite\")"))
        XCTAssertTrue(source.contains(".sheet(isPresented: $showInvite)"))
        XCTAssertTrue(source.contains(".task(id: sessionStore.authenticatedUserID) { await loadConnections() }"))
        XCTAssertFalse(source.contains("await reload(); await loadConnections()"), "Prime Path must not delay connection loading.")
    }

    func testInvitationAPIFailureThrowsAndRetryTargetsSamePlanAndPerson() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativePartyURLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        defer { NativePartyURLProtocolStub.handler = nil; session.invalidateAndCancel() }
        let api = NativePlanAPI(client: BytspotAPIClient(baseURL: URL(string: "https://party.test")!, urlSession: session))
        var attempts = 0
        NativePartyURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/trpc/plans.invite")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try XCTUnwrap(NativePartyURLProtocolStub.bodyData(for: request))
            XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String],
                           ["planId": "plan-1", "userId": "friend"])
            attempts += 1
            return attempts == 1 ? (503, Data("{}".utf8)) : (200, Data("{\"result\":{\"data\":{\"ok\":true}}}".utf8))
        }
        do {
            try await api.invite("plan-1", userId: "friend")
            XCTFail("A failed invite must remain retryable, not be marked Invited.")
        } catch { /* Expected; the sheet displays its inline retry message. */ }
        try await api.invite("plan-1", userId: "friend")
        XCTAssertEqual(attempts, 2)
    }
}

final class NativeAppearanceModeContractTests: XCTestCase {
    func testAppearanceModeInteractiveSelectionContract() {
        XCTAssertEqual(NativeAppearanceMode.defaultsKey, "bytspot_native_appearance_mode")
        XCTAssertEqual(NativeAppearanceMode.environmentKey, "BYT_NATIVE_APPEARANCE")
        XCTAssertEqual(NativeAppearanceMode.panelAutorunEnvironmentKey, "BYT_NATIVE_APPEARANCE_PANEL_AUTORUN")
        XCTAssertEqual(NativeAppearanceMode.userSelectionNotification.rawValue, "BytspotNativeAppearanceUserSelectionDidChange")
        XCTAssertEqual(NativeAppearanceMode.userSelectionUserInfoKey, "mode")
        XCTAssertEqual(NativeAppearanceMode.allCases.map(\.rawValue), ["system", "dark", "light"])
        XCTAssertEqual(NativeAppearanceMode.resolved(raw: "DARK"), .dark)
        XCTAssertEqual(NativeAppearanceMode.resolved(raw: "bad-value"), .system)
        XCTAssertNil(NativeAppearanceMode.system.preferredColorScheme)
        XCTAssertEqual(NativeAppearanceMode.dark.uiUserInterfaceStyle, .dark)
        XCTAssertEqual(NativeAppearanceMode.light.uiUserInterfaceStyle, .light)
    }
}

final class NativeMenuCheckoutTests: XCTestCase {
    private func fixture() -> (venue: NativeVenueSummary, menu: PartnerMenu, firstItem: MenuItem) {
        let venue = NativeVenueSummary(id: "broni", name: "Broni Home Taste", category: "dining", address: "Authentic Ghanaian Home Cooking", distance: "Dining", rating: 4.9, latitude: 0, longitude: 0, crowd: nil, parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "Paid"), verifiedPatchId: "DISCOVER-VERIFIED", imageUrl: nil)
        let menu = PartnerMenu.sample(for: venue)
        return (venue, menu, menu.sections.first!.items.first!)
    }

    func testPlacedOrderSnapshotMirrorsSelectedLineItems() {
        let (venue, menu, firstItem) = fixture()
        let placement = NativeMenuCheckoutProbe.placeOrder(menu: menu, quantities: [firstItem.id: 2], paymentLabel: NativeMenuCheckoutProbe.paymentMethods[0], authenticated: true)
        let order = placement.order
        XCTAssertEqual(order.status, "confirmed")
        XCTAssertEqual(order.totalLabel, PartnerMenu.formatPrice(cents: firstItem.priceCents * 2, currencyCode: menu.currencyCode))
        XCTAssertEqual(order.itemCountLabel, "2 items")
        XCTAssertEqual(order.venueName, venue.name)
        XCTAssertTrue(order.orderCode.hasPrefix("BYO"), "Menu order code must use the BYO prefix.")
        XCTAssertTrue(order.itemSummary.contains("2× \(firstItem.name)"), "Order summary must reflect the selected quantity × item name.")
    }

    func testConfirmedOrderSurfacesInMyAccessLedger() {
        let (venue, menu, firstItem) = fixture()
        let placement = NativeMenuCheckoutProbe.placeOrder(menu: menu, quantities: [firstItem.id: 2], paymentLabel: NativeMenuCheckoutProbe.paymentMethods[0], authenticated: true)
        let ledger = placement.ledger
        XCTAssertEqual(ledger.title, "Menu Order")
        XCTAssertEqual(ledger.venue, venue.name)
        XCTAssertEqual(ledger.statusBadge, "CONFIRMED")
        XCTAssertEqual(ledger.reservation, "Confirmed")
        XCTAssertEqual(ledger.actionTitle, "View order in My Access")
        XCTAssertEqual(ledger.window, placement.order.fulfillmentLabel)
        XCTAssertEqual(ledger.payment, "\(placement.order.paymentLabel) · \(placement.order.totalLabel)")
    }

    func testEmptyCartOrderIsZeroedButStillWellFormed() {
        let (_, menu, _) = fixture()
        let order = NativeMenuCheckoutProbe.placeOrder(menu: menu, quantities: [:], paymentLabel: NativeMenuCheckoutProbe.paymentMethods[0], authenticated: true).order
        XCTAssertEqual(order.itemCountLabel, "0 items")
        XCTAssertEqual(order.totalLabel, "$0")
        XCTAssertEqual(order.itemSummary, "Menu order")
    }

    func testFulfillmentLabelReflectsAuthenticationState() {
        let (_, menu, firstItem) = fixture()
        let quantities = [firstItem.id: 1]
        XCTAssertEqual(NativeMenuCheckoutProbe.placeOrder(menu: menu, quantities: quantities, paymentLabel: NativeMenuCheckoutProbe.paymentMethods[0], authenticated: true).order.fulfillmentLabel, "Ready for pickup · ~20 min")
        XCTAssertEqual(NativeMenuCheckoutProbe.placeOrder(menu: menu, quantities: quantities, paymentLabel: NativeMenuCheckoutProbe.paymentMethods[0], authenticated: false).order.fulfillmentLabel, "Ready for pickup · confirm on arrival")
    }

    func testCheckoutOffersTheSharedNativePaymentMethods() {
        XCTAssertEqual(NativeMenuCheckoutProbe.paymentMethods, ["Apple Pay", "Credit / Debit Card"])
        XCTAssertTrue(NativeMenuCheckoutProbe.sharesNativeCheckoutPaymentMethods, "Menu checkout must offer the same payment methods as other native checkouts.")
    }

    func testCatalogOccupancyCannotBeLive() {
        let plan = NativeCollapseInstrument.collapse(
            hang: NativeHangInput(id: "patio-1", name: "Chilled Patio", vibeTokens: ["chill"], occupancySource: "typical"),
            stall: NativeStallInput(name: "1380 W Peachtree Garage", source: .vendor, walkMinutes: 3, paid: true)
        )
        XCTAssertEqual(plan.occupancy.kind, .typical)
        XCTAssertTrue(plan.because.localizedCaseInsensitiveContains("usually"))
        XCTAssertFalse(plan.canCheckout)
    }

    func testOnlyAFreshDoorWriteIsLive() {
        let plan = NativeCollapseInstrument.collapse(
            hang: NativeHangInput(id: "patio-1", name: "Chilled Patio", vibeTokens: ["chill"], occupancySource: "user_report", recordedAt: Date()),
            stall: NativeStallInput(name: "1380 W Peachtree Garage", source: .vendor, walkMinutes: 3, paid: true),
            detector: .room,
            settlementReady: true
        )
        XCTAssertEqual(plan.occupancy.kind, .live)
        XCTAssertTrue(plan.because.localizedCaseInsensitiveContains("door wrote"))
        XCTAssertTrue(plan.canCheckout)
        let stale = NativeCollapseInstrument.collapse(
            hang: NativeHangInput(id: "patio-1", name: "Chilled Patio", vibeTokens: ["chill"], occupancySource: "user_report", recordedAt: Date().addingTimeInterval(-31 * 60), waitMins: 12),
            stall: NativeStallInput(name: "1380 W Peachtree Garage", source: .vendor, walkMinutes: 3, paid: true)
        )
        XCTAssertEqual(stale.occupancy.kind, .typical)
        XCTAssertEqual(stale.occupancy.label, "typically ~12m wait")
    }

    func testPlaceDetectorNeverSettles() {
        XCTAssertFalse(NativeCollapseInstrument.detectorCanSettle(.place, stallSource: .vendor, settlementReady: true))
        let plan = NativeCollapseInstrument.collapse(
            hang: NativeHangInput(id: "patio-1", name: "Chilled Patio"),
            stall: NativeStallInput(name: "1380 W Peachtree Garage", source: .vendor, walkMinutes: 3, paid: true),
            detector: .place,
            settlementReady: true
        )
        XCTAssertFalse(plan.canCheckout)
    }

    func testFortyAtlantaDoorsStayTypicalCatalog() {
        XCTAssertEqual(NativeAtlantaCorridor.midtown.count, NativeAtlantaCorridor.kitDoorCount)
        XCTAssertEqual(NativeAtlantaCorridor.kitDoorCount, 10)
        XCTAssertEqual(NativeAtlantaCorridor.atlanta.count, NativeAtlantaCorridor.catalogDoorCount)
        XCTAssertEqual(NativeAtlantaCorridor.catalogDoorCount, 40)
        for plan in NativeAtlantaCorridor.catalogPlans() {
            XCTAssertEqual(plan.occupancy.kind, .typical)
            XCTAssertFalse(plan.canCheckout)
            XCTAssertTrue(plan.because.contains("min walk"))
            let crowdLabel = NativeAtlantaCorridor.crowdLabel(for: plan)
            XCTAssertFalse(crowdLabel.localizedCaseInsensitiveContains("Live"))
            // Provenance stated once: "Typical · Typical now" reads as a fault.
            XCTAssertFalse(crowdLabel.localizedCaseInsensitiveContains("Typical · Typical"), "Doubled provenance in \(crowdLabel)")
            XCTAssertTrue(crowdLabel.localizedCaseInsensitiveContains("Typical"), "Typical occupancy must still say so: \(crowdLabel)")
        }
        // A bare measure still gets the provenance prefix it needs.
        let waiting = NativeCollapseInstrument.collapse(
            hang: NativeHangInput(id: "door", name: "Door", vibeTokens: [], occupancySource: "typical", waitMins: 10, occupancyLevel: 2, lat: 33.78, lng: -84.38),
            stall: NativeStallInput(name: "Stall", source: .fallback, walkMinutes: 4, paid: true)
        )
        XCTAssertEqual(NativeAtlantaCorridor.crowdLabel(for: waiting), "typically ~10m wait")
        let kinds = Set(NativeAtlantaCorridor.atlanta.map(\.kind))
        XCTAssertTrue(kinds.contains(.sport))
        XCTAssertTrue(kinds.contains(.event))
        XCTAssertEqual(NativeAtlantaCorridor.atlanta.filter { $0.kind == .sport }.count, 6)
        XCTAssertEqual(NativeAtlantaCorridor.atlanta.filter { $0.kind == .event }.count, 13)
        XCTAssertEqual(Set(NativeAtlantaCorridor.atlanta.map(\.id)).count, NativeAtlantaCorridor.atlanta.count)
    }

    func testTypicalHomePlanIsOfferedOnMeasuredAtlantaAndNeverOnFallbackOrSeattle() {
        // A fallback coordinate is an unknown location, not Midtown.
        XCTAssertNil(NativeAtlantaCorridor.homePlan(at: .midtown, hour: 19))
        XCTAssertFalse(NativeAtlantaCorridor.canOfferTypicalHomePlan(at: .midtown))
        XCTAssertNotNil(NativeAtlantaCorridor.homePlan(at: .verifiedMidtown, hour: 9))
        XCTAssertTrue(NativeAtlantaCorridor.canOfferTypicalHomePlan(at: .verifiedMidtown))
        let seattle = NativeLocationCoordinate(latitude: 47.6062, longitude: -122.3321, isFallback: false)
        XCTAssertNil(NativeAtlantaCorridor.homePlan(at: seattle, hour: 19))
        XCTAssertFalse(NativeAtlantaCorridor.canOfferTypicalHomePlan(at: seattle))
        let evening = NativeAtlantaCorridor.homePlan(at: .verifiedMidtown, hour: 20)
        XCTAssertNotEqual(evening?.hang.id.hasPrefix("door-host-"), true)
        XCTAssertEqual(evening?.occupancy.kind, .typical)
    }

    func testTypicalHomePlanDoesNotChangeEmptyStatePredicate() {
        let emptySnapshot = NativeTabContentSnapshot(venues: [], discoverCards: NativeTabContentSnapshot.fallback.discoverCards, events: [], source: .fallback, lastUpdated: nil, errorMessage: nil)
        XCTAssertTrue(NativeHomeRegionPresentation.shouldShowLocalEmptyState(in: emptySnapshot, launchPicksCompleted: true, launchPickCount: 0))
        XCTAssertFalse(NativeHomeRegionPresentation.hasTrustedLocalRecommendations(in: emptySnapshot))
    }
}

extension BytspotTrustEngineTests {
    func testVibeFocusCatalogOnlyOffersTokensTheRankingDistinguishes() {
        // A control that maps to a token the scorer ignores would be a switch
        // wired to nothing, which is what this panel used to be.
        var leadingTypes: [String] = []
        for token in NativeVibeFocusCatalog.offeredIntentTokens {
            let types = NativeVibeFocusCatalog.focusTypes(intent: token, walk: "", crew: "")
            XCTAssertFalse(types.isEmpty, "intent \(token) produces no ranking preference")
            leadingTypes.append(types[0])
        }
        XCTAssertEqual(Set(leadingTypes).count, Set(NativeVibeFocusCatalog.offeredIntentTokens).count - 2,
                       "coffee and work, and food and date night, intentionally share a leading type; every other intent must differ")
    }

    func testVibeFocusWalkChoicesMatchTheDistanceTheyPromise() {
        XCTAssertEqual(NativeVibeFocusCatalog.maxFocusWalkMiles("closest"), 1.0)
        XCTAssertEqual(NativeVibeFocusCatalog.maxFocusWalkMiles("medium"), 3.0)
        XCTAssertNil(NativeVibeFocusCatalog.maxFocusWalkMiles("far"))

        for choice in NativeVibeFocusCatalog.walks {
            let miles = NativeVibeFocusCatalog.maxFocusWalkMiles(choice.value)
            if choice.subtitle == "No limit" { XCTAssertNil(miles, "\(choice.value) claims no limit but has one") }
            else { XCTAssertNotNil(miles, "\(choice.value) promises a distance the ranking does not apply") }
        }
    }

    func testVibeFocusSummaryDescribesTheRankingItReadsBack() {
        let drinks = NativeVibeFocusCatalog.focusSummary(intent: "drinks", walk: "closest", crew: "solo")
        XCTAssertEqual(drinks, "Home leads with Nightlife, within 1 mile.")

        let coffee = NativeVibeFocusCatalog.focusSummary(intent: "coffee", walk: "medium", crew: "solo")
        XCTAssertEqual(coffee, "Home leads with Coffee, within 3 miles.")

        let unlimited = NativeVibeFocusCatalog.focusSummary(intent: "food", walk: "far", crew: "solo")
        XCTAssertEqual(unlimited, "Home leads with Dining.")

        // No focus chosen yet: the ranking still returns its neutral default,
        // and presenting that as the member's own setting would be the same
        // false claim this panel was fixed for.
        XCTAssertNil(NativeVibeFocusCatalog.focusSummary(intent: "", walk: "", crew: ""))
        XCTAssertNil(NativeVibeFocusCatalog.focusSummary(intent: "", walk: "closest", crew: "group"))
        XCTAssertFalse(NativeVibeFocusCatalog.focusTypes(intent: "", walk: "", crew: "").isEmpty,
                       "the default ranking still exists; the summary just must not claim it")

        // Only the type Home tries first is named; the rest is fallback.
        XCTAssertEqual(NativeVibeFocusCatalog.focusTypes(intent: "drinks", walk: "closest", crew: "solo").count > 1, true)
    }

    func testVibeFocusPanelEditsTheSameKeysHomeRanksOn() {
        XCTAssertEqual(NativeLaunchPersonalizationStorage.vibeKey, "bytspot_native_launch_vibe")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.walkKey, "bytspot_native_launch_walk")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.crewKey, "bytspot_native_launch_crew")

        // The quiz and the panel must agree on token spelling, or editing in
        // Profile would silently reset what onboarding captured.
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "🍸 A good drink"), "drinks")
        XCTAssertTrue(NativeVibeFocusCatalog.offeredIntentTokens.contains("drinks"))
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "👥 A group"), "group")

        // The shortened, emoji-free labels must resolve to the same tokens the
        // emoji ones did, or every preference saved before the rewording would
        // read back as a different intent.
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "A group"), "group")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "Coffee"), "coffee")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "A real meal"), "food")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "Somewhere quiet"), "work")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "Easy parking"), "parking")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "Two of us"), "date_night")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "A place to stay"), "sleep")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "Keep going"), "drinks")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "Dinner"), "food")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "A good drink"), "drinks")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "Something happening"), "events")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "Date night"), "date_night")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "Just me"), "solo")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "Work"), "work")

        // Distance answers must stay on the distance axis. "Easy arrival" used
        // to sit in this question and resolved to parking, so the answer was
        // stored as a category and the distance was lost.
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "Right nearby"), "closest")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "Across town"), "medium")
        XCTAssertEqual(NativeLaunchPersonalizationStorage.token(for: "Somewhere new"), "far")
        for option in NativeAuthLaunchContract.walkOptions {
            XCTAssertNotEqual(NativeLaunchPersonalizationStorage.token(for: option), "parking")
        }
        XCTAssertTrue(NativeVibeFocusCatalog.offeredCrewTokens.contains("group"))
    }

    func testEverySetupAnswerShowsAsAChoiceInProfile() {
        // An answer the panel has no choice for reads back as nothing selected.
        let contexts: [NativeLaunchQuizContext] = [.day, .evening, .lateNight]
        let vibes = Set(contexts.flatMap { NativePersonalizationStep.vibe.options(context: $0, selectedIntent: "") })
        for option in vibes {
            XCTAssertTrue(NativeVibeFocusCatalog.offeredIntentTokens.contains(NativeLaunchPersonalizationStorage.token(for: option)), option)
        }
        for option in NativeAuthLaunchContract.walkOptions {
            let token = NativeLaunchPersonalizationStorage.token(for: option)
            XCTAssertTrue(NativeVibeFocusCatalog.offeredWalkTokens.contains(token), option)
            XCTAssertEqual(NativeVibeFocusCatalog.walks.first { $0.value == token }?.label, option, "same wording as the setup question")
        }
        for option in NativeAuthLaunchContract.crewOptions {
            XCTAssertTrue(NativeVibeFocusCatalog.offeredCrewTokens.contains(NativeLaunchPersonalizationStorage.token(for: option)), option)
        }
        XCTAssertEqual(NativeVibeFocusCatalog.focusSummary(intent: "date_night", walk: "close", crew: "date_night"), "Home leads with Dining, within 1 mile.")
    }
}

/// Serves a 1x1 PNG for recap byte reads and records the Authorization header,
/// so the loader can be tested without a network or a real session.
final class NativeRecapStubProtocol: URLProtocol {
    static var observedAuthorization: String?
    static var status = 200
    /// Holds a read open so a test can clear the store while bytes are still
    /// in the air, which is the only way to prove a clear invalidates work in
    /// flight rather than merely dropping what already arrived.
    ///
    /// A held read parks its instance and returns: blocking inside
    /// `startLoading` would wedge the session's loader thread, so the reload a
    /// test is trying to race against could never be dispatched at all.
    static var holdsUntilReleased = false
    static let reachedServer = DispatchSemaphore(value: 0)
    /// Every request that reached the server, so a test can prove a read was
    /// actually issued rather than de-duplicated away.
    static var requestCount = 0
    private static let heldLock = NSLock()
    private static var held: [NativeRecapStubProtocol] = []

    static func reset() {
        observedAuthorization = nil
        status = 200
        holdsUntilReleased = false
        requestCount = 0
        heldLock.lock()
        held.removeAll()
        heldLock.unlock()
        // Drain rather than recreate: a test that failed while a read was held
        // would otherwise leave a count behind and let the next test's wait
        // return before its own request had reached the server.
        while reachedServer.wait(timeout: .now()) == .success {}
    }

    /// Bounded so a regression that stops the loader reaching the server fails
    /// the test instead of hanging the run. The bound stays well inside the
    /// client's own 8s request timeout, so a held read is never released by
    /// expiry instead of by the test.
    static func waitForServer(timeout: DispatchTime = .now() + 3) async -> Bool {
        await Task.detached { reachedServer.wait(timeout: timeout) == .success }.value
    }

    /// Lets every parked read deliver its response.
    static func releaseHeld() {
        heldLock.lock()
        let parked = held
        held.removeAll()
        heldLock.unlock()
        parked.forEach { $0.deliver() }
    }

    private static let onePixelPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.observedAuthorization = request.value(forHTTPHeaderField: "Authorization")
        Self.requestCount += 1
        if Self.holdsUntilReleased {
            Self.heldLock.lock()
            Self.held.append(self)
            Self.heldLock.unlock()
            Self.reachedServer.signal()
            return
        }
        deliver()
    }

    private func deliver() {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: Self.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "image/png", "Cache-Control": "private, no-store"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if Self.status == 200 { client?.urlProtocol(self, didLoad: Self.onePixelPNG) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Starting a Plan: the wire shape the router is handed, and the words the
/// caller reads while filling the form in. Kept apart from the profile-data
/// suite so a Plan rule fails under a Plan name.
final class NativePlanCreateTests: XCTestCase {
    func testStartPlanAndMyPlansNameDifferentDestinations() {
        XCTAssertEqual(BytspotNativeTab.plan.barTitle, "Start Plan")
        XCTAssertEqual(NativeProfilePanel.plans.title, "My Plans")
        XCTAssertNotEqual(BytspotNativeTab.plan.barTitle, NativeProfilePanel.plans.title)
    }

    func testPlanCreationMovesFromIdeaThroughDetailsToReview() {
        XCTAssertEqual(NativePlanCreationStep.allCases.map(\.title), ["Idea", "Details", "Review"])
        XCTAssertNil(NativePlanCreationStep.idea.previous)
        XCTAssertEqual(NativePlanCreationStep.idea.next, .details)
        XCTAssertEqual(NativePlanCreationStep.details.next, .review)
        XCTAssertNil(NativePlanCreationStep.review.next)
    }

    func testPlanCreationBackNavigationNeverOpensAList() {
        XCTAssertEqual(NativePlanCreationStep.review.previous, .details)
        XCTAssertEqual(NativePlanCreationStep.details.previous, .idea)
        for step in NativePlanCreationStep.allCases {
            if let next = step.next { XCTAssertEqual(next.previous, step) }
        }
    }

    func testPlanCreateOmitsEveryOptionalTheCallerLeftAlone() {
        let input = NativePlanContract.createInput(
            idempotencyKey: "1D9F0C1E-0000-4000-8000-00000000000B",
            title: "  Friday  ",
            intent: "  Go out  ",
            startsAt: nil,
            partySize: nil,
            needs: []
        )
        // Trimmed to match the router, which trims before its own min(1) check.
        XCTAssertEqual(input["title"] as? String, "Friday")
        XCTAssertEqual(input["intent"] as? String, "Go out")
        // A Plan with no time is a real state. Sending a date the caller never
        // picked would invent a start and silently move the Plan's expiry,
        // which the router derives from startsAt.
        XCTAssertNil(input["startsAt"])
        XCTAssertNil(input["partySize"])
        // endsAt is never collected, so the router's endsAt <= startsAt
        // rejection cannot be reached from this surface.
        XCTAssertNil(input["endsAt"])
        XCTAssertEqual(input["needs"] as? [String], [])
    }

    func testPlanCreateSendsTheOptionalsTheCallerDidSet() {
        let startsAt = ISO8601DateFormatter.partyControlDate(from: "2026-09-05T19:00:00.000Z")!
        let input = NativePlanContract.createInput(
            idempotencyKey: "1D9F0C1E-0000-4000-8000-00000000000C",
            title: "Friday",
            intent: "Go out",
            startsAt: startsAt,
            partySize: 4,
            needs: ["coffee"]
        )
        XCTAssertEqual(input["startsAt"] as? String, "2026-09-05T19:00:00Z")
        XCTAssertEqual(input["partySize"] as? Int, 4)
        XCTAssertEqual(input["needs"] as? [String], ["coffee"])
        // Lifecycle and state are the server's to derive; a client that sent
        // either could stand a Plan up as confirmed without anyone confirming.
        XCTAssertNil(input["lifecycle"])
        XCTAssertNil(input["state"])
        XCTAssertNil(input["capability"])
    }

    func testPlanNeedsRefuseAVocabularyThisClientNeverOffered() {
        // A need this client did not offer never reaches the wire: the chips
        // are the vocabulary, so nothing else can be smuggled into `needs`.
        // Duplicates are structurally impossible now the input is a Set.
        XCTAssertEqual(NativePlanDisplay.normalizedNeeds(["coffee", "charter-jet"]), ["coffee"])
        XCTAssertEqual(NativePlanDisplay.normalizedNeeds([]), [])
    }

    func testPlanNeedsAreOrderedByTheChipListNotBySelection() {
        // A Set iterates arbitrarily, and this order is stored and printed
        // back as "Still open". Two identical selections must serialize
        // identically, in the order the chips were shown.
        let selection: Set<String> = ["stay", "coffee", "nightlife"]
        XCTAssertEqual(NativePlanDisplay.normalizedNeeds(selection), ["coffee", "nightlife", "stay"])
        XCTAssertEqual(NativePlanDisplay.normalizedNeeds(selection), NativePlanDisplay.normalizedNeeds(selection))
    }

    func testPlanNeedChipsSayWhichOnesBytspotCanAskFor() {
        // Seven selectable needs; only some reach local businesses. The footnotes
        // are the only thing stopping the chips from reading as seven pending
        // arrangements.
        XCTAssertEqual(NativePlanDisplay.selectableNeeds.count, 7)
        XCTAssertTrue(NativePlanDisplay.selectableNeeds.contains("coffee"))
        XCTAssertEqual(
            NativePlanDisplay.needsFootnote,
            "Where Bytspot has partner businesses, it can ask them for Coffee, Dinner, Nightlife and Somewhere to stay. Parking and Ride stay your own checklist. Pick Flight to add your flight and be told when to leave."
        )
        // The durable surface says nothing is booked by asking. The create
        // sheet's footnote is gone by the time anyone reads "Still open".
        XCTAssertTrue(NativePlanDisplay.openNeedsFootnote.contains("Nothing is booked until you accept an offer"))
        // No chip may name a settlement the app cannot make.
        for need in NativePlanDisplay.selectableNeeds {
            let label = NativePlanDisplay.needLabel(need)
            XCTAssertFalse(label.lowercased().contains("book"), "\(label) promises a booking")
            XCTAssertFalse(label.lowercased().contains("reserve"), "\(label) promises a reservation")
        }
    }

    func testPlanNeedLabelIsTheSameWordOnEveryScreen() {
        // The create sheet offers "Dinner" and "Ride". Neither the
        // detail's "Still open" list nor its attached-item rows may rename
        // them to "Dining" and "Mobility" — all three call this one helper.
        XCTAssertEqual(NativePlanDisplay.needLabel("dining"), "Dinner")
        XCTAssertEqual(NativePlanDisplay.needLabel("mobility"), "Ride")
        XCTAssertEqual(NativePlanDisplay.needLabel("flight"), "Flight")
        XCTAssertEqual(NativePlanDisplay.needLabel("stay"), "Somewhere to stay")
        // A need the server knows and this build does not still prints.
        XCTAssertEqual(NativePlanDisplay.needLabel("brunch"), "Brunch")
    }

    func testPlanTitleClampCountsWhatTheRouterCounts() {
        // zod's .max() counts UTF-16 units. Counting grapheme clusters would
        // let an 80-emoji title pass the clamp and still come back 400.
        let emoji = String(repeating: "🎈", count: 80)
        XCTAssertEqual(emoji.count, 80)
        XCTAssertEqual(emoji.utf16.count, 160)
        let clamped = NativePlanDisplay.clamped(emoji, utf16Limit: 80)
        XCTAssertLessThanOrEqual(clamped.utf16.count, 80)
        // Truncation never splits a surrogate pair into an invalid scalar.
        XCTAssertEqual(clamped, String(repeating: "🎈", count: 40))
        // Text already inside the budget is returned untouched.
        XCTAssertEqual(NativePlanDisplay.clamped("Friday", utf16Limit: 80), "Friday")
    }

    func testPlanDisclosesWhatSettingATimeCosts() {
        // Setting a time also sets when the Plan stops waiting; the caller
        // should not discover that by finding it marked Expired.
        XCTAssertTrue(NativePlanDisplay.timeShortensLifeFootnote.contains("stops waiting"))
        XCTAssertTrue(NativePlanDisplay.timeShortensLifeFootnote.contains("week"))
    }

    func testPlanSaysWhenAPartyIsBiggerThanACoffeeHold() {
        // The coffee attach sheet clamps to the router's 8. Saying so here
        // stops the ask from being quietly reduced two screens later.
        XCTAssertNil(NativePlanDisplay.partySizeExceedsCoffeeNotice(8))
        XCTAssertNil(NativePlanDisplay.partySizeExceedsCoffeeNotice(2))
        XCTAssertEqual(
            NativePlanDisplay.partySizeExceedsCoffeeNotice(12),
            "A coffee hold covers up to 8. A table for 12 needs the spot's own say-so."
        )
    }

    func testPlanCreateFailureCopyIsAppAuthored() {
        XCTAssertEqual(
            NativePlanDisplay.createFailureMessage(for: BytspotAPIClient.APIError.server(status: 429, body: "slow down buddy")),
            "Too many plans just now. Wait a moment and try again."
        )
        XCTAssertEqual(
            NativePlanDisplay.createFailureMessage(for: BytspotAPIClient.APIError.server(status: 400, body: "intent: String must contain at least 1 character(s)")),
            "Check the title and what the plan is, then try again."
        )
        // An unmapped status falls back to bounded copy rather than echoing
        // whatever the server said.
        XCTAssertEqual(
            NativePlanDisplay.createFailureMessage(for: BytspotAPIClient.APIError.server(status: 500, body: "PrismaClientKnownRequestError")),
            "That didn't go through."
        )
    }

    private func serverError(_ status: Int, _ message: String) -> BytspotAPIClient.APIError {
        .server(status: status, body: #"{"error":{"message":"\#(message)","code":-32600}}"#)
    }

    private func editablePlan(startsAt: String? = nil, partySize: Int? = nil, areaLabel: String? = nil,
                              latitude: Double? = nil, longitude: Double? = nil) -> NativePlan {
        NativePlan(id: "plan-1", title: "Catch up", intent: "Together", creatorUserId: "creator", startsAt: startsAt,
                   endsAt: nil, areaLabel: areaLabel, partySize: partySize, needs: ["dining"], lifecycle: "proposed", state: "proposed",
                   readiness: .init(going: 1, maybe: 0, pending: 0, declined: 0, total: 1), openNeeds: ["dining"],
                   participants: [], items: [], joinToken: nil, latitude: latitude, longitude: longitude)
    }

    func testAPlanPlaceIsAWholeRealPointAndIsSentOnCreate() throws {
        XCTAssertNil(NativePlanPlace(label: "Null Island", latitude: 0, longitude: 0))
        XCTAssertNil(NativePlanPlace(label: "Off Earth", latitude: 91, longitude: 10))
        XCTAssertEqual(NativePlanPlace(label: "   ", latitude: 33.78, longitude: -84.38)?.label, "Near me")
        let place = try XCTUnwrap(NativePlanPlace(label: "Midtown", latitude: 33.78, longitude: -84.38))
        let input = NativePlanContract.createInput(idempotencyKey: "k", title: "T", intent: "I", startsAt: nil, partySize: nil, needs: [], place: place)
        XCTAssertEqual(input["areaLabel"] as? String, "Midtown")
        XCTAssertEqual(input["latitude"] as? Double, 33.78)
        XCTAssertEqual(input["longitude"] as? Double, -84.38)
        let without = NativePlanContract.createInput(idempotencyKey: "k", title: "T", intent: "I", startsAt: nil, partySize: nil, needs: [])
        XCTAssertNil(without["areaLabel"])
        XCTAssertNil(without["latitude"])
    }

    func testADeviceFixIsAPlanPlaceOnlyWhenRecentAndAccurate() {
        let now = Date()
        let coordinate = CLLocationCoordinate2D(latitude: 33.78, longitude: -84.38)
        let good = CLLocation(coordinate: coordinate, altitude: 0, horizontalAccuracy: 50, verticalAccuracy: 10, timestamp: now)
        XCTAssertEqual(NativePlanPlace(fix: good, label: "Midtown", now: now)?.label, "Midtown")
        XCTAssertEqual(NativePlanPlace(fix: good, label: nil, now: now)?.label, "Near me")
        let vague = CLLocation(coordinate: coordinate, altitude: 0, horizontalAccuracy: 5_000, verticalAccuracy: 10, timestamp: now)
        XCTAssertNil(NativePlanPlace(fix: vague, label: "Midtown", now: now))
        let stale = CLLocation(coordinate: coordinate, altitude: 0, horizontalAccuracy: 50, verticalAccuracy: 10, timestamp: now.addingTimeInterval(-3_600))
        XCTAssertNil(NativePlanPlace(fix: stale, label: "Midtown", now: now))
        XCTAssertNil(NativePlanPlace(fix: nil, label: "Midtown", now: now))
    }

    func testAPlanUpdateSendsOnlyWhatChangedAndNullForWhatWasCleared() throws {
        let start = "2026-11-08T23:00:00.000Z"
        let original = editablePlan(startsAt: start, partySize: 4, areaLabel: "Midtown", latitude: 33.78, longitude: -84.38)
        let sameStart = try XCTUnwrap(ISO8601DateFormatter.partyControlDate(from: start))
        let unchanged = NativePlanContract.updateInput(planID: "plan-1", original: original, startsAt: sameStart, partySize: 4, place: original.place)
        XCTAssertEqual(unchanged.keys.sorted(), ["planId"])

        let cleared = NativePlanContract.updateInput(planID: "plan-1", original: original, startsAt: nil, partySize: nil, place: nil)
        XCTAssertTrue(cleared["startsAt"] is NSNull)
        XCTAssertTrue(cleared["partySize"] is NSNull)
        XCTAssertTrue(cleared["latitude"] is NSNull)
        XCTAssertTrue(cleared["longitude"] is NSNull)
        XCTAssertTrue(cleared["areaLabel"] is NSNull)

        let moved = try XCTUnwrap(NativePlanPlace(label: "Old Fourth Ward", latitude: 33.77, longitude: -84.36))
        let changed = NativePlanContract.updateInput(planID: "plan-1", original: editablePlan(), startsAt: nil, partySize: 6, place: moved)
        XCTAssertEqual(changed["partySize"] as? Int, 6)
        XCTAssertEqual(changed["areaLabel"] as? String, "Old Fourth Ward")
        XCTAssertNil(changed["startsAt"], "A time that was never set and is still unset is not sent.")
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: cleared))
    }

    func testOnlyARefusalRetryingCannotFixUnfreezesTheCreateDraft() {
        XCTAssertTrue(NativePlanDisplay.createFailureIsFinal(serverError(404, "That offering is not available.")))
        XCTAssertTrue(NativePlanDisplay.createFailureIsFinal(serverError(400, "A Plan cannot start in the past.")))
        XCTAssertFalse(NativePlanDisplay.createFailureIsFinal(URLError(.timedOut)))
        XCTAssertFalse(NativePlanDisplay.createFailureIsFinal(serverError(429, "Too many requests")))
        XCTAssertFalse(NativePlanDisplay.createFailureIsFinal(serverError(500, "boom")))
        XCTAssertEqual(NativePlanDisplay.createFailureMessage(for: serverError(400, "A Plan cannot start in the past.")), "A Plan cannot start in the past.")

        var write = NativePlanWriteDraft()
        let request = NativePlanContract.createRequest(idempotencyKey: "k", title: "T", intent: "I", startsAt: nil, partySize: nil, needs: [], bookableSelections: [])
        _ = write.begin(request)
        write.finish()
        XCTAssertFalse(write.allowsEdits)
        write.release()
        XCTAssertTrue(write.allowsEdits)
    }

    func testPlanChangeFailuresSayWhatHappenedWithoutEchoingUnknownServerText() {
        XCTAssertEqual(NativePlanDisplay.actionFailureMessage(for: serverError(409, "This Plan is full.")), "This Plan is full.")
        XCTAssertEqual(NativePlanDisplay.actionFailureMessage(for: serverError(409, "This Plan expired.")), "This Plan expired.")
        XCTAssertEqual(NativePlanDisplay.actionFailureMessage(for: serverError(409, "Cancel the booking before removing it from the Plan.")),
                       "Cancel the booking before removing it from the Plan.")
        XCTAssertEqual(NativePlanDisplay.actionFailureMessage(for: serverError(409, "Prisma exploded at row 7")), "That didn't go through. Try again.")
        XCTAssertEqual(NativePlanDisplay.actionFailureMessage(for: serverError(404, "Plan not found.")), "This Plan isn't available anymore.")
        XCTAssertEqual(NativePlanDisplay.actionFailureMessage(for: serverError(429, "slow")), "Too many changes just now. Wait a moment and try again.")
        XCTAssertEqual(NativePlanDisplay.actionFailureMessage(for: URLError(.notConnectedToInternet)), "We couldn't connect. Check your internet and try again.")
    }

    func testAPlanSaysWhenItClosesAndWhoCanFinalizeIt() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let deadline = now.addingTimeInterval(3_600)
        let when = deadline.formatted(date: .abbreviated, time: .shortened)
        let iso = ISO8601DateFormatter()
        var proposed = editablePlan()
        proposed.expiresAt = iso.string(from: deadline)
        XCTAssertEqual(NativePlanDisplay.closesLabel(proposed, isCreator: true, now: now), "Finalize the itinerary by \(when) or this Plan expires.")
        XCTAssertEqual(NativePlanDisplay.closesLabel(proposed, isCreator: false, now: now), "This Plan expires \(when) unless the host finalizes the itinerary.")
        proposed.expiresAt = iso.string(from: now.addingTimeInterval(-60))
        XCTAssertNil(NativePlanDisplay.closesLabel(proposed, isCreator: true, now: now), "A deadline already past is the Expired state, not a warning.")
        proposed.expiresAt = nil
        XCTAssertNil(NativePlanDisplay.closesLabel(proposed, isCreator: false, now: now))
    }

    func testAJoinFailureIsOnlyAClosedLinkWhenTheServerSaysSo() {
        XCTAssertEqual(NativePlanJoinView.stateAfterFailure(serverError(404, "Plan not found.")), .unavailable)
        guard case .failed(let full) = NativePlanJoinView.stateAfterFailure(serverError(409, "This Plan is full.")) else { return XCTFail("A full Plan can be retried") }
        XCTAssertTrue(full.contains("full"))
        guard case .failed = NativePlanJoinView.stateAfterFailure(URLError(.notConnectedToInternet)) else { return XCTFail("Offline is retryable") }
        guard case .failed = NativePlanJoinView.stateAfterFailure(serverError(429, "slow")) else { return XCTFail("Rate limits are retryable") }
        XCTAssertEqual(NativePlanJoinView.stateBeforeLoad(current: .failed("x"), signedIn: true), .loading, "Try again re-sends the join.")
    }

    func testPrimePathButtonsDoWhatTheySayOrAreNotButtons() throws {
        func candidate(_ id: String, capability: String, discovered: Bool?) -> NativePrimePathCandidate {
            NativePrimePathCandidate(id: id, label: "X", capability: capability, ownInventory: true, seats: 5, discovered: discovered, minParty: 1,
                                     confirmableNow: true, travelMinutes: nil, reliability: 0, continuationValue: 0, startLabel: nil)
        }
        func item(_ row: [String: Any]) throws -> NativePlan.Item {
            var base: [String: Any] = ["id": "item-1", "needKind": "nightlife", "title": "Room", "capability": "book", "status": "available"]
            base.merge(row) { _, new in new }
            return try JSONDecoder().decode(NativePlan.Item.self, from: JSONSerialization.data(withJSONObject: base))
        }
        let suggestion = candidate("discovered:party-9", capability: "book", discovered: true)
        XCTAssertEqual(NativePlanDisplay.primePathAction(suggestion, items: [], canEdit: true), .addParty("party-9"))
        XCTAssertNil(NativePlanDisplay.primePathAction(suggestion, items: [], canEdit: false), "Only the creator can add to the Plan.")

        let room = try item(["id": "item-1", "partyId": "party-1"])
        XCTAssertEqual(NativePlanDisplay.primePathAction(candidate("item-1", capability: "book", discovered: false), items: [room], canEdit: false), .openParty("party-1"))

        let coffee = try item(["id": "item-2", "needKind": "coffee", "capability": "request", "coffeeSpotId": "spot-1"])
        XCTAssertEqual(NativePlanDisplay.primePathAction(candidate("item-2", capability: "request", discovered: false), items: [coffee], canEdit: true), .requestCoffee("spot-1"))
        XCTAssertNil(NativePlanDisplay.primePathAction(candidate("item-2", capability: "request", discovered: false), items: [coffee], canEdit: false))

        let gone = try item(["id": "item-3", "partyId": "party-3", "status": "cancelled"])
        XCTAssertNil(NativePlanDisplay.primePathAction(candidate("item-3", capability: "book", discovered: false), items: [gone], canEdit: true))
        XCTAssertNil(NativePlanDisplay.primePathAction(candidate("missing", capability: "book", discovered: false), items: [room], canEdit: true))
    }
}

/// Asking Google the coffee question. Discover previously filtered the
/// nightlife queries for the word "coffee", so the category was near-empty and
/// fell through to a hardcoded card despite the Places key being paid for.
final class NativeDiscoverCoffeeSourceTests: XCTestCase {
    func testCoffeeAsksForBothGoogleTypesInOneRequest() {
        // coffee_shop is the tight match; cafe catches what Google files only
        // under the broader type. One request, so one billed call.
        XCTAssertEqual(NativeDiscoverPlaceTypes.coffee, ["coffee_shop", "cafe"])
    }

    func testEveryCoffeeTypeAskedForComesBackFiledUnderCoffee() {
        // If the question and the shelf ever disagree, the cards arrive and
        // land in the wrong category, which reads as coffee still being empty.
        for type in NativeDiscoverPlaceTypes.coffee {
            XCTAssertEqual(
                NativeDiscoverCategoryNormalizer.type(for: type),
                "coffee",
                "\(type) is requested for coffee but normalizes elsewhere"
            )
        }
    }

    func testCoffeeIsNotSilentlyReclassifiedAsDining() {
        // "coffee shop" and "coffee house" both appear in the dining phrase
        // list. The coffee-token check runs first and must keep winning.
        XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: "coffee_shop"), "coffee")
        XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: "coffee house"), "coffee")
        XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: "espresso_bar"), "coffee")
        // A restaurant that merely serves coffee is still dining.
        XCTAssertEqual(NativeDiscoverCategoryNormalizer.type(for: "fine dining"), "dining")
    }
}

final class NativeVenueVisitTests: XCTestCase {
    @MainActor
    private func arrivalVenue() throws -> NativeVenueSummary {
        try XCTUnwrap(NativeTabContentStore.canonicalVenue(from: [
            "id": "arrival-venue", "name": "Arrival Cafe", "category": "coffee",
            "lat": 33.7866, "lng": -84.3833
        ]))
    }

    @MainActor
    func testArrivalOffersDirectionsAwayAndCheckInOnlyNearby() throws {
        let venue = try arrivalVenue()
        let far = NativeLocationCoordinate(latitude: 33.80, longitude: -84.40, isFallback: false)
        XCTAssertEqual(NativeVenueArrivalAction.resolve(venue: venue, coordinate: far, state: .idle), .directions)
        XCTAssertEqual(NativeVenueArrivalAction.resolve(venue: venue, coordinate: .verifiedMidtown, state: .idle), .checkIn)
        let unusable: [NativeLocationCoordinate?] = [nil, .midtown,
            NativeLocationCoordinate(latitude: 999, longitude: 0, isFallback: false)]
        for coordinate in unusable {
            XCTAssertEqual(NativeVenueArrivalAction.resolve(venue: venue, coordinate: coordinate, state: .idle), .locate)
        }
        var reference = venue
        reference.checkInVenueID = nil
        XCTAssertEqual(NativeVenueArrivalAction.resolve(venue: reference, coordinate: .verifiedMidtown, state: .idle), .unavailable)
    }

    @MainActor
    func testArrivalCannotUseAnExpiredOrUnauthorizedFix() throws {
        let venue = try arrivalVenue()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fix = CLLocation(coordinate: CLLocationCoordinate2D(latitude: venue.latitude, longitude: venue.longitude),
            altitude: 0, horizontalAccuracy: 20, verticalAccuracy: 20, timestamp: now)
        let fresh = NativeVenueVisitLocation.freshCoordinate(location: fix, authorized: true, now: now)
        XCTAssertEqual(NativeVenueArrivalAction.resolve(venue: venue, coordinate: fresh, state: .idle), .checkIn)
        for coordinate in [
            NativeVenueVisitLocation.freshCoordinate(location: fix, authorized: true, now: now.addingTimeInterval(61)),
            NativeVenueVisitLocation.freshCoordinate(location: fix, authorized: false, now: now)
        ] {
            XCTAssertEqual(NativeVenueArrivalAction.resolve(venue: venue, coordinate: coordinate, state: .idle), .locate)
        }
    }

    @MainActor
    func testArrivalKeepsInFlightAndConfirmedResultsWhenLocationChanges() throws {
        let venue = try arrivalVenue()
        XCTAssertEqual(NativeVenueArrivalAction.resolve(venue: venue, coordinate: nil, state: .inProgress), .verifying)
        XCTAssertEqual(NativeVenueArrivalAction.resolve(venue: venue, coordinate: nil, state: .confirmed(try response())), .confirmed)
        XCTAssertEqual(NativeVenueArrivalAction.resolve(venue: venue, coordinate: .verifiedMidtown, state: .rejected("Not nearby")), .checkIn)
        let far = NativeLocationCoordinate(latitude: 33.80, longitude: -84.40, isFallback: false)
        for coordinate in [NativeLocationCoordinate.verifiedMidtown, far] {
            XCTAssertEqual(NativeVenueArrivalAction.resolve(venue: venue, coordinate: coordinate, state: .failed), .retry,
                "A lost response must remain reconcilable using the same idempotency key after leaving")
        }
        XCTAssertEqual(NativeVenueArrivalAction.resolve(venue: venue, coordinate: nil, state: .failed), .locate)
        XCTAssertEqual(NativeVenueArrivalAction.verifying.label, "Verifying arrival…")
    }

    func testCheckInButtonReadsCheckInAwayAndPromisesTheRouteNotPoints() {
        // Away from the place the button still says Check In; tapping it opens
        // the route. Points are only promised on arrival.
        XCTAssertEqual(NativeVenueArrivalAction.directions.label, "Check In")
        XCTAssertEqual(NativeVenueArrivalAction.locate.label, "Check In")
        XCTAssertEqual(NativeVenueArrivalAction.checkIn.label, "Check In")
        XCTAssertTrue(NativeVenueArrivalAction.directions.detail.contains("route"))
        XCTAssertTrue(NativeVenueArrivalAction.directions.detail.contains("when you arrive"))
        XCTAssertTrue(NativeVenueArrivalAction.notThereYetMessage.contains("Tap Check In again when you arrive"))
        XCTAssertFalse(NativeVenueArrivalAction.notThereYetMessage.contains("+"), "No points are earned for the route itself")
    }

    func testForegroundLocationRefreshCoalescesCardsAndDiscoverIncludingFailedFixes() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var schedule = NativeVenueLocationRefreshSchedule()
        for second in [0, 15, 30] {
            let now = start.addingTimeInterval(TimeInterval(second))
            XCTAssertTrue(schedule.shouldRequest(now: now))
            // Discover and multiple visible cards must not issue duplicate requests.
            for _ in 0..<10 { XCTAssertFalse(schedule.shouldRequest(now: now)) }
            XCTAssertFalse(schedule.shouldRequest(now: now.addingTimeInterval(14)))
        }
        XCTAssertTrue(schedule.shouldRequest(now: start), "A clock correction must not suppress refresh indefinitely")
    }

    private func response(_ json: String = #"{"success":true,"proof":"nearby","pointsEarned":10,"pointsReason":"paid"}"#) throws -> NativeVenueVisitResponse {
        try JSONDecoder().decode(NativeVenueVisitResponse.self, from: Data(json.utf8))
    }

    func testMountedResponseDecodesPlainAndTRPCEnvelopes() throws {
        let row: [String: Any] = ["success": true, "proof": "verified", "pointsEarned": 10,
                                  "pointsReason": "paid", "newCrowdLevel": 2]
        let payloads: [Any] = [row, ["result": ["data": row]], ["result": ["data": ["json": row]]]]
        for payload in payloads {
            let data = try JSONSerialization.data(withJSONObject: BytspotAPIClient.unwrapTRPCData(payload))
            let result = try JSONDecoder().decode(NativeVenueVisitResponse.self, from: data)
            XCTAssertTrue(result.isConfirmed)
            XCTAssertEqual(result.proof, .verified)
            XCTAssertEqual(result.pointsEarned, 10)
            XCTAssertEqual(result.pointsReason, .paid)
        }
    }

    func testMalformedMissingUnknownAndContradictoryAwardsFailClosed() {
        let invalid = [
            #"null"#, #"[]"#, #"true"#, #"{}"#,
            #"{"success":true}"#,
            #"{"success":"true","proof":"nearby","pointsEarned":10,"pointsReason":"paid"}"#,
            #"{"success":1,"proof":"nearby","pointsEarned":10,"pointsReason":"paid"}"#,
            #"{"proof":"nearby","pointsEarned":10,"pointsReason":"paid"}"#,
            #"{"success":true,"pointsEarned":10,"pointsReason":"paid"}"#,
            #"{"success":true,"proof":null,"pointsEarned":10,"pointsReason":"paid"}"#,
            #"{"success":true,"proof":"unknown","pointsEarned":10,"pointsReason":"paid"}"#,
            #"{"success":true,"proof":"nearby","pointsReason":"paid"}"#,
            #"{"success":true,"proof":"nearby","pointsEarned":"10","pointsReason":"paid"}"#,
            #"{"success":true,"proof":"nearby","pointsEarned":true,"pointsReason":"paid"}"#,
            #"{"success":true,"proof":"nearby","pointsEarned":1.5,"pointsReason":"paid"}"#,
            #"{"success":true,"proof":"nearby","pointsEarned":-10,"pointsReason":"paid"}"#,
            #"{"success":true,"proof":"nearby","pointsEarned":10}"#,
            #"{"success":true,"proof":"nearby","pointsEarned":10,"pointsReason":"unknown"}"#,
            #"{"success":true,"proof":"nearby","pointsEarned":0,"pointsReason":"paid"}"#,
            #"{"success":true,"proof":"nearby","pointsEarned":10,"pointsReason":"same_visit"}"#,
            #"{"success":true,"proof":"verified","pointsEarned":10,"pointsReason":"daily_ceiling"}"#,
            #"{"success":true,"proof":"self_reported","pointsEarned":10,"pointsReason":"paid"}"#,
            #"{"success":true,"proof":"nearby","pointsEarned":0,"pointsReason":"unproven"}"#
        ]
        for json in invalid { XCTAssertThrowsError(try response(json), json) }
    }

    @MainActor
    func testZeroPointReasonsStillConfirmProvenVisitAndExplainWhy() async throws {
        for proof in ["nearby", "verified"] {
            for (reason, copy) in [("same_visit", "already earned"), ("daily_ceiling", "Daily check-in")] {
                let store = NativeVenueVisitStore()
                let context = try XCTUnwrap(store.synchronize(userID: "member"))
                let result = try response("{\"success\":true,\"proof\":\"\(proof)\",\"pointsEarned\":0,\"pointsReason\":\"\(reason)\"}")
                await store.submit(context: context, venueID: "internal-venue", coordinate: .verifiedMidtown) { _ in result }
                let state = store.state(userID: "member", venueID: "internal-venue")
                XCTAssertTrue(state.isConfirmed)
                XCTAssertEqual(state.label, "Checked In")
                XCTAssertEqual(state.pointsEarned, 0)
                XCTAssertTrue(state.detail?.contains(copy) == true)
                XCTAssertFalse(state.canRetry)
            }
        }
    }

    @MainActor
    func testPendingHasNoOptimisticConfirmationAndBlocksOtherSurfaceAndSuccessResubmit() async throws {
        let store = NativeVenueVisitStore()
        let context = try XCTUnwrap(store.synchronize(userID: "member"))
        let result = try response()
        var calls = 0
        await store.submit(context: context, venueID: "internal-venue", coordinate: .verifiedMidtown) { _ in
            calls += 1
            let otherSurface = store.state(userID: "member", venueID: "internal-venue")
            XCTAssertTrue(otherSurface.isLoading)
            XCTAssertFalse(otherSurface.isConfirmed)
            XCTAssertEqual(otherSurface.pointsEarned, 0)
            XCTAssertFalse(otherSurface.canRetry)
            XCTAssertNotEqual(otherSurface.label, "Checked In")
            await store.submit(context: context, venueID: "internal-venue", coordinate: .verifiedMidtown) { _ in
                calls += 1
                return result
            }
            return result
        }
        await store.submit(context: context, venueID: "internal-venue", coordinate: nil) { _ in
            calls += 1
            return result
        }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(store.state(userID: "member", venueID: "internal-venue").pointsEarned, 10)
        XCTAssertTrue(store.state(userID: "member", venueID: "internal-venue").detail?.contains("+10 points") == true)
    }

    @MainActor
    func testAConfirmedCheckInReloadsServerPointsAndARejectedOneDoesNot() async throws {
        let store = NativeVenueVisitStore()
        let context = try XCTUnwrap(store.synchronize(userID: "points-member"))
        let result = try response()
        let before = NativePointsStore.shared.revision
        await store.submit(context: context, venueID: "points-venue", coordinate: .verifiedMidtown) { _ in result }
        XCTAssertEqual(NativePointsStore.shared.revision, before + 1)
        let rejected = try XCTUnwrap(store.synchronize(userID: "points-member-2"))
        await store.submit(context: rejected, venueID: "points-venue", coordinate: .verifiedMidtown) { _ in throw URLError(.timedOut) }
        XCTAssertEqual(NativePointsStore.shared.revision, before + 1)
    }

    func testServerPointsDecodeAndLabelWithoutLocalRecords() throws {
        let balance = try JSONDecoder().decode(NativePointsBalance.self, from: Data(#"{"total":1250,"lifetime":1300,"spent":50,"tier":"silver"}"#.utf8))
        let earn = try JSONDecoder().decode(NativePointsHistoryItem.self, from: Data(#"{"id":"p1","userId":"u","type":"earn","amount":10,"description":"Checked in at Vidash","category":"checkin","createdAt":"2026-11-10T20:00:00.000Z"}"#.utf8))
        let spend = try JSONDecoder().decode(NativePointsHistoryItem.self, from: Data(#"{"id":"p2","userId":"u","type":"spend","amount":50,"description":"Redeemed","category":"reward","createdAt":"2026-11-10T21:00:00.000Z"}"#.utf8))
        let snapshot = NativePointsSnapshot(balance: balance, checkIns: 3, history: [earn, spend])
        XCTAssertEqual(snapshot.pointsLabel, "1.2K")
        XCTAssertEqual(snapshot.checkInsLabel, "3")
        XCTAssertEqual(earn.amountLabel, "+10")
        XCTAssertEqual(spend.amountLabel, "-50")
        XCTAssertEqual(NativePointsSnapshot.empty.pointsLabel, "—")
        XCTAssertEqual(NativePointsAPI.count(from: 7), 7)
        XCTAssertEqual(NativePointsAPI.count(from: ["data": 7]), 7)
        XCTAssertNil(NativePointsAPI.count(from: "7"))
        XCTAssertEqual(NativePointsAPI.balancePath, "/trpc/user.points.get")
        XCTAssertEqual(NativePointsAPI.checkInCountPath, "/trpc/user.checkins.count")
    }

    @MainActor
    func testTransportAndCancellationFailuresRetainKeyAcrossAmbiguousRetries() async throws {
        let store = NativeVenueVisitStore()
        let context = try XCTUnwrap(store.synchronize(userID: "member"))
        var keys: [String] = []
        let moved = NativeLocationCoordinate(latitude: 33.7867, longitude: -84.3834, isFallback: false)
        for attempt in 0..<2 {
            await store.submit(context: context, venueID: "internal-venue", coordinate: .verifiedMidtown) { input in
                keys.append(try XCTUnwrap(input["idempotencyKey"] as? String))
                if attempt == 0 { throw URLError(.timedOut) }
                throw CancellationError()
            }
            let state = store.state(userID: "member", venueID: "internal-venue")
            XCTAssertEqual(state, .failed)
            XCTAssertFalse(state.isConfirmed)
            XCTAssertEqual(state.pointsEarned, 0)
            XCTAssertEqual(state.label, "Retry Check In")
            XCTAssertTrue(state.canRetry)
        }
        // Losing location between attempts must neither mutate nor lose the key.
        await store.submit(context: context, venueID: "internal-venue", coordinate: .midtown) { _ in
            XCTFail("Fallback must not mutate")
            return try self.response()
        }
        await store.submit(context: context, venueID: "internal-venue", coordinate: moved) { input in
            keys.append(try XCTUnwrap(input["idempotencyKey"] as? String))
            XCTAssertEqual(input["venueId"] as? String, "internal-venue")
            XCTAssertEqual(input["lat"] as? Double, moved.latitude)
            XCTAssertEqual(input["lng"] as? Double, moved.longitude)
            XCTAssertEqual(Set(input.keys), Set(["venueId", "idempotencyKey", "lat", "lng"]))
            return try self.response()
        }
        XCTAssertEqual(keys.count, 3)
        XCTAssertEqual(Set(keys).count, 1)
        XCTAssertNotNil(UUID(uuidString: keys[0]))
        XCTAssertTrue(store.state(userID: "member", venueID: "internal-venue").isConfirmed)
    }

    @MainActor
    func testUnprovenAndExplicitFailureCannotConfirmOrAwardAndNewEvidenceCanRetry() async throws {
        for json in [
            #"{"success":true,"proof":"self_reported","pointsEarned":0,"pointsReason":"unproven"}"#,
            #"{"success":false,"proof":"nearby","pointsEarned":10,"pointsReason":"paid"}"#
        ] {
            let store = NativeVenueVisitStore()
            let context = try XCTUnwrap(store.synchronize(userID: "member"))
            var firstKey: String?
            await store.submit(context: context, venueID: "internal-venue", coordinate: .verifiedMidtown) { input in
                firstKey = input["idempotencyKey"] as? String
                return try self.response(json)
            }
            let state = store.state(userID: "member", venueID: "internal-venue")
            guard case .rejected = state else { return XCTFail("Expected rejection, got \(state)") }
            XCTAssertFalse(state.isConfirmed)
            XCTAssertEqual(state.pointsEarned, 0)
            XCTAssertTrue(state.canRetry)
            XCTAssertNotEqual(state.label, "Checked In")
            XCTAssertNotNil(state.detail)
            await store.submit(context: context, venueID: "internal-venue", coordinate: .verifiedMidtown) { input in
                XCTAssertNotEqual(input["idempotencyKey"] as? String, firstKey)
                return try self.response()
            }
            XCTAssertTrue(store.state(userID: "member", venueID: "internal-venue").isConfirmed)
        }
    }

    @MainActor
    func testMalformedResponseLeavesFailedStateAndRetainsRetryKey() async throws {
        let store = NativeVenueVisitStore()
        let context = try XCTUnwrap(store.synchronize(userID: "member"))
        var key: String?
        await store.submit(context: context, venueID: "internal-venue", coordinate: .verifiedMidtown) { input in
            key = input["idempotencyKey"] as? String
            return try self.response(#"{"success":true}"#)
        }
        XCTAssertEqual(store.state(userID: "member", venueID: "internal-venue"), .failed)
        await store.submit(context: context, venueID: "internal-venue", coordinate: .verifiedMidtown) { input in
            XCTAssertEqual(input["idempotencyKey"] as? String, key)
            return try self.response()
        }
        XCTAssertTrue(store.state(userID: "member", venueID: "internal-venue").isConfirmed)
    }

    @MainActor
    func testExactIdentityAndPerUserLookupNeverChangeCurrentContext() async throws {
        let store = NativeVenueVisitStore()
        let context = try XCTUnwrap(store.synchronize(userID: "member"))
        await store.submit(context: context, venueID: "Venue-A", coordinate: .verifiedMidtown) { _ in try self.response() }
        XCTAssertEqual(store.state(userID: "member", venueID: "venue-a"), .idle)
        XCTAssertEqual(store.state(userID: "member", venueID: "Venue-B"), .idle)
        XCTAssertEqual(store.state(userID: "other", venueID: "Venue-A"), .idle)
        XCTAssertEqual(store.state(userID: nil, venueID: "Venue-A"), .idle)
        XCTAssertEqual(store.state(userID: "member", venueID: nil), .idle)
        XCTAssertEqual(store.context(for: "member"), context)
        XCTAssertEqual(store.synchronize(userID: "member"), context)
        XCTAssertTrue(store.state(userID: "member", venueID: "Venue-A").isConfirmed)
        XCTAssertNil(store.context(for: "other"))
        _ = store.synchronize(userID: "other")
        XCTAssertTrue(store.states.isEmpty)
        XCTAssertEqual(store.state(userID: "member", venueID: "Venue-A"), .idle)
        XCTAssertNil(store.synchronize(userID: nil))
        XCTAssertNil(store.context(for: "other"))
    }

    @MainActor
    func testABAStaleSuccessAndStaleSubmissionCannotOverwriteNewAccountGeneration() async throws {
        let store = NativeVenueVisitStore()
        let firstA = try XCTUnwrap(store.synchronize(userID: "a"))
        var oldKey: String?
        await store.submit(context: firstA, venueID: "internal-venue", coordinate: .verifiedMidtown) { input in
            oldKey = input["idempotencyKey"] as? String
            _ = store.synchronize(userID: "b")
            let nextA = try XCTUnwrap(store.synchronize(userID: "a"))
            XCTAssertNotEqual(firstA, nextA)
            await store.submit(context: firstA, venueID: "internal-venue", coordinate: .verifiedMidtown) { _ in
                XCTFail("Stale queued view must not submit")
                return try self.response()
            }
            await store.submit(context: nextA, venueID: "internal-venue", coordinate: .verifiedMidtown) { input in
                XCTAssertNotEqual(input["idempotencyKey"] as? String, oldKey)
                return try self.response(#"{"success":true,"proof":"nearby","pointsEarned":0,"pointsReason":"same_visit"}"#)
            }
            return try self.response() // Old paid result must not replace the new zero.
        }
        XCTAssertEqual(store.state(userID: "a", venueID: "internal-venue").pointsEarned, 0)
        XCTAssertTrue(store.state(userID: "a", venueID: "internal-venue").detail?.contains("already earned") == true)
    }

    @MainActor
    func testStaleFailureDoesNotClearNewSuccessAndSignOutRejectsLateSuccess() async throws {
        let store = NativeVenueVisitStore()
        let context = try XCTUnwrap(store.synchronize(userID: "a"))
        await store.submit(context: context, venueID: "internal-venue", coordinate: .verifiedMidtown) { _ in
            let replacement = try XCTUnwrap(store.synchronize(userID: "a", forceReset: true))
            XCTAssertNotEqual(context, replacement)
            await store.submit(context: replacement, venueID: "internal-venue", coordinate: .verifiedMidtown) { _ in try self.response() }
            throw CancellationError()
        }
        XCTAssertTrue(store.state(userID: "a", venueID: "internal-venue").isConfirmed)
        let replacement = try XCTUnwrap(store.synchronize(userID: "a", forceReset: true))
        await store.submit(context: replacement, venueID: "internal-venue", coordinate: .verifiedMidtown) { _ in
            store.synchronize(userID: nil)
            return try self.response()
        }
        XCTAssertTrue(store.states.isEmpty)
        XCTAssertEqual(store.state(userID: "a", venueID: "internal-venue"), .idle)
    }

    @MainActor
    func testAbsentFallbackAndInvalidCoordinateDoNotMutate() async throws {
        let store = NativeVenueVisitStore()
        let context = try XCTUnwrap(store.synchronize(userID: "member"))
        let coordinates: [NativeLocationCoordinate?] = [nil, .midtown,
            NativeLocationCoordinate(latitude: .nan, longitude: 0, isFallback: false),
            NativeLocationCoordinate(latitude: 91, longitude: 0, isFallback: false),
            NativeLocationCoordinate(latitude: 0, longitude: 0, isFallback: false)]
        for coordinate in coordinates {
            await store.submit(context: context, venueID: "internal-venue", coordinate: coordinate) { _ in
                XCTFail("Missing or invalid location must not mutate")
                return try self.response()
            }
            XCTAssertEqual(store.state(userID: "member", venueID: "internal-venue"), .rejected(NativeVenueVisitLocation.requiredDetail))
        }
        for id in ["", " internal-venue", "internal-venue "] {
            await store.submit(context: context, venueID: id, coordinate: .verifiedMidtown) { _ in
                XCTFail("Do not normalize identity or submit empty IDs")
                return try self.response()
            }
        }
    }

    func testLocationMustBeAuthorizedFreshAccurateAndNotFutureDated() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func location(age: TimeInterval = 0, accuracy: Double = 25) -> CLLocation {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: 33.7866, longitude: -84.3833),
                       altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 25,
                       timestamp: now.addingTimeInterval(-age))
        }
        XCTAssertEqual(NativeVenueVisitLocation.freshCoordinate(location: location(), authorized: true, now: now), .verifiedMidtown)
        XCTAssertNil(NativeVenueVisitLocation.freshCoordinate(location: nil, authorized: true, now: now))
        XCTAssertNil(NativeVenueVisitLocation.freshCoordinate(location: location(), authorized: false, now: now))
        XCTAssertNil(NativeVenueVisitLocation.freshCoordinate(location: location(age: 61), authorized: true, now: now))
        XCTAssertNil(NativeVenueVisitLocation.freshCoordinate(location: location(age: -1), authorized: true, now: now))
        XCTAssertNil(NativeVenueVisitLocation.freshCoordinate(location: location(accuracy: 251), authorized: true, now: now))
        XCTAssertNil(NativeVenueVisitLocation.freshCoordinate(location: location(accuracy: -1), authorized: true, now: now))
        XCTAssertNotNil(NativeVenueVisitLocation.freshCoordinate(location: location(age: 60, accuracy: 250), authorized: true, now: now))
    }
}

@MainActor
final class NativeVenueRichDetailsTests: XCTestCase {
    private let placeID = "ChIJ_Exact-MixedCase42"

    private var sparseVenue: [String: Any] {
        ["id": "internal-venue", "name": "Listed Coffee", "category": "coffee",
         "lat": 33.7866, "lng": -84.3833]
    }

    private var suppliedFacts: [String: Any] {
        ["description": "  A quiet courtyard.  ",
         "photoUrls": ["https://venue.example/photo.jpg"],
         "vibeVideoUrl": "https://venue.example/vibe.mp4",
         "phone": "+1 (404) 555-0100", "menuUrl": "https://venue.example/menu",
         "websiteUrl": "https://venue.example/", "openingHours": [" Monday: 9–5 ", " "],
         "amenities": [" Courtyard "], "accessibility": ["Step-free entry"],
         "rules": ["No smoking"], "cancellationPolicy": "Contact the venue.",
         "entryPrice": "$12", "vendorName": "Courtyard operator"]
    }

    /// The Bytspot places.details projection, not Google's upstream Place DTO.
    private var placePayload: [String: Any] {
        ["place": ["placeId": placeID, "name": "Listed Coffee",
                   "editorialSummary": "  Coffee in a courtyard.  ",
                   "photoUrls": ["https://places.example/photo.jpg"],
                   "websiteUri": "https://venue.example/", "phone": "+1 (404) 555-0100",
                   "openingHours": [" Monday: 9–5 ", " "], "priceLevel": "PRICE_LEVEL_MODERATE",
                   "isOpen": true, "types": ["cafe", "restaurant"],
                   "reviews": [["text": "Great menu and live music"]]]]
    }

    private func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativePartyURLProtocolStub.self]
        return URLSession(configuration: configuration)
    }

    func testSparseCanonicalVenueOnlyBindsCheckInAtCanonicalBoundary() throws {
        let canonical = try XCTUnwrap(NativeTabContentStore.canonicalVenue(from: sparseVenue))
        let display = try XCTUnwrap(NativeTabContentStore.venue(from: sparseVenue))
        XCTAssertEqual(canonical.checkInVenueID, "internal-venue")
        XCTAssertNil(display.checkInVenueID)
        var unbound = canonical
        unbound.checkInVenueID = nil
        XCTAssertEqual(unbound, display)
        XCTAssertNil(canonical.googlePlaceID)
        XCTAssertNil(canonical.richDetails)
        XCTAssertNil(canonical.rating)
        XCTAssertNil(canonical.crowd)
        XCTAssertNil(canonical.verifiedPatchId)
        XCTAssertNil(canonical.imageUrl)
        XCTAssertFalse(NativeDiscoverCardControl.isControlled(venue: canonical))
    }

    func testVenueIsBytspotControlledOnlyWhenTheAPISaysSo() throws {
        XCTAssertEqual(try XCTUnwrap(NativeTabContentStore.canonicalVenue(from: sparseVenue)).control, .listed)
        for (raw, expected) in [("bytspot", NativeVenueControl.bytspot), (" Bytspot ", .bytspot), ("listed", .listed), ("vendor", .listed), ("", .listed)] {
            var row = sparseVenue
            row["control"] = raw
            let venue = try XCTUnwrap(NativeTabContentStore.canonicalVenue(from: row))
            XCTAssertEqual(venue.control, expected, raw)
            XCTAssertEqual(venue.withDistance("0.2 mi").control, expected, raw)
        }
        var row = sparseVenue
        row["control"] = 1
        XCTAssertEqual(try XCTUnwrap(NativeTabContentStore.canonicalVenue(from: row)).control, .listed)
    }

    func testCanonicalCheckInNeverUsesAliasesOrMalformedDisplayIDs() throws {
        for id in ["", " internal-venue", "internal-venue ", "internal venue", "internal\nvenue"] {
            var row = sparseVenue
            row["id"] = id
            let venue = try XCTUnwrap(NativeTabContentStore.canonicalVenue(from: row))
            XCTAssertNil(venue.checkInVenueID, id)
        }
        var row = sparseVenue
        row.removeValue(forKey: "id")
        row["slug"] = "display-slug"
        row["googlePlaceId"] = placeID
        row["checkInVenueID"] = "untrusted-alias"
        let venue = try XCTUnwrap(NativeTabContentStore.canonicalVenue(from: row))
        XCTAssertEqual(venue.id, "display-slug")
        XCTAssertEqual(venue.googlePlaceID, placeID)
        XCTAssertNil(venue.checkInVenueID)
    }

    func testGooglePlaceIDIsExactAndNeverDerivedFromDisplayIdentity() throws {
        var row = sparseVenue
        row["googlePlaceId"] = placeID
        XCTAssertEqual(try XCTUnwrap(NativeTabContentStore.venue(from: row)).googlePlaceID, placeID)
        XCTAssertEqual(NativeVenueDetailsDTO.exactGooglePlaceID(placeID), placeID)
        let invalid: [Any] = ["", " \(placeID)", "\(placeID) ", "\(placeID)\n", "places/\(placeID)",
                              "\(placeID)?other=1", "ChIJé", 42, NSNull()]
        for value in invalid {
            row["googlePlaceId"] = value
            XCTAssertNil(NativeVenueDetailsDTO.exactGooglePlaceID(value))
            XCTAssertNil(try XCTUnwrap(NativeTabContentStore.venue(from: row)).googlePlaceID)
        }
        row.removeValue(forKey: "googlePlaceId")
        row["id"] = placeID
        row["placeId"] = placeID
        row["googlePlaceID"] = placeID
        XCTAssertNil(try XCTUnwrap(NativeTabContentStore.venue(from: row)).googlePlaceID)
    }

    func testExplicitVenueFactsDecodeAndSurviveWithDistance() throws {
        var row = sparseVenue.merging(suppliedFacts) { _, supplied in supplied }
        row["googlePlaceId"] = placeID
        row["imageUrl"] = "https://venue.example/hero.jpg"
        row["rating"] = 4.7
        row["crowd"] = ["level": 2, "label": "Typical", "source": "typical", "waitMins": 5]
        let original = try XCTUnwrap(NativeTabContentStore.canonicalVenue(from: row))
        let details = try XCTUnwrap(original.richDetails)
        XCTAssertEqual(details.source, .venue)
        XCTAssertEqual(details.description, "A quiet courtyard.")
        XCTAssertEqual(details.photoURLs?.map(\.absoluteString), ["https://venue.example/photo.jpg"])
        XCTAssertEqual(details.vibeVideoURL?.absoluteString, "https://venue.example/vibe.mp4")
        XCTAssertEqual(details.phone, "+1 (404) 555-0100")
        XCTAssertEqual(details.phoneURL?.absoluteString, "tel:+14045550100")
        XCTAssertEqual(details.menuURL?.absoluteString, "https://venue.example/menu")
        XCTAssertEqual(details.websiteURL?.absoluteString, "https://venue.example/")
        XCTAssertEqual(details.hours, ["Monday: 9–5"])
        XCTAssertEqual(details.amenities, ["Courtyard"])
        XCTAssertEqual(details.accessibility, ["Step-free entry"])
        XCTAssertEqual(details.rules, ["No smoking"])
        XCTAssertEqual(details.cancellationPolicy, "Contact the venue.")
        XCTAssertEqual(details.price, "$12")
        XCTAssertEqual(details.vendorName, "Courtyard operator")
        let moved = original.withDistance("1.2 mi")
        XCTAssertEqual(moved.distance, "1.2 mi")
        XCTAssertEqual(moved.checkInVenueID, original.checkInVenueID)
        XCTAssertEqual(moved.googlePlaceID, placeID)
        XCTAssertEqual(moved.richDetails, details)
        XCTAssertEqual(moved.withDistance(original.distance), original, "Distance must be the only changed field")
        XCTAssertFalse(NativeDiscoverCardControl.isControlled(venue: moved), "Supplied menu/vendor facts do not grant control")
    }

    func testEmptyNullAndMalformedOptionalFactsRemainAbsent() {
        XCTAssertNil(NativeVenueDetailsDTO.venueDetails(from: [:]))
        let empty: [String: Any] = ["description": " \n", "photoUrls": [], "vibeVideoUrl": NSNull(),
                                   "phone": 123, "menuUrl": "", "websiteUrl": NSNull(),
                                   "openingHours": [" "], "amenities": [""], "accessibility": NSNull(),
                                   "rules": [42], "cancellationPolicy": false, "entryPrice": NSNull(),
                                   "vendorName": " "]
        XCTAssertNil(NativeVenueDetailsDTO.venueDetails(from: empty))
        XCTAssertNil(NativeVenueDetailsDTO.placeDetails(from: ["place": ["placeId": placeID]], googlePlaceID: placeID))
    }

    func testActualPlacesDetailsPayloadDecodesPlainAndTRPCEnvelopes() throws {
        let payloads: [Any] = [placePayload, ["result": ["data": placePayload]],
                               ["result": ["data": ["json": placePayload]]]]
        for payload in payloads {
            let details = try XCTUnwrap(NativeVenueDetailsDTO.placeDetails(from: payload, googlePlaceID: placeID))
            XCTAssertEqual(details.source, .googlePlaces(placeID: placeID))
            XCTAssertEqual(details.description, "Coffee in a courtyard.")
            XCTAssertEqual(details.photoURLs?.map(\.absoluteString), ["https://places.example/photo.jpg"])
            XCTAssertEqual(details.websiteURL?.absoluteString, "https://venue.example/")
            XCTAssertEqual(details.phoneURL?.absoluteString, "tel:+14045550100")
            XCTAssertEqual(details.hours, ["Monday: 9–5"])
            XCTAssertEqual(details.price, "Moderate")
            XCTAssertNil(details.menuURL)
            XCTAssertNil(details.vibeVideoURL)
            XCTAssertNil(details.amenities)
            XCTAssertNil(details.accessibility)
            XCTAssertNil(details.rules)
            XCTAssertNil(details.vendorName)
            XCTAssertNil(details.cancellationPolicy)
        }
    }

    func testPlacesDetailsRejectsMissingMalformedAndMismatchedIdentity() throws {
        let place = try XCTUnwrap(placePayload["place"] as? [String: Any])
        let invalid: [Any] = [NSNull(), [], [:], ["place": NSNull()], ["place": []], place,
                              ["place": ["editorialSummary": "No ID"]],
                              ["place": ["id": placeID, "editorialSummary": "Wrong ID field"]]]
        for payload in invalid {
            XCTAssertNil(NativeVenueDetailsDTO.placeDetails(from: payload, googlePlaceID: placeID))
        }
        for id in ["ChIJ_other", placeID.lowercased(), " \(placeID)", "\(placeID) "] {
            var mismatched = place
            mismatched["placeId"] = id
            XCTAssertNil(NativeVenueDetailsDTO.placeDetails(from: ["place": mismatched], googlePlaceID: placeID))
        }
        var malformed = place
        malformed["placeId"] = "bad/id"
        XCTAssertNil(NativeVenueDetailsDTO.placeDetails(from: ["place": malformed], googlePlaceID: "bad/id"))
    }

    func testHTTPSValidationRejectsUnsafeLinksAcrossAllRichMediaFields() throws {
        let unsafe = ["http://venue.example/menu", "javascript:alert(1)", "data:text/plain,menu",
                      "file:///menu", "//venue.example/menu", "/menu", "https:///",
                      "https://visitor@venue.example/menu", "https://venue.example/a b",
                      "https://venue.example/a\nb", "https://venue.example/%0Amenu",
                      "https://venue.example/%00menu", "https://venue.example/%5Cmenu"]
        XCTAssertNil(NativeVenueDetailsDTO.safeHTTPSURL(nil))
        XCTAssertEqual(NativeVenueDetailsDTO.safeHTTPSURL("  https://venue.example/menu  ")?.absoluteString,
                       "https://venue.example/menu")
        for raw in unsafe {
            XCTAssertNil(NativeVenueDetailsDTO.safeHTTPSURL(raw), raw)
            let details = try XCTUnwrap(NativeVenueDetailsDTO.venueDetails(from:
                ["description": "Retained", "photoUrls": [raw], "vibeVideoUrl": raw,
                 "menuUrl": raw, "websiteUrl": raw]))
            XCTAssertNil(details.photoURLs, raw)
            XCTAssertNil(details.vibeVideoURL, raw)
            XCTAssertNil(details.menuURL, raw)
            XCTAssertNil(details.websiteURL, raw)
            let place = try XCTUnwrap(NativeVenueDetailsDTO.placeDetails(from:
                ["place": ["placeId": placeID, "editorialSummary": "Retained", "photoUrls": [raw], "websiteUri": raw]],
                googlePlaceID: placeID))
            XCTAssertNil(place.photoURLs, raw)
            XCTAssertNil(place.websiteURL, raw)
        }
        let mixed = try XCTUnwrap(NativeVenueDetailsDTO.venueDetails(from:
            ["photoUrls": ["http://venue.example/no.jpg", "https://venue.example/yes.jpg"]]))
        XCTAssertEqual(mixed.photoURLs?.map(\.absoluteString), ["https://venue.example/yes.jpg"])
    }

    func testPhoneValidationRejectsDialCommandsExtensionsAndURLs() {
        XCTAssertNil(NativeVenueDetailsDTO.safePhoneURL(nil))
        XCTAssertEqual(NativeVenueDetailsDTO.safePhoneURL(" (404) 555-0100 ")?.absoluteString, "tel:4045550100")
        XCTAssertEqual(NativeVenueDetailsDTO.safePhoneURL("+1 404.555.0100")?.absoluteString, "tel:+14045550100")
        for raw in ["", "123456", "1234567890123456", "tel:+14045550100", "+14045550100;123",
                    "+14045550100,123", "+14045550100 ext 2", "*1234567#", "++14045550100",
                    "1404+5550100", "404\n5550100", "https://venue.example/call"] {
            XCTAssertNil(NativeVenueDetailsDTO.safePhoneURL(raw), raw)
            XCTAssertNil(NativeVenueDetailsDTO.venueDetails(from: ["phone": raw]), raw)
            XCTAssertNil(NativeVenueDetailsDTO.placeDetails(from: ["place": ["placeId": placeID, "phone": raw]],
                                                            googlePlaceID: placeID), raw)
        }
    }

    func testCategoryReviewsAndWebsiteNeverInferMenuVideoOrBookingAuthority() throws {
        let row = sparseVenue.merging(["websiteUrl": "https://venue.example/menu", "entryPrice": "$12",
                                       "isOpen": true, "capability": "book", "vendorName": "Operator",
                                       "bookingUrl": "https://venue.example/book", "videoUrl": "https://venue.example/video.mp4"]) { _, value in value }
        let venue = try XCTUnwrap(NativeTabContentStore.venue(from: row))
        let details = try XCTUnwrap(venue.richDetails)
        XCTAssertNil(details.menuURL)
        XCTAssertNil(details.vibeVideoURL)
        XCTAssertNil(details.amenities)
        XCTAssertNil(venue.checkInVenueID)
        XCTAssertNil(venue.verifiedPatchId)
        XCTAssertNil(venue.crowd)
        XCTAssertFalse(NativeDiscoverCardControl.isControlled(venue: venue))
        let action = try XCTUnwrap(NativeVenueDetailContract.actions.first { $0.id == "getTickets" })
        XCTAssertEqual(NativeVenueDetailPresentation.actionTitle(for: action, venue: venue), "Details")
        let inferenceOnly: [String: Any] = ["placeId": placeID, "isOpen": true, "types": ["restaurant"],
                                           "reviews": [["text": "Menu, video and bookable tables"]],
                                           "menuUrl": "https://venue.example/menu", "vibeVideoUrl": "https://venue.example/vibe.mp4",
                                           "vendorName": "Not a Places authority", "capability": "book"]
        XCTAssertNil(NativeVenueDetailsDTO.placeDetails(from: ["place": inferenceOnly], googlePlaceID: placeID))
    }

    func testDetailsAPIRequestsOnlyExactPlaceIDAndRejectsMismatchedResponse() async throws {
        let session = stubSession()
        defer { session.invalidateAndCancel(); NativePartyURLProtocolStub.handler = nil }
        let api = NativeVenueDetailsAPI(client: BytspotAPIClient(baseURL: try XCTUnwrap(URL(string: "https://party.test")), urlSession: session))
        let expectedID = placeID
        let payload = placePayload
        NativePartyURLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/trpc/places.details")
            let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.queryItems?.map(\.name), ["input"])
            let input = try XCTUnwrap(components.queryItems?.first?.value)
            let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: String])
            XCTAssertEqual(decoded, ["placeId": expectedID])
            XCTAssertNil(NativePartyURLProtocolStub.bodyData(for: request))
            return (200, try JSONSerialization.data(withJSONObject: ["result": ["data": ["json": payload]]]))
        }
        let result = try await api.details(googlePlaceID: placeID)
        XCTAssertEqual(result?.source, .googlePlaces(placeID: placeID))
        XCTAssertEqual(result?.description, "Coffee in a courtyard.")
        NativePartyURLProtocolStub.handler = { _ in
            (200, try JSONSerialization.data(withJSONObject:
                ["result": ["data": ["place": ["placeId": "ChIJ_other", "editorialSummary": "Wrong venue"]]]]))
        }
        let mismatched = try await api.details(googlePlaceID: placeID)
        XCTAssertNil(mismatched)
    }

    func testEnrichmentPreservesIdentityPrimaryMediaCoordinatesAndAuthority() async throws {
        let session = stubSession()
        defer { session.invalidateAndCancel(); NativePartyURLProtocolStub.handler = nil }
        let api = NativeVenueDetailsAPI(client: BytspotAPIClient(baseURL: try XCTUnwrap(URL(string: "https://party.test")), urlSession: session))
        let payload = placePayload
        NativePartyURLProtocolStub.handler = { _ in (200, try JSONSerialization.data(withJSONObject: payload)) }
        var row = sparseVenue
        row["googlePlaceId"] = placeID
        row["imageUrl"] = "https://venue.example/primary.jpg"
        let original = try XCTUnwrap(NativeTabContentStore.venue(from: row))
        var enriched = try await api.enrich(original)
        XCTAssertEqual(enriched.richDetails?.source, .googlePlaces(placeID: placeID))
        XCTAssertEqual(enriched.withDistance("2 mi").richDetails, enriched.richDetails)
        XCTAssertNil(enriched.checkInVenueID)
        XCTAssertFalse(NativeDiscoverCardControl.isControlled(venue: enriched))
        enriched.richDetails = nil
        XCTAssertEqual(enriched, original, "Enrichment may change only richDetails")
    }

    func testInvalidIDsNeverRequestAndEnrichmentPreservesExistingVenueFacts() async throws {
        let session = stubSession()
        defer { session.invalidateAndCancel(); NativePartyURLProtocolStub.handler = nil }
        let api = NativeVenueDetailsAPI(client: BytspotAPIClient(baseURL: try XCTUnwrap(URL(string: "https://party.test")), urlSession: session))
        NativePartyURLProtocolStub.handler = { _ in
            XCTFail("No provider request is allowed for absent/invalid identity")
            throw URLError(.badServerResponse)
        }
        for id in ["", " \(placeID)", "\(placeID) ", "places/\(placeID)"] {
            let result = try await api.details(googlePlaceID: id)
            XCTAssertNil(result)
        }
        var row = sparseVenue
        row["id"] = placeID // A plausible display ID is still not a source binding.
        let unbound = try XCTUnwrap(NativeTabContentStore.venue(from: row))
        let unchanged = try await api.enrich(unbound)
        XCTAssertEqual(unchanged, unbound)
        row["googlePlaceId"] = placeID
        row["entryPrice"] = "$12" // Pricing must not block missing phone/hours enrichment.
        let supplied = try XCTUnwrap(NativeTabContentStore.canonicalVenue(from: row))
        let payload = placePayload
        NativePartyURLProtocolStub.handler = { _ in (200, try JSONSerialization.data(withJSONObject: payload)) }
        let preserved = try await api.enrich(supplied)
        XCTAssertEqual(preserved.checkInVenueID, supplied.checkInVenueID)
        XCTAssertEqual(preserved.richDetails?.price, "$12")
        XCTAssertEqual(preserved.richDetails?.phone, "+1 (404) 555-0100")
        XCTAssertEqual(preserved.richDetails?.source, .venue)
        XCTAssertEqual(preserved.richDetails?.supplementarySource, .googlePlaces(placeID: placeID))
        XCTAssertEqual(preserved.richDetails?.hasGoogleFacts, true)
    }
}

@MainActor
final class NativeSceneLifecycleTests: XCTestCase {
    func testInitialPhaseUsesOnlyTheAttachedScenesActivationState() {
        XCTAssertEqual(NativeSceneLifecycle().phase, .background)
        XCTAssertEqual(NativeSceneLifecycle(activationState: .unattached).phase, .background)
        XCTAssertEqual(NativeSceneLifecycle(activationState: .background).phase, .background)
        XCTAssertEqual(NativeSceneLifecycle(activationState: .foregroundInactive).phase, .inactive)
        XCTAssertEqual(NativeSceneLifecycle(activationState: .foregroundActive).phase, .active)
    }

    func testDelegateTransitionsHidePrivateContentBeforeBackgroundAndOnDisconnect() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first)
        let delegate = BytspotSceneDelegate()
        let lifecycle = delegate.lifecycle
        XCTAssertEqual(lifecycle.phase, .background)
        delegate.sceneWillEnterForeground(scene)
        XCTAssertEqual(lifecycle.phase, .inactive)
        delegate.sceneDidBecomeActive(scene)
        XCTAssertEqual(lifecycle.phase, .active)
        delegate.sceneWillResignActive(scene)
        XCTAssertEqual(lifecycle.phase, .inactive)
        delegate.sceneDidEnterBackground(scene)
        XCTAssertEqual(lifecycle.phase, .background)
        delegate.sceneWillEnterForeground(scene)
        XCTAssertEqual(lifecycle.phase, .inactive)
        delegate.sceneDidBecomeActive(scene)
        XCTAssertEqual(lifecycle.phase, .active)
        delegate.sceneDidDisconnect(scene)
        XCTAssertEqual(lifecycle.phase, .background)
        XCTAssertTrue(delegate.lifecycle === lifecycle, "Lifecycle events must not replace the root's observed identity.")
        XCTAssertNil(delegate.window, "Lifecycle updates must not create or replace a hosting window.")
    }

    func testActivityInOneSceneDoesNotActivateAnotherScene() {
        let first = NativeSceneLifecycle()
        let second = NativeSceneLifecycle()
        first.update(.active)
        XCTAssertEqual(first.phase, .active)
        XCTAssertEqual(second.phase, .background)
        second.update(.inactive)
        XCTAssertEqual(first.phase, .active)
        first.update(.background)
        XCTAssertEqual(second.phase, .inactive)
    }

    func testDuplicateCallbacksDoNotRepublishPhase() {
        let lifecycle = NativeSceneLifecycle()
        var observed: [ScenePhase] = []
        let observation = lifecycle.$phase.sink { observed.append($0) }
        lifecycle.update(.background)
        lifecycle.update(.inactive)
        lifecycle.update(.inactive)
        lifecycle.update(.active)
        lifecycle.update(.active)
        lifecycle.update(.inactive)
        lifecycle.update(.background)
        XCTAssertEqual(observed, [.background, .inactive, .active, .inactive, .background])
        observation.cancel()
    }
}

/// Every way the app can be opened. iOS 27 moved cold-start arrivals from
/// `launchOptions` to `UIScene.ConnectionOptions`; these pin each entry point
/// so the migration cannot silently drop a Party link, a universal link or a
/// notification tap.
@MainActor
final class NativeLaunchRoutingTests: XCTestCase {
    private var restoreSignIn: ((URL) -> Bool)!

    override func setUp() {
        super.setUp()
        restoreSignIn = NativeLaunchRouting.handleExternalSignIn
        // No Google client is configured under test; claim nothing by default.
        NativeLaunchRouting.handleExternalSignIn = { _ in false }
        _ = NativeIncomingURLCenter.drain()
    }

    override func tearDown() {
        NativeLaunchRouting.handleExternalSignIn = restoreSignIn
        _ = NativeIncomingURLCenter.drain()
        super.tearDown()
    }

    private func url(_ value: String) -> URL { URL(string: value)! }

    private func activity(_ value: String) -> NSUserActivity {
        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = url(value)
        return activity
    }

    func testWarmDeepLinkPublishesAsDeepLink() {
        NativeLaunchRouting.publish(openedURLs: [url("bytspot://party/abc")])
        let drained = NativeIncomingURLCenter.drain()
        XCTAssertEqual(drained.count, 1)
        XCTAssertEqual(drained.first?.0.absoluteString, "bytspot://party/abc")
        XCTAssertEqual(drained.first?.1, .deepLink)
    }

    func testWarmUniversalLinkPublishesAsUniversalLink() {
        NativeLaunchRouting.publish(userActivities: [activity("https://bytspot.app/p/GREEN-1")])
        let drained = NativeIncomingURLCenter.drain()
        XCTAssertEqual(drained.count, 1)
        XCTAssertEqual(drained.first?.1, .universalLink)
    }

    func testVibeMatchWithNoPlaceOpensDiscoverAndDoesNotRunAnAction() {
        NativeLaunchRouting.publish(notificationPayload: ["type": "vibe.match"], notificationAction: NativePushActions.directions)
        XCTAssertTrue(NativeIncomingURLCenter.drain().isEmpty)
        NativeLaunchRouting.publish(notificationPayload: ["type": "vibe.match", "url": "https://bytspot.app/party/p_9"])
        let drained = NativeIncomingURLCenter.drain()
        XCTAssertEqual(drained.first?.0.absoluteString, "https://bytspot.app/party/p_9")
        XCTAssertEqual(drained.first?.1, .universalLink)
    }

    func testNotificationTapPublishesItsRoute() {
        NativeLaunchRouting.publish(notificationPayload: ["deepLink": "bytspot://party/xyz"])
        let drained = NativeIncomingURLCenter.drain()
        XCTAssertEqual(drained.count, 1)
        XCTAssertEqual(drained.first?.1, .deepLink)
    }

    /// The push URL policy still gates notification routes after the migration.
    func testNotificationTapToAForeignHostPublishesNothing() {
        NativeLaunchRouting.publish(notificationPayload: ["deepLink": "https://evil.example.com/party/1"])
        XCTAssertTrue(NativeIncomingURLCenter.drain().isEmpty)
    }

    /// A Google Sign-In callback is consumed by the SDK and must never be
    /// mistaken for a route.
    func testSignInCallbackIsConsumedAndNeverPublished() {
        var handed: URL?
        NativeLaunchRouting.handleExternalSignIn = { handed = $0; return true }
        NativeLaunchRouting.publish(openedURLs: [url("com.googleusercontent.apps.123:/oauth2redirect")])
        XCTAssertEqual(handed?.scheme, "com.googleusercontent.apps.123")
        XCTAssertTrue(NativeIncomingURLCenter.drain().isEmpty)
    }

    /// Cold start can deliver more than one kind of arrival at once.
    func testColdStartPublishesEveryArrivalItWasGiven() {
        NativeLaunchRouting.publish(openedURLs: [url("bytspot://map")],
                                    userActivities: [activity("https://bytspot.app/v/ponce-city-market")],
                                    notificationPayload: ["deepLink": "bytspot://discover"])
        let drained = NativeIncomingURLCenter.drain()
        XCTAssertEqual(drained.count, 3)
        XCTAssertEqual(drained.map(\.1), [.deepLink, .universalLink, .deepLink])
    }

    func testActivityWithoutAWebPageURLIsIgnored() {
        NativeLaunchRouting.publish(userActivities: [NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)])
        XCTAssertTrue(NativeIncomingURLCenter.drain().isEmpty)
    }

    /// Nothing is published when nothing arrived, so an ordinary launch does
    /// not navigate away from Home.
    func testAnOrdinaryLaunchPublishesNothing() {
        NativeLaunchRouting.publish()
        XCTAssertTrue(NativeIncomingURLCenter.drain().isEmpty)
    }
}

final class NativeDiscoverSwipePolicyTests: XCTestCase {
    func testSwipeLeftPastThresholdAdvances() {
        XCTAssertEqual(NativeDiscoverSwipePolicy.outcome(translation: -120, velocity: 0, canAdvance: true), .advance)
    }

    func testSwipeLeftOnLastCardSettles() {
        XCTAssertEqual(NativeDiscoverSwipePolicy.outcome(translation: -200, velocity: -900, canAdvance: false), .settle)
    }

    func testSwipeRightAlwaysOpensDetailsAndNeverGoesBack() {
        XCTAssertEqual(NativeDiscoverSwipePolicy.outcome(translation: 120, velocity: 0, canAdvance: true), .openDetails)
        XCTAssertEqual(NativeDiscoverSwipePolicy.outcome(translation: 120, velocity: 0, canAdvance: false), .openDetails)
    }

    func testShortSlowDragSettles() {
        XCTAssertEqual(NativeDiscoverSwipePolicy.outcome(translation: -40, velocity: -50, canAdvance: true), .settle)
        XCTAssertEqual(NativeDiscoverSwipePolicy.outcome(translation: 40, velocity: 50, canAdvance: true), .settle)
    }

    func testFlickCountsEvenWhenShort() {
        XCTAssertEqual(NativeDiscoverSwipePolicy.outcome(translation: -30, velocity: -600, canAdvance: true), .advance)
        XCTAssertEqual(NativeDiscoverSwipePolicy.outcome(translation: 30, velocity: 600, canAdvance: true), .openDetails)
    }

    func testOnlyClearlySidewaysMotionStartsTheSwipe() {
        XCTAssertTrue(NativeDiscoverSwipePolicy.isHorizontal(CGPoint(x: 300, y: 40)))
        XCTAssertFalse(NativeDiscoverSwipePolicy.isHorizontal(CGPoint(x: 40, y: 300)))
        XCTAssertFalse(NativeDiscoverSwipePolicy.isHorizontal(CGPoint(x: 100, y: 95)))
    }
}

final class NativeMapReportsTests: XCTestCase {
    private func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private func report(id: String = "r1", kind: String = "police", status: String = "unconfirmed", lat: Double = 33.7810, lng: Double = -84.3880,
                        created: Date = Date().addingTimeInterval(-4 * 60), expires: Date = Date().addingTimeInterval(26 * 60),
                        mine: Bool? = nil, myVote: String? = nil) -> NativeMapReport {
        NativeMapReport(id: id, kind: kind, lat: lat, lng: lng, venueId: nil, venueName: nil, status: status, agreeCount: 1, goneCount: 0,
                        createdAt: iso(created), expiresAt: iso(expires), mine: mine, myVote: myVote)
    }

    func testStreamLinesDecodeIntoChanges() {
        let snapshot = #"data: {"type":"snapshot","reports":[{"id":"r1","kind":"police","lat":33.78,"lng":-84.38,"venueId":null,"venueName":null,"status":"unconfirmed","agreeCount":1,"goneCount":0,"createdAt":"2026-10-11T22:00:00.000Z","expiresAt":"2026-10-11T22:30:00.000Z"}]}"#
        guard case .snapshot(let reports)? = NativeMapReportChange.decode(line: snapshot) else { return XCTFail("snapshot") }
        XCTAssertEqual(reports.map(\.id), ["r1"])
        XCTAssertNotNil(reports[0].createdDate, "fractional ISO dates parse")

        let upsert = #"data: {"type":"upsert","report":{"id":"r2","kind":"incident","lat":33.78,"lng":-84.38,"venueId":null,"venueName":null,"status":"confirmed","agreeCount":2,"goneCount":0,"createdAt":"2026-10-11T22:00:00Z","expiresAt":"2026-10-11T22:30:00Z"}}"#
        guard case .upsert(let updated)? = NativeMapReportChange.decode(line: upsert) else { return XCTFail("upsert") }
        XCTAssertTrue(updated.isConfirmed)
        XCTAssertNotNil(updated.createdDate, "whole-second ISO dates parse too")

        XCTAssertEqual(NativeMapReportChange.decode(line: #"data: {"type":"remove","id":"r1","lat":33.78,"lng":-84.38}"#), .remove("r1"))
        XCTAssertNil(NativeMapReportChange.decode(line: ": ping"))
        XCTAssertNil(NativeMapReportChange.decode(line: "data: not json"))
        XCTAssertNil(NativeMapReportChange.decode(line: #"data: {"type":"other"}"#))
    }

    func testStreamChangesKeepTheMembersOwnFields() {
        let listed = [report(id: "r1", mine: true), report(id: "r2", myVote: "still")]
        let confirmed = NativeMapReportChange.upsert(report(id: "r2", status: "confirmed")).applied(to: listed)
        XCTAssertEqual(confirmed.map(\.id), ["r1", "r2"])
        XCTAssertEqual(confirmed[1].myVote, "still")
        XCTAssertTrue(confirmed[1].isConfirmed)
        XCTAssertEqual(NativeMapReportChange.upsert(report(id: "r3")).applied(to: listed).first?.id, "r3", "a new report goes first")
        XCTAssertEqual(NativeMapReportChange.remove("r1").applied(to: listed).map(\.id), ["r2"])
        XCTAssertEqual(NativeMapReportChange.snapshot([report(id: "r1")]).applied(to: listed).first?.mine, true)
    }

    func testRequestsMatchTheServer() {
        let submit = NativeMapReportsAPI.submitInput(kind: "police", latitude: 33.78, longitude: -84.38, clientReportID: "ABCDEF12-3456")
        XCTAssertEqual(submit["kind"] as? String, "police")
        XCTAssertEqual(submit["lat"] as? Double, 33.78)
        XCTAssertEqual(submit["lng"] as? Double, -84.38)
        XCTAssertEqual(submit["clientReportId"] as? String, "ABCDEF12-3456")
        XCTAssertEqual(NativeMapReportsAPI.voteInput(reportID: "r1", stillThere: true)["vote"] as? String, "still")
        XCTAssertEqual(NativeMapReportsAPI.voteInput(reportID: "r1", stillThere: false)["vote"] as? String, "gone")
        XCTAssertEqual(NativeMapReportsAPI.listInput(latitude: 1, longitude: 2)["radiusMiles"] as? Double, 1.0)
        let stream = NativeMapReportsAPI.streamPath(latitude: 33.78, longitude: -84.38)
        XCTAssertTrue(stream.hasPrefix("/map/reports/stream?"))
        XCTAssertTrue(stream.contains("lat=33.78"))
        XCTAssertTrue(stream.contains("lng=-84.38"))
    }

    func testRefusalsShowWhatToFix() {
        func refused(_ status: Int, _ message: String) -> Error {
            BytspotAPIClient.APIError.server(status: status, body: #"{"error":{"message":"\#(message)","code":-32003,"data":{"code":"FORBIDDEN","httpStatus":\#(status)}}}"#)
        }
        XCTAssertEqual(NativeMapReportsAPI.message(for: refused(403, "Confirm your email to report on the Map.")), "Confirm your email to report on the Map.")
        XCTAssertEqual(NativeMapReportsAPI.message(for: refused(400, "You can't vote on your own report.")), "You can't vote on your own report.")
        XCTAssertEqual(NativeMapReportsAPI.message(for: refused(429, "Rate limit exceeded for map-report. Try again later.")), NativeMapReportsAPI.tooManyMessage)
        XCTAssertEqual(NativeMapReportsAPI.message(for: refused(404, "That report has expired.")), NativeMapReportsAPI.expiredMessage)
        XCTAssertEqual(NativeMapReportsAPI.message(for: refused(500, "boom")), NativeMapReportsAPI.offlineMessage)
        XCTAssertEqual(NativeMapReportsAPI.message(for: URLError(.notConnectedToInternet)), NativeMapReportsAPI.offlineMessage)
    }

    func testServerReportsBecomeMapReports() throws {
        let origin = CLLocationCoordinate2D(latitude: 33.7810, longitude: -84.3880)
        // Fixed clock: the report is created 4 minutes before `now`. Reading
        // minutes from the live clock drifts to 3 on a slow test Mac.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let live = try XCTUnwrap(NativeCommunityReport.live(report(lat: 33.7955, created: now.addingTimeInterval(-4 * 60), expires: now.addingTimeInterval(26 * 60), mine: true), from: origin, now: now))
        XCTAssertEqual(live.category, .police)
        XCTAssertEqual(live.title, "Police reported")
        XCTAssertEqual(live.distance, "1.0 mi")
        XCTAssertEqual(live.minutesAgo, 4)
        XCTAssertFalse(live.isConfirmed)
        XCTAssertEqual(live.statusLabel, "Unconfirmed")
        XCTAssertTrue(live.isMine)
        XCTAssertNil(NativeCommunityReport.live(report(expires: Date().addingTimeInterval(-1)), from: origin), "expired")
        XCTAssertNil(NativeCommunityReport.live(report(kind: "long_line"), from: origin), "a kind the Map doesn't show")

        let pin = try XCTUnwrap(NativeMapReportPin(live))
        XCTAssertEqual(pin.id, "r1")
        XCTAssertEqual(pin.accessibilityLabel, "Police / Speed Trap reported, unconfirmed")
        XCTAssertNil(NativeMapReportPin(NativeCommunityReport.samples[0]), "samples have no place on the real map")
    }

    func testReportsShareWithTheirAreaAndLink() throws {
        let json = #"{"id":"r1","kind":"police","lat":33.78,"lng":-84.38,"venueId":null,"venueName":null,"status":"confirmed","agreeCount":2,"goneCount":0,"createdAt":"2026-10-11T22:00:00Z","expiresAt":"2099-10-11T22:30:00Z","area":"Midtown","shareUrl":"https://api.bytspot.app/alert/r1"}"#
        let decoded = try JSONDecoder().decode(NativeMapReport.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.area, "Midtown")
        XCTAssertEqual(decoded.shareURL?.absoluteString, "https://api.bytspot.app/alert/r1")
        let live = try XCTUnwrap(NativeCommunityReport.live(decoded, from: nil))
        XCTAssertEqual(live.shareText, "Midtown: Police reported")
        XCTAssertEqual(live.shareURL, decoded.shareURL)

        var outside = report()
        outside.shareUrl = "http://example.com/alert/r1"
        XCTAssertNil(outside.shareURL, "only an https link is shared")
        XCTAssertEqual(NativeCommunityReport.live(outside, from: nil)?.shareText, "Police reported", "no area, title alone")
    }

    func testStandingDecodesTheBadge() throws {
        XCTAssertEqual(NativeMapReportsAPI.standingPath, "/trpc/mapReports.standing")
        let top = try JSONDecoder().decode(NativeMapReportStanding.self, from: Data(#"{"confirmedThisWeek":4,"badge":"Top Midtown reporter"}"#.utf8))
        XCTAssertEqual(top, NativeMapReportStanding(confirmedThisWeek: 4, badge: "Top Midtown reporter"))
        XCTAssertNil(try JSONDecoder().decode(NativeMapReportStanding.self, from: Data(#"{"confirmedThisWeek":0,"badge":null}"#.utf8)).badge)
    }

    func testVenueCrowdReportsAreAboutTheVenueAndAskOnlyOnce() throws {
        func venueReport(_ id: String, kind: String, venueId: String?, minutesAgo: Double, mine: Bool? = nil, myVote: String? = nil,
                         status: String = "unconfirmed", expires: Date = Date().addingTimeInterval(20 * 60)) -> NativeMapReport {
            NativeMapReport(id: id, kind: kind, lat: 33.78, lng: -84.38, venueId: venueId, venueName: "Real Bar", status: status,
                            agreeCount: 2, goneCount: 0, createdAt: iso(Date().addingTimeInterval(-minutesAgo * 60)), expiresAt: iso(expires),
                            mine: mine, myVote: myVote)
        }
        let listed = [
            venueReport("old", kind: "long_line", venueId: "v1", minutesAgo: 20),
            venueReport("new", kind: "packed", venueId: "v1", minutesAgo: 3, status: "confirmed"),
            venueReport("other", kind: "packed", venueId: "v2", minutesAgo: 1),
            venueReport("road", kind: "police", venueId: nil, minutesAgo: 1),
            venueReport("ended", kind: "packed", venueId: "v1", minutesAgo: 1, expires: Date().addingTimeInterval(-1)),
        ]
        XCTAssertEqual(NativeVenueCrowdReports.active(listed, venueID: "v1").map(\.id), ["new", "old"])
        let shown = try XCTUnwrap(NativeVenueCrowdReports.active(listed, venueID: "v1").first)
        XCTAssertEqual(NativeVenueCrowdReports.status(shown), "Confirmed by 2 guests · 3m ago")
        XCTAssertEqual(NativeVenueCrowdReportKind(rawValue: shown.kind)?.question, "Still packed?")
        XCTAssertTrue(NativeVenueCrowdReports.shouldAsk(shown))
        XCTAssertFalse(NativeVenueCrowdReports.shouldAsk(venueReport("m", kind: "packed", venueId: "v1", minutesAgo: 1, mine: true)), "never about my own report")
        XCTAssertFalse(NativeVenueCrowdReports.shouldAsk(venueReport("a", kind: "packed", venueId: "v1", minutesAgo: 1, myVote: "gone")), "never twice")
        XCTAssertEqual(NativeVenueCrowdReportKind.allCases.map(\.rawValue), ["packed", "long_line"])

        let submit = NativeMapReportsAPI.submitInput(kind: "packed", latitude: 33.78, longitude: -84.38, clientReportID: "ABCDEF12-3456", venueID: "v1")
        XCTAssertEqual(submit["venueId"] as? String, "v1")
        XCTAssertNil(NativeMapReportsAPI.submitInput(kind: "police", latitude: 33.78, longitude: -84.38, clientReportID: "ABCDEF12-3456")["venueId"])

        let key = P256.Signing.PrivateKey()
        let held = try NativeRelayedReport.make(kind: "packed", latitude: 33.78, longitude: -84.38, clientReportID: "relay-venue-1",
                                                venueID: "v1", keyID: "k1", privateKey: key)
        XCTAssertTrue(held.isValid(at: Date()))
        XCTAssertEqual(held.decoded?.venueId, "v1", "the venue is part of what is signed")
        XCTAssertTrue(held.payload.contains(#""venueId":"v1""#))
        XCTAssertFalse(try carried(key: key).payload.contains("venueId"), "a road report signs the same JSON as before")
    }

    private func carried(_ id: String = "relay-0001", key: P256.Signing.PrivateKey = P256.Signing.PrivateKey(), at date: Date = Date()) throws -> NativeRelayedReport {
        try NativeRelayedReport.make(kind: "police", latitude: 33.78, longitude: -84.38, clientReportID: id, keyID: "k1", privateKey: key, at: date)
    }

    func testASignedReportCannotBeChangedOnTheWay() throws {
        let key = P256.Signing.PrivateKey()
        let report = try carried(key: key)
        XCTAssertTrue(report.isValid(at: Date()))
        XCTAssertEqual(report.decoded?.keyId, "k1", "the key id is part of what is signed")
        XCTAssertEqual(report.publicKey, key.publicKey.x963Representation.base64EncodedString())

        let changed = NativeRelayedReport(keyId: report.keyId, publicKey: report.publicKey, payload: report.payload.replacingOccurrences(of: "police", with: "incident"), signature: report.signature)
        XCTAssertFalse(changed.isValid(at: Date()))
        let otherKey = NativeRelayedReport(keyId: report.keyId, publicKey: P256.Signing.PrivateKey().publicKey.x963Representation.base64EncodedString(), payload: report.payload, signature: report.signature)
        XCTAssertFalse(otherKey.isValid(at: Date()))
        let renamed = NativeRelayedReport(keyId: "k2", publicKey: report.publicKey, payload: report.payload, signature: report.signature)
        XCTAssertFalse(renamed.isValid(at: Date()), "carried under another key id")
        XCTAssertFalse(try carried(at: Date(timeIntervalSinceNow: -31 * 60)).isValid(at: Date()), "older than thirty minutes")
    }

    func testAPhoneHoldsEachReportOnceForThirtyMinutes() throws {
        var inbox = NativeRelayInbox()
        let now = Date()
        let report = try carried(at: now)
        XCTAssertTrue(inbox.add(report, isMine: true, now: now))
        XCTAssertFalse(inbox.add(report, now: now), "already held")
        XCTAssertTrue(inbox.mine.contains("relay-0001"))
        let invalid = NativeRelayedReport(keyId: "k1", publicKey: report.publicKey, payload: report.payload, signature: try carried("relay-0002").signature)
        XCTAssertFalse(inbox.add(invalid, now: now))
        inbox.prune(now: now.addingTimeInterval(31 * 60))
        XCTAssertTrue(inbox.reports.isEmpty)
        XCTAssertTrue(inbox.mine.isEmpty)

        for index in 0...NativeRelayInbox.capacity { inbox.add(try carried(String(format: "relay-%04d", index), at: now), now: now) }
        XCTAssertEqual(inbox.reports.count, NativeRelayInbox.capacity)
        XCTAssertEqual(inbox.reports.first?.id, "relay-0001", "the oldest is dropped")
    }

    @MainActor
    func testHeldReportsAreSavedAcrossLaunches() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("held-\(UUID().uuidString)/held-map-reports.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let report = try carried()
        NativeReportRelay(storeURL: file).hold(report, isMine: true)

        let relaunched = NativeReportRelay(storeURL: file)
        XCTAssertEqual(relaunched.inbox.reports, [report])
        XCTAssertTrue(relaunched.inbox.mine.contains(report.id))
        relaunched.remove(ids: [report.id])
        XCTAssertTrue(NativeReportRelay(storeURL: file).inbox.reports.isEmpty, "a sent report is let go on disk too")
    }

    func testACarriedReportShowsUnconfirmedUntilItReachesBytspot() throws {
        let report = try carried()
        let nearby = try XCTUnwrap(report.communityReport(from: nil, isMine: false))
        XCTAssertEqual(nearby.statusLabel, "Unconfirmed · from a nearby phone")
        XCTAssertNil(nearby.serverID)
        XCTAssertNil(nearby.shareURL)
        XCTAssertEqual(try XCTUnwrap(report.communityReport(from: nil, isMine: true)).statusLabel, "Unconfirmed · waiting for signal")
        XCTAssertNil(NativeMapReportPin(nearby), "no pin until Bytspot has it")
    }

    func testRelayRequestsAndAnswers() throws {
        XCTAssertEqual(NativeMapReportsAPI.registerRelayKeyPath, "/trpc/mapReports.registerRelayKey")
        XCTAssertEqual(NativeMapReportsAPI.relayPath, "/trpc/mapReports.relay")
        let report = try carried()
        let sent = try XCTUnwrap(NativeMapReportsAPI.relayInput([report])["reports"] as? [[String: String]])
        XCTAssertEqual(sent, [["keyId": "k1", "payload": report.payload, "signature": report.signature]], "the public key stays on the phones")

        let json = #"[{"clientReportId":"relay-0001","status":"accepted","report":{"id":"r1","kind":"police","lat":33.78,"lng":-84.38,"venueId":null,"venueName":null,"status":"unconfirmed","agreeCount":1,"goneCount":0,"createdAt":"2026-10-11T22:00:00Z","expiresAt":"2099-10-11T22:30:00Z"},"removed":false},{"clientReportId":null,"status":"rejected","message":"That report could not be verified."}]"#
        let results = try JSONDecoder().decode([NativeRelayResult].self, from: Data(json.utf8))
        XCTAssertEqual(results.map(\.isAccepted), [true, false])
        XCTAssertEqual(results[0].report?.id, "r1")

        XCTAssertTrue(NativeMapReportsAPI.isNoSignal(URLError(.notConnectedToInternet)))
        XCTAssertFalse(NativeMapReportsAPI.isNoSignal(URLError(.cancelled)))
        XCTAssertFalse(NativeMapReportsAPI.isNoSignal(BytspotAPIClient.APIError.server(status: 403, body: "")), "Bytspot refused it; nothing to hold")
    }
}

/// Parking near the guest comes from Apple Maps; Bytspot routes there and the guest pays the lot.
final class NativeNearbyParkingTests: XCTestCase {
    private let origin = NativeLocationCoordinate(latitude: 33.7866, longitude: -84.3833, isFallback: false)

    func testAnAppleMapsLotBecomesAParkingPinThatClaimsNoSpacesOrPrice() throws {
        let lot = try XCTUnwrap(NativeNearbyParking.venue(name: " Deck A ", address: "10 Peachtree St", latitude: 33.7880, longitude: -84.3840, origin: origin))
        XCTAssertEqual(lot.name, "Deck A")
        XCTAssertEqual(lot.discoverType, "parking")
        XCTAssertFalse(lot.parking.isKnown, "Apple Maps does not tell us how many spaces are free")
        XCTAssertEqual(lot.parking.priceLabel, NativeNearbyParking.payAtLotLabel)
        XCTAssertNil(lot.verifiedPatchId)
    }

    func testALotWithoutANameOrPlaceIsDropped() {
        XCTAssertNil(NativeNearbyParking.venue(name: "  ", address: nil, latitude: 33.78, longitude: -84.38, origin: origin))
        XCTAssertNil(NativeNearbyParking.venue(name: "Deck", address: nil, latitude: 0, longitude: 0, origin: origin))
    }

    func testALotBytspotAlreadyListsIsNotShownTwice() throws {
        let listed = try XCTUnwrap(NativeNearbyParking.venue(name: "Listed Garage", address: nil, latitude: 33.7880, longitude: -84.3840, origin: origin))
        let sameSpot = try XCTUnwrap(NativeNearbyParking.venue(name: "Garage Entrance", address: nil, latitude: 33.7882, longitude: -84.3840, origin: origin))
        let sameName = try XCTUnwrap(NativeNearbyParking.venue(name: "listed garage", address: nil, latitude: 33.7950, longitude: -84.3900, origin: origin))
        let elsewhere = try XCTUnwrap(NativeNearbyParking.venue(name: "Deck B", address: nil, latitude: 33.7950, longitude: -84.3900, origin: origin))
        let merged = NativeNearbyParking.merge([sameSpot, sameName, elsewhere], into: [listed])
        XCTAssertEqual(merged.map(\.name), ["Listed Garage", "Deck B"])
    }
}
