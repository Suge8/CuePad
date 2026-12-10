#if os(macOS)
import CueStore
import Foundation

extension AgentFacts {
    public func installCommand(_ presence: AgentStatus.Presence) -> String {
        upgrades(presence) ? upgradeCommand ?? installScript : installScript
    }

    public func upgrades(_ presence: AgentStatus.Presence) -> Bool {
        if upgradeCommand != nil, case .tooOld = presence { true } else { false }
    }
}

public struct InstallPrerequisite: Sendable, Equatable {
    public let name: String
    public let command: String
    public let minimum: AgentVersion
    public let site: URL

    static let node = InstallPrerequisite(name: "Node.js", command: "node", minimum: AgentVersion(22, 19, 0), site: URL(string: "https://nodejs.org")!)
}

/// 官方脚本装进家目录（`~/.local/bin`、OpenCode 的 `~/.opencode/bin`，检测本来就查那里）。
extension AgentIntegration {
    @concurrent public func runInstaller(_ kind: AgentKind, _ presence: AgentStatus.Presence) async -> (status: Int32, output: String)? {
        let shell = URL(filePath: "/bin/sh")
        let environment = await locate().environment(launching: shell, overrides: paths.environment)
        return await ChildProcess.run(
            shell, ["-c", "{ \(installCommand(kind, presence)); } 2>&1"], environment: environment, timeout: Self.installLimit)
    }

    public func startLogin(_ kind: AgentKind, executable: URL) async throws -> ChildProcess {
        let environment = await locate().environment(launching: executable, overrides: paths.environment)
        switch kind.facts.login {
        case .acp(let arguments, let method)?:
            return try await ACPConnection.authenticate(executable, arguments, environment: environment, method: method)
        case .arguments(let arguments)?:
            return try await ChildProcess(executable, arguments, environment: environment, placement: .group, keepErrors: false)
        case nil:
            preconditionFailure("\(kind.name) 只能在它的终端界面里登录")
        }
    }

    /// 在终端里起它的脚本（`.command`，系统交给用户默认的终端开）：带上 CuePad 起它时的家目录、PATH（Node 在里面），
    /// CuePad 给它换过配置目录时带上那个目录，Pi 另带它连 CuePad 的环境（`PiPaths.launchEnvironment`）。
    /// 不给目录是在家目录里起（终端默认的目录，隔离运行时是换走的那个）。
    /// Pi 只能在它的终端界面里 /login，登录用的也是它（不带参数）。
    public func terminalScript(_ kind: AgentKind, executable: URL, arguments: [String] = [], in directory: URL? = nil) async -> String {
        let launching = await locate().environment(launching: executable, overrides: paths.environment)
        let home = kind.facts.homeVariable
        let own = kind == .pi ? paths.pi.launchEnvironment
            : home != "HOME" && !(paths.environment[home] ?? "").isEmpty ? [home: paths.home(of: kind).path] : [:]
        let environment = own.merging(["HOME": launching["HOME"] ?? paths.userHome.path, "PATH": launching["PATH"] ?? ""]) { $1 }
        let exports = environment.sorted { $0.key < $1.key }.map { "export \($0.key)=\(SessionBrief.shellQuoted($0.value))" }
        let place = directory.map { "cd \(SessionBrief.shellQuoted($0.path))" } ?? "cd \"$HOME\""
        let command = ([executable.path] + arguments).map(SessionBrief.shellQuoted).joined(separator: " ")
        return (["#!/bin/sh", "clear"] + exports + [place, "exec \(command)"]).joined(separator: "\n") + "\n"
    }

    /// 实测（2026-10）Claude Code 下载约 260 MB，慢的网络要七八分钟
    static let installLimit = Duration.seconds(30 * 60)
}
#endif
