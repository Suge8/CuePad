import CueStore
import CueText
import Foundation

extension CueActivity {
  public static func named(tool: String, arguments: String, store: CueStore) async -> Named {
    await Named(Parsed(arguments), tool: tool, store: store)
  }

  public static func step(tool: String, arguments: String, named: Named) -> Touch? {
    let args = Parsed(arguments)
    guard tool == "task", let kind = args.action?.kind, let name = named.name else { return nil }
    return Touch(kind: kind, name: name, task: named.task, session: named.session)
  }

  public static func detail(tool: String, arguments: String) -> String {
    let args = Parsed(arguments)
    func line(_ action: String, _ target: String? = nil) -> String {
      guard let target else { return action }
      return action + SessionState.detailSeparator + target.clipped(targetLimit)
    }
    switch tool {
    case "task": return args.line("action") == "peek" && args.board ? String(localized: "查看看板") : String(localized: "查看任务")
    case "tell": return String(localized: "写消息")
    case "memory":
      switch args.line("action") {
      case "recall": return line(String(localized: "查找记忆"), args.line("query"))
      case "save": return String(localized: "保存记忆")
      case "forget": return String(localized: "忘记记忆")
      case "remind": return String(localized: "定时")
      default: return String(localized: "使用记忆")
      }
    case "setup": return setupWords(args)
    case "bash": return line(tool, args.line("command"))
    case "grep", "find", "glob": return line(tool == "glob" ? "find" : tool, args.line("pattern"))
    default: return line(tool, args.path.map { URL(filePath: $0).lastPathComponent })
    }
  }

  public static func item(tool: String, arguments: String, named: Named, failed: Bool, store: CueStore) async -> ChatMessage.Tools.Item {
    let args = Parsed(arguments)
    func item(_ kind: ChatMessage.Tools.Kind, _ target: String, at place: Named? = nil) -> ChatMessage.Tools.Item {
      .init(
        kind: kind, target: target.clipped(ChatMessage.Tools.targetLimit), failed: failed, task: place?.task, name: place?.name,
        session: place?.session, note: place == nil ? nil : args.line("note")?.clipped(ChatMessage.Tools.targetLimit))
    }
    switch tool {
    case "task":
      let action = args.action
      guard let words = action?.words(named.quoted, board: args.board, starts: args.raw["start"] as? Bool == true) else { return item(.other, "task") }
      guard let kind = action?.kind else { return item(.other, words, at: action == .wait ? named : nil) }
      let place = action == .add && !failed ? await named.added(args, store: store) : named
      return item(kind, action == .say ? "\(words)：\(args.line("text") ?? "")" : words, at: place)
    case "tell": return item(.said, args.line("text") ?? "")
    case "memory":
      switch args.line("action") {
      case "recall": return item(.search, args.line("query") ?? "记忆")
      case "save":
        let replaced = (args.raw["replaces"] as? [Any])?.count ?? 0, text = args.line("text") ?? ""
        let kept = Args(args.raw).string("text")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = failed ? nil : try? await store.cueMemory().last { $0.text == kept }
        return .init(
          kind: .other, target: ((replaced > 0 ? "记住（换掉 \(replaced) 条）：" : "记住：") + text).clipped(ChatMessage.Tools.targetLimit), failed: failed,
          name: line?.text, memory: line?.id)
      case "remind":
        let text = args.line("text") ?? ""
        var task: UUID?
        if !failed, let ref = args.line("task") { task = try? await CueReferences(store: store).task(ref).id }
        return .init(kind: .schedule, target: "定时：\(text)".clipped(ChatMessage.Tools.targetLimit), failed: failed, task: task, name: text)
      case "forget": return item(.other, "忘掉：" + (args.line("text") ?? ""))
      default: return item(.other, "memory")
      }
    case "setup": return item(args.line("action") == "look" ? .read : .other, setupWords(args))
    case "bash": return item(.command, args.line("command") ?? tool)
    case "grep", "find", "glob": return item(.search, args.line("pattern") ?? tool)
    case "read": return item(.read, args.path.map { URL(filePath: $0).lastPathComponent } ?? tool)
    default: return item(.other, tool)
    }
  }

  static func setupWords(_ args: Parsed) -> String {
    switch args.line("action") {
    case "look": return String(localized: "查看设置") + (args.line("part").map { SessionState.detailSeparator + $0 } ?? "")
    case "set":
      let changed = ["agent", "model", "effort", "name"].compactMap { key in args.line(key).map { "\(key)=\($0)" } }
        + [(args.raw["fast"] as? Bool).map { "fast=\($0)" }].compactMap(\.self)
      return String(localized: "更换模型") + (changed.isEmpty ? "" : "：" + changed.joined(separator: " "))
    case "project": return ((args.raw["new"] as? Bool) == true ? String(localized: "新建项目") : String(localized: "编辑项目")) + String(localized: "「\(args.line("project") ?? "")」")
    case "tidy": return String(localized: "整理技能与规则")
    default: return String(localized: "更改设置")
    }
  }

  public struct Named: Sendable {
    public let task: UUID?
    public let session: UUID?
    public let name: String?
    var quoted: String { "「\(name ?? "")」" }

    private init(task: UUID?, session: UUID?, name: String?) {
      self.task = task
      self.session = session
      self.name = name
    }

    init(_ args: Parsed, tool: String, store: CueStore) async {
      var task: Card?, found: SessionState?
      switch try? await CueReferences(store: store).place(Args(args.raw)) {
      case .session(let state): found = state
      case .task(let card): task = card
      case nil: break
      }
      self.task = task?.id
      session = found?.id
      let named = if let task { try? await store.name(of: task) } else if let found { try? await store.names(of: [found])[found.sessionID] } else { TaskName?.none }
      let written = args.line("task") ?? args.line("session")
      name = named.flatMap { $0.title.isEmpty ? nil : $0.title } ?? (found == nil ? args.line("task") : nil) ?? args.line("title") ?? written
    }

    func added(_ args: Parsed, store: CueStore) async -> Named {
      let refs = CueReferences(store: store)
      guard let title = Args(args.raw).string("title")?.trimmingCharacters(in: .whitespacesAndNewlines),
        let project = try? await refs.addProject(Args(args.raw)),
        let card = try? await refs.openTask(titled: title, in: project)
      else { return self }
      return Named(task: card.id, session: session, name: TaskName(task: card, session: nil).title)
    }
  }

  static let targetLimit = 80

  struct Parsed {
    let raw: [String: Any]

    init(_ arguments: String) { raw = Args.given((try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]) }

    func line(_ key: String) -> String? {
      (raw[key] as? String)?.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    var action: TaskAction? { line("action").flatMap(TaskAction.init(rawValue:)) }

    var path: String? { line("path") ?? line("file_path") }
    var board: Bool { line("task") == nil && line("session") == nil }
  }
}
