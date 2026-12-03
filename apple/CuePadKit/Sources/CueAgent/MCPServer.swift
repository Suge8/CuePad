import CueStore
import Foundation

public struct CueMCPServer: Sendable {
  let tools: CueTools

  static let protocolVersions = ["2025-11-25", "2025-06-18"]
  public static let name = "cuepad"
  /// 模型在这家看到的 CuePad 工具名的前缀，唯一的一处（系统提示照它写工具名，大脑的事件照它去掉）：
  /// Pi 是原名（随包的扩展 cue-tools.ts 照原名登记，不走 Pi 内置 MCP 的 `mcp__` 命名）；Codex 也是原名（MCP 工具放在命名空间
  /// `mcp__<服务>__` 里，函数名是原名）；Claude Code、dsh 一律是 `mcp__<服务>__<工具>`，改不了；OpenCode 是 `<服务>_<工具>`，Grok Build 是 `<服务>__<工具>`；
  /// Antigravity 不当 Cue（`AgentKind.canBeCue`），按 cindy 插件对 1.5.19 的实测写成 `mcp_<服务>_<工具>`。
  public static func toolPrefix(on runtime: AgentKind) -> String {
    switch runtime {
    case .pi, .codex: ""
    case .claudeCode, .dsh: "mcp__\(name)__"
    case .opencode: "\(name)_"
    case .grok: "\(name)__"
    case .agy: "mcp_\(name)_"
    }
  }

  public static func toolName(_ tool: String, on runtime: AgentKind) -> String { toolPrefix(on: runtime) + tool }

  public static func bareName(_ name: String, on runtime: AgentKind) -> String {
    let prefix = toolPrefix(on: runtime)
    return (!prefix.isEmpty && name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name).lowercased()
  }

  public init(store: CueStore, wait: TimeInterval, toolset: CueTools.Toolset = .cue) { tools = CueTools(store: store, wait: wait, toolset: toolset) }

  public func serve(_ input: some AsyncSequence<String, any Error>, output: (String) throws -> Void) async throws {
    for try await line in input where !line.trimmingCharacters(in: .whitespaces).isEmpty {
      if let reply = await handle(line) { try output(reply) }
    }
  }

  private func handle(_ line: String) async -> String? {
    guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) else {
      return Self.encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "不是 JSON"]])
    }
    guard let message = object as? [String: Any] else { return Self.error(id: NSNull(), code: -32600, "不支持批量") }
    guard let method = message["method"] as? String else {
      let isResponse = message["result"] != nil || message["error"] != nil
      return isResponse ? nil : Self.error(id: message["id"] ?? NSNull(), code: -32600, "不是 JSON-RPC 请求")
    }
    guard let id = message["id"] else { return nil }
    let params = message["params"] as? [String: Any] ?? [:]
    switch method {
    case "initialize":
      let requested = params["protocolVersion"] as? String
      return Self.result(
        id: id,
        [
          "protocolVersion": requested.flatMap { Self.protocolVersions.contains($0) ? $0 : nil } ?? Self.protocolVersions[0],
          "capabilities": ["tools": ["listChanged": false]],
          "serverInfo": ["name": Self.name, "title": "CuePad", "version": "1"],
        ])
    case "ping":
      return Self.result(id: id, [:])
    case "tools/list":
      return Self.result(id: id, ["tools": CueTools.definitions(tools.toolset)])
    case "tools/call":
      guard let name = params["name"] as? String else { return Self.error(id: id, code: -32602, "缺少工具名") }
      guard let result = await tools.call(name, params["arguments"] as? [String: Any] ?? [:]) else {
        return Self.error(id: id, code: -32602, "没有工具 \(name)")
      }
      return Self.result(
        id: id,
        ["content": [["type": "text", "text": result.text]], "isError": result.isError])
    default:
      return Self.error(id: id, code: -32601, "不支持 \(method)")
    }
  }

  private static func result(id: Any, _ result: [String: Any]) -> String { encode(["jsonrpc": "2.0", "id": id, "result": result]) }

  private static func error(id: Any, code: Int, _ message: String) -> String {
    encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
  }

  private static func encode(_ object: [String: Any]) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    return String(decoding: data, as: UTF8.self)
  }
}
