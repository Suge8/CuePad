import Foundation

public struct CuePlace: Codable, Equatable, Sendable {
  public var name: String?
  public var status: Open<TaskStatus>?
  public var steps: Steps?

  public struct Steps: Codable, Equatable, Sendable {
    public var done: Int
    public var total: Int
  }

  static func key(session: String) -> String { "session:" + session }
  static func key(task: UUID) -> String { "task:" + task.uuidString.lowercased() }
}

extension CueStore {
  /// 记下这条消息提到的会话与任务此刻叫什么（`TaskName`）、任务做到哪：之后改名、删掉，这条消息仍按当时的说。
  func places(task: UUID?, wake: CueWake?) throws -> [String: CuePlace] {
    var sessions: [String] = [], tasks: [UUID] = task.map { [$0] } ?? []
    if case .sessionActivity(let stirs)? = wake {
      for stir in stirs {
        if let session = stir.session { sessions.append(session) } else if let task = stir.task { tasks.append(task) }
      }
    }
    var places: [String: CuePlace] = [:]
    for (session, name) in try names(of: Array(sessionStates(sessions).values)) {
      places[CuePlace.key(session: session)] = CuePlace(name: name.title.isEmpty ? nil : name.title)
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
