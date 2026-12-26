import ActivityKit
import SwiftUI
import WidgetKit

/// Lock Screen and Dynamic Island for a plan that is already underway.
/// Tapping opens that plan with the same link the home-screen widget uses.
/// The extension deployment target is iOS 16.2, which is when this API exists.
struct BytspotPlanLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BytspotPlanActivityAttributes.self) { context in
            BytspotPlanLockScreen(state: context.state)
                .activityBackgroundTint(BytspotWidgetStyle.ink)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(BytspotSurfaceLink.plan(id: context.attributes.planID))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 7) {
                        BytspotPlanMark(size: 20)
                        Text(BytspotSurfaceCopy.activityEyebrow(phase: context.state.phase))
                            .font(.system(size: 12, weight: .heavy))
                            .foregroundStyle(BytspotWidgetStyle.cyan)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.friendsLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(BytspotWidgetStyle.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    BytspotPlanDetails(state: context.state)
                        .padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: "mappin.and.ellipse")
                    .foregroundStyle(BytspotWidgetStyle.cyan)
                    .accessibilityLabel(context.state.phase)
            } compactTrailing: {
                Text(BytspotPlanLiveActivityCompact.trailing(context.state))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(BytspotWidgetStyle.primary)
                    .lineLimit(1)
            } minimal: {
                Image(systemName: "mappin")
                    .foregroundStyle(BytspotWidgetStyle.cyan)
                    .accessibilityLabel(context.state.stopTitle)
            }
            .widgetURL(BytspotSurfaceLink.plan(id: context.attributes.planID))
            .keylineTint(BytspotWidgetStyle.purple)
        }
    }
}

enum BytspotPlanLiveActivityCompact {
    /// A short drive time when the app has one. Otherwise how many friends
    /// are in, or the phase when it's just you and there's no drive time.
    static func trailing(_ state: BytspotPlanActivityAttributes.ContentState) -> String {
        if let compact = state.compactTiming { return compact }
        if state.friendsCount > 0 { return "\(state.friendsCount)" }
        return state.phase
    }
}

/// The Bytspot mark. Sized for the Lock Screen card and the Dynamic Island.
struct BytspotPlanMark: View {
    var size: CGFloat = 22

    var body: some View {
        Image("BytspotMark")
            .resizable()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The system adds no margin of its own, so the padding here is what keeps
/// text clear of the card's rounded corners.
struct BytspotPlanLockScreen: View {
    let state: BytspotPlanActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                BytspotPlanMark()
                Text(BytspotSurfaceCopy.activityEyebrow(phase: state.phase))
                    .font(.system(size: 12, weight: .heavy))
                    .tracking(0.6)
                    .foregroundStyle(BytspotWidgetStyle.cyan)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(state.friendsLabel)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(BytspotWidgetStyle.secondary)
                    .lineLimit(1)
            }
            BytspotPlanDetails(state: state)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Opens the plan")
    }

    private var accessibilityLabel: String {
        [BytspotSurfaceCopy.activityEyebrow(phase: state.phase).capitalized, state.planName, state.stopTitle, state.timing,
         state.schedule, state.friendsLabel, state.busyness]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}

/// The plan, where it is now, and when it moves on. Shared by the Lock Screen
/// and the open Dynamic Island.
struct BytspotPlanDetails: View {
    let state: BytspotPlanActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(state.planName)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(BytspotWidgetStyle.primary)
                .lineLimit(1)
            HStack(spacing: 5) {
                Image(systemName: "mappin.circle.fill").foregroundStyle(BytspotWidgetStyle.cyan)
                Text(state.stopTitle).foregroundStyle(BytspotWidgetStyle.primary).lineLimit(1)
                if let timing = state.timing {
                    Text("· \(timing)").foregroundStyle(BytspotWidgetStyle.secondary).lineLimit(1).layoutPriority(1)
                }
            }
            .font(.system(size: 14, weight: .semibold))
            if let busyness = state.busyness {
                Text(busyness)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BytspotWidgetStyle.secondary)
                    .lineLimit(1)
            }
            HStack(spacing: 8) {
                if let schedule = state.schedule {
                    Text(schedule).foregroundStyle(BytspotWidgetStyle.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                HStack(spacing: 3) {
                    Text(BytspotSurfaceCopy.openPlan)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(BytspotWidgetStyle.cyan)
                .fixedSize()
            }
            .font(.system(size: 13, weight: .semibold))
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
