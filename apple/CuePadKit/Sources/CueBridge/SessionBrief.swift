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
        String(localized: "用户在 CuePad 里看这个对话，可能在手机上、也可能在电脑上，本机路径在手机上打不开。要他看的文件用 `\(command) show <file…> --title <title>…` 发到 CuePad，两边都能看；第一次用前先看 `\(command) show --help`。本机起的网页服务要他看，用 `\(command) live` 开在他 Mac 上（手机与 Mac 在同一个网络时也看得到），开着的页面你也能自己看、点，见 `\(command) live --help`。iOS 模拟器里跑着的应用要他看、上手试，用 `\(command) live sim`；你在做的 Mac 应用用 `\(command) live app`。别的会话可能也在这个项目里干活：动手前用 `\(command) task list` 看哪些任务已有会话在做（列表里标着 ← session \"…\" on it），不重复做；接下一件任务就 `\(command) task start <id>` 认领。同一件任务里别的步骤做到哪、交了什么，先用 `\(command) task peek` 看，不必去问做那一步的会话。任务由他在 CuePad 里点完成，或由 Cue 判定做完；他点完成时，在做这件任务的会话没别的任务就跟着休眠。他随手记的想法是灵感，用 `\(command) search` 查。这些 cuepad 命令单独跑，或只拿 && 连几条 cuepad，同一条里不夹别的命令、管道、重定向与变量，就不用他批准。")
    }

    /// 这段命令只运行 CuePad 包里的命令行：一条，或用 `&&`、`;`、换行连着的几条，每条都以它的绝对路径打头（换成工作区里同名的脚本认不出来）。
    func runsOnlyCuePad(_ script: String) -> Bool {
        guard let commands = Self.commands(script), !commands.isEmpty else { return false }
        return commands.allSatisfy { $0 == command || $0.hasPrefix(command + " ") || $0.hasPrefix(command + "\t") }
    }

    /// 按引号外的 `&&`、`;`、换行切开的各条命令；引号外还有别的 shell 语法、引号没合上时是 nil，宁可多问一次。
    /// 替换（`$`、反引号）在双引号里也会运行；括号要拦：zsh 的 `=(…)` 与 glob 限定符 `(e:…:)` 不带 `$` 也运行别的命令；
    /// `#` 起注释，能把后面一行藏进看着没合上的引号里。
    static func commands(_ script: String) -> [String]? {
        let scalars = Array(script.unicodeScalars)
        var commands: [String] = [], start = 0, index = 0, quote: Unicode.Scalar?
        func cut(_ end: Int) {
            let text = String(String.UnicodeScalarView(scalars[start..<end])).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if !text.isEmpty { commands.append(text) }
        }
        while index < scalars.count {
            let scalar = scalars[index]
            switch (quote, scalar) {
            case ("'", "'"), ("\"", "\""): quote = nil
            case ("'", _): break
            case (_, "\\"): index += 1
            case (_, "$"), (_, "`"): return nil
            case ("\"", _): break
            case (nil, "'"), (nil, "\""): quote = scalar
            case (nil, ";"), (nil, "\n"):
                cut(index)
                start = index + 1
            case (nil, "&") where index + 1 < scalars.count && scalars[index + 1] == "&":
                cut(index)
                index += 1
                start = index + 1
            case (nil, _) where "&|<>()#\r".unicodeScalars.contains(scalar): return nil
            default: break
            }
            index += 1
        }
        guard quote == nil else { return nil }
        cut(scalars.count)
        return commands
    }

    /// Claude Code 的放行规则（`--allowedTools`）：它自己把连着的几条命令拆开逐条认，不会让 `cuepad … && 别的` 整条过。
    var claudeRule: String { "Bash(\(command):*)" }

    static func shellQuoted(_ path: String) -> String {
        path.allSatisfy { $0.isLetter || $0.isNumber || "/._-+".contains($0) } ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
#endif
