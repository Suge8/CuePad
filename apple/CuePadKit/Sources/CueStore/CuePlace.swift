import Foundation

public struct CuePlace: Codable, Equatable, Sendable {
  public var name: String?
  public var status: Open<TaskStatus>?
  public var steps: Steps?
  /// 做完一件事的那条消息上：它是在这条会话里做成的（`CueSolved`）
  var solved: Solved?

  public struct Steps: Codable, Equatable, Sendable {
    public var done: Int
    public var total: Int
  }

  struct Solved: Codable, Equatable, Sendable {
    var passage: UUID?
  }

  private static let sessionPrefix = "session:"
  static func key(session: String) -> String { sessionPrefix + session }
  static func session(of key: String) -> String? { key.hasPrefix(sessionPrefix) ? String(key.dropFirst(sessionPrefix.count)) : nil }
  static func key(task: UUID) -> String { "task:" + task.uuidString.lowercased() }
}

/// 一件自己没有会话的事是在哪做成的：哪条会话、它说到做成了的那一条（对话已从库里清掉的不知道）。Cue 点完成时指明（`CueStore.finishTask`），记在那条结果的 `CueMessage.places` 上。
public struct CueSolved: Equatable, Sendable {
  public let session: String
  public let passage: UUID?

  public init(session: String, passage: UUID?) { (self.session, self.passage) = (session, passage) }
}

extension CueMessage {
  var solved: CueSolved? {
    places.lazy.compactMap { key, place in
      place.solved.flatMap { solved in CuePlace.session(of: key).map { CueSolved(session: $0, passage: solved.passage) } }
    }.first
  }
}

extension CueStore {
  /// 记下这条消息提到的会话与任务此刻叫什么（`TaskName`）、任务做到哪：之后改名、删掉，这条消息仍按当时的说。
  func places(task: UUID?, wake: CueWake?, solved: CueSolved? = nil) throws -> [String: CuePlace] {
    var sessions = solved.map { [$0.session] } ?? [], tasks: [UUID] = task.map { [$0] } ?? []
    if case .sessionActivity(let stirs)? = wake {
      for stir in stirs {
        if let session = stir.session { sessions.append(session) } else if let task = stir.task { tasks.append(task) }
      }
    }
    var places: [String: CuePlace] = [:]
    for (session, name) in try names(of: Array(sessionStates(sessions).values)) {
      places[CuePlace.key(session: session)] = CuePlace(name: name.title.isEmpty ? nil : name.title, solved: solved?.session == session ? CuePlace.Solved(passage: solved?.passage) : nil)
    }
    for id in tasks {
      guard let card = try find(Card.self, id) else { continue }
      let steps = try CueStore.subtaskProgress(scope: "AND parentID = ?", [id], in: db)[id]
      let name = try name(of: card).title
      places[CuePlace.key(task: id)] = CuePlace(
        name: name.isEmpty ? nil : name, status: card.status.map(Open.known), steps: steps.map { CuePlace.Steps(done: $0.done, total: $0.total) })
    }
    return places
  }
}

extension CueMessage {
  public func place(session: String) -> CuePlace? { places[CuePlace.key(session: session)] }
  public func place(task: UUID) -> CuePlace? { places[CuePlace.key(task: task)] }
}
