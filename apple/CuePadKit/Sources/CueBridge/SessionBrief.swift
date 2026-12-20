#if os(macOS)
import Foundation

/// CuePad 托管的会话里交给 Agent 的那段说明（`text`），与它教 Agent 用的 CuePad 命令行（`command`，CuePad 包里那份的绝对路径）。
/// 只是运行这个命令行的命令各家都不用你批准（`runsOnlyCuePad`）。
public struct SessionBrief: Sendable {
    public let cuepad: URL

    public init(cuepad: URL) { self.cuepad = cuepad }

    var command: String { Self.shellQuoted(cuepad.path) }

    /// 跟界面语言走：Agent 照着系统提示的语言回话，中文的指引让英文用户的会话也回中文。
    public var text: String {
        String(localized: "用户在 CuePad 里看这个对话，可能在手机上、也可能在电脑上，本机路径在手机上打不开。要他看的文件用 `\(command) show <file…> --title <title>…` 发到 CuePad，两边都能看；第一次用前先看 `\(command) show --help`。本机起的网页服务要他看，用 `\(command) live` 开在他 Mac 上（手机与 Mac 在同一个网络时也看得到），开着的页面你也能自己看、点，见 `\(command) live --help`。iOS 模拟器里跑着的应用要他看、上手试，用 `\(command) live sim`；你在做的 Mac 应用用 `\(command) live app`。别的会话可能也在这个项目里干活：动手前用 `\(command) task list` 看哪些任务已有会话在做（列表里标着 ← session \"…\" on it），不重复做；接下一件任务就 `\(command) task start <id>` 认领。同一件任务里别的步骤做到哪、交了什么，先用 `\(command) task peek` 看，不必去问做那一步的会话。任务由他在 CuePad 里点完成，或由 Cue 判定做完；他点完成时，在做这件任务的会话没别的任务就跟着休眠。他随手记的想法是灵感，用 `\(command) search` 查。")
    }

    /// 这条命令只运行 CuePad 包里的命令行：以它的绝对路径打头（换成工作区里同名的脚本认不出来），而且是单独一条（`isSingle`）。
    func runsOnlyCuePad(_ line: String) -> Bool {
        (line == command || line.hasPrefix(command + " ")) && Self.isSingle(line)
    }

    /// 没有接别的命令、重定向、替换与换行的符号（引号里的也算，宁可多问一次）。
    static func isSingle(_ line: String) -> Bool { !line.contains { ";&|<>$`\n\r".contains($0) } }

    /// Claude Code 的放行规则（`--allowedTools`）：它自己把连着的几条命令拆开逐条认，不会让 `cuepad … && 别的` 整条过。
    var claudeRule: String { "Bash(\(command):*)" }

    static func shellQuoted(_ path: String) -> String {
        path.allSatisfy { $0.isLetter || $0.isNumber || "/._-+".contains($0) } ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
#endif
