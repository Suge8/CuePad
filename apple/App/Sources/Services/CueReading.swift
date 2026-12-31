import CueStore
import Foundation

nonisolated enum CueReading {
    struct Read: Equatable, Sendable {
        let digest: CueDigest
        let widget: WidgetContent?
        let activity: ActivityRead?

        static func read(from store: isolated CueStore, widget: Bool) throws -> Read {
            try read(from: store, widget: widget, tally: try store.cueTally(), done: try store.tasksDoneByDay())
        }

        /// 小组件自己读的那份。
        static func lastHeard(from store: isolated CueStore) throws -> Read { try store.asLastHeard { try read(from: store, widget: true) } }

        /// 个数与做完的那几件取传进来的那份（共用的那次读取，`SessionFeed.Page`），不另读。
        static func read(from store: isolated CueStore, widget: Bool, tally: CueTally, done: DoneByDay) throws -> Read {
            let destinations = widget ? [] : try store.activityDestinations()
            return Read(
                digest: try CueDigest.read(from: store, tally: tally, done: done), widget: widget ? try store.widgetContent() : nil,
                activity: destinations.isEmpty ? nil : ActivityRead(destinations: destinations, publisher: try store.activityPublisher()))
        }
    }

    struct ActivityRead: Equatable, Sendable {
        let destinations: [ActivityDestination]
        let publisher: String?
    }
}
