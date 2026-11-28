import SwiftUI

/// A typical arrival estimate from `venues.bestTimeToGo`, `venues.getBySlug`,
/// or `GET /venues/:slug`. The field is not on the list endpoints yet. A missing
/// or unrecognised payload decodes to nil so the row stays hidden.
struct NativeBestTimeToGo: Equatable {
    static let caption = "Typical for this hour, not live"
    static let liveSources: Set<String> = ["bytspot", "user_report", "sensor"]
    static let freshFor: TimeInterval = 30 * 60
    static let labels: Set<String> = ["Chill", "Active", "Busy", "Packed"]
    static let path = "/trpc/venues.bestTimeToGo"

    struct Window: Equatable {
        let startsAt: String
        let endsAt: String
    }

    struct Slot: Equatable, Identifiable {
        let arrivalAt: String
        let level: Int
        let label: String
        let waitMins: Int
        var id: String { arrivalAt }
    }

    struct RightNow: Equatable {
        let level: Int
        let label: String
        let source: String
        let recordedAt: Date
        let line: String
    }

    let source: String
    let slotMinutes: Int?
    let summary: String
    /// Nil when the caller did not already know a drive time.
    let driveMinutes: Int?
    let window: Window?
    let preferredArrivalAt: String?
    let preferredLeaveBy: String?
    /// Calmest first, as the API ranks them.
    let slots: [Slot]
    /// Set only for a fresh live reading. Anything else is nil.
    let rightNow: RightNow?

    /// The same slots in clock order, so the row reads as a curve.
    var chronologicalSlots: [Slot] {
        slots.sorted { lhs, rhs in
            let left = ISO8601DateFormatter.partyControlDate(from: lhs.arrivalAt)?.timeIntervalSince1970 ?? .greatestFiniteMagnitude
            let right = ISO8601DateFormatter.partyControlDate(from: rhs.arrivalAt)?.timeIntervalSince1970 ?? .greatestFiniteMagnitude
            return left < right
        }
    }

    /// "Leave by 4:30 PM", only when this response was built with a known drive.
    var leaveByLabel: String? {
        guard driveMinutes != nil, let preferredLeaveBy,
              let clock = Self.clock(preferredLeaveBy) else { return nil }
        return "Leave by \(clock)"
    }

    /// The API's live sentence, only while `rightNow` survived the freshness check.
    var liveLine: String? { rightNow?.line }

    static func slug(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let blocked = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        guard (1...160).contains(trimmed.count),
              trimmed.unicodeScalars.allSatisfy({ !blocked.contains($0) }) else { return nil }
        return trimmed
    }

    /// Minutes the route model already computed. Outside 0...180 the API rejects
    /// the field, so the request omits it and the row omits leave-by.
    static func driveMinutes(fromTravel seconds: TimeInterval) -> Int? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        let minutes = Int((seconds / 60).rounded(.up))
        guard (0...180).contains(minutes) else { return nil }
        return minutes
    }

    static func queryInput(slug: String, driveMinutes: Int?, originLat: Double?, originLng: Double?) -> [String: Any]? {
        guard let slug = self.slug(slug) else { return nil }
        var input: [String: Any] = ["slug": slug]
        if let driveMinutes, (0...180).contains(driveMinutes) { input["driveMinutes"] = driveMinutes }
        if let originLat, let originLng,
           NativeVenueSummary.hasValidMapCoordinate(latitude: originLat, longitude: originLng) {
            input["originLat"] = originLat
            input["originLng"] = originLng
        }
        return input
    }

    /// Nil when the field is absent, null, or not a typical estimate.
    static func decode(_ value: Any?, now: Date = Date()) -> NativeBestTimeToGo? {
        guard let item = value as? [String: Any],
              (item["source"] as? String) == "typical",
              let summary = text(item["summary"]) else { return nil }
        let minutes = item["slotMinutes"] as? Int ?? (item["slotMinutes"] as? Double).map { Int($0) }
        return NativeBestTimeToGo(
            source: "typical",
            slotMinutes: minutes == 15 || minutes == 30 ? minutes : nil,
            summary: summary,
            driveMinutes: wholeMinutes(item["driveMinutes"]),
            window: window(item["window"]),
            preferredArrivalAt: text(item["preferredArrivalAt"]),
            preferredLeaveBy: text(item["preferredLeaveBy"]),
            slots: slots(item["slots"]),
            rightNow: rightNow(item["rightNow"], now: now)
        )
    }

    /// Atlanta clock from an offset timestamp. The device zone is not used.
    static func clock(_ raw: String) -> String? {
        guard let date = ISO8601DateFormatter.partyControlDate(from: raw) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone(in: raw) ?? TimeZone(identifier: "America/New_York")
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date)
    }

    private static func timeZone(in raw: String) -> TimeZone? {
        guard let match = raw.range(of: #"([+-])(\d{2}):(\d{2})$"#, options: .regularExpression) else { return nil }
        let piece = String(raw[match])
        let sign: Int = piece.hasPrefix("-") ? -1 : 1
        let parts = piece.dropFirst().split(separator: ":")
        guard parts.count == 2, let hours = Int(parts[0]), let mins = Int(parts[1]) else { return nil }
        return TimeZone(secondsFromGMT: sign * (hours * 3600 + mins * 60))
    }

    private static func window(_ value: Any?) -> Window? {
        guard let item = value as? [String: Any],
              let startsAt = text(item["startsAt"]),
              let endsAt = text(item["endsAt"]) else { return nil }
        return Window(startsAt: startsAt, endsAt: endsAt)
    }

    private static func slots(_ value: Any?) -> [Slot] {
        guard let rows = value as? [Any] else { return [] }
        return rows.compactMap { row -> Slot? in
            guard let item = row as? [String: Any],
                  let arrivalAt = text(item["arrivalAt"]),
                  let level = int(item["level"]), (1...4).contains(level),
                  let label = text(item["label"]), labels.contains(label) else { return nil }
            let wait = int(item["waitMins"]) ?? 0
            guard [0, 5, 12, 20].contains(wait) else { return nil }
            return Slot(arrivalAt: arrivalAt, level: level, label: label, waitMins: wait)
        }
    }

    /// A live sentence only for bytspot, user_report, or sensor, recorded at
    /// most 30 minutes ago. Null, a future stamp, or an older reading is hidden.
    private static func rightNow(_ value: Any?, now: Date) -> RightNow? {
        guard let item = value as? [String: Any],
              let line = text(item["line"]),
              let source = text(item["source"])?.lowercased(), liveSources.contains(source),
              let recordedRaw = text(item["recordedAt"]),
              let recordedAt = ISO8601DateFormatter.partyControlDate(from: recordedRaw),
              let level = int(item["level"]), (1...4).contains(level),
              let label = text(item["label"]), labels.contains(label) else { return nil }
        let age = now.timeIntervalSince(recordedAt)
        guard age >= 0, age <= freshFor else { return nil }
        return RightNow(level: level, label: label, source: source, recordedAt: recordedAt, line: line)
    }

    private static func wholeMinutes(_ value: Any?) -> Int? {
        if value == nil || value is NSNull { return nil }
        let number: Int?
        if let value = value as? Int { number = value }
        else if let value = value as? Double, value.rounded() == value { number = Int(value) }
        else if let value = value as? NSNumber, value.doubleValue.rounded() == value.doubleValue { number = value.intValue }
        else { number = nil }
        guard let number, (0...180).contains(number) else { return nil }
        return number
    }

    private static func int(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? Double, value.rounded() == value { return Int(value) }
        if let value = value as? NSNumber { return value.intValue }
        return nil
    }

    private static func text(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}

struct NativeBestTimeAPI {
    let client: BytspotAPIClient

    func estimate(slug: String, driveMinutes: Int?, originLat: Double?, originLng: Double?, now: Date = Date()) async throws -> NativeBestTimeToGo? {
        guard let input = NativeBestTimeToGo.queryInput(slug: slug, driveMinutes: driveMinutes, originLat: originLat, originLng: originLng) else { return nil }
        let payload = try await client.trpcQueryPayload(path: NativeBestTimeToGo.path, input: input)
        return NativeBestTimeToGo.decode(payload, now: now)
    }
}

/// Which timeline stops may show the estimate. This does not reorder stops,
/// score candidates, or touch Prime Path.
enum NativeBestTimePlan {
    static let maxLookups = 6

    struct Arrival: Equatable {
        let itemId: String
        let slug: String
    }

    static func arrivalSlugs(stops: [NativePlanItinerary.Stop], items: [NativePlan.Item]) -> [Arrival] {
        let byItem = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.venueSlug) })
        var seen = Set<String>()
        return stops.compactMap { stop in
            guard stop.arriveAt != nil else { return nil }
            let raw = stop.venueSlug ?? byItem[stop.itemId] ?? nil
            guard let slug = NativeBestTimeToGo.slug(raw), seen.insert(stop.itemId).inserted else { return nil }
            return Arrival(itemId: stop.itemId, slug: slug)
        }
    }
}

/// One line of the API summary. Renders nothing when there is no summary.
struct NativeBestTimeSummaryLine: View {
    let summary: String?

    var body: some View {
        if let summary, !summary.isEmpty {
            Text(summary)
                .font(.footnote.weight(.semibold))
                .foregroundColor(.white.opacity(0.78))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("native-best-time-summary")
        }
    }
}

/// One lookup for the single spot card on screen. A list of cards must not use
/// this: `bestTimeToGo` is not on the list payload, and a call per row is not cheap.
struct NativeBestTimeSummaryLoader: View {
    let slug: String?
    var preloaded: String? = nil
    @State private var summary: String?

    var body: some View {
        NativeBestTimeSummaryLine(summary: summary ?? preloaded)
            .task(id: slug) { await load() }
    }

    private func load() async {
        guard summary == nil, preloaded == nil, let slug = NativeBestTimeToGo.slug(slug) else { return }
        let loaded = try? await NativeBestTimeAPI(client: BytspotAPIClient()).estimate(
            slug: slug, driveMinutes: nil, originLat: nil, originLng: nil
        )
        guard !Task.isCancelled else { return }
        summary = loaded?.summary
    }
}

struct NativeBestTimeToGoRow: View {
    let estimate: NativeBestTimeToGo

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Best time to go")
                .font(.system(size: 15, weight: .black))
                .foregroundColor(NativeTheme.textPrimary)
            Text(estimate.summary)
                .font(.body)
                .foregroundColor(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("native-best-time-summary")
            if let line = estimate.liveLine {
                Text(line)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("native-best-time-right-now")
            }
            if let leaveBy = estimate.leaveByLabel {
                Text(leaveBy)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(NativeTheme.cyan)
                    .accessibilityIdentifier("native-best-time-leave-by")
            }
            if !estimate.chronologicalSlots.isEmpty {
                NativeBestTimeCurve(slots: Array(estimate.chronologicalSlots.prefix(12)))
            }
            Text(NativeBestTimeToGo.caption)
                .font(.footnote.weight(.semibold))
                .foregroundColor(.white.opacity(0.62))
                .accessibilityIdentifier("native-best-time-caption")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("native-best-time-to-go")
    }
}

private struct NativeBestTimeCurve: View {
    let slots: [NativeBestTimeToGo.Slot]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(slots) { slot in
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(color(slot.level))
                            .frame(width: 14, height: CGFloat(slot.level) * 8)
                        Text(NativeBestTimeToGo.clock(slot.arrivalAt) ?? "")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(NativeBestTimeToGo.clock(slot.arrivalAt) ?? slot.arrivalAt), \(slot.label)")
                }
            }
        }
        .accessibilityIdentifier("native-best-time-curve")
    }

    private func color(_ level: Int) -> Color {
        switch level {
        case 1: return NativeTheme.emerald
        case 2: return .yellow
        case 3: return NativeTheme.orange
        default: return .red
        }
    }
}
