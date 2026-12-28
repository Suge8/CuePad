import Foundation

public enum CueActivity {
  public static func verb(_ kind: ChatMessage.Tools.Kind) -> String? {
    switch kind {
    case .read: String(localized: "查看")
    case .talk: String(localized: "发给")
    case .add: String(localized: "创建任务")
    case .start: String(localized: "启动")
    case .stop: String(localized: "停止")
    case .done: String(localized: "已完成")
    case .leave: String(localized: "等你")
    case .schedule: String(localized: "新建 定时")
    case .edit: String(localized: "修改")
    case .command, .search, .other, .said, .ask: nil
    }
  }

  static let weight: [ChatMessage.Tools.Kind] = [.done, .stop, .talk, .start, .add, .edit, .read]

  /// 一轮里动过的几处，最该写出来的那一处
  public static func outcome(of touches: [Touch]) -> Touch? {
    func rank(_ kind: ChatMessage.Tools.Kind) -> Int { [.done, .stop, .leave, .talk, .start, .add, .schedule, .edit, .read].firstIndex(of: kind) ?? .max }
    return touches.min { rank($0.kind) < rank($1.kind) }
  }

  public struct Touch: Codable, Equatable, Sendable {
    public var kind: ChatMessage.Tools.Kind
    public let name: String
    public let task: UUID?
    public let session: UUID?
    public let memory: UUID?

    public init(kind: ChatMessage.Tools.Kind, name: String, task: UUID? = nil, session: UUID? = nil, memory: UUID? = nil) {
      self.kind = kind
      self.name = name
      self.task = task
      self.session = session
      self.memory = memory
    }
  }

  /// 一整句（动作连名字）：英文的语序随动作变，不拿动词与名字直接拼。
  public static func line(_ touch: Touch) -> String {
    let name = touch.name
    return switch touch.kind {
    case .read: String(localized: "查看 \(name)")
    case .talk: String(localized: "发给 \(name)")
    case .add: String(localized: "创建任务 \(name)")
    case .start: String(localized: "启动 \(name)")
    case .stop: String(localized: "停止 \(name)")
    case .done: String(localized: "完成 \(name)")
    case .leave: String(localized: "留给你 \(name)")
    case .schedule: String(localized: "新建 定时 \(name)")
    case .edit: String(localized: "修改 \(name)")
    case .command, .search, .other, .said, .ask: name
    }
  }

  public static func touches(_ tools: ChatMessage.Tools?) -> [Touch] {
    var touches: [Touch] = []
    for item in tools?.items ?? [] where !item.failed {
      guard let name = item.name, item.memory != nil || item.kind.ownLine || weight.contains(item.kind) else { continue }
      let touch = Touch(kind: item.kind, name: name, task: item.task, session: item.session, memory: item.memory)
      guard let index = touches.firstIndex(where: { $0.same(touch) }) else {
        touches.append(touch)
        continue
      }
      if rank(item.kind) < rank(touches[index].kind) { touches[index].kind = item.kind }
    }
    return touches
  }

  private static func rank(_ kind: ChatMessage.Tools.Kind) -> Int { weight.firstIndex(of: kind) ?? weight.count }
}

extension ChatMessage.Tools.Kind {
  var ownLine: Bool { self == .leave || self == .schedule }
}

extension CueActivity.Touch {
  func same(_ other: Self) -> Bool {
    guard memory == other.memory, kind.ownLine == other.kind.ownLine, !kind.ownLine || kind == other.kind else { return false }
    if task != nil || other.task != nil { return task == other.task }
    if session != nil || other.session != nil { return session == other.session }
    return name == other.name
  }
}
