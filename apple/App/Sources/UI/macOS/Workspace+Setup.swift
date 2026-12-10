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

    func setupRows(here: MacAgents) -> [SetupRow] {
        let needsAgent = setupCue(here: here) == .needsAgent
        return Self.rowOrder.compactMap { kind in
            setupStep(kind, here: here).map { SetupRow(kind: kind, step: $0) }
        }.filter { $0.step.isActionable || needsAgent }
    }

    private static let rowOrder: [AgentKind] = [.claudeCode, .codex, .pi, .opencode, .grok, .dsh, .agy]

    /// 这台 Mac 上这一家下一步要做什么：接入面板的行与设置页的圆钮读同一份
    var localSetup: MacAgents { localAgents ?? MacAgents(hostID: services.hostID, agents: [], modifiedAt: .distantPast) }

    func setupStep(_ kind: AgentKind, here: MacAgents) -> SetupStep? {
        let agents = services.agents
        var failure: String?
        switch agents.jobs[kind] {
        case .installing(let since): return .installing(since: since)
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

enum SetupStep: Equatable {
    case checking
    case install(String?)
    case needs(InstallPrerequisite)
    case installing(since: Date)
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
