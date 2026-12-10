import ActivityKit
import CueStore
import SwiftUI
import WidgetKit

@main
struct CuePadWidgets: WidgetBundle {
    var body: some Widget {
        DefaultProjectWidget()
        CueWidget()
        CueActivityWidget()
    }
}

struct CueActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CueActivityAttributes.self) { context in
            CueActivityViews(context.state, at: .now).lockScreen
                .widgetURL(DeepLink.cue.url)
        } dynamicIsland: { context in
            let views = CueActivityViews(context.state, at: .now)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { views.expandedLeading }
                DynamicIslandExpandedRegion(.trailing) { views.expandedTrailing }
                DynamicIslandExpandedRegion(.bottom) { views.expandedBottom }
            } compactLeading: {
                views.compactLeading
            } compactTrailing: {
                views.compactTrailing
            } minimal: {
                views.minimal
            }
            .keylineTint(views.keyline)
            .widgetURL(DeepLink.cue.url)
        }
    }
}

struct SnapshotEntry<S: SnapshotFile>: TimelineEntry {
    let date: Date
    let snapshot: S?
}

struct SnapshotProvider<S: SnapshotFile>: TimelineProvider {
    let empty: S
    var timeline: (S, Date) -> [SnapshotEntry<S>] = { [SnapshotEntry(date: $1, snapshot: $0)] }

    func placeholder(in context: Context) -> SnapshotEntry<S> { SnapshotEntry(date: .now, snapshot: empty) }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry<S>) -> Void) { completion(entries()[0]) }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry<S>>) -> Void) {
        completion(Timeline(entries: entries(), policy: .never))
    }

    private func entries() -> [SnapshotEntry<S>] {
        let directory = (try? LibraryLocation.resolve())?.snapshotsDirectory
        guard let snapshot = directory.flatMap({ Snapshots.read(S.self, from: $0) }) else {
            return [SnapshotEntry(date: .now, snapshot: nil)]
        }
        return timeline(snapshot, .now)
    }
}

extension CueNow {
    /// 显示的内容变的时刻，加上天换段的时刻（小组件的天跟着钟点换，`SkyPeriod`）
    static func timeline(_ now: CueNow, from date: Date) -> [SnapshotEntry<CueNow>] {
        let changes = Array(sequence(first: date) { now.nextShownChange(after: $0) })
        return Set(changes + SkyPeriod.turns(after: date)).sorted().map { SnapshotEntry(date: $0, snapshot: now.shown(at: $0)) }
    }
}

struct CueWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: CueNow.widgetKind, provider: SnapshotProvider(empty: CueNow.empty, timeline: CueNow.timeline)) { entry in
            WidgetViews.cue(entry.snapshot ?? .empty, at: entry.date)
        }
        .contentMarginsDisabled()
        .configurationDisplayName("Cue")
        .description("它此刻在做什么、手上几件活、几件等你，点一下和它说话。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct DefaultProjectWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: DefaultProjectSnapshot.widgetKind, provider: SnapshotProvider(empty: DefaultProjectSnapshot(name: Project.defaultName, cards: [], total: 0))) { entry in
            WidgetViews.defaultProject(entry.snapshot, at: entry.date)
        }
        .contentMarginsDisabled()
        .configurationDisplayName("默认")
        .description("最近记下的灵感，点一下对 Cue 说。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
