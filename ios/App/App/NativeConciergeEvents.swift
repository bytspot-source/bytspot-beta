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
