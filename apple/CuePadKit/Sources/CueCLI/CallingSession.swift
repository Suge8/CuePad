import CueStore

extension Command {
  static func agentSession(_ call: Call, _ why: String) throws -> String {
    guard let session = callingSession(call) else {
      throw CLIError.invalid("not in an agent session: none of \(AgentKind.sessionVariables.joined(separator: ", ")) is set. \(why)")
    }
    return session
  }

  /// 整份换掉一张卡前读到哪一版记在谁名下（`CueStore.replaceCard`）：在会话里是那条会话，不在的都是终端这一个
  static func reader(_ call: Call) -> String { callingSession(call) ?? "terminal" }

  static func callingSession(_ call: Call) -> String? {
    AgentKind.sessionVariables.lazy.compactMap { call.environment[$0] }.first { !$0.isEmpty }
  }

  /// 去掉的命令，不列在帮助里。更新前就开着的会话还照旧的说明运行它（Grok 与 Antigravity 的说明只在开会话时收）：当场告诉它改成了什么，不为此问用户（#932）。
  static let show = Command(path: ["show"], summary: "gone: files go in your reply", options: [Opt("title", "ignored", value: "title")], preapproved: true) { _ in
    throw CLIError.invalid("cuepad show is gone and nothing was sent. Put the file in your last reply instead, right under the sentence about it: ![name](/absolute/path)")
  }
}
