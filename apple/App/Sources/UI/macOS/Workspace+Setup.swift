#if os(macOS)
import CueBridge
import CueStore
import Foundation

extension Workspace {
    func offerSetup() {
        showsSetup = cue.hostID == nil && services.settings.connectedAgents.isEmpty
    }

    enum SetupCue: Equatable {
        case none
        case waiting(String)
        case needsAgent
        case enable
    }

    func setupCue(here: MacAgents) -> SetupCue {
        switch CueGate.of(services, running: cue.canHear ? cue.hostID : nil, name: cue.hostName) {
        case .runs: return .none
        case .waiting(let why): return .waiting(why)
        case .open:
            return here.kinds.isEmpty ? .needsAgent : .enable
        }
    }

    /// 设置页那一排的顺序（`AgentKind.allCases`）里，能直接接入的在前，装了要登录的其次，没装的最后（`SetupStep.stage`）。
    func setupRows(here: MacAgents) -> [SetupRow] {
        let needsAgent = setupCue(here: here) == .needsAgent
        let rows = AgentKind.allCases.compactMap { kind in
            setupStep(kind, here: here).map { SetupRow(kind: kind, step: $0) }
        }.filter { $0.step.isActionable || needsAgent }
        return rows.enumerated().sorted { ($0.element.step.stage, $0.offset) < ($1.element.step.stage, $1.offset) }.map(\.element)
    }

    /// 这台 Mac 上这一家下一步要做什么：接入面板的行与设置页的圆钮读同一份
    var localSetup: MacAgents { localAgents ?? MacAgents(hostID: services.hostID, agents: [], modifiedAt: .distantPast) }

    func setupStep(_ kind: AgentKind, here: MacAgents) -> SetupStep? {
        let agents = services.agents
        var failure: String?
        switch agents.jobs[kind] {
        case .installing(let since, let stage): return .installing(since: since, stage: stage)
        case .loggingIn: return .loggingIn
        case .failed(let why): failure = why
        case nil: break
        }
        guard let status = agents.status(kind) else { return .checking }
        guard status.isAvailable else { return status.lacking.map(SetupStep.needs) ?? .install(failure) }
        let problem = here.problem(kind)
        if problem == .notLoggedIn { return .logIn(failure) }
        if services.connectableAgents.contains(kind) {
            return problem.flatMap { $0 == .notInstalled ? nil : .unusable($0.description) } ?? .connect
        }
        switch problem {
        case nil, .notInstalled?: return failure.map(SetupStep.problem) ?? (here.kinds.contains(kind) ? nil : .checking)
        case let reason?: return .problem(reason.description)
        }
    }

    func installAgent(_ kind: AgentKind) async {
        do { try await services.installAgent(kind) } catch { fail(error) }
    }

    func logIn(_ kind: AgentKind) async {
        guard kind.facts.login != nil else {
            do { try await services.agents.openPiLogin() } catch { fail(error) }
            return
        }
        await services.agents.logIn(kind)
        await recheckAgents()
    }

    /// 要在这台 Mac 上启用 Cue、却没有一家能用：先开接入面板
    func setsUpFirst(_ host: CueSettings.Host?) -> Bool {
        guard let host, host.isHere, !host.usable else { return false }
        showsSetup = true
        return true
    }

    func recheckAgents() async {
        do { try await services.macAgents.record(redetecting: true) } catch { fail(error) }
    }

    func setUp(connecting kinds: [AgentKind], enablingCue: Bool) async -> SetupFailures {
        services.connectAgents(kinds)
        var failures = SetupFailures()
        guard enablingCue else { return failures }
        do {
            try await services.enableCue(on: services.hostID, moving: false)
            show(.cue)
        } catch CueEnableError.noRuntime(_, let why) {
            failures.cue = why
        } catch {
            failures.cue = error.localizedDescription
        }
        return failures
    }
}

struct SetupRow: Equatable, Identifiable {
    let kind: AgentKind
    let step: SetupStep
    var id: AgentKind { kind }
}

extension [SetupRow] {
    /// 还没有一家能用时推荐的那一家：最靠前的、能直接点安装或登录的（要先装 Node 的不算）；已经有一家在装就不再推荐
    var lead: AgentKind? {
        if contains(where: { if case .installing = $0.step { true } else { false } }) { return nil }
        return first { row in
            switch row.step {
            case .install, .logIn, .loggingIn: true
            default: false
            }
        }?.kind
    }
}

enum SetupStep: Equatable {
    case checking
    case install(String?)
    case needs(InstallPrerequisite)
    case installing(since: Date, stage: InstallStage?)
    case logIn(String?)
    case loggingIn
    case connect
    case unusable(String)
    case problem(String)

    /// 要登录、登录中时的动作钮、旁边那句与算不算出错；面板的行与圆钮的气泡同一套
    func login(_ kind: AgentKind) -> SetupLogin? {
        let terminal = kind.facts.login == nil
        switch self {
        case .logIn(let failure):
            let line = failure.map { Dotted($0) } ?? (terminal ? Dotted(String(localized: "在 \(kind.name) 里输入 /login")) : nil)
            return SetupLogin(action: terminal ? "打开终端" : "登录", line: line, failed: failure != nil, inProgress: false, help: terminal ? nil : "在浏览器里登录")
        case .loggingIn:
            return SetupLogin(action: "重新登录", line: Dotted(String(localized: "在浏览器里登录完回到这里")), failed: false, inProgress: true, help: nil)
        default:
            return nil
        }
    }

    /// 接入面板里按它排：装好登录了的、装了还差一步的、没装的（正在装的也算，留在点它的地方；前两档有行时收起）
    enum Stage: Comparable { case ready, oneStepLeft, notInstalled }

    var stage: Stage {
        switch self {
        case .connect: .ready
        case .install, .needs, .installing: .notInstalled
        case .checking, .logIn, .loggingIn, .unusable, .problem: .oneStepLeft
        }
    }

    var isActionable: Bool {
        switch self {
        case .connect, .unusable, .logIn, .loggingIn, .installing: true
        default: false
        }
    }
}

struct SetupLogin {
    let action: LocalizedStringResource
    let line: Dotted?
    let failed: Bool
    let inProgress: Bool
    let help: LocalizedStringResource?
}

struct SetupFailures: Equatable {
    var cue: String?

    var isEmpty: Bool { cue == nil }
}
#endif
