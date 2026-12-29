import Foundation

extension Workspace {
    var narrowTab: NarrowTab { if case .narrow(let state) = navigation { state.tab } else { .cue } }

    func narrowStack(_ tab: NarrowTab) -> [Route] { if case .narrow(let state) = navigation { state.stack(of: tab) } else { [] } }

    /// 系统导航栈报来的那一摞（滑回、点返回、再点一次所在的格退到根）。
    func setNarrowPath(_ next: [Route], on tab: NarrowTab) {
        guard case .narrow(var state) = navigation, state.stack(of: tab) != next else { return }
        if let route = next.last { remember(route) }
        state.set(next, on: tab)
        navigation = .narrow(state)
    }

    func turn(to tab: NarrowTab) {
        guard case .narrow(var state) = navigation, state.tab != tab else { return }
        openTask = nil
        remember(tab.root)
        state.turn(to: tab)
        navigation = .narrow(state)
    }

    func showNarrow(_ route: Route) {
        if case .session = route { pushNarrow(route) } else { selectNarrow(route) }
    }

    func selectNarrow(_ route: Route) {
        guard case .narrow(var state) = navigation else { return }
        remember(route)
        state.select(route, over: parent(of: route))
        navigation = .narrow(state)
    }

    func pushNarrow(_ route: Route) {
        guard case .narrow(var state) = navigation else { return }
        remember(route)
        state.push(route)
        navigation = .narrow(state)
    }

    var ideaDock: IdeaDock? { if case .narrow(let state) = navigation { state.dock } else { nil } }
    var pickingDock: Bool { ideaDock.map { $0.session == nil } ?? false }

    func pickDock(_ card: UUID) {
        guard case .narrow(var state) = navigation else { return }
        state.select(.cue)
        state.dock = IdeaDock(card: card)
        navigation = .narrow(state)
        say("选一个会话", tone: .pick, next: .act(NoticeAction(title: String(localized: "取消"), icon: .close) { $0.setDock(nil) }))
    }

    func setDock(_ dock: IdeaDock?) {
        guard case .narrow(var state) = navigation else { return }
        state.dock = dock
        navigation = .narrow(state)
    }
}
