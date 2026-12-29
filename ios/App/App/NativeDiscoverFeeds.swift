import SwiftUI

/// What Discover asks Google for beyond coffee and nightlife, and how Google's
/// places are filed under Discover's pills.
enum NativeDiscoverGoogle {
    struct Search: Equatable {
        let query: String
        /// The Discover type every result is filed under.
        let type: String
    }

    /// By words, not by nearest: Google then leads with the places people know.
    static let searches = [
        Search(query: "museums and attractions", type: "attraction"),
        Search(query: "vintage shops, boutiques and bookstores", type: "shopping"),
        Search(query: "day spas, saunas and yoga studios", type: "spa"),
        Search(query: "pottery, art and cooking classes", type: "class"),
    ]
    static let searchLimit = 20

    /// Rated well by enough people to be worth a card.
    static func isWorthACard(_ place: NativePlaceSearchResult) -> Bool {
        (place.rating ?? 0) >= 4.2 && (place.facts.ratingCount ?? 0) >= 50
    }

    /// Google's own kind of place as a Discover type. Nil for an office or
    /// anything else no pill claims, which keeps it out of Discover.
    static func type(for facts: NativeDiscoverRankFacts) -> String? {
        if let primary = facts.primaryType { return type(forGoogleType: primary) }
        return facts.types.lazy.compactMap { Self.type(forGoogleType: $0) }.first
    }

    static func type(forGoogleType raw: String) -> String? {
        if raw == "restaurant" || raw.hasSuffix("_restaurant") { return "dining" }
        switch raw {
        case "coffee_shop", "cafe": return "coffee"
        case "bakery", "dessert_shop", "ice_cream_shop", "food_court", "steak_house", "bistro": return "dining"
        case "bar", "night_club", "pub", "wine_bar", "cocktail_bar", "lounge_bar", "sports_bar", "brewery", "bar_and_grill": return "nightlife"
        case "museum", "art_museum", "history_museum", "art_gallery": return "museum"
        case "tourist_attraction", "aquarium", "zoo", "botanical_garden", "historical_landmark", "historical_place", "observation_deck", "amusement_park": return "attraction"
        case "park", "state_park", "national_park", "garden", "hiking_area": return "outdoor"
        case "spa", "sauna", "massage", "massage_spa", "wellness_center": return "spa"
        case "gym", "fitness_center", "yoga_studio": return "fitness"
        case "book_store", "clothing_store", "gift_shop", "shoe_store", "jewelry_store", "home_goods_store", "department_store", "shopping_mall", "toy_store", "thrift_store": return "shopping"
        case "art_studio": return "class"
        case "performing_arts_theater", "movie_theater", "concert_hall", "comedy_club", "live_music_venue", "opera_house": return "entertainment"
        case "hotel", "resort_hotel", "bed_and_breakfast", "inn": return "hotel"
        default: return nil
        }
    }

    /// The Google id behind a card made from a Google place, so the card shows its photo, credit and hours.
    static func placeID(cardID: String, badgeText: String) -> String? {
        guard badgeText == "GOOGLE PLACES", cardID.hasPrefix("place-") else { return nil }
        return NativeVenueDetailsDTO.exactGooglePlaceID(String(cardID.dropFirst("place-".count)))
    }
}

/// How a place with a known category is filed. The word reader is for free
/// text, and hears "museum" as a night out and "class" as an event.
enum NativeDiscoverFiling {
    /// Types with their own word and symbol. Anything else goes by its pill.
    private static let named: Set<String> = ["dining", "nightlife", "coffee", "parking", "entertainment", "fitness", "shopping", "boutique_apartment", "mobility", "service"]

    static func type(category: String) -> String {
        let read = NativeDiscoverCategoryNormalizer.type(for: category)
        guard let rail = NativeDiscoverBookablePresentation.rail(category: category),
              NativeDiscoverBookablePresentation.rail(category: read) != rail else { return read }
        return category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func label(type: String, reading: (String) -> String) -> String {
        guard !named.contains(type), NativeDiscoverBookablePresentation.rail(category: type) != nil else { return reading(type) }
        return NativeDiscoverBrowsePolicy.categoryLabel(type)
    }

    static func icon(type: String) -> String {
        named.contains(type) ? NativeTabContentStore.icon(for: type) : "mappin.and.ellipse"
    }
}

/// Which pills show: Explore, the one open now, and any with enough in it.
enum NativeDiscoverPills {
    static let minimum = 5
    static let storageKey = "bytspot_native_discover_pills"

    static func visible(counts: [String: Int], selected: String?) -> [String] {
        NativeDiscoverBookablePresentation.railTokens.filter { token in
            token == "explore" || token == selected || (counts[token] ?? 0) >= minimum
        }
    }

    /// The last counts, so the row doesn't rebuild itself each time the app opens.
    static func encode(_ counts: [String: Int]) -> String {
        counts.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
    }

    static func decode(_ stored: String) -> [String: Int] {
        var counts: [String: Int] = [:]
        for part in stored.split(separator: ",") {
            let pair = part.split(separator: ":")
            if pair.count == 2, let count = Int(pair[1]) { counts[String(pair[0])] = count }
        }
        return counts
    }
}

/// Venue activities under Discover's pills: by what is on, and by the kind of place it is at.
enum NativeDiscoverActivities {
    static let limit = 12

    static func rails(for promo: NativeVenuePromo) -> Set<String> {
        var rails: Set<String> = ["explore"]
        switch promo.kind {
        case "food": rails.insert("eat_drink")
        case "dj", "theme_night": rails.formUnion(["events", "nightlife"])
        default: rails.insert("events")
        }
        if let place = NativeDiscoverBookablePresentation.rail(category: promo.venue.category) { rails.insert(place) }
        return rails
    }

    static func shown(_ promos: [NativeVenuePromo], filter: String?, now: Date, near location: NativeLocationCoordinate) -> [NativeVenuePromo] {
        NativePromos.current(promos, now: now, near: location).filter { rails(for: $0).contains(filter ?? "explore") }
    }
}

struct NativeDiscoverActivitiesRow: View {
    let promos: [NativeVenuePromo]
    let location: NativeLocationCoordinate
    let open: (NativeVenuePromo) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("On tonight").font(.headline).foregroundColor(.white).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(promos.prefix(NativeDiscoverActivities.limit)) { promo in
                        NativePromoHomeCard(promo: promo, now: Date(),
                                            distance: location.isFallback ? nil : location.distanceLabel(toLatitude: promo.venue.lat, longitude: promo.venue.lng),
                                            open: { nativeImpactLight(); open(promo) }, surface: .discover)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-discover-activities")
    }
}

/// With location off, Discover shows Midtown and says so.
struct NativeDiscoverMidtownNotice: View {
    /// Signing in or out drops a load under way, so a new id starts another.
    let reloadID: UUID
    let load: () async -> Void
    @EnvironmentObject private var locationStore: NativeLocationStore

    var body: some View {
        HStack(spacing: 12) {
            Text("Showing Midtown Atlanta").font(.subheadline.weight(.semibold)).foregroundColor(.white)
            Spacer(minLength: 8)
            Button("Use my location") {
                if [.denied, .restricted, .unavailable].contains(locationStore.authorizationState), let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                } else {
                    locationStore.requestWhenInUseIfNeeded()
                }
            }
            .font(.subheadline.weight(.bold)).foregroundColor(NativeTheme.cyan).frame(minHeight: 44)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-discover-midtown")
        .task(id: reloadID) { await load() }
    }
}

/// Counts pills opened and cards tapped for the admin Growth tab. The pill only; nothing about the guest or the place.
enum NativeDiscoverTapCounter {
    enum Kind: String { case open, card }

    static func input(_ kind: Kind, rail: String?) -> [String: Any] { ["rail": rail ?? "explore", "kind": kind.rawValue] }

    static func openedPill(isTabActive: Bool, selected: String?) -> String? { isTabActive ? selected ?? "explore" : nil }

    /// Counted once the pill settles: arriving from Home switches the tab, then the pill.
    static func noteOpened(_ pill: String?) async {
        guard let pill else { return }
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard !Task.isCancelled else { return }
        note(.open, rail: pill)
    }

    static func note(_ kind: Kind, rail: String?) {
        let input = input(kind, rail: rail)
        Task.detached(priority: .utility) {
            _ = try? await BytspotAPIClient().trpcPayload(path: "/trpc/discover.tap", method: "POST", input: input)
        }
    }
}
