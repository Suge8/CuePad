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

/// 安装脚本此刻在做的那一步。只认各家官方脚本输出里说得出的（2026-12 读过 Claude Code、Codex、OpenCode、Pi、Antigravity、Grok 的脚本），
/// 认不出的不算：界面那时只转圈。脚本改了说法就退回只转圈，不会说错。
/// 有字的各行：去掉终端的颜色与光标控制，进度条用回车（`\r`）就地改写的按行算
private func lines(_ output: String) -> [String] {
    output.replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "").split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}

public enum InstallStage: Sendable, Equatable {
    case downloading, verifying, unpacking, installing

    /// 先认校验与解包：\"Download complete and checksum verified\"、\"Verifying Node.js download\" 说的是校验
    init?(line: String) {
        let line = line.lowercased()
        if line.contains("checksum") || line.contains("verif") || line.contains("sha256") { self = .verifying }
        else if line.contains("extract") || line.contains("unpack") { self = .unpacking }
        else if line.contains("download") || line.contains("fetching") || line.contains(/\d%/) { self = .downloading }
        else if line.contains("install") || line.contains("setting up") || line.contains("copying") || line.contains("configuring") { self = .installing }
        else { return nil }
    }

    /// 到此为止的输出里最后一行认得出的
    static func latest(in output: String) -> InstallStage? {
        lines(output).reversed().lazy.compactMap(InstallStage.init(line:)).first
    }
}

/// 官方脚本装进家目录（`~/.local/bin`、OpenCode 的 `~/.opencode/bin`，检测本来就查那里）。
extension AgentIntegration {
    /// `progress`：认得出的最近一步（每读到输出就报一次，认不出时不报）
    @concurrent public func runInstaller(
        _ kind: AgentKind, _ presence: AgentStatus.Presence, progress: @escaping @Sendable (InstallStage) -> Void
    ) async -> (status: Int32, output: String)? {
        let shell = URL(filePath: "/bin/sh")
        let environment = await locate().environment(launching: shell, overrides: paths.environment)
        return await ChildProcess.run(
            shell, ["-c", "{ \(installCommand(kind, presence)); } 2>&1"], environment: environment, timeout: Self.installLimit
        ) { output in
            if let stage = InstallStage.latest(in: String(decoding: output, as: UTF8.self)) { progress(stage) }
        }
    }

    /// 最后一行有字的（没装上时照原话说）
    public static func lastLine(_ output: String) -> String? { lines(output).last }

    public func startLogin(_ kind: AgentKind, executable: URL) async throws -> ChildProcess {
        let environment = await locate().environment(launching: executable, overrides: paths.launchEnvironment(of: kind))
        switch kind.facts.login {
        case .acp(let arguments, let method)?:
            return try await ACPConnection.authenticate(executable, arguments, environment: environment, method: method)
        case .arguments(let arguments)?:
            return try await ChildProcess(executable, arguments, environment: environment, placement: .group, keepErrors: false)
        case nil:
            preconditionFailure("\(kind.name) 只能在它的终端界面里登录")
        }
    }

    /// 在终端里起它的脚本（`.command`，系统交给用户默认的终端开）：来源是起它托管会话时的那一份（`AgentPaths.launchEnvironment(of:)`），
    /// 只带其中与 CuePad 自己的进程环境不同的项与算好的 PATH（正式版里是 Pi 的连接目录、这家的配置目录），别的照终端的：进程环境里可能有密钥，不落盘。
    /// 隔离运行另把位置变量（HOME、`XDG_` 开头的、各家的配置目录变量）整组换成托管时的，托管时没有的先清掉：隔离目录常是起 CuePad 时就放进进程环境的
    /// （`app_env.py`），与进程环境相同、上一条带不上；`~/.zshenv` 设的 XDG 目录不清掉，这家就去读写真实目录下的。
    /// 经 `env` 带而不是 `export`：环境里可能有 shell 不认的变量名，`sh` 遇到就整个退出。
    /// 不给目录是在家目录里起（终端默认的目录，隔离运行时是换走的那个）。Pi 只能在它的终端界面里 /login，登录用的也是它（不带参数）。
    public func terminalScript(_ kind: AgentKind, executable: URL, arguments: [String] = [], in directory: URL? = nil) async -> String {
        let own = ProcessInfo.processInfo.environment
        let hosted = await locate().environment(launching: executable, overrides: paths.launchEnvironment(of: kind))
        var carried = hosted.filter { $0.key == "PATH" || own[$0.key] != $0.value }
        var clearing: [String] = []
        if fileAccess.isolated {
            let places = Set(["HOME"] + AgentKind.allCases.map(\.facts.homeVariable))
            carried.merge(hosted.filter { places.contains($0.key) || $0.key.hasPrefix("XDG_") }) { $1 }
            clearing = [#"unset $(env | sed -n 's/^\(XDG_[A-Za-z0-9_]*\)=.*/\1/p') "# + places.subtracting(hosted.keys).sorted().joined(separator: " ")]
        }
        let place = directory?.path ?? hosted["HOME"] ?? paths.userHome.path
        let command = ["exec /usr/bin/env"] + carried.sorted { $0.key < $1.key }.map { SessionBrief.shellQuoted("\($0.key)=\($0.value)") }
            + ([executable.path] + arguments).map(SessionBrief.shellQuoted)
        return (["#!/bin/sh", "clear"] + clearing + ["cd \(SessionBrief.shellQuoted(place))", command.joined(separator: " \\\n  ")]).joined(separator: "\n") + "\n"
    }

    /// 实测（2026-10）Claude Code 下载约 260 MB，慢的网络要七八分钟
    public static let installLimit = Duration.seconds(30 * 60)
}
#endif
