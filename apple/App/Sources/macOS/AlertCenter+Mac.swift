#if os(macOS)
import CueStore
import CueSync
import UserNotifications
import os

extension AlertCenter: CueNotifying {
    func post(_ message: UUID, title: String, body: String) async {
        await post(AlertMessage(cue: message, title: title, body: body))
    }

    /// CuePad 在前台时系统要呈现一条通知：发出之后才关掉这种提示、才开着那一页的，不呈现；其余同后台，系统横幅
    /// （遵守专注模式）。不在窗口里另出提示条：macOS 27 实测前台回复里只要带 `.sound`，系统照样弹横幅。
    func present(_ route: AlertRoute) async -> UNNotificationPresentationOptions {
        await reach(route) == .banner ? [.banner, .sound, .list] : []
    }

    /// 一条提示在这台 Mac 上怎么到你。你在这台上正开着那一页也响一声：人在电脑前不等于在看屏幕；
    /// 横幅只在哪台 Mac 都没开着那一页时弹，正看着的不用它再说一遍。开着那一页的是另一台 Mac 时这台不出声
    enum Reach { case ring, banner }

    func reach(_ route: AlertRoute) async -> Reach? {
        guard let kind = route.kind, let subject = route.subject else { return .banner }
        guard let services = workspace?.services, services.settings.alerts[kind] else { return nil }
        return switch await services.reach(subject) {
        case .alert: .banner
        case .wake: watches(subject, services.viewer.viewing) ? .ring : nil
        case nil: nil
        }
    }

    private func watches(_ subject: AlertSubject, _ viewing: ViewerKeeper.Viewing) -> Bool {
        switch subject {
        case .cue: viewing.cue
        case .session(let id, _): viewing.sessions.contains { $0.id == id }
        }
    }
}
#endif
