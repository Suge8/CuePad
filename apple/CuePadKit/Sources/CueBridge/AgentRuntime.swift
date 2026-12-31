#if os(macOS)
import CueStore
import Foundation

public struct AgentPaths: Sendable, Equatable {
    public var pi: PiPaths
    public var environment: [String: String]

    public init(pi: PiPaths = PiPaths(), environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.pi = pi
        self.environment = environment
    }

    public func home(of kind: AgentKind) -> URL {
        let facts = kind.facts
        return facts.home?(self) ?? directory(facts.homeVariable) ?? user(facts.projectFolder)
    }

    public var agentsDirectory: URL { directory("CUEPAD_AGENTS_DIR") ?? user(".agents") }

    public var agentsConfigDirectory: URL { directory("CUEPAD_AGENTS_CONFIG_DIR") ?? xdg("XDG_CONFIG_HOME", ".config").appending(path: "agents", directoryHint: .isDirectory) }

    public var userHome: URL { directory("HOME") ?? UserHome.directory }

    public func sessionsDirectory(of kind: AgentKind) -> URL? { kind.facts.sessionFiles?.directory(self) }

    public var openCodeService: URL {
        xdg("XDG_STATE_HOME", ".local/state").appending(path: "opencode/service.json")
    }

    /// 起这家 Agent 给它的环境，盖在 CuePad 自己的环境上（`ExecutableLocator.environment`）：托管、问模型、登录、在终端里接着都用这一份，
    /// 各处起的它读写同一个配置目录。Pi 另带它连 CuePad 的环境（`PiPaths.launchEnvironment`）。
    func launchEnvironment(of kind: AgentKind) -> [String: String] {
        let own = kind == .pi ? pi.launchEnvironment : kind.facts.setsHome ? [kind.facts.homeVariable: home(of: kind).path] : [:]
        return environment.merging(own) { $1 }
    }

    /// 起这家 Agent 的命令行参数，与 `launchEnvironment(of:)` 一起给。
    func launchArguments(of kind: AgentKind, _ arguments: [String]) -> [String] {
        guard let option = kind.facts.homeOption, let home = directory(kind.facts.homeVariable) else { return arguments }
        return ["\(option)=\(home.path)"] + arguments
    }

    func directory(_ variable: String) -> URL? {
        environment[variable].flatMap { $0.isEmpty ? nil : URL(filePath: UserHome.expanding($0), directoryHint: .isDirectory) }
    }

    func xdg(_ variable: String, _ fallback: String) -> URL { directory(variable) ?? user(fallback) }

    func expanding(_ path: String) -> String {
        path == "~" || path.hasPrefix("~/") ? userHome.path + path.dropFirst() : path
    }

    func user(_ path: String) -> URL { userHome.appending(path: path, directoryHint: .isDirectory) }
}

extension AgentKind {
    public var facts: AgentFacts {
        switch self {
        case .pi: PiRuntime.facts
        case .claudeCode: ClaudeCodeRuntime.facts
        case .codex: CodexRuntime.facts
        case .opencode: OpenCodeRuntime.facts
        case .grok: GrokRuntime.facts
        case .dsh: DshRuntime.facts
        case .agy: AgyRuntime.facts
        }
    }
}

public struct AgentFacts: Sendable {
    public let command: String
    /// OpenCode 另认 `XDG_CONFIG_HOME`；不碰真实世界时没给它就不读这家（`AgentFileAccess.touches`）。
    public let homeVariable: String
    var home: (@Sendable (AgentPaths) -> URL)?
    public var minimumVersion: AgentVersion?
    let installScript: String
    var installDirectory: String?
    var upgradeCommand: String?
    public var installPrerequisite: InstallPrerequisite?
    public var login = AgentLogin.terminal([])
    /// 在手机上也能登完的几家
    public var awayLogin: AwayLogin?
    /// 起它时把它的配置目录写进 `homeVariable`（没设时它自己的缺省也是这里，写明了与 CuePad 认的一定一致）。
    /// Claude Code 不写：设了它就到那个目录里找 `.claude.json`，与没设时的 `~/.claude.json` 不是一份；OpenCode 的是在缺省之外再读的一处；Agy 自己不认，走 `homeOption`。
    var setsHome = false
    /// 只认参数、不认环境变量的（Agy）：指定了 `homeVariable` 时用这个参数把目录告诉它（`AgentPaths.launchArguments`），没指定就不带。
    var homeOption: String?
    var homeMeansInstalled = true
    public internal(set) var sessionFiles: SessionFileFormat?
    var releasesIdleHosted = false
    let probe: @Sendable (_ executable: URL, AgentProbe) async throws -> MacAgent?
    let brain: @MainActor @Sendable () -> any HostedSession
    /// 便宜那一档模型的名字里带的词，清单里头一个带它的就是；报价的几家（`ModelOption.price`）按价挑，没有这一项
    public var smallModel: String?
    var sharedSkills = SharedSkills.recursive
    /// CuePad 替它整理技能与全局规则（链共享的那份、并进它原生读的几份）
    var sharesLibrary = true
    var skillFolders = ["skills"]
    let projectFolder: String
    /// 在终端里接着这个会话的参数，工作目录是会话的；托管时靠命令行接着的几家（Claude Code、Pi）起进程也用它。会话 id 是它自己的，文件是它的会话文件。
    /// 没有终端界面的（dsh 只有网页与一次性的 headless）没有。
    public let resume: Resume?
    public typealias Resume = @Sendable (_ id: String, _ file: String) -> [String]
    var selfManagedSkills: String?
    var instructionsFile = "AGENTS.md"
    var globalReads = ["AGENTS.md"]
    var readsFirstOnly = true
    /// 压缩线按上游的规则与用户的设置算（读它的配置文件，缺省是上游源码里的数）：这几家问不到它自己算好的那一个。
    /// 问得到的（Claude Code 的 `get_context_usage`、Codex 的 `config/read`、Pi 桥扩展经 Pi 自己的设置解析）随上下文用量报来，没有这一项。
    var compactsAt: (@Sendable (_ window: Int, AgentPaths) -> Int?)?
}

/// 前两种不要终端：打开浏览器，在网页上登录完它自己退出。
public enum AgentLogin: Sendable, Equatable {
    /// 命令行登录的参数
    case arguments([String])
    /// 以这些参数起它的 ACP 服务、发 `authenticate`（`method` 是登录方式的 id）：Agent 自己打开浏览器，登完才回
    case acp(arguments: [String], method: String)
    /// 只能在终端里登录，以这些参数起它；没有参数的是在它的界面里输入 /login
    case terminal([String])
}

/// 读不到的技能 CuePad 逐个链到它自己的技能目录（`<配置目录>/skills/<名>`、项目里的 `<projectFolder>/skills/<名>`），整个目录链不行：
/// Claude Code 往自己的 `skills/synced` 写 claude.ai 同步的技能。
enum SharedSkills: Sendable {
    case recursive
    case topLevel
    case none

    func reaches(group: String) -> Bool { self == .recursive || self == .topLevel && group.isEmpty }
}

@MainActor
public protocol AgentRuntime: AnyObject, Sendable {
    func start() throws
    func stop() -> @concurrent @Sendable () async -> Void
    var hostedSessionsOutliveApp: Bool { get }
    func open(
        in directory: URL, launchToken: String, name: String?, model: ModelKey?, thinking: ThinkingLevel?
    ) async throws -> Session.ID
    func resume(_ session: IndexedSession) async throws -> Session.ID
    /// Cue 用这家当大脑、起大脑之前调：会话那边有什么得先于大脑起好的，在这里起好
    func prepareForBrain() async throws
    /// 这个会话在 CuePad 起的进程都退了才回：结束、让出时先下桥，进程还要收一会儿（`HostedProcesses`）；`last` 是库里记的它最近的进程。
    /// 接着它、交给终端、看它的会话记录写全了没有之前等：两个进程不同时写一个会话，走了的不会再写
    func released(_ sessionID: String, last: SessionProcess?) async
    /// 他点开的会话库里没有整段对话：从头读一遍写进库，写没写成看库里（`CueStore.isTranscribed`）。会话落文件的几家由索引读（`HistoryIndexer.restore`），不经这里
    func restoreTranscript(of session: IndexedSession) async throws
    func stepDetail(_ calls: [String], of session: IndexedSession) async throws -> ToolCallDetail
    /// 这台 Mac 重新检查各家时（唤醒、接入面板打开或回到前台、装好或登录后）与侧栏里点项目、从项目开新会话时调：会话既不落文件、也没有事件可跟的家趁这时重列
    func recheck()
    /// 额度刷新的那一次（`AccountQuotas`）问每家已接入的：这家看得到的号报一次额度。报告与会话里官方顺带给的一样经桥（`SessionChange.quota`）进库，
    /// 查不到的也报（记成查询失败）再抛出。报不了额度的家（OpenCode、DeepSeek Harness）什么也不做。
    func refreshQuota() async throws
    /// 额度来源的标识，变了 App 就再问一次（`AccountQuotas`）；只有 Pi 的来源随在线会话变
    var quotaSources: [String] { get }
}

extension AgentRuntime {
    public var hostedSessionsOutliveApp: Bool { false }
    public func prepareForBrain() async throws {}
    public func released(_ sessionID: String, last: SessionProcess?) async {}
    public func restoreTranscript(of session: IndexedSession) async throws {}
    public func recheck() {}
    public func refreshQuota() async throws {}
    public var quotaSources: [String] { [] }

    func configure(
        opened id: Session.ID, name: String?, model: ModelKey?, thinking: ThinkingLevel?, on bridge: Bridge
    ) async throws -> Session.ID {
        let name = name.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        guard name != nil || model != nil || thinking != nil else { return id }
        do {
            try await bridge.configure(SessionConfig(model: model, thinking: thinking, name: name), in: id)
        } catch {
            try? await bridge.end(id)
            throw error
        }
        return id
    }

    public func stepDetail(_ calls: [String], of session: IndexedSession) async throws -> ToolCallDetail {
        try await ToolCallDetail.read(file: URL(filePath: session.path), calls: calls)
    }
}

public enum AgentRuntimeError: Error, Equatable {
    case notInstalled(AgentKind)
    case launchTimedOut(AgentKind)
    case launchFailed(AgentKind, String)
    case openElsewhere
}

extension AgentRuntimeError: ShownError {
    public var shown: String.LocalizationValue {
        switch self {
        case .notInstalled(let kind): "这台 Mac 上没有找到 \(kind.name)"
        case .launchTimedOut(let kind): "\(kind.name) 启动超时"
        case .launchFailed(let kind, let reason): "\(kind.name) 启动失败：\(reason)"
        case .openElsewhere: "这个会话已在其他地方打开（如终端），请先在那里退出"
        }
    }
}
#endif
