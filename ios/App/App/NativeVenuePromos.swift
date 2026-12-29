import SwiftUI

/// A bar or restaurant promo, as `promos.tonight` and `promos.get` send it.
struct NativeVenuePromo: Decodable, Equatable, Identifiable {
    struct Action: Decodable, Equatable {
        let label: String
        let url: String
    }

    struct Venue: Decodable, Equatable {
        let id: String
        let name: String
        let slug: String
        let address: String
        let lat: Double
        let lng: Double
        let category: String
        let googlePlaceId: String?
    }

    let id: String
    let kind: String
    let title: String
    let details: String?
    let startsAt: String
    let endsAt: String
    let timeZone: String
    let photoUrl: String?
    let action: Action?
    let venue: Venue

    var start: Date? { NativePromos.date(startsAt) }
    var end: Date? { NativePromos.date(endsAt) }

    var venueSummary: NativeVenueSummary {
        var summary = NativeVenueSummary(id: venue.id, name: venue.name, category: venue.category, address: venue.address, distance: "", rating: nil,
                                         latitude: venue.lat, longitude: venue.lng, crowd: nil,
                                         parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "", isKnown: false),
                                         verifiedPatchId: nil, imageUrl: nil, checkInVenueID: venue.id, googlePlaceID: venue.googlePlaceId)
        summary.slug = venue.slug
        return summary
    }
}

enum NativePromos {
    enum Surface: String { case home, map, discover }
    enum Event: String { case view, open, action }

    static let homeLimit = 6
    static let radiusMiles = 30.0

    static func date(_ iso: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    }

    static func kindLabel(_ kind: String) -> String {
        switch kind {
        case "dj": return "DJ"
        case "live_music": return "Live music"
        case "food": return "Food special"
        case "game_night": return "Game night"
        case "theme_night": return "Theme night"
        case "event": return "Event"
        default: return "Tonight"
        }
    }

    /// Not ended, and within reach of a guest whose location is known.
    static func current(_ promos: [NativeVenuePromo], now: Date, near location: NativeLocationCoordinate) -> [NativeVenuePromo] {
        promos.filter { promo in
            guard let end = promo.end, end > now else { return false }
            guard !location.isFallback else { return true }
            guard let miles = location.distanceMiles(toLatitude: promo.venue.lat, longitude: promo.venue.lng) else { return false }
            return miles <= radiusMiles
        }
    }

    private static func formatter(_ format: String, zone: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: zone) ?? .current
        formatter.dateFormat = format
        return formatter
    }

    /// "10 PM" or "9:30 PM", at the venue.
    static func time(_ date: Date, zone: String) -> String {
        formatter("h:mm a", zone: zone).string(from: date).replacingOccurrences(of: ":00", with: "")
    }

    /// "On now · 10 PM–2 AM", "Today · …" or "Fri, Jan 15 · …", at the venue.
    static func when(_ promo: NativeVenuePromo, now: Date) -> String {
        guard let start = promo.start, let end = promo.end else { return "" }
        let day = formatter("yyyy-MM-dd", zone: promo.timeZone)
        let lead = start <= now ? "On now" : day.string(from: start) == day.string(from: now) ? "Today"
            : formatter("EEE, MMM d", zone: promo.timeZone).string(from: start)
        return "\(lead) · \(time(start, zone: promo.timeZone))–\(time(end, zone: promo.timeZone))"
    }

    /// The Map pin's badge: "DJ 10 PM", or "DJ now" once it has started.
    static func badge(_ promo: NativeVenuePromo, now: Date) -> String {
        guard let start = promo.start else { return kindLabel(promo.kind) }
        return start <= now ? "\(kindLabel(promo.kind)) now" : "\(kindLabel(promo.kind)) \(time(start, zone: promo.timeZone))"
    }

    /// The button's link. A Bytspot party opens in the app instead of Safari.
    static func actionURL(_ action: NativeVenuePromo.Action) -> URL? {
        guard let url = URL(string: action.url), url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return nil }
        guard host == "bytspot.app", url.path.hasPrefix("/party/") else { return url }
        return URL(string: action.url.replacingOccurrences(of: "https://bytspot.app/", with: "bytspot://", options: [.anchored, .caseInsensitive]))
    }

    static func noteInput(promoID: String, event: Event, surface: Surface) -> [String: Any] {
        ["events": [["promoId": promoID, "event": event.rawValue, "surface": surface.rawValue]]]
    }
}

/// `bytspot://promo/<id>`, and the same page on bytspot.app.
struct NativePromoRoute: Equatable {
    let promoID: String

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let scheme = url.scheme?.lowercased()
        let host = components.host?.lowercased() ?? ""
        guard scheme == "bytspot" || (scheme == "https" && host == "bytspot.app") else { return nil }
        var parts = components.path.split(separator: "/").map(String.init)
        if scheme == "bytspot", !host.isEmpty { parts.insert(host, at: 0) }
        guard parts.count == 2, parts[0].lowercased() == "promo", parts[1].count <= 64,
              parts[1].range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { return nil }
        promoID = parts[1]
    }
}

struct NativePromosAPI {
    static let tonightPath = "/trpc/promos.tonight"
    static let getPath = "/trpc/promos.get"
    static let notePath = "/trpc/promos.note"
    let client: BytspotAPIClient

    func tonight() async throws -> [NativeVenuePromo] {
        struct Reply: Decodable { let promos: [NativeVenuePromo] }
        return try await client.trpcDecode(Reply.self, path: Self.tonightPath).promos
    }

    func promo(id: String) async throws -> NativeVenuePromo {
        let payload = try await client.trpcQueryPayload(path: Self.getPath, input: ["id": id])
        return try JSONDecoder().decode(NativeVenuePromo.self, from: JSONSerialization.data(withJSONObject: payload))
    }
}

@MainActor
final class NativePromoStore: ObservableObject {
    static let shared = NativePromoStore()
    static let freshness: TimeInterval = 5 * 60
    @Published private(set) var promos: [NativeVenuePromo] = []
    private var loadedAt: Date?
    private var isLoading = false
    private var seen: Set<String> = []

    /// A failed load keeps the last list. Ended promos drop out where they are shown.
    func refresh(now: Date = Date()) async {
        if let loadedAt, now.timeIntervalSince(loadedAt) < Self.freshness { return }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        guard let loaded = try? await NativePromosAPI(client: BytspotAPIClient()).tonight() else { return }
        promos = loaded
        loadedAt = now
    }

    /// Counts an event, with nothing about the guest. A view counts once per launch.
    func note(_ event: NativePromos.Event, promoID: String, surface: NativePromos.Surface) {
        if event == .view, !seen.insert(promoID).inserted { return }
        let input = NativePromos.noteInput(promoID: promoID, event: event, surface: surface)
        Task.detached(priority: .utility) {
            _ = try? await BytspotAPIClient().trpcPayload(path: NativePromosAPI.notePath, method: "POST", input: input)
        }
    }
}

private struct NativePromoPhoto: View {
    let url: String?

    var body: some View {
        ZStack {
            LinearGradient(colors: [NativeTheme.purple.opacity(0.45), NativeTheme.cyan.opacity(0.25)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let url = url.flatMap(URL.init(string:)) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { Color.clear }
                }
            } else {
                Image(systemName: "music.note").font(.title).foregroundColor(.white.opacity(0.7))
            }
        }
        .accessibilityHidden(true)
    }
}

/// A card in Home's Tonight row and Discover's. It counts as seen once its middle is on screen.
struct NativePromoHomeCard: View {
    let promo: NativeVenuePromo
    let now: Date
    let distance: String?
    let open: () -> Void
    var surface: NativePromos.Surface = .home
    @Environment(\.nativeTabIsActive) private var isTabActive

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                NativePromoPhoto(url: promo.photoUrl)
                    .frame(width: 172, height: 128)
                    .overlay(alignment: .bottomLeading) {
                        Text(NativePromos.badge(promo, now: now))
                            .font(.system(size: 11, weight: .black)).foregroundColor(.white)
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(NativeTheme.purple.opacity(0.92)).clipShape(Capsule())
                            .padding(10)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(NativePolish.softBorder, lineWidth: 1))
                Text(promo.title).font(.system(size: 14, weight: .black)).foregroundColor(NativeTheme.textPrimary).lineLimit(1)
                Text([promo.venue.name, distance].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11, weight: .bold)).foregroundColor(NativeTheme.textSecondary).lineLimit(1)
            }
            .frame(width: 172, alignment: .leading)
        }
        .buttonStyle(.plain)
        .background(GeometryReader { geometry in
            let frame = geometry.frame(in: .global)
            let isSeen = isTabActive && UIScreen.main.bounds.contains(CGPoint(x: frame.midX, y: frame.midY))
            Color.clear
                .onAppear { if isSeen { noteView() } }
                .onChange(of: isSeen) { if $0 { noteView() } }
        })
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open() }
        .accessibilityLabel("\(promo.title), \(promo.venue.name), \(NativePromos.when(promo, now: now))")
        .accessibilityIdentifier("native-\(surface.rawValue)-promo-\(promo.id)")
    }

    private func noteView() { NativePromoStore.shared.note(.view, promoID: promo.id, surface: surface) }
}

/// The Map's Tonight filter. Hidden when nothing is on.
struct NativePromoMapFilter: View {
    let count: Int
    @Binding var isOn: Bool

    var body: some View {
        if count > 0 {
            Button { nativeImpactLight(); isOn.toggle() } label: {
                Label("Tonight · \(count)", systemImage: "sparkles")
                    .font(.system(size: 13, weight: .black))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .background(isOn ? NativeTheme.purple : Color.black.opacity(0.62))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Tonight, \(count) \(count == 1 ? "place" : "places")")
            .accessibilityHint(isOn ? "Shows every place" : "Shows only places with something on tonight")
            .accessibilityAddTraits(isOn ? [.isSelected] : [])
            .accessibilityIdentifier("native-map-tonight-filter")
        }
    }
}

struct NativePromoSheet: View {
    let promo: NativeVenuePromo
    /// Where an opening is counted. Nil for a link, which its web page already counted.
    var surface: NativePromos.Surface?
    var openVenue: (() -> Void)?
    var openAuth: (() -> Void)?
    @EnvironmentObject private var sessionStore: BytspotSessionStore
    @EnvironmentObject private var locationStore: NativeLocationStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var showRoute = false
    @State private var planSelection: NativeDiscoverPlanSelection?
    @State private var signInAfterPlan = false
    @State private var message: String?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    NativePromoPhoto(url: promo.photoUrl)
                        .frame(maxWidth: .infinity).frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(NativePromos.kindLabel(promo.kind)).font(.subheadline.weight(.bold)).foregroundColor(NativeTheme.cyan)
                        Text(promo.title).font(.title2.bold()).foregroundColor(NativeTheme.textPrimary).accessibilityAddTraits(.isHeader)
                        Text(promo.venue.name).font(.headline).foregroundColor(NativeTheme.textPrimary)
                        Text(NativePromos.when(promo, now: Date())).font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                    }
                    if let details = promo.details {
                        Text(details).font(.body).foregroundColor(NativeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(promo.venue.address).font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                    buttons
                    if let message {
                        Text(message).font(.subheadline).foregroundColor(NativeTheme.textSecondary).accessibilityIdentifier("native-promo-message")
                    }
                }
                .padding(20)
            }
            .background(NativeDeepSpaceGround())
            .navigationTitle("Tonight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.frame(minWidth: 44, minHeight: 44) }
            }
        }
        .navigationViewStyle(.stack)
        .sheet(isPresented: $showRoute) {
            NativeM2RouteSheet(venue: promo.venueSummary).environmentObject(locationStore)
        }
        .sheet(item: $planSelection, onDismiss: {
            guard signInAfterPlan else { return }
            signInAfterPlan = false
            openAuth?()
        }) { selection in
            NativeDiscoverAddToPlanSheet(selection: selection, sessionStore: sessionStore,
                                         onSignIn: { signInAfterPlan = true },
                                         onAdded: { _ in message = "Added to Plan. Nothing is booked or requested." })
        }
        .onAppear { if let surface { NativePromoStore.shared.note(.open, promoID: promo.id, surface: surface) } }
        .accessibilityIdentifier("native-promo-sheet")
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            if let action = promo.action, let url = NativePromos.actionURL(action) {
                button(action.label, icon: "ticket.fill", isPrimary: true, id: "native-promo-action") {
                    if let surface { NativePromoStore.shared.note(.action, promoID: promo.id, surface: surface) }
                    openURL(url)
                }
            }
            button("Directions", icon: "arrow.triangle.turn.up.right.diamond.fill", isPrimary: promo.action == nil, id: "native-promo-directions") { showRoute = true }
            button("Add to Plan", icon: "calendar.badge.plus", isPrimary: false, id: "native-promo-add-to-plan") {
                planSelection = NativeDiscoverPlanSelection(title: promo.venue.name, needKind: promo.venueSummary.discoverType, placeID: promo.venue.googlePlaceId)
            }
            if let openVenue {
                button("About \(promo.venue.name)", icon: "mappin", isPrimary: false, id: "native-promo-venue", action: openVenue)
            }
        }
    }

    private func button(_ title: String, icon: String, isPrimary: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button { nativeImpactLight(); action() } label: {
            Label(title, systemImage: icon)
                .font(.headline).lineLimit(1)
                .foregroundColor(isPrimary ? .black : NativeTheme.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(isPrimary ? NativeTheme.cyan : Color.white.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

/// Presents a promo, then the place or sign-in the guest chose once it has closed.
private struct NativePromoPresenter: ViewModifier {
    private enum Next { case venue(NativeVenueSummary), auth }

    @Binding var promo: NativeVenuePromo?
    let surface: NativePromos.Surface
    let openVenue: (NativeVenueSummary) -> Void
    let openAuth: () -> Void
    @State private var next: Next?
    @EnvironmentObject private var sessionStore: BytspotSessionStore
    @EnvironmentObject private var locationStore: NativeLocationStore

    func body(content: Content) -> some View {
        content.sheet(item: $promo, onDismiss: {
            let chosen = next
            next = nil
            switch chosen {
            case .venue(let venue): openVenue(venue)
            case .auth: openAuth()
            case nil: break
            }
        }) { shown in
            NativePromoSheet(promo: shown, surface: surface,
                             openVenue: { next = .venue(shown.venueSummary); promo = nil },
                             openAuth: { next = .auth; promo = nil })
                .environmentObject(sessionStore)
                .environmentObject(locationStore)
        }
    }
}

extension View {
    func presentsPromo(_ promo: Binding<NativeVenuePromo?>, surface: NativePromos.Surface,
                       openVenue: @escaping (NativeVenueSummary) -> Void, openAuth: @escaping () -> Void) -> some View {
        modifier(NativePromoPresenter(promo: promo, surface: surface, openVenue: openVenue, openAuth: openAuth))
    }
}

/// Opens the promo a link or QR code named.
struct NativePromoLinkView: View {
    let promoID: String
    let requestAuthentication: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var promo: NativeVenuePromo?
    @State private var unavailable = false

    var body: some View {
        Group {
            if let promo {
                NativePromoSheet(promo: promo, openAuth: requestAuthentication)
            } else {
                VStack(spacing: 16) {
                    if unavailable {
                        Text("This promo isn't available").font(.title2.bold()).foregroundColor(NativeTheme.textPrimary)
                        Text("It may have ended. Home shows what's on tonight.").font(.body).foregroundColor(NativeTheme.textSecondary)
                        Button("Done") { dismiss() }.font(.headline).frame(minWidth: 88, minHeight: 44)
                    } else {
                        ProgressView().tint(NativeTheme.cyan)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(NativeDeepSpaceGround())
            }
        }
        .task {
            guard promo == nil else { return }
            do { promo = try await NativePromosAPI(client: BytspotAPIClient()).promo(id: promoID) } catch { unavailable = true }
        }
    }
}
