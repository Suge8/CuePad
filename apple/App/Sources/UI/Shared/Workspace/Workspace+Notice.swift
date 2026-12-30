import CueStore
import SwiftUI

extension Workspace {
    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let text: Dotted
        var tone = Tone.done
        var next: Next?
        var sound: Sound?
        /// 声与触感已经在别处给过了：状态的变化照轻重表给（`StateMark`）
        var quiet = false
        /// 他点了上面的钮，结果还没回来：提示在原处等着，结果接着写在它身上
        var acted: ContinuousClock.Instant?

        var isError: Bool { tone == .failure }
        var takesHits: Bool { next != nil || isError }
        var link: Route? { if case .go(let route) = next { route } else { nil } }
        var alert: SessionAlert? { if case .session(let alert) = tone { alert } else { nil } }
        var action: NoticeAction? { if case .act(let action) = next { action } else { nil } }

        /// 一条提示至多一个去处：点整条过去，或者点行尾的钮做一件事。
        enum Next: Equatable {
            case go(Route)
            case act(NoticeAction)

            static func undo(_ what: LocalizedStringResource, _ run: @escaping Undo) -> Self {
                .act(NoticeAction(title: String(localized: "撤销"), icon: .undo, undoes: String(localized: what)) { _ in try await run() })
            }
        }

        /// 这一条说的是哪一类事，前面的图形与它的颜色都由此定；字一律是墨色。
        enum Tone: Equatable {
            case done
            /// 只是告诉他一声，或东西收走了
            case plain(Icon)
            /// 等他处理
            case needsYou(Icon)
            case failure
            case session(SessionAlert)
            case pick
        }
    }

    struct NoticeAction: Equatable {
        let token = NSObject()
        let title: String
        /// 没有认得出的图形时钮上写字
        var icon: Icon?
        var undoes: String?
        let run: @MainActor (Workspace) async throws -> Void
        static func == (lhs: NoticeAction, rhs: NoticeAction) -> Bool { lhs.token === rhs.token }
    }

    private static let briefNotice: Duration = .seconds(4)
    private static let lastingNotice: Duration = .seconds(8)
    private static let graceNotice: Duration = .seconds(2)

    /// 会话条开着、看得见（宽屏里放得下；手机的侧栏拉出来就是）：提示在它底部，不盖在它顶上那几行上。
    var noticeInRail: Bool { sidebarOpen && (layout == .narrow || wideSizes?.railFits == true) }
    var noticeOnHead: Bool { notice != nil && !noticeInRail }

    func say(_ text: Dotted, tone: Notice.Tone = .done, next: Notice.Next? = nil, sound: Sound? = nil, quiet: Bool = false) {
        var notice = Notice(text: text, tone: tone, next: next, sound: sound, quiet: quiet)
        let action = notice.action
        if sound == nil { notice.sound = notice.isError ? .fail : action?.undoes != nil && !quiet ? .act : nil }
        self.notice = notice
        noticeDue = .now + (action != nil || notice.isError ? Self.lastingNotice : Self.briefNotice)
        if let action, let what = action.undoes { remember(action.token, what) { try await action.run($0) } }
        holdNotice(false)
    }

    func say(_ text: LocalizedStringResource, tone: Notice.Tone = .done, next: Notice.Next? = nil, sound: Sound? = nil, quiet: Bool = false) {
        say(Dotted(String(localized: text)), tone: tone, next: next, sound: sound, quiet: quiet)
    }

    func fail(_ error: any Error) {
        say(Dotted(error.localizedDescription), tone: .failure)
    }

    func holdNotice(_ held: Bool) {
        noticeTask?.cancel()
        guard !held, let notice, notice.acted == nil, notice.tone != .pick else { return }
        let due = max(noticeDue, .now + Self.graceNotice)
        noticeTask = Task { [weak self, id = notice.id] in
            guard (try? await Task.sleep(until: due)) != nil, self?.notice?.id == id else { return }
            self?.notice = nil
        }
    }

    /// 点了提示上的钮。撤销的那一条就是系统撤销最上面那条时走系统撤销，撤过的不留在"编辑 › 撤销"里；
    /// 其间又打过字（最上面是打字的那一步）就直接撤、把它那一条的内容拿掉：系统撤销只能从最上面撤，那里会剩一步空的。
    /// 提示不先收走：撤销的结果写在同一颗胶囊里；没有结果要说的，等钮上的图形转完一圈才收。
    func run(_ action: NoticeAction) {
        if notice?.action == action {
            guard notice?.acted == nil else { return }
            notice?.acted = .now
            holdNotice(true)
        }
        guard let what = action.undoes else {
            return attempt {
                try await action.run(self)
                guard self.notice?.action == action, let acted = self.notice?.acted else { return }
                if !Motion.reduced { try? await Task.sleep(until: acted + Motion.Spin.beat) }
                if self.notice?.action == action { self.notice = nil }
            }
        }
        if let undoManager, undoManager.canUndo, undoManager.undoActionName == what { return undoManager.undo() }
        undoManager?.removeAllActions(withTarget: action.token)
        undo(what) { try await action.run($0) }
    }

    func undoable(_ what: LocalizedStringResource, _ run: @escaping Undo) {
        remember(NSObject(), String(localized: what)) { _ in try await run() }
    }

    private func remember(_ token: NSObject, _ what: String, _ run: @escaping @MainActor (Workspace) async throws -> Void) {
        guard let undoManager else { return }
        // 系统撤销不攥着主人：这一条在，它就得在，由闭包攥住
        undoManager.registerUndo(withTarget: token) { [weak self, token] _ in
            _ = token
            self?.undo(what, run)
        }
        undoManager.setActionName(what)
    }

    private func undo(_ what: String, _ run: @escaping @MainActor (Workspace) async throws -> Void) {
        attempt {
            try await run(self)
            self.say("已撤销：\(what)", tone: .plain(.undo), sound: .undo)
        }
    }
}

extension View {
    func followsUndo(_ workspace: Workspace) -> some View { modifier(UndoFollower(workspace: workspace)) }
}

private struct UndoFollower: ViewModifier {
    let workspace: Workspace
    @Environment(\.undoManager) private var undoManager

    func body(content: Content) -> some View {
        content.onChange(of: undoManager, initial: true) { workspace.undoManager = undoManager }
    }
}
