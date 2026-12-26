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
        case nil: .failed(String(localized: "\(minutes) 分钟还没装完，停下了；多半是网络慢，换个网络再试"))
        case let (status, output)? where status != 0:
            .failed(AgentIntegration.lastLine(output) ?? String(localized: "安装脚本出错退出了（退出码 \(status)），没说原因"))
        case _ where statuses[kind]?.isAvailable != true: .failed(String(localized: "装好了，但找不到 \(kind.facts.command)"))
        default: nil
        }
    }

    /// 再点一次就结束旧的、等它退出（放开 Codex 的固定端口）再重来。没登录成的记在 `jobs`。
    func logIn(_ kind: AgentKind) async {
        if let previous = logins.removeValue(forKey: kind) {
            previous.end()
            _ = await previous.waitForExit()
        }
        guard let executable = statuses[kind]?.executable else { return }
        jobs[kind] = .loggingIn
        do {
            let process = try await integration.startLogin(kind, executable: executable)
            logins[kind] = process
            let status = await process.waitForExit()
            guard logins[kind] === process else { return }
            logins[kind] = nil
            jobs[kind] = status == 0 ? nil : .failed(String(localized: "没登录成功"))
        } catch {
            jobs[kind] = .failed(error.localizedDescription)
        }
    }

    /// Pi 只能在它的终端界面里登录：开一个终端窗口跑 Pi（带上 CuePad 起它时的环境），你在里面输入 /login。
    func openPiLogin() async throws {
        try await openInTerminal(.pi, as: "pi-login")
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
            reportIssue(StartupIssue(String(localized: "断开的 Agent 的额度没能拿掉"), error))
        }
    }

    var connectableAgents: [AgentKind] {
        AgentKind.allCases.filter { agents.integration.touches($0) && agents.status($0)?.isAvailable == true && !isConnected($0) }
    }
}

enum AgentJob: Equatable {
    case installing(since: Date, stage: InstallStage?)
    case loggingIn
    case failed(String)
}
#endif
