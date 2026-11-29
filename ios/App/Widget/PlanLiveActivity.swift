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
                .activitySystemActionForegroundColor(BytspotWidgetStyle.cyan)
                .widgetURL(BytspotSurfaceLink.plan(id: context.attributes.planID))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.state.phase)
                        .font(.system(size: 13, weight: .heavy))
                        .foregroundStyle(BytspotWidgetStyle.cyan)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.friendsLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(BytspotWidgetStyle.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.planName)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(BytspotWidgetStyle.primary)
                            .lineLimit(1)
                        Text(context.state.stopTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(BytspotWidgetStyle.secondary)
                            .lineLimit(1)
                        if let timing = context.state.timing {
                            Text(timing)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(BytspotWidgetStyle.purple)
                                .lineLimit(1)
                        }
                        if let busyness = context.state.busyness {
                            Text(busyness)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(BytspotWidgetStyle.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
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

struct BytspotPlanLockScreen: View {
    let state: BytspotPlanActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(state.phase)
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(BytspotWidgetStyle.cyan)
                Spacer(minLength: 8)
                Text(state.friendsLabel)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BytspotWidgetStyle.secondary)
                    .lineLimit(1)
            }
            Text(state.planName)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(BytspotWidgetStyle.primary)
                .lineLimit(1)
            Text(state.stopTitle)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(BytspotWidgetStyle.secondary)
                .lineLimit(1)
            if let timing = state.timing {
                Text(timing)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(BytspotWidgetStyle.purple)
                    .lineLimit(1)
            }
            if let busyness = state.busyness {
                Text(busyness)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BytspotWidgetStyle.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        [state.phase, state.planName, state.stopTitle, state.timing, state.friendsLabel, state.busyness]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}
