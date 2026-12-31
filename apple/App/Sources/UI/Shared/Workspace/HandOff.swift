import CueStore
import Foundation

/// 任务交给谁。`planned`：手上有接着能做的会话就交给它，没有就开一条（`CueStore.handOffPlan`）；`fresh`：一定新开；`session`：他挑的那条开着的。
nonisolated enum HandOffTarget: Equatable { case planned, fresh, session(String) }

extension Workspace {
    /// 不进那一页就开工：行尾的纸飞机、拖进进行中。交给了谁、去哪看写在提示上，没开成也说一声；上次开成没开成还说不准的，进那一页去看。
    @discardableResult
    func start(_ leaf: Card) -> Task<Void, Never>? {
        let task = leaf.id, launching = sessionLaunching(.card(task))
        guard let handing = handOff(task, says: true) else {
            if !launching.inFlight(at: services.speech) { enter(task: task) }
            return nil
        }
        return Task { [weak self] in
            await handing.value
            for await waits in Observations({ self.map { launching.inFlight(at: $0.services.speech) } }) where waits != true { break }
            guard let self, let outcome = launching.outcome(at: services.speech), !shownRoutes.contains(.task(task)) else { return }
            say(Dotted(String(localized: "开始失败：\(outcome.text)")), tone: .failure, next: .go(.task(task)))
        }
    }

    /// 把任务交给 Agent。`first`：交之前先办的（正写着的先存下）。有了会话，开着它的那一页跟着变成那条对话（`begin`）。
    @discardableResult
    func handOff(_ task: UUID, to target: HandOffTarget = .planned, says: Bool = false, first prepare: @escaping () async throws -> Void = {}) -> Task<Void, Never>? {
        let key = SessionLaunching.Key.card(task)
        if sessionLaunching(key).launch == nil {
            do {
                if let pending = try services.store.snapshot({ try SessionLaunch.unresolved(of: task, in: $0) }).value {
                    adopt(task, pending)
                    return nil
                }
            } catch {
                fail(error)
                return nil
            }
        }
        return launch(sessionLaunching(key), opened: Self.beginning(task)) { [services] workspace, intent, id in
            let store = services.store
            try await prepare()
            if case .session(let session) = target { try await store.bindSession(session, to: task) }
            let plan = try await store.handOffPlan(task, host: workspace.localHost, fresh: target == .fresh)
            switch plan.destination {
            case .session(let session, let title, let host):
                guard let host = host ?? workspace.localHost else { throw CueStoreError.noMac }
                let said = try await store.opening(of: plan.leaf, false)
                workspace.begin(task, as: session)
                if says { workspace.say("已交给「\(title)」", next: .go(.task(task))) }
                await workspace.speak(said, to: .session(SendTarget(kind: .piSession, name: title, ref: session), host: host, mode: .send, card: task), as: id).value
                return nil
            case .launch(let project, let host):
                let choice = try services.settings.launchChoice(on: try await store.macAgents(on: host), in: project)
                let title = if let name = plan.name { name } else { try await store.project(project)?.shownName ?? "" }
                let launch = try await services.launchSession(
                    in: project, prompt: nil, title: title, on: host, card: task, agent: choice.agent!,
                    model: choice.model, thinking: choice.shownThinking, fast: choice.launchFast, intent: intent, as: id)
                if says { workspace.say("已交给 \(choice.agent!.name)", next: .go(.task(task))) }
                return launch
            }
        }
    }

    func followUnresolvedLaunches() async {
        do {
            for try await pending in services.store.observe({ try $0.latestUnresolvedLaunches().compactMapValues(SessionLaunch.init) }) {
                for (task, launch) in pending where sessionLaunching(.card(task)).launch == nil { adopt(task, launch) }
            }
        } catch is CancellationError {
        } catch {
            fail(error)
        }
    }

    func launchUnsettled(_ task: UUID) -> Bool {
        switch sessionLaunching(.card(task)).phase(at: services.speech) {
        case .unconfirmed, .missing: true
        default: false
        }
    }

    func isLaunching(_ task: UUID, in agents: AgentLinks) -> Bool {
        agents.launching[task] != nil && !launchUnsettled(task)
    }

    private func adopt(_ task: UUID, _ launch: SessionLaunch) { resume(.card(task), with: launch, opened: Self.beginning(task)) }

    private static func beginning(_ task: UUID) -> LaunchOpened { { $0.begin(task, as: $1.sessionID) } }
}

nonisolated extension SessionLaunch {
    static func unresolved(of task: UUID, in store: isolated CueStore) throws -> SessionLaunch? {
        try store.unresolvedLaunches(for: task).first.flatMap(SessionLaunch.init)
    }

    init?(_ request: DeliveryRequest) {
        guard let token = request.launch?.token else { return nil }
        self.init(request: request.id, token: token)
    }
}
