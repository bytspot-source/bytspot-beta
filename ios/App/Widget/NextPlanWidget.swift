import SwiftUI
import WidgetKit

enum BytspotWidgetStyle {
    static let navy = Color(red: 0.086, green: 0.106, blue: 0.227)
    static let ink = Color(red: 0.043, green: 0.051, blue: 0.125)
    static let cyan = Color(red: 0.0, green: 0.749, blue: 1.0)
    static let purple = Color(red: 0.659, green: 0.333, blue: 0.969)
    static let primary = Color.white.opacity(0.96)
    static let secondary = Color.white.opacity(0.72)

    static var background: LinearGradient {
        LinearGradient(colors: [navy, ink], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private extension View {
    @ViewBuilder func bytspotWidgetBackground() -> some View {
        if #available(iOS 17.0, *) {
            containerBackground(for: .widget) { BytspotWidgetStyle.background }
        } else {
            background(BytspotWidgetStyle.background)
        }
    }
}

struct BytspotNextPlanWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: BytspotNextPlanWidgetKind.kind, provider: BytspotNextPlanProvider()) { entry in
            BytspotNextPlanView(content: entry.content)
        }
        .configurationDisplayName("Next plan")
        .description("Your next Bytspot plan, or Discover when you don't have one.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct BytspotNextPlanEntry: TimelineEntry {
    let date: Date
    let content: BytspotHomeWidgetContent
}

struct BytspotNextPlanProvider: TimelineProvider {
    func placeholder(in context: Context) -> BytspotNextPlanEntry {
        BytspotNextPlanEntry(date: Date(), content: .findSpot)
    }

    func getSnapshot(in context: Context, completion: @escaping (BytspotNextPlanEntry) -> Void) {
        let now = Date()
        let content = BytspotHomeWidgetModel.content(snapshot: BytspotHomeWidgetStore.load(), now: now)
        completion(BytspotNextPlanEntry(date: now, content: content))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BytspotNextPlanEntry>) -> Void) {
        let now = Date()
        let moments = BytspotHomeWidgetModel.moments(snapshot: BytspotHomeWidgetStore.load(), now: now)
        let entries = moments.map { BytspotNextPlanEntry(date: $0.date, content: $0.content) }
        let policy: TimelineReloadPolicy = entries.count > 1
            ? .atEnd
            : .after(now.addingTimeInterval(6 * 3600))
        completion(Timeline(entries: entries, policy: policy))
    }
}

struct BytspotNextPlanView: View {
    @Environment(\.widgetFamily) private var family
    let content: BytspotHomeWidgetContent

    var body: some View {
        VStack(alignment: .leading, spacing: family == .systemMedium ? 8 : 5) {
            Text(content.eyebrow)
                .font(.system(size: 11, weight: .heavy))
                .tracking(0.8)
                .foregroundStyle(BytspotWidgetStyle.cyan)
            Text(content.title)
                .font(.system(size: family == .systemMedium ? 22 : 17, weight: .bold))
                .foregroundStyle(BytspotWidgetStyle.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Text(content.detail)
                .font(.system(size: family == .systemMedium ? 15 : 13, weight: .semibold))
                .foregroundStyle(BytspotWidgetStyle.secondary)
                .lineLimit(2)
            if let footnote = content.footnote {
                Text(footnote)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(content.isFindSpot ? BytspotWidgetStyle.secondary : BytspotWidgetStyle.purple)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .bytspotWidgetBackground()
        .widgetURL(content.url)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content.accessibilityLabel)
    }
}
