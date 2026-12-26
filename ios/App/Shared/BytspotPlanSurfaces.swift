import ActivityKit
import Foundation

/// Shared by the app and the widget extension. The home-screen widget reads a
/// snapshot from the App Group; a Live Activity's content travels through
/// ActivityKit, so this file is compiled into both targets and the type name
/// `BytspotPlanActivityAttributes` has to stay the same in each.
///
/// Nothing here is a live occupancy reading. Drive times are either a route
/// the app already calculated or the server's floor, and the floor says
/// "estimated". A busyness line, if one is ever attached, says "Typical" or
/// "Estimated".

enum BytspotSurfaceLink {
    /// Opens Discover through the same host the shell already routes.
    static let discover = URL(string: "bytspot://discover")!

    /// A token-less plan link. The bearer join token is not put on a widget
    /// or a Live Activity; someone who already has a seat can open the plan.
    static func plan(id: String) -> URL? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 200,
              !trimmed.contains("/"), !trimmed.contains("?"), !trimmed.contains("#"),
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "bytspot://plan/\(encoded)") else { return nil }
        return url
    }
}

enum BytspotSurfaceCopy {
    static let findSpotTitle = "Find a spot"
    static let findSpotDetail = "Open Discover"
    static let findSpotEyebrow = "BYTSPOT"
    static let nextPlanEyebrow = "NEXT PLAN"
    static let happeningEyebrow = "HAPPENING NOW"
    static let upNextEyebrow = "UP NEXT"
    static let openPlan = "Open plan"
    static let noStops = "No stops yet"
    static let timeTBD = "Time TBD"
    static let nameLimit = 80

    static func clamped(_ value: String, limit: Int = nameLimit) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        var result = trimmed
        while result.count > limit, !result.isEmpty { result.removeLast() }
        return result
    }

    static func containsLiveClaim(_ text: String) -> Bool {
        text.range(of: #"\blive\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func containsScarcity(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return lowered.contains("hurry")
            || lowered.contains("almost gone")
            || lowered.contains("selling out")
            || lowered.contains("spots left")
            || lowered.contains("tables left")
            || lowered.contains("only one")
            || lowered.contains("last spot")
    }

    /// Fixed phrases the widget and Live Activity generate themselves.
    /// A plan or stop title is someone else's words and is not checked here.
    static func isHonestGeneratedCopy(_ text: String) -> Bool {
        !containsLiveClaim(text) && !containsScarcity(text)
    }

    static func friendsLabel(_ count: Int) -> String {
        switch count {
        case ..<1: return "Just you"
        case 1: return "1 friend in"
        default: return "\(count) friends in"
        }
    }

    static func duration(_ minutes: Int) -> String {
        let minutes = max(1, minutes)
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(minutes) min" }
        if rest == 0 { return "\(hours) hr" }
        return "\(hours) hr \(rest) min"
    }

    /// `fromMaps` is a drive time Apple Maps already returned. Anything else
    /// is the server's floor and is labeled estimated. Neither is called live.
    static func timingLabel(minutes: Int, fromMaps: Bool) -> String {
        let span = duration(minutes)
        return fromMaps ? "\(span) drive" : "About \(span) · estimated"
    }

    static func compactTiming(minutes: Int, fromMaps: Bool) -> String {
        let minutes = max(1, minutes)
        let hours = minutes / 60
        let rest = minutes % 60
        let clock = hours == 0 ? "\(minutes)m" : (rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m")
        return fromMaps ? clock : "≈\(clock)"
    }

    /// The only way a busyness sentence is allowed onto these surfaces.
    /// A typical pattern says Typical. Anything else says Estimated. The word
    /// "live" is removed, and a scarcity pitch is dropped rather than shown.
    static func busynessLine(_ summary: String, typical: Bool) -> String? {
        let stripped = summary.replacingOccurrences(
            of: #"\blive\b"#, with: " ", options: [.regularExpression, .caseInsensitive])
        let body = stripped.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !body.isEmpty else { return nil }
        let line = "\(typical ? "Typical" : "Estimated"): \(body)"
        guard isHonestGeneratedCopy(line) else { return nil }
        return line
    }

    /// The Live Activity's heading for its `phase`, which stays "Now" or "Next".
    static func activityEyebrow(phase: String) -> String {
        phase == "Now" ? happeningEyebrow : upNextEyebrow
    }

    /// "8:00 PM", with the day in front when it isn't today at the plan.
    static func clock(_ date: Date, now: Date, timeZoneID: String?) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = formatter.timeZone
        // 2 AM still belongs to tonight.
        let isTonight = date.timeIntervalSince(now) < 12 * 3600
        formatter.dateFormat = isTonight || calendar.isDate(date, inSameDayAs: now) ? "h:mm a" : "EEE h:mm a"
        return formatter.string(from: date)
    }

    static func startTimeLabel(startsAt: Date?, timeZoneID: String?) -> String {
        guard let startsAt else { return timeTBD }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current
        formatter.dateFormat = "EEE, MMM d, h:mm a"
        return formatter.string(from: startsAt)
    }
}

/// One App Group snapshot. The widget shows the plan that has already started,
/// or the soonest one that hasn't ended. No plan means Find a spot.
struct BytspotHomeWidgetSnapshot: Codable, Equatable {
    struct Plan: Codable, Equatable {
        var id: String
        var name: String
        var firstStop: String
        var startsAt: Date?
        var endsAt: Date
        var timeZoneID: String?
        /// The server already calls this plan active, even if the clock has not reached `startsAt`.
        var underway: Bool
    }

    var plans: [Plan]
    var updatedAt: Date

    static let empty = BytspotHomeWidgetSnapshot(plans: [], updatedAt: Date(timeIntervalSince1970: 0))
}

enum BytspotHomeWidgetStore {
    /// Same suite as App.entitlements and the App Clip. The portal has to
    /// enable it on the widget App ID before the extension can read this.
    static let suiteName = "group.com.bytspot.app"
    static let key = "bytspot.homeWidget.snapshot.v1"

    static func save(_ snapshot: BytspotHomeWidgetSnapshot, defaults: UserDefaults? = UserDefaults(suiteName: suiteName)) {
        guard let defaults, let data = try? encoder.encode(snapshot) else { return }
        defaults.set(data, forKey: key)
    }

    static func load(defaults: UserDefaults? = UserDefaults(suiteName: suiteName)) -> BytspotHomeWidgetSnapshot {
        guard let data = defaults?.data(forKey: key),
              let snapshot = try? decoder.decode(BytspotHomeWidgetSnapshot.self, from: data) else { return .empty }
        return snapshot
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

struct BytspotHomeWidgetContent: Equatable {
    var eyebrow: String
    var title: String
    var detail: String
    var footnote: String?
    var url: URL
    var isFindSpot: Bool

    var accessibilityLabel: String {
        if isFindSpot { return "\(BytspotSurfaceCopy.findSpotTitle). \(BytspotSurfaceCopy.findSpotDetail)." }
        return [eyebrow, title, detail, footnote].compactMap { $0 }.joined(separator: ", ")
    }

    static let findSpot = BytspotHomeWidgetContent(
        eyebrow: BytspotSurfaceCopy.findSpotEyebrow,
        title: BytspotSurfaceCopy.findSpotTitle,
        detail: BytspotSurfaceCopy.findSpotDetail,
        footnote: nil,
        url: BytspotSurfaceLink.discover,
        isFindSpot: true)
}

struct BytspotHomeWidgetMoment: Equatable {
    var date: Date
    var content: BytspotHomeWidgetContent
}

enum BytspotHomeWidgetModel {
    static func content(snapshot: BytspotHomeWidgetSnapshot, now: Date) -> BytspotHomeWidgetContent {
        guard let plan = visiblePlan(snapshot.plans, now: now),
              let url = BytspotSurfaceLink.plan(id: plan.id) else { return .findSpot }
        let happening = isHappening(plan, now: now)
        return BytspotHomeWidgetContent(
            eyebrow: happening ? BytspotSurfaceCopy.happeningEyebrow : BytspotSurfaceCopy.nextPlanEyebrow,
            title: plan.name,
            detail: plan.firstStop,
            footnote: BytspotSurfaceCopy.startTimeLabel(startsAt: plan.startsAt, timeZoneID: plan.timeZoneID),
            url: url,
            isFindSpot: false)
    }

    /// Entries that flip the widget when a plan starts or ends, without the
    /// app having to be open. A single entry reloads later so an empty widget
    /// does not spin.
    static func moments(snapshot: BytspotHomeWidgetSnapshot, now: Date, horizon: TimeInterval = 36 * 3600) -> [BytspotHomeWidgetMoment] {
        var dates = [now]
        let limit = now.addingTimeInterval(horizon)
        for plan in snapshot.plans {
            if let start = plan.startsAt, start > now, start <= limit { dates.append(start) }
            if plan.endsAt > now, plan.endsAt <= limit { dates.append(plan.endsAt) }
        }
        dates.sort()
        var kept: [Date] = []
        for date in dates {
            if let last = kept.last, abs(date.timeIntervalSince(last)) < 1 { continue }
            kept.append(date)
        }
        var moments: [BytspotHomeWidgetMoment] = []
        for date in kept.prefix(8) {
            let content = content(snapshot: snapshot, now: date)
            if moments.last?.content == content { continue }
            moments.append(BytspotHomeWidgetMoment(date: date, content: content))
        }
        if moments.isEmpty {
            moments.append(BytspotHomeWidgetMoment(date: now, content: .findSpot))
        }
        return moments
    }

    /// A plan the server calls active, or whose clock has started, wins.
    /// Otherwise the soonest plan that has not ended. Two plans already
    /// started: the one that started later.
    static func visiblePlan(_ plans: [BytspotHomeWidgetSnapshot.Plan], now: Date) -> BytspotHomeWidgetSnapshot.Plan? {
        let open = plans.filter { now < $0.endsAt && BytspotSurfaceLink.plan(id: $0.id) != nil }
        let happening = open.filter { isHappening($0, now: now) }
        if let current = happening.sorted(by: { rank($0, $1, now: now) }).first { return current }
        return open
            .filter { plan in
                guard let start = plan.startsAt else { return false }
                return start > now
            }
            .min { ($0.startsAt ?? .distantFuture) < ($1.startsAt ?? .distantFuture) }
    }

    private static func isHappening(_ plan: BytspotHomeWidgetSnapshot.Plan, now: Date) -> Bool {
        guard now < plan.endsAt else { return false }
        if plan.underway { return true }
        guard let start = plan.startsAt else { return false }
        return now >= start
    }

    /// True when `lhs` should be shown ahead of `rhs`.
    private static func rank(_ lhs: BytspotHomeWidgetSnapshot.Plan, _ rhs: BytspotHomeWidgetSnapshot.Plan, now: Date) -> Bool {
        let leftStarted = (lhs.startsAt ?? now) <= now
        let rightStarted = (rhs.startsAt ?? now) <= now
        if leftStarted != rightStarted { return leftStarted }
        let left = lhs.startsAt ?? .distantPast
        let right = rhs.startsAt ?? .distantPast
        if left != right { return left > right }
        return lhs.id < rhs.id
    }
}

enum BytspotNextPlanWidgetKind {
    static let kind = "BytspotNextPlan"
}

/// Local Live Activity for one plan. `planID` is fixed when the activity
/// starts; everything the Lock Screen shows can change. Push tokens are not
/// requested.
@available(iOS 16.2, *)
struct BytspotPlanActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var planName: String
        var phase: String
        var stopTitle: String
        var timing: String?
        var compactTiming: String?
        var friendsLabel: String
        var friendsCount: Int
        /// Already passed through `BytspotSurfaceCopy.busynessLine`, or nil
        /// when the app has no typical or estimated line to show.
        var busyness: String?
        /// "Until 11:00 PM", "Then Dinner, about 8:00 PM", or nil when no time is known.
        var schedule: String?
    }

    var planID: String
}
