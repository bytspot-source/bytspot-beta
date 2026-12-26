import ActivityKit
import Foundation
import WidgetKit

/// A drive time the app already has. `fromMaps` is Apple Maps' answer for a
/// leg on the plan timeline. Otherwise it is the server's "at least" floor,
/// which the Live Activity labels estimated.
struct BytspotKnownDrive: Equatable {
    var minutes: Int
    var fromMaps: Bool
}

/// Which plan the widget and the Live Activity describe. The widget keeps
/// every plan that has not ended so it can advance on its own. The activity
/// runs only while one plan is underway, and only on this phone.
enum BytspotPlanSurfacePolicy {
    static let fallbackLength = NativeArrivalNotificationPolicy.fallbackLength
    private static let terminal: Set<String> = ["cancelled", "expired", "completed"]

    static func widgetSnapshot(plans: [NativePlan], now: Date) -> BytspotHomeWidgetSnapshot {
        let open = plans.compactMap { plan -> BytspotHomeWidgetSnapshot.Plan? in
            guard let window = window(plan, now: now), window.end > now,
                  BytspotSurfaceLink.plan(id: plan.id) != nil else { return nil }
            return BytspotHomeWidgetSnapshot.Plan(
                id: plan.id,
                name: planName(plan.title),
                firstStop: firstStop(in: plan.items),
                startsAt: window.start,
                endsAt: window.end,
                timeZoneID: plan.timeZone,
                underway: isInProgress(plan, now: now))
        }.sorted { lhs, rhs in
            let left = lhs.startsAt ?? .distantPast
            let right = rhs.startsAt ?? .distantPast
            if left != right { return left < right }
            return lhs.id < rhs.id
        }
        return BytspotHomeWidgetSnapshot(plans: Array(open.prefix(8)), updatedAt: now)
    }

    /// The plan that started most recently and has not ended. Nil starts a
    /// Live Activity only when the server already calls the plan active.
    static func inProgressPlan(_ plans: [NativePlan], now: Date) -> NativePlan? {
        plans.filter { isInProgress($0, now: now) }
            .sorted { lhs, rhs in
                let leftStarted = (startDate(lhs) ?? now) <= now
                let rightStarted = (startDate(rhs) ?? now) <= now
                if leftStarted != rightStarted { return leftStarted }
                let left = startDate(lhs) ?? .distantPast
                let right = startDate(rhs) ?? .distantPast
                if left != right { return left > right }
                return lhs.id < rhs.id
            }
            .first
    }

    static func isInProgress(_ plan: NativePlan, now: Date) -> Bool {
        guard let window = window(plan, now: now), now < window.end else { return false }
        if plan.state == "active" { return true }
        guard let start = window.start else { return false }
        return now >= start
    }

    /// The next moment the widget or the activity should change. The shell
    /// waits only while it is still in the foreground.
    static func nextBoundary(plans: [NativePlan], now: Date) -> Date? {
        var times: [Date] = []
        for plan in plans {
            guard let window = window(plan, now: now) else { continue }
            if let start = window.start, start > now { times.append(start) }
            if window.end > now { times.append(window.end) }
        }
        return times.min()
    }

    @available(iOS 16.2, *)
    static func activity(
        plan: NativePlan,
        itinerary: NativePlanItinerary?,
        drives: [String: BytspotKnownDrive],
        now: Date,
        selfUserID: String?,
        busynessSummary: String? = nil,
        busynessIsTypical: Bool = true
    ) -> BytspotPlanActivityPresentation? {
        guard isInProgress(plan, now: now), let window = window(plan, now: now) else { return nil }
        let focus = focus(itinerary: itinerary, items: plan.items, now: now)
        let drive = focus.phase == "Next" ? focus.itemID.flatMap { drives[$0] } : nil
        let friends = friendsIn(plan, selfUserID: selfUserID)
        let state = BytspotPlanActivityAttributes.ContentState(
            planName: planName(plan.title),
            phase: focus.phase,
            stopTitle: placeName(focus.title, item: plan.items.first { $0.id == focus.itemID } ?? plan.items.first { $0.title == focus.title }),
            timing: drive.map { BytspotSurfaceCopy.timingLabel(minutes: $0.minutes, fromMaps: $0.fromMaps) },
            compactTiming: drive.map { BytspotSurfaceCopy.compactTiming(minutes: $0.minutes, fromMaps: $0.fromMaps) },
            friendsLabel: BytspotSurfaceCopy.friendsLabel(friends),
            friendsCount: friends,
            busyness: busynessSummary.flatMap { BytspotSurfaceCopy.busynessLine($0, typical: busynessIsTypical) },
            schedule: schedule(plan: plan, itinerary: itinerary, focus: focus, now: now))
        return BytspotPlanActivityPresentation(planID: plan.id, state: state, staleAt: window.end)
    }

    /// A stop saved under its street address shows the place's name when the plan has one.
    static func placeName(_ title: String, item: NativePlan.Item?) -> String {
        guard title.first?.isNumber == true,
              let name = item?.destination?.name.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name.first?.isNumber == false else { return title }
        return BytspotSurfaceCopy.clamped(name)
    }

    /// What the clock says next. A time nobody stated reads "about", and an end nobody set is left out.
    private static func schedule(plan: NativePlan, itinerary: NativePlanItinerary?,
                                 focus: (phase: String, title: String, itemID: String?), now: Date) -> String? {
        func time(_ stop: NativePlanItinerary.Stop) -> String? {
            guard let arrive = NativePlanTimelineDisplay.date(stop.arriveAt), arrive > now else { return nil }
            let clock = BytspotSurfaceCopy.clock(arrive, now: now, timeZoneID: plan.timeZone)
            return stop.timeSource == nil ? "about \(clock)" : clock
        }
        let stops = itinerary?.stops ?? []
        if let index = stops.firstIndex(where: { $0.itemId == focus.itemID }) {
            if focus.phase == "Next" {
                if let at = time(stops[index]) { return at.prefix(1).uppercased() + at.dropFirst() }
            } else if index + 1 < stops.count, let at = time(stops[index + 1]) {
                return "Then \(BytspotSurfaceCopy.clamped(stops[index + 1].title, limit: 40)), \(at)"
            }
        }
        guard let end = plan.endsAt.flatMap({ ISO8601DateFormatter.partyControlDate(from: $0) }), end > now else { return nil }
        return "Until \(BytspotSurfaceCopy.clock(end, now: now, timeZoneID: plan.timeZone))"
    }

    static func drives(itinerary: NativePlanItinerary, legs: [String: NativePlanTimelineLeg]) -> [String: BytspotKnownDrive] {
        var drives: [String: BytspotKnownDrive] = [:]
        for stop in itinerary.stops {
            if let minutes = stop.travel?.atLeastMins, minutes > 0 {
                drives[stop.itemId] = BytspotKnownDrive(minutes: minutes, fromMaps: false)
            }
        }
        for (id, leg) in legs where leg.minutes >= 0 {
            drives[id] = BytspotKnownDrive(minutes: leg.minutes, fromMaps: true)
        }
        return drives
    }

    static func friendsIn(_ plan: NativePlan, selfUserID: String?) -> Int {
        plan.participants.filter { seat in
            guard seat.status == "accepted" else { return false }
            if let selfUserID { return seat.userId != selfUserID }
            return seat.role != "creator"
        }.count
    }

    static func firstStop(in items: [NativePlan.Item]) -> String {
        for item in items where item.status != "cancelled" {
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { return BytspotSurfaceCopy.clamped(title) }
            if let name = item.destination?.name.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return BytspotSurfaceCopy.clamped(name)
            }
        }
        return BytspotSurfaceCopy.noStops
    }

    static func planName(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return BytspotSurfaceCopy.clamped(trimmed.isEmpty ? "Plan" : trimmed)
    }

    private struct PlanWindow {
        var start: Date?
        var end: Date
    }

    /// Same window the arrival reminders use: a stated end, or four hours
    /// after the start. A plan the server calls active but that has no clock
    /// still gets a window, so the activity can end if the app is not opened
    /// again.
    private static func window(_ plan: NativePlan, now: Date) -> PlanWindow? {
        guard !terminal.contains(plan.lifecycle), !terminal.contains(plan.state) else { return nil }
        let start = startDate(plan)
        let statedEnd = plan.endsAt.flatMap { ISO8601DateFormatter.partyControlDate(from: $0) }
        if let start {
            let end = statedEnd ?? start.addingTimeInterval(fallbackLength)
            guard end > start else { return nil }
            return PlanWindow(start: start, end: end)
        }
        guard plan.state == "active" else { return nil }
        if let statedEnd { return statedEnd > now ? PlanWindow(start: nil, end: statedEnd) : nil }
        return PlanWindow(start: nil, end: now.addingTimeInterval(fallbackLength))
    }

    private static func startDate(_ plan: NativePlan) -> Date? {
        plan.startsAt.flatMap { ISO8601DateFormatter.partyControlDate(from: $0) }
    }

    private static func focus(itinerary: NativePlanItinerary?, items: [NativePlan.Item], now: Date) -> (phase: String, title: String, itemID: String?) {
        if let stops = itinerary?.stops, !stops.isEmpty {
            for stop in stops {
                guard let arrive = NativePlanTimelineDisplay.date(stop.arriveAt) else { continue }
                let leave = NativePlanTimelineDisplay.date(stop.leaveAt)
                    ?? arrive.addingTimeInterval(TimeInterval(max(stop.lengthMins, 1) * 60))
                if now >= arrive && now < leave {
                    return ("Now", titled(stop.title), stop.itemId)
                }
            }
            if let upcoming = stops.first(where: { stop in
                guard let arrive = NativePlanTimelineDisplay.date(stop.arriveAt) else { return false }
                return arrive > now
            }) {
                return ("Next", titled(upcoming.title), upcoming.itemId)
            }
            if let last = stops.last {
                return ("Now", titled(last.title), last.itemId)
            }
        }
        return ("Next", firstStop(in: items), nil)
    }

    private static func titled(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return BytspotSurfaceCopy.clamped(trimmed.isEmpty ? BytspotSurfaceCopy.noStops : trimmed)
    }
}

@available(iOS 16.2, *)
struct BytspotPlanActivityPresentation: Equatable {
    var planID: String
    var state: BytspotPlanActivityAttributes.ContentState
    var staleAt: Date?
}

/// Writes the widget snapshot and starts, updates, or ends the local Live
/// Activity. `pushType` stays nil: nothing is registered for push-to-start
/// or push updates.
@MainActor
enum BytspotPlanSurfaceSync {
    static func apply(
        plans: [NativePlan],
        client: BytspotAPIClient,
        now: Date = Date(),
        selfUserID: String?,
        stillCurrent: @escaping () -> Bool = { true }
    ) async {
        guard stillCurrent() else { return }
        let snapshot = BytspotPlanSurfacePolicy.widgetSnapshot(plans: plans, now: now)
        BytspotHomeWidgetStore.save(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: BytspotNextPlanWidgetKind.kind)
        guard stillCurrent() else { return }
        guard #available(iOS 16.2, *) else { return }
        await syncActivity(plans: plans, client: client, now: now, selfUserID: selfUserID, stillCurrent: stillCurrent)
    }

    static func clear() async {
        var snapshot = BytspotHomeWidgetSnapshot.empty
        snapshot.updatedAt = Date()
        BytspotHomeWidgetStore.save(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: BytspotNextPlanWidgetKind.kind)
        await BytspotPlanLiveActivityController.endAll()
    }

    /// A cancelled fetch leaves the activity already on screen alone. No plan
    /// underway ends it.
    @available(iOS 16.2, *)
    private static func syncActivity(
        plans: [NativePlan],
        client: BytspotAPIClient,
        now: Date,
        selfUserID: String?,
        stillCurrent: @escaping () -> Bool
    ) async {
        guard let plan = BytspotPlanSurfacePolicy.inProgressPlan(plans, now: now) else {
            if stillCurrent() {
                await BytspotPlanLiveActivityController.reconcile(nil, stillCurrent: stillCurrent)
            }
            return
        }
        let itinerary = try? await NativePlanAPI(client: client).itinerary(plan.id)
        guard stillCurrent() else { return }
        let drives = await knownDrives(plan: plan, itinerary: itinerary, now: now)
        guard stillCurrent() else { return }
        let presentation = BytspotPlanSurfacePolicy.activity(
            plan: plan, itinerary: itinerary, drives: drives, now: now, selfUserID: selfUserID)
        guard stillCurrent() else { return }
        await BytspotPlanLiveActivityController.reconcile(presentation, stillCurrent: stillCurrent)
    }

    private static func knownDrives(plan: NativePlan, itinerary: NativePlanItinerary?, now: Date) async -> [String: BytspotKnownDrive] {
        guard let itinerary else { return [:] }
        let points = NativePlanDisplay.timelinePoints(plan.items)
        let legs = await NativePlanTimelineETA.legs(for: itinerary, points: points, now: now)
        return BytspotPlanSurfacePolicy.drives(itinerary: itinerary, legs: legs)
    }
}

enum BytspotPlanLiveActivityController {
    @available(iOS 16.2, *)
    static func reconcile(_ presentation: BytspotPlanActivityPresentation?, stillCurrent: @escaping () -> Bool) async {
        await BytspotPlanLiveActivityRuntime.reconcile(presentation, stillCurrent: stillCurrent)
    }

    static func endAll() async {
        guard #available(iOS 16.2, *) else { return }
        await BytspotPlanLiveActivityRuntime.endAll()
    }
}

@available(iOS 16.2, *)
@MainActor
enum BytspotPlanLiveActivityRuntime {
    static func reconcile(_ presentation: BytspotPlanActivityPresentation?, stillCurrent: @escaping () -> Bool) async {
        guard stillCurrent() else { return }
        guard let presentation else {
            await endAll()
            return
        }
        let content = ActivityContent(state: presentation.state, staleDate: presentation.staleAt)
        let current = Activity<BytspotPlanActivityAttributes>.activities
        if let existing = current.first(where: { $0.attributes.planID == presentation.planID }) {
            await existing.update(content)
            await endActivities(except: existing.id)
            return
        }
        // Local only. A later push-to-start needs `pushType: .token`,
        // `Activity.pushToStartTokenUpdates`, and an APNs request with
        // `apns-push-type: liveactivity` and topic
        // `com.bytspot.app.push-type.liveactivity`. The content-state has to
        // match `BytspotPlanActivityAttributes.ContentState`, and a start
        // payload names this attributes type plus `planID`. None of that is
        // registered here.
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            let started = try Activity.request(
                attributes: BytspotPlanActivityAttributes(planID: presentation.planID),
                content: content,
                pushType: nil)
            await endActivities(except: started.id)
        } catch {
            // The system can refuse another activity, or the setting can be
            // off. The plan itself is unchanged.
        }
    }

    static func endAll() async {
        for activity in Activity<BytspotPlanActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private static func endActivities(except kept: String) async {
        for activity in Activity<BytspotPlanActivityAttributes>.activities where activity.id != kept {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
