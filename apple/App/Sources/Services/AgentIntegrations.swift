#if os(macOS)
import AppKit
import CueBridge
import CueStore
import Foundation
import Observation

@Observable
final class AgentIntegrations {
    private(set) var statuses: [AgentKind: AgentStatus] = [:]
    private(set) var jobs: [AgentKind: AgentJob] = [:]
    /// 在等你在浏览器里登录完的进程：再点一次登录先结束旧的（Codex 的登录占着固定端口）。
    @ObservationIgnored private var logins: [AgentKind: ChildProcess] = [:]

    private var tested: [AgentKind: Tested] = [:]

    private struct Tested {
        let status: AgentStatus
        let finding: AgentFinding
    }

    var detected: Bool { statuses.count == AgentKind.allCases.count }
    @ObservationIgnored let integration: AgentIntegration

    init(_ integration: AgentIntegration) {
        self.integration = integration
    }

    func status(_ kind: AgentKind) -> AgentStatus? { statuses[kind] }

    func detect(_ kind: AgentKind) async {
        statuses[kind] = await integration.status(of: kind)
    }

    func executable(_ kind: AgentKind) async -> URL? {
        if statuses[kind] == nil { await detect(kind) }
        return statuses[kind]?.executable
    }

    /// 各家一起测，谁先测完谁先出。不要求重新检测时，这次运行里已经测得能用、现状没变的不再问一遍。
    func test(redetecting: Bool) async {
        await withTaskGroup { group in
            for kind in AgentKind.allCases { group.addTask { await self.test(kind, redetecting: redetecting) } }
        }
    }

    private func test(_ kind: AgentKind, redetecting: Bool) async {
        if redetecting || statuses[kind] == nil { await detect(kind) }
        guard let status = statuses[kind], redetecting || tested[kind]?.status != status || tested[kind]?.finding.agent == nil else { return }
        tested[kind] = Tested(status: status, finding: await integration.probe(kind, status))
    }

    /// 再问一次能用的这家有哪些模型，交回问出来没有。没问出来就照旧，不因为一次没答上就当它用不了。
    func refresh(_ kind: AgentKind) async -> Bool {
        guard let status = statuses[kind], tested[kind]?.finding.agent != nil else { return false }
        let finding = await integration.probe(kind, status)
        guard finding.agent != nil, statuses[kind] == status else { return false }
        tested[kind] = Tested(status: status, finding: finding)
        return true
    }

    /// 有哪一家的现状在测过之后又变了。
    var outdated: Bool { statuses.contains { tested[$0.key]?.status != $0.value } }

    /// 这次运行里已经测完的那几家；还没测完的两边都没有它。
    func found(on host: String) -> MacAgents {
        let findings = AgentKind.allCases.compactMap { tested[$0]?.finding }
        return MacAgents(hostID: host, agents: findings.compactMap(\.agent), problems: findings.compactMap(\.problem), modifiedAt: .distantPast)
    }

    /// 再测一遍之前先忘掉上次的，界面写成正在测。
    func forget(_ kind: AgentKind) { tested[kind] = nil }

    /// 装的时候跟着脚本说到哪一步（`AgentJob.installing` 的 `stage`）：慢的要好几分钟，认得出就说下载、校验、解包。
    func installAgent(_ kind: AgentKind) async {
        let since = Date.now
        jobs[kind] = .installing(since: since, stage: nil)
        let result = await integration.runInstaller(kind, statuses[kind]?.presence ?? .notFound) { [weak self] stage in
            Task { @MainActor in
                guard let self, case .installing(since, let was)? = self.jobs[kind], was != stage else { return }
                self.jobs[kind] = .installing(since: since, stage: stage)
            }
        }
        await detect(kind)
        let minutes = Int(AgentIntegration.installLimit / .seconds(60))
        jobs[kind] = switch result {
        case nil: .failed(String(localized: "安装超过 \(minutes) 分钟，已停止。网络可能较慢，请换个网络重试"))
        case let (status, output)? where status != 0:
            .failed(AgentIntegration.lastLine(output) ?? String(localized: "安装失败（退出码 \(status)），没有给出原因"))
        case _ where statuses[kind]?.isAvailable != true: .failed(String(localized: "安装完成，但找不到 \(kind.facts.command)"))
        default: nil
        }
    }

    /// 再点一次就结束旧的、等它退出（放开 Codex 的固定端口）再重来。没登录成的记在 `jobs`。
    func logIn(_ kind: AgentKind) async {
        await endLogin(kind)
        guard let executable = await executable(kind) else { return }
        jobs[kind] = .loggingIn
        do {
            let process = try await integration.startLogin(kind, executable: executable)
            logins[kind] = process
            let status = await process.waitForExit()
            guard logins[kind] === process else { return }
            logins[kind] = nil
            jobs[kind] = status == 0 ? nil : .failed(String(localized: "登录失败"))
        } catch {
            jobs[kind] = .failed(error.localizedDescription)
        }
    }

    /// 人不在这台 Mac 跟前：交回登录页，进程留着等他登完（`logins`）
    func logInAway(_ kind: AgentKind, _ login: AwayLogin) async throws -> LoginPage {
        await endLogin(kind)
        guard let executable = await executable(kind) else { throw CueStoreError.agentUnavailable(MacAgentProblem(kind: kind, reason: .notInstalled)) }
        let (process, page) = try await integration.startAwayLogin(kind, login, executable: executable)
        logins[kind] = process
        jobs[kind] = .loggingIn
        return page
    }

    /// 等在别处的那次登录登完，交回登没登成；换了一次、被取消的算没有
    func awayLogin(of kind: AgentKind, code: String? = nil) async -> Bool {
        guard let process = logins[kind] else { return false }
        let done = if let code { await integration.finishAwayLogin(process, code: code) } else { await process.waitForExit() == 0 }
        guard logins[kind] === process else { return false }
        logins[kind] = nil
        jobs[kind] = nil
        return done
    }

    private func endLogin(_ kind: AgentKind) async {
        guard let previous = logins.removeValue(forKey: kind) else { return }
        previous.end()
        _ = await previous.waitForExit()
    }

    /// 只能在终端里登录的：开一个终端窗口跑它（带上 CuePad 起它时的环境）。
    func openTerminalLogin(_ kind: AgentKind, arguments: [String]) async throws {
        if statuses[kind] == nil { await detect(kind) }
        try await openInTerminal(kind, arguments: arguments, as: "login")
    }

    /// 在用户默认的终端里接着这个会话（各家的续接参数，`AgentFacts.resume`），在会话的工作目录里起。
    func resumeInTerminal(_ kind: AgentKind, id: String, file: String, in directory: URL) async throws {
        guard let resume = kind.facts.resume else { return }
        try await openInTerminal(kind, arguments: resume(id, file), in: directory, as: "resume")
    }

    private func openInTerminal(_ kind: AgentKind, arguments: [String] = [], in directory: URL? = nil, as name: String) async throws {
        guard let executable = statuses[kind]?.executable else { throw CueStoreError.agentUnavailable(MacAgentProblem(kind: kind, reason: .notInstalled)) }
        let script = FileManager.default.temporaryDirectory.appending(path: "cuepad-\(name).command")
        try await Data(integration.terminalScript(kind, executable: executable, arguments: arguments, in: directory).utf8).write(to: script, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        NSWorkspace.shared.open(script)
    }
}

extension AppServices {
    func installAgent(_ kind: AgentKind) async throws {
        await agents.installAgent(kind)
        try await macAgents.record(redetecting: true)
    }

    /// 在这台 Mac 上重新登录：经中转的在中转里登，打开它；其余的开它自己的登录
    func logIn(_ source: Fault.Source) async throws {
        if source.gateway != nil {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.magpie) else { throw LoginError.gatewayGone }
            try await NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
            return recovery.expect(.login)
        }
        guard let kind = AgentKind(rawValue: source.agent) else { return }
        try await logIn(kind)
    }

    func logIn(_ kind: AgentKind) async throws {
        if case .terminal(let arguments) = kind.facts.login {
            try await agents.openTerminalLogin(kind, arguments: arguments)
            return recovery.expect(.login)
        }
        await agents.logIn(kind)
        try await loggedIn()
    }

    /// 他在别的设备上点了登录（`LoginRequest`）
    func logIn(_ asked: LoginRequest) async throws -> DeliveryOutcome {
        guard asked.source.gateway == nil, let kind = AgentKind(rawValue: asked.source.agent), let login = kind.facts.awayLogin else {
            Task { do { try await logIn(asked.source) } catch { Self.log.error("没能打开登录：\(String(describing: error), privacy: .public)") } }
            return .succeeded
        }
        if let code = asked.code {
            guard await agents.awayLogin(of: kind, code: code) else { return .failed(ShownText("登录码无效或已过期")) }
            Task { try? await loggedIn() }
            return .succeeded
        }
        let page = try await agents.logInAway(kind, login)
        if case .shown = page.code { Task { if await agents.awayLogin(of: kind) { try? await loggedIn() } } }
        return .loginPage(page)
    }

    /// 登好了：停着的马上接着做，别的照新的登录重测
    private func loggedIn() async throws {
        recovery.hurry { $0 == .login }
        try await macAgents.record(redetecting: true)
    }

    private static let magpie = "com.yetone.magpie"

    /// 在这台 Mac 上打开模型菜单时：再问一次这一家此刻有哪些模型。问到了菜单当场跟着变，手机与 iPad 随后也是。
    func refreshModels(of kind: AgentKind, on host: String) {
        guard host == hostID else { return }
        Task {
            do { try await macAgents.refresh(kind) } catch { Self.log.error("\(kind.rawValue, privacy: .public) 的模型没能记下：\(String(describing: error), privacy: .public)") }
        }
    }

    func isConnected(_ kind: AgentKind) -> Bool { settings.connectedAgents.contains(kind) }

    func connectAgents(_ kinds: some Sequence<AgentKind>) { settings.connectedAgents.formUnion(kinds) }

    func disconnectAgent(_ kind: AgentKind) {
        settings.connectedAgents.remove(kind)
        Task { await forgetDisconnectedQuotas() }
    }

    /// 按此刻的接入收敛：启动时与断开后各调一次，断开后马上接回不误删，断开后马上退出下次启动补上。
    /// 断开后还在路上的报告进库前按接入丢掉（`consumeSessionChanges`），删掉的不会再被写回来。
    func forgetDisconnectedQuotas() async {
        do { try await store.forgetQuotas(exceptConnected: settings.connectedAgents, on: hostID) } catch {
            reportIssue(StartupIssue(String(localized: "清除已断开 Agent 的额度失败"), error))
        }
    }

    var connectableAgents: [AgentKind] {
        AgentKind.allCases.filter { agents.integration.touches($0) && agents.status($0)?.isAvailable == true && !isConnected($0) }
    }
}

enum LoginError: LocalizedError {
    case gatewayGone

    var errorDescription: String? { String(localized: "这台 Mac 上找不到 magpie") }
}

enum AgentJob: Equatable {
    case installing(since: Date, stage: InstallStage?)
    case loggingIn
    case failed(String)
}
#endif
