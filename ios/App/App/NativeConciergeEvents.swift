import SwiftUI

/// Something on near the guest, as `concierge.discover` sends it. Ticketmaster
/// events open their ticket page; Bytspot's own open in the app.
struct NativeConciergeEvent: Decodable, Equatable, Identifiable {
    enum Source: String, Decodable {
        case ticketmaster, party = "bytspot_party", promo = "bytspot_promo"
    }

    let id: String
    let source: Source
    let title: String
    /// Nil when a host shares the place only after approval.
    let venueName: String?
    let address: String?
    let lat: Double?
    let lng: Double?
    let when: String
    let moreDates: Int
    let price: String?
    let distance: String?
    let imageUrl: String?
    let url: String?

    /// Keeps the events that read correctly, so one bad row can't cost the guest the answer.
    static func list(_ rows: [Lossy]?) -> [NativeConciergeEvent] {
        var seen = Set<String>()
        return Array((rows ?? []).compactMap(\.event).filter { seen.insert($0.id).inserted && $0.primaryURL != nil }.prefix(5))
    }

    struct Lossy: Decodable {
        let event: NativeConciergeEvent?
        init(from decoder: Decoder) throws { event = try? NativeConciergeEvent(from: decoder) }
    }

    var primaryURL: URL? {
        switch source {
        case .ticketmaster:
            guard let url = url.flatMap(URL.init(string:)), url.scheme?.lowercased() == "https", url.host?.contains(".") == true else { return nil }
            return url
        case .party: return bytspotURL("party")
        case .promo: return bytspotURL("promo")
        }
    }

    private func bytspotURL(_ kind: String) -> URL? {
        guard id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil else { return nil }
        return URL(string: "bytspot://\(kind)/\(id)")
    }

    var primaryTitle: String {
        switch source {
        case .ticketmaster: return "Get tickets ↗"
        case .party: return "View party"
        case .promo: return "See details"
        }
    }

    var sourceLabel: String {
        switch source {
        case .ticketmaster: return "Ticketmaster"
        case .party: return "Bytspot party"
        case .promo: return "On tonight with Bytspot"
        }
    }

    var place: String { [venueName ?? "Place shared by the host", distance].compactMap { $0 }.joined(separator: " · ") }

    var whenLine: String {
        guard moreDates > 0 else { return when }
        return "\(when) · \(moreDates) more \(moreDates == 1 ? "date" : "dates")"
    }

    var hasDirections: Bool {
        guard let lat, let lng else { return false }
        return NativeVenueSummary.hasValidMapCoordinate(latitude: lat, longitude: lng)
    }
}

struct NativeConciergeEventCard: View {
    let event: NativeConciergeEvent
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                photo
                VStack(alignment: .leading, spacing: 4) {
                    Text(event.whenLine).font(.subheadline.weight(.semibold)).foregroundColor(NativeTheme.cyan)
                    Text(event.title).font(.headline).foregroundColor(NativeTheme.textPrimary).lineLimit(3)
                        .accessibilityAddTraits(.isHeader)
                    Text(event.place).font(.subheadline).foregroundColor(NativeTheme.textSecondary).lineLimit(2)
                    Text([event.price, event.sourceLabel].compactMap { $0 }.joined(separator: " · "))
                        .font(.footnote).foregroundColor(NativeTheme.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                if let url = event.primaryURL {
                    button(event.primaryTitle, isPrimary: true) { openURL(url) }
                        .accessibilityHint(event.source == .ticketmaster ? "Opens Ticketmaster in the browser." : "")
                        .accessibilityIdentifier("native-concierge-event-open")
                }
                if event.hasDirections {
                    button("Directions", isPrimary: false) {
                        NativeAppleMapsHandoff.open(name: event.venueName ?? event.title, latitude: event.lat, longitude: event.lng)
                    }
                    .accessibilityHint("Opens Apple Maps.")
                    .accessibilityIdentifier("native-concierge-event-directions")
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(NativePolish.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-concierge-event-card")
    }

    private var photo: some View {
        ZStack {
            LinearGradient(colors: [NativeTheme.purple.opacity(0.45), NativeTheme.cyan.opacity(0.25)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "ticket.fill").font(.title3).foregroundColor(.white.opacity(0.7))
            if let url = event.imageUrl.flatMap(URL.init(string:)) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { Color.clear }
                }
            }
        }
        .frame(width: 84, height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityHidden(true)
    }

    private func button(_ title: String, isPrimary: Bool, action: @escaping () -> Void) -> some View {
        Button { nativeImpactLight(); action() } label: {
            Text(title).font(.subheadline.weight(.semibold)).foregroundColor(isPrimary ? .black : NativeTheme.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(isPrimary ? NativeTheme.cyan : Color.white.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title.replacingOccurrences(of: " ↗", with: "")) for \(event.title)")
    }
}

/// When a listed event is on, in plain words. Listings give a day and a clock
/// time at the venue; the feed covers Atlanta only.
enum NativeEventTiming {
    static let unknownPrice = "See link"
    static let zone = TimeZone(identifier: "America/New_York") ?? .current

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = format
        return formatter
    }

    static func validDay(_ raw: String?) -> String? {
        guard let raw, raw.count == 10, formatter("yyyy-MM-dd").date(from: raw) != nil else { return nil }
        return raw
    }

    /// "19:30" reads "7:30 PM". Nil when the time is not announced.
    static func clock(_ raw: String?) -> String? {
        guard let raw, let date = formatter("HH:mm").date(from: String(raw.prefix(5))) else { return nil }
        return formatter("h:mm a").string(from: date).replacingOccurrences(of: ":00", with: "")
    }

    /// "Thu, Dec 31 · 9 PM". Nil when the listing says nothing about a day.
    static func label(day: String?, clock raw: String?) -> String? {
        guard let day else { return nil }
        guard let valid = validDay(day), let date = formatter("yyyy-MM-dd").date(from: valid) else { return "Date to be announced" }
        return [formatter("EEE, MMM d").string(from: date), clock(raw)].compactMap { $0 }.joined(separator: " · ")
    }

    /// The night runs until 5 AM, so 1 AM still belongs to the evening before.
    static func tonight(_ now: Date) -> String { formatter("yyyy-MM-dd").string(from: now.addingTimeInterval(-5 * 3600)) }

    static func isTonight(_ event: NativeEventSummary, now: Date) -> Bool { event.day == tonight(now) }

    /// "Tonight · 7 PM" for tonight, otherwise the date.
    static func when(_ event: NativeEventSummary, now: Date) -> String {
        guard isTonight(event, now: now) else { return event.time }
        let parts = event.time.components(separatedBy: " · ")
        return parts.count > 1 ? "Tonight · \(parts[1])" : "Tonight"
    }

    /// Dated events that have not passed, soonest first as listed.
    static func upcoming(_ events: [NativeEventSummary], now: Date, limit: Int) -> [NativeEventSummary] {
        let today = tonight(now)
        return Array(events.filter { ($0.day ?? "") >= today }.prefix(limit))
    }

    /// Home's row is called Tonight only when something in it is on tonight.
    static func homeTitle(events: [NativeEventSummary], hasPromos: Bool, hasMusicTonight: Bool, now: Date) -> String {
        let onTonight = hasPromos || hasMusicTonight || events.contains { isTonight($0, now: now) }
        let later = events.contains { !isTonight($0, now: now) }
        if onTonight { return later ? "Tonight and coming up" : "Tonight" }
        return later ? "Coming up" : "This weekend"
    }

    static func ticketURL(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host?.contains(".") == true else { return nil }
        return url
    }

    /// Who sells the ticket, from the page it opens.
    static func seller(_ url: URL?) -> String {
        let host = url?.host?.lowercased() ?? ""
        if host == "ticketmaster.com" || host.hasSuffix(".ticketmaster.com") { return "Ticketmaster" }
        if host == "ticketweb.com" || host.hasSuffix(".ticketweb.com") { return "TicketWeb" }
        return "the ticket site"
    }

    /// The event behind a Discover card made from the same feed.
    static func event(forCardID id: String, in events: [NativeEventSummary]) -> NativeEventSummary? {
        events.first { id == "event-\($0.id)" || id == "nightlife-event-\($0.id)" }
    }
}

/// One listed event: what, when, where, its ticket page and directions.
struct NativeEventSheet: View {
    let event: NativeEventSummary
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    photo
                    VStack(alignment: .leading, spacing: 6) {
                        Text(NativeEventTiming.when(event, now: Date())).font(.subheadline.weight(.bold)).foregroundColor(NativeTheme.cyan)
                        Text(event.title).font(.title2.bold()).foregroundColor(NativeTheme.textPrimary).accessibilityAddTraits(.isHeader)
                        Text(event.venue).font(.headline).foregroundColor(NativeTheme.textPrimary)
                        if let address = event.address { Text(address).font(.subheadline).foregroundColor(NativeTheme.textSecondary) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    buttons
                }
                .padding(20)
            }
            .background(NativeDeepSpaceGround())
            .navigationTitle("Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.frame(minWidth: 44, minHeight: 44) }
            }
        }
        .navigationViewStyle(.stack)
        .nativeStarfieldSheet()
        .accessibilityIdentifier("native-event-sheet")
    }

    private var photo: some View {
        ZStack {
            LinearGradient(colors: [NativeTheme.purple.opacity(0.45), NativeTheme.cyan.opacity(0.25)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(event.emoji).font(.system(size: 56))
            if let url = event.imageUrl {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { Color.clear }
                }
            }
        }
        .frame(maxWidth: .infinity).frame(height: 210)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityHidden(true)
    }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let url = event.ticketURL {
                let seller = NativeEventTiming.seller(url)
                Text(event.price == NativeEventTiming.unknownPrice ? "See prices on \(seller)." : "\(event.price) on \(seller).")
                    .font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                button("Get tickets ↗", isPrimary: true, id: "native-event-tickets") { openURL(url) }
                    .accessibilityLabel("Get tickets for \(event.title)")
                    .accessibilityHint("Opens \(seller) in the browser.")
            } else {
                Text("This listing has no ticket link.").font(.subheadline).foregroundColor(NativeTheme.textSecondary)
            }
            if event.hasKnownCoordinates {
                button("Directions", isPrimary: event.ticketURL == nil, id: "native-event-directions") {
                    NativeAppleMapsHandoff.open(name: event.venue, latitude: event.latitude, longitude: event.longitude)
                }
                .accessibilityHint("Opens Apple Maps.")
            }
        }
    }

    private func button(_ title: String, isPrimary: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button { nativeImpactLight(); action() } label: {
            Text(title).font(.headline)
                .foregroundColor(isPrimary ? .black : NativeTheme.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(isPrimary ? NativeTheme.cyan : Color.white.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
