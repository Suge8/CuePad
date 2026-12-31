import CueStore
import Observation
import SwiftUI

@Observable
final class SessionLaunching {
    enum Key: Hashable { case form, card(UUID) }

    fileprivate(set) var launch: SessionLaunch?
    fileprivate(set) var progress: LaunchProgress?
    /// 按下了、还没写进库的这一次；写进去就是那条请求的编号
    fileprivate(set) var sending: UUID?
    var confirmingAgain = false
    fileprivate(set) var error: String?
    @ObservationIgnored fileprivate var opened: Workspace.LaunchOpened?
    @ObservationIgnored fileprivate var again: (() -> Task<Void, Never>?)?
    @ObservationIgnored fileprivate var watching: Task<Void, Never>?

    func phase(at moment: Speech.Moment) -> LaunchProgress.Phase { progress?.phase(at: moment) ?? .idle }

    func canSubmit(at moment: Speech.Moment) -> Bool {
        sending == nil && (launch == nil || progress?.launch == launch?.request) && progress?.submission(at: moment) != .waiting
    }

    func inFlight(at moment: Speech.Moment) -> Bool {
        guard sending == nil else { return true }
        guard let launch else { return false }
        return (progress?.launch == launch.request ? phase(at: moment) : .opening).inFlight
    }

    /// 这一次开场说的那句在库里的编号
    var opening: UUID? { sending ?? launch?.request }

    func outcome(at moment: Speech.Moment) -> (text: String, failed: Bool)? {
        if let error { return (error, true) }
        return switch phase(at: moment) {
        case .failed(let failure): (failure.text, true)
        case .unconfirmed(let reason): (reason, false)
        case .missing: (String(localized: "无法查询上次新建会话的结果"), false)
        default: nil
        }
    }

    @discardableResult
    func launchAgain() -> Task<Void, Never>? {
        confirmingAgain = false
        return again?()
    }

    deinit { watching?.cancel() }

    fileprivate func reset() {
        watching?.cancel()
        (launch, progress, error, confirmingAgain, opened, again, watching) = (nil, nil, nil, false, nil, nil, nil)
    }
}

extension Workspace {
    typealias LaunchOpened = (Workspace, LaunchProgress.Claimed) -> Void
    /// `as`：这一次的请求在库里用哪个编号。交给了已有的会话、没有新开的是 nil
    typealias LaunchMaking = (_ workspace: Workspace, _ intent: SessionLaunchIntent, _ as: UUID) async throws -> SessionLaunch?

    func sessionLaunching(_ key: SessionLaunching.Key) -> SessionLaunching {
        if let launching = launches[key] { return launching }
        let launching = SessionLaunching()
        launches[key] = launching
        return launching
    }

    @discardableResult
    func submitSession(
        in place: ProjectFolders.LaunchPlace?, draft: ComposerDraft, choice: AgentModelChoice?,
        opened: @escaping LaunchOpened
    ) -> Task<Void, Never>? {
        guard let place, let host = place.host, let choice, let agent = choice.agent else { return nil }
        guard !draft.isEmpty(accepting: [.files, .cards]) else { return nil }
        let claim = claimImports(draft)
        return launch(sessionLaunching(.form), opened: opened) { [services] _, intent, id in
            let draft = await claim.settled(), card = draft.attachments.first?.card
            return try await services.launchSession(
                in: place.project.id, prompt: draft.besides(card), title: place.project.shownName, on: host, card: card, agent: agent,
                model: choice.model, thinking: choice.shownThinking, fast: choice.launchFast, intent: intent, as: id)
        }
    }

    @discardableResult
    func launch(
        _ launching: SessionLaunching, confirmedAgain: Bool = false, opened: LaunchOpened? = nil,
        _ make: @escaping LaunchMaking
    ) -> Task<Void, Never>? {
        guard launching.canSubmit(at: services.speech) else { return nil }
        if launching.progress?.submission(at: services.speech) == .confirm, !confirmedAgain {
            launching.again = { [weak self, weak launching] in launching.flatMap { self?.launch($0, confirmedAgain: true, opened: opened, make) } }
            launching.confirmingAgain = true
            return nil
        }
        let intent: SessionLaunchIntent = launching.launch.map { confirmedAgain ? .repeatingConfirmed($0.request) : .replacing($0.request) } ?? .new
        let id = UUID()
        launching.sending = id
        launching.error = nil
        return Task {
            defer {
                launching.sending = nil
                begin()
            }
            do {
                guard let launch = try await make(self, intent, id) else { return }
                watch(launching, launch, opened: opened)
            } catch CueStoreError.noAgent(let agents) {
                sayNoAgent(on: agents)
            } catch {
                // 写在它的输入框旁边（`LaunchStatusLine`）；没有输入框的那一路自己说（`Workspace.start`）
                launching.error = error.localizedDescription
            }
        }
    }

    func resume(_ key: SessionLaunching.Key, opened: LaunchOpened?) {
        let launching = sessionLaunching(key)
        if let launch = launching.launch { watch(launching, launch, opened: opened) }
    }

    func resume(_ key: SessionLaunching.Key, with launch: SessionLaunch, opened: LaunchOpened? = nil) {
        watch(sessionLaunching(key), launch, opened: opened)
    }

    static func entering(_ start: SessionStart) -> LaunchOpened {
        { workspace, claimed in
            #if os(macOS)
            workspace.newSession = nil
            workspace.show(.session(claimed.sessionID))
            #else
            guard workspace.newSession?.id == start.id else { return }
            workspace.newSession = nil
            workspace.openSession(claimed.id)
            #endif
        }
    }

    func settleLaunch(_ key: SessionLaunching.Key) {
        guard let launching = launches[key], !launching.inFlight(at: services.speech),
              launching.progress?.submission(at: services.speech) != .confirm else { return }
        launching.reset()
    }

    private func watch(_ launching: SessionLaunching, _ launch: SessionLaunch, opened: LaunchOpened?) {
        launching.opened = opened
        guard launching.launch != launch || launching.watching == nil else { return }
        launching.watching?.cancel()
        launching.launch = launch
        launching.watching = Task { [weak self, weak launching, store = services.store] in
            do {
                for try await progress in store.observe({ try launch.progress(from: $0) }) {
                    // 取消了就是又开了一次：上一次的进度读好了还在等主线程，写上去会把上一次开成的会话当成这一次的打开
                    guard let self, let launching, !Task.isCancelled else { return }
                    launching.progress = progress
                    guard let claimed = progress.claimed else { continue }
                    let opened = launching.opened
                    launching.reset()
                    begin()
                    opened?(self, claimed)
                    return
                }
            } catch is CancellationError {
            } catch {
                self?.fail(error)
            }
        }
    }
}

extension View {
    func confirmsLaunchAgain(_ launching: SessionLaunching) -> some View {
        dialog("再开一个会话？", isPresented: Bindable(launching).confirmingAgain, message: "上次可能已新建会话，再次新建可能让 Agent 重复操作。原请求会保留。", buttons: [
            DialogButton(title: "仍然新建") { launching.launchAgain() },
        ])
    }
}

extension Workspace {
    /// 开会话的那台 Mac 上没有能用的 Agent：只这一句提示（不再在卡上另写一遍），这台 Mac 上带一个去接入的钮（打开接入面板）。
    func sayNoAgent(on agents: MacAgents) {
        say(Dotted(noAgent(on: agents)), tone: .needsYou(.gone), next: agents.hostID == localHost ? connectAgents.map(Notice.Next.act) : nil)
    }

    func noAgent(on agents: MacAgents) -> String {
        agents.hostID == localHost ? String(localized: "还没有能用的 Agent")
            : String(localized: "「\(agents.shownName)」上还没有能用的 Agent，在那台 Mac 的 CuePad 里接入一个")
    }

    /// 这台 Mac 上打开接入面板；手机上没有（接入在 Mac 上做）
    var connectAgents: NoticeAction? {
        #if os(macOS)
        NoticeAction(title: String(localized: "接入"), icon: .connect) { $0.showsSetup = true }
        #else
        nil
        #endif
    }
}
