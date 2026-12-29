#if os(macOS)
import Foundation

public struct FakeRequest: Sendable {
  public enum API: Sendable { case chat, responses, messages, other }
  public enum Role: Sendable { case system, user, assistant, tool }

  public struct Message: Sendable {
    public let role: Role
    public let text: String
    public let images: [String]
    public let calls: [String]
  }

  public let api: API
  public let method: String
  public let path: String
  public let model: String
  public let system: String
  public private(set) var messages: [Message]
  /// 请求带的工具清单（名字）
  public let tools: [String]
  public let effort: String?
  public let body: Data
  /// 工具搜索（Responses）找到的工具所在的命名空间，工具名 → 命名空间；调它们时要带上
  public let found: [String: String]

  public var prompt: String { lastUser.map { messages[$0].text } ?? "" }
  /// 会话那一家按第一句话起名的旁路请求：带着 CuePad 的起名说明（`OneLiner.name`），Pi 放在系统提示里，Codex 拼在你的话前面
  public var isTitle: Bool { system.contains("single-line task title") || prompt.contains("single-line task title") }
  public var images: [String] { lastUser.map { messages[$0].images } ?? [] }
  public var step: Int { after.filter { !$0.calls.isEmpty }.count }
  /// 有工具搜索可用、`name` 还没搜出来（Codex 的 MCP 工具）
  public func needsSearch(_ name: String) -> Bool {
    tools.contains("tool_search") && !found.contains { $0.key == name || $0.key.hasSuffix("_" + name) }
  }
  public var results: [String] { after.filter { $0.role == .tool }.map(\.text) }
  public var said: [String] { messages.filter { $0.role == .user }.map(\.text) }
  /// 发给模型的只在 `earlier` 后面接着加，前面一个字没动：提供方缓存着的那一段照用（只比 Chat 与 Responses；Anthropic 的缓存标记每次挪位置）
  public func extends(_ earlier: FakeRequest) -> Bool {
    func log(_ request: FakeRequest) -> [NSObject] { (request.json["messages"] ?? request.json["input"]) as? [NSObject] ?? [] }
    return ["instructions", "tools"].allSatisfy { json[$0] as? NSObject == earlier.json[$0] as? NSObject } && log(self).starts(with: log(earlier))
  }
  var estimatedTokens: Int { messages.reduce(0) { $0 + $1.text.count } / 4 + 1 }
  public var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }

  /// 被拒（结果含 `refused` 里的一句）之后还没照原样再调过的头一次调工具（Anthropic 格式）
  func unretried(refused: [String]) -> FakeReply? {
    let blocks = (json["messages"] as? [[String: Any]] ?? []).flatMap { $0["content"] as? [[String: Any]] ?? [] }
    let uses = blocks.filter { $0["type"] as? String == "tool_use" }
    let refusedIDs = Set(blocks.compactMap { block -> String? in
      guard block["type"] as? String == "tool_result" else { return nil }
      let content = block["content"].flatMap { $0 as? String ?? ($0 as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined() } ?? ""
      return refused.contains(where: content.contains) ? block["tool_use_id"] as? String : nil
    })
    for (index, use) in uses.enumerated() where refusedIDs.contains(use["id"] as? String ?? "") {
      let name = use["name"] as? String ?? "", input = use["input"] as? [String: Any] ?? [:]
      let retried = uses[(index + 1)...].contains { $0["name"] as? String == name && NSDictionary(dictionary: $0["input"] as? [String: Any] ?? [:]).isEqual(to: input) }
      if !retried { return .call(name, input.mapValues(Self.sendable)) }
    }
    return nil
  }

  private static func sendable(_ value: Any) -> any Sendable {
    switch value {
    case let string as String: string
    case let number as NSNumber: number
    case let array as [Any]: array.map(sendable)
    case let object as [String: Any]: object.mapValues(sendable)
    default: String(describing: value)
    }
  }

  /// 抹掉被拒的那几次调工具（结果含 `refused` 里的一句）与宿主补的话（含 `marker`）：重做过之后照没被拒过数步；没有被拒的回 nil
  func replayed(refused: [String], marker: String) -> FakeRequest? {
    var kept: [Message] = [], dropped = false, index = 0
    while index < messages.count {
      let message = messages[index]
      let results = messages[(index + 1)...].prefix { $0.role == .tool }
      if message.role == .assistant, !message.calls.isEmpty, results.contains(where: { refused.contains(where: $0.text.contains) }) {
        dropped = true
        index += 1 + results.count
        continue
      }
      if !(message.role == .user && message.text.contains(marker)) { kept.append(message) }
      index += 1
    }
    guard dropped else { return nil }
    var copy = self
    copy.messages = kept
    return copy
  }

  private var lastUser: Int? { messages.lastIndex { $0.role == .user } }
  private var after: ArraySlice<Message> { messages[((lastUser ?? -1) + 1)...] }

  init(path: String, method: String, body: Data) {
    self.path = path
    self.method = method
    self.body = body
    let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    let route = path.split(separator: "?").first.map(String.init) ?? path
    api = method != "POST" ? .other
      : route.hasSuffix("/chat/completions") ? .chat
      : route.hasSuffix("/responses") ? .responses
      : route.hasSuffix("/messages") || route.hasSuffix("/messages/count_tokens") ? .messages
      : .other
    model = json["model"] as? String ?? ""
    let parsed: (system: String, messages: [Message]) = switch api {
    case .chat: Self.chat(json)
    case .responses: Self.responses(json)
    case .messages: Self.anthropic(json)
    case .other: ("", [])
    }
    (system, messages) = parsed
    found = api == .responses ? Self.searched(json) : [:]
    tools = (json["tools"] as? [[String: Any]] ?? []).compactMap { tool in
      (tool["function"] as? [String: Any])?["name"] as? String ?? tool["name"] as? String ?? (tool["type"] as? String == "tool_search" ? "tool_search" : nil)
    }
    effort = json["reasoning_effort"] as? String ?? (json["reasoning"] as? [String: Any])?["effort"] as? String
  }

  /// 命名空间里的工具（工具名 → 命名空间）：工具搜索的结果，和 `additional_tools`（新模型把工具放在对话开头的一条里）
  private static func searched(_ json: [String: Any]) -> [String: String] {
    var found: [String: String] = [:]
    for item in json["input"] as? [[String: Any]] ?? [] where ["tool_search_output", "additional_tools"].contains(item["type"] as? String) {
      for space in item["tools"] as? [[String: Any]] ?? [] {
        for tool in space["tools"] as? [[String: Any]] ?? [] {
          if let name = tool["name"] as? String, let namespace = space["name"] as? String { found[name] = namespace }
        }
      }
    }
    return found
  }

  /// 工具清单里叫这个名字的、或以 `_<名字>` 结尾的那个（MCP 工具带着服务名前缀）
  func tool(_ name: String) -> String {
    tools.first { $0 == name } ?? found.keys.first { $0 == name || $0.hasSuffix("_" + name) } ?? tools.first { $0.hasSuffix("_" + name) } ?? name
  }

  // MARK: 三种协议

  private static func chat(_ json: [String: Any]) -> (String, [Message]) {
    var system: [String] = []
    var messages: [Message] = []
    for message in json["messages"] as? [[String: Any]] ?? [] {
      let content = message["content"]
      let parts = content as? [[String: Any]] ?? []
      let text = (content as? String) ?? parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
      let images = parts.compactMap { ($0["image_url"] as? [String: Any])?["url"] as? String }.map(dataURL)
      let calls = (message["tool_calls"] as? [[String: Any]] ?? []).compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
      switch message["role"] as? String {
      case "system", "developer": system.append(text)
      // 宿主补的说明，不算你的话：CuePad 给 Pi 会话的，OpenCode 改了指令条目时的
      case "user" where text.hasPrefix("<cuepad>") || text.hasPrefix("<system-update>"): system.append(text)
      case "user": messages.append(Message(role: .user, text: text, images: images, calls: []))
      case "assistant": messages.append(Message(role: .assistant, text: text, images: [], calls: calls))
      case "tool": messages.append(Message(role: .tool, text: text, images: images, calls: []))
      default: break
      }
    }
    return (system.joined(separator: "\n"), messages)
  }

  private static func responses(_ json: [String: Any]) -> (String, [Message]) {
    var system = [json["instructions"] as? String].compactMap(\.self)
    var messages: [Message] = []
    for item in json["input"] as? [[String: Any]] ?? [] {
      switch item["type"] as? String ?? "message" {
      case "message":
        let content = item["content"]
        let parts = content as? [[String: Any]] ?? []
        let text = (content as? String) ?? parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
        let images = parts.compactMap { $0["type"] as? String == "input_image" ? $0["image_url"] as? String : nil }.map(dataURL)
        switch item["role"] as? String {
        case "system", "developer": system.append(text)
        case "user": messages.append(Message(role: .user, text: text, images: images, calls: []))
        default: messages.append(Message(role: .assistant, text: text, images: [], calls: []))
        }
      case "agent_message":
        // 代理之间的消息（子代理收到的任务、主代理收到的子代理结果）：对收到的一方是一句“你的话”；正文可能在 encrypted_content 里（Codex 的测试里是明文）
        let parts = item["content"] as? [[String: Any]] ?? []
        let text = parts.compactMap { $0["text"] as? String ?? $0["encrypted_content"] as? String }.joined(separator: "\n")
        messages.append(Message(role: .user, text: text, images: [], calls: []))
      case "function_call", "custom_tool_call", "local_shell_call":
        messages.append(Message(role: .assistant, text: "", images: [], calls: [item["name"] as? String ?? "shell"]))
      case "function_call_output", "custom_tool_call_output", "local_shell_call_output":
        let output = item["output"]
        let text = (output as? String) ?? (output as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        messages.append(Message(role: .tool, text: text, images: [], calls: []))
      default: break
      }
    }
    return (system.joined(separator: "\n"), messages)
  }

  /// 带工具结果的你那一条算工具结果（Claude Code 把提醒的文字也放在那一条里，提醒以外的文字是你的话）；
  /// 对话中间角色为 system 的消息（Claude Code 2.1 起用来放环境说明）并入 system，不算你的话；
  /// 只有一种例外：一轮还在跑时你又说的话，Claude Code 2.1.318 包成 system 消息放进这一轮（`midTurn`）
  private static func anthropic(_ json: [String: Any]) -> (String, [Message]) {
    var system = [(json["system"] as? String) ?? (json["system"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")]
    var messages: [Message] = []
    for message in json["messages"] as? [[String: Any]] ?? [] {
      let content = message["content"]
      let blocks = content as? [[String: Any]] ?? []
      func texts(_ blocks: [[String: Any]]) -> String {
        blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
      }
      func images(_ blocks: [[String: Any]]) -> [String] {
        blocks.compactMap { block in
          guard block["type"] as? String == "image", let source = block["source"] as? [String: Any] else { return nil }
          return "\(source["media_type"] as? String ?? "?"):\((source["data"] as? String)?.count ?? 0)"
        }
      }
      let text = (content as? String) ?? texts(blocks)
      if message["role"] as? String == "system" {
        if let said = midTurn(text) { messages.append(Message(role: .user, text: said, images: [], calls: [])) } else { system.append(text) }
        continue
      }
      if message["role"] as? String == "assistant" {
        let calls = blocks.compactMap { $0["type"] as? String == "tool_use" ? $0["name"] as? String : nil }
        messages.append(Message(role: .assistant, text: text, images: [], calls: calls))
        continue
      }
      let results = blocks.filter { $0["type"] as? String == "tool_result" }
      guard !results.isEmpty else {
        messages.append(Message(role: .user, text: text, images: images(blocks), calls: []))
        continue
      }
      for result in results {
        let inner = result["content"]
        let text = (inner as? String) ?? texts(inner as? [[String: Any]] ?? [])
        messages.append(Message(role: .tool, text: text, images: images(inner as? [[String: Any]] ?? []), calls: []))
      }
      // 工具结果之后同在一条里的文字是你的话：dsh 放进行中插进来的话，Claude Code 放停下上一轮后接着说的话；`<system-reminder>` 开头的是 Claude Code 的提醒，不算
      let said = blocks.filter { $0["type"] as? String == "text" && !(($0["text"] as? String) ?? "").hasPrefix("<system-reminder>") }
      if !said.isEmpty { messages.append(Message(role: .user, text: texts(said), images: images(blocks), calls: [])) }
    }
    return (system.filter { !$0.isEmpty }.joined(separator: "\n"), messages)
  }

  /// Claude Code 把一轮中途收到的你的话写成 "The user sent a new message while you were working:\n<你的话>\n\nThis is how Claude Code surfaces…"
  private static func midTurn(_ text: String) -> String? {
    let lead = "The user sent a new message while you were working:\n"
    guard text.hasPrefix(lead) else { return nil }
    let said = text.dropFirst(lead.count)
    return String(said.range(of: "\n\nThis is how Claude Code surfaces").map { said[..<$0.lowerBound] } ?? said)
  }

  private static func dataURL(_ url: String) -> String {
    guard url.hasPrefix("data:"), let comma = url.firstIndex(of: ",") else { return "url:\(url.count)" }
    let mime = url.dropFirst("data:".count).prefix { $0 != ";" && $0 != "," }
    return "\(mime):\(url[url.index(after: comma)...].count)"
  }
}
#endif
