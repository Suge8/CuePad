import CueStore
import Foundation

nonisolated extension SessionListItem {
    func isCurrent(at moment: Speech.Moment) -> Bool {
        state.state != .known(.ended) || state.isWaking(by: delivery, at: moment)
    }

    static func undelivered(_ items: [SessionListItem], at moment: Speech.Moment) -> [String: Int] {
        Dictionary(items.compactMap { item in
            let count = item.undelivered(at: moment)
            return count > 0 ? (item.state.sessionID, count) : nil
        }) { first, _ in first }
    }
}

nonisolated extension SessionState {
    static func inListOrder<Item>(
        _ items: [Item], state: KeyPath<Item, SessionState>, deliveries: [String: DeliveryRequest] = [:], cue: CueDuty? = nil,
        at moment: Speech.Moment
    ) -> [Item] {
        items.enumerated()
            .map { index, item in
                let session = item[keyPath: state]
                let shown = SessionShown(session, delivery: deliveries[session.sessionID], cue: cue, at: moment)
                let waited = shown.status == .awaitsReply ? session.stateSince : .distantPast
                return (rank: shown.rank, waited: waited, offset: index, item: item)
            }
            .sorted { ($0.rank, $0.waited, $0.offset) < ($1.rank, $1.waited, $1.offset) }
            .map(\.item)
    }
}

nonisolated extension DeliveryShown.Transit {
    var label: String {
        switch self {
        case .sending: String(localized: "发送中")
        case .sent: String(localized: "已发出")
        case .delivering: String(localized: "送达中")
        case .waking: String(localized: "正在唤醒")
        case .unconfirmed: String(localized: "送达未确认")
        }
    }

    var note: String {
        switch self {
        case .sending: String(localized: "你的话发送中")
        case .sent: String(localized: "你的话已发出")
        case .delivering: String(localized: "你的话送达中")
        case .waking: String(localized: "你的话正在唤醒")
        case .unconfirmed: String(localized: "你的话送达未确认")
        }
    }
}

extension Workspace {
    /// 界面各处读会话状态的入口：落盘的那一行加上这台 Mac 上活着的进程此刻在不在出字，走 `SessionShown` 那一个推导。
    func shown(_ session: SessionState, delivery: DeliveryRequest?) -> SessionShown {
        shown(session, delivery: delivery, marks: services.sessionFeed.marks[session.sessionID])
    }

    /// 会话在它自己那一页上的状态：人正看着，没有"没读过"这回事。
    func shownOnPage(_ session: SessionState, delivery: DeliveryRequest?) -> SessionShown {
        shown(session, delivery: delivery, marks: SessionMarks(seen: .distantFuture))
    }

    func shown(_ item: SessionListItem) -> SessionShown { shown(item.state, delivery: item.delivery) }

    var cueDuty: CueDuty? { services.sessionFeed.cue }

    private func shown(_ session: SessionState, delivery: DeliveryRequest?, marks: SessionMarks?) -> SessionShown {
        #if os(macOS)
        let speaking = services.bridge.slot(sessionID: session.sessionID)?.speaking ?? false
        #else
        let speaking = false
        #endif
        return SessionShown(
            session, delivery: delivery, failed: services.sessionFeed.lastFailed[session.sessionID], marks: marks, cue: cueDuty, speaking: speaking, at: services.speech)
    }
}

nonisolated extension Question {
    var displayText: String {
        ([text] + options.map { "· \($0)" }).joined(separator: "\n")
    }
}
