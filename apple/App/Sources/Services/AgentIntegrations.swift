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

    func redetect() async {
        let integration = integration
        statuses = await withTaskGroup(of: (AgentKind, AgentStatus).self) { group in
            for kind in AgentKind.allCases { group.addTask { (kind, await integration.status(of: kind)) } }
            var found: [AgentKind: AgentStatus] = [:]
            for await (kind, status) in group { found[kind] = status }
            return found
        }
    }

    /// 装的时候跟着脚本说到哪一步（`AgentJob.installing` 的 `stage`）：慢的要好几分钟，认得出就说下载、校验、解包、安装。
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
