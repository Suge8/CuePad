import CueStore
import Foundation

/// 键盘上对着"此刻这个会话"的几个动作（Mac 的菜单、iPad 外接键盘）。`focused` 是焦点所在的那一块，焦点不在哪一块里时是 nil。
extension Workspace {
    /// 焦点那一块里的会话；焦点不在会话里时是这一排最左的会话（手机是此刻这一页的）。
    func keyedSession(focused: Column?) -> (route: SessionRoute, column: Column)? {
        switch navigation {
        case .narrow(let state):
            guard case .session(let route)? = state.path.last else { return nil }
            return (route, .main)
        case .wide:
            if let focused, let route = session(in: focused) { return (route, focused) }
            return panes.indices.lazy.compactMap { index in self.panes[index].session.map { ($0, Column(index: index)) } }.first
        }
    }

    /// 照会话条上的次序（`SessionRailRows.ordered`）换到上一个、下一个，到头绕回；换在原来那一块里。
    func stepSession(by step: Int, focused: Column?) {
        let order = SessionRailRows(services.sessionFeed.rail, pulse: pulse(of:), at: services.speech).ordered(in: catalog?.projects ?? [])
        guard !order.isEmpty else { return say("侧栏里没有会话", tone: .plain(.session)) }
        let keyed = keyedSession(focused: focused)
        let at = keyed.flatMap { keyed in order.firstIndex { $0.session.id == keyed.route.id } }
        let next = at.map { ($0 + step + order.count) % order.count } ?? (step > 0 ? 0 : order.count - 1)
        openSession(order[next].session.id, sessionID: order[next].session.sessionID, in: keyed?.column ?? .main)
    }

    /// 焦点所在的那处对话走一步；没有会话开着时是 Cue 的。
    func stepChat(_ step: ChatStep, focused: WideSlot?) {
        let session = focused == .cue ? nil : keyedSession(focused: focused?.column)?.route.id
        chatStep = ChatStepRequest(step: step, place: session.map(ChatPlace.session) ?? .cue)
    }

    /// 等你的卡里排在此刻这个后面的那一个，到头绕回；此刻的不在里面时是第一个。
    func showNextWaiting(focused: Column?) {
        let waiting = SessionRailRows(services.sessionFeed.rail, pulse: pulse(of:), at: services.speech).waiting
        guard !waiting.isEmpty else { return say("没有等你的会话", tone: .plain(.session)) }
        let keyed = keyedSession(focused: focused)
        let at = keyed.flatMap { keyed in waiting.firstIndex { $0.session.id == keyed.route.id } }
        let next = waiting[at.map { ($0 + 1) % waiting.count } ?? 0].session
        openSession(next.id, sessionID: next.sessionID, in: keyed?.column ?? .main)
    }

    /// 此刻这个会话在跑、停得下来时的它（回复框上的停止钮同一条件，`MacDelivery.button`）。
    func interruptible(focused: Column?) -> SessionState? {
        guard let route = keyedSession(focused: focused)?.route,
              let item = services.sessionFeed.live.first(where: { $0.state.id == route.id }) else { return nil }
        let session = pulse(of: item).session ?? item.state
        return session.canStop ? session : nil
    }

    func interrupt(focused: Column?) {
        guard let session = interruptible(focused: focused) else { return }
        Task { await stop(SessionAddress(session)) }
    }
}
