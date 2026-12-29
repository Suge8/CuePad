import CueStore

struct Opt {
  let name: String
  let value: String?
  let help: String
  var short: Character?

  init(_ name: String, _ help: String, value: String? = nil, short: Character? = nil) {
    self.name = name
    self.value = value
    self.help = help
    self.short = short
  }

  static func project(_ help: String) -> Opt { Opt("project", "\(help) (name, case-insensitive, or id)", value: "project") }
  static let allProjects = Opt("all-projects", "all projects (ignore the project bound to the current directory)")
  static let body = Opt("body", "text; read from stdin when omitted. Kept verbatim, not trimmed; empty stdin is an error, pass --body '' for empty text", value: "text")
}

struct Command: Sendable {
  let path: [String]
  let summary: String
  var arguments = ""
  var options: [Opt] = []
  var notes = ""
  /// CuePad 托管的会话里 Agent 运行它，不用用户批准（`CLI.preapproved`：各家的放行都从这里来）。在 Codex、Grok 里放行就是到沙箱外跑，
  /// 所以按它在沙箱外能做什么来定。缺省要批准：新命令要有人对照下面的标准标上才不问。
  /// - 不问：只读写 CuePad 自己的数据，只操作 CuePad 托管的预览。
  ///   预览会跟随重定向，本机页面上的脚本也能请求任意网址，所以“只开本机地址”管不住出网；对关了网络的 Codex 沙箱来说，预览是一条不问的出网通道。
  ///   预览就是一个浏览器，这是它的本意。
  /// - 问：会起别的程序，往工作目录与临时目录之外写文件，把本机文件送到用户自己的设备之外。
  var preapproved = false
  let run: @Sendable (Call) async throws -> Reply

  var name: String { path.joined(separator: " ") }

  #if os(macOS)
  static let all: [Command] = project + card + task + [search, show] + cue + [call, live, liveSim, liveApp] + liveActions + conflicts
  #else
  static let all: [Command] = project + card + task + [search, show] + cue + conflicts
  #endif
  static let nouns: [String] = all.map(\.path[0]).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
}

struct Reply {
  var text: String
  var json: any Sendable
}

struct Call {
  let args: Arguments
  let store: CueStore
  let environment: [String: String]
  let directory: String
  let stdin: StdinReader
}
