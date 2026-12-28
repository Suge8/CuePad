import CueStore
import SwiftUI

extension Workspace {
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
