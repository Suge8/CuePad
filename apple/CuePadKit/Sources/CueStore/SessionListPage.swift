import Foundation

public enum SessionScope: Sendable, Equatable {
  case live, ended, all, current
}

public struct SessionFolder: Sendable, Equatable {
  public var hostID: String
  public var folder: String
  public var sessionID: String
  public var projectID: UUID?
  public var count: Int
  public var macName: String

  public init(hostID: String, folder: String, sessionID: String, projectID: UUID?, count: Int, macName: String) {
    self.hostID = hostID
    self.macName = macName
    self.folder = folder
    self.sessionID = sessionID
    self.projectID = projectID
    self.count = count
  }
}

public struct SessionQuery: Sendable, Equatable {
  public var scope: SessionScope
  public var text: String?
  public var project: UUID?
  public var launchToken: String?
  public var id: UUID?
  public var pinned: Bool
  public var excluding: [UUID]
  /// 连叫来帮忙的（`SessionState.calledBy`）一起；给人看的列表不带，它们摆在叫它们的那条会话里
  public var helpers: Bool
  public var offset: Int
  public var limit: Int

  public init(
    scope: SessionScope = .all, text: String? = nil, project: UUID? = nil, launchToken: String? = nil, id: UUID? = nil,
    pinned: Bool = false, offset: Int = 0, limit: Int = 50, excluding: [UUID] = [], helpers: Bool = true
  ) {
    self.scope = scope
    self.text = text
    self.project = project
    self.launchToken = launchToken
    self.id = id
    self.pinned = pinned
    self.offset = offset
    self.limit = limit
    self.excluding = excluding
    self.helpers = helpers
  }

  public static let live = SessionQuery(scope: .live, limit: .max)
  public static let current = SessionQuery(scope: .current, limit: .max)
}

public struct SessionListItem: Identifiable, Sendable, Equatable {
  public var state: SessionState
  public var project: Project?
  public var delivery: DeliveryRequest?
  /// 它此刻问的那一问，答它的那条（`answering`）：不是最近一次投送，答完又说了一句的，那一句才是最近的
  public var answer: DeliveryRequest?
  public var rename: DeliveryRequest?
  public var unsettled: [DeliveryRequest]
  public var task: SessionTask?
  public var id: UUID { state.id }

  public init(
    state: SessionState, project: Project? = nil, delivery: DeliveryRequest? = nil, answer: DeliveryRequest? = nil, rename: DeliveryRequest? = nil,
    unsettled: [DeliveryRequest] = [], task: SessionTask? = nil
  ) {
    self.state = state
    self.project = project
    self.delivery = delivery
    self.answer = answer
    self.rename = rename
    self.unsettled = unsettled
    self.task = task
  }

  public func undelivered(at moment: Speech.Moment) -> Int { Speech.undelivered(unsettled, at: moment) }
}

/// 会话归属的那件事（`sessionOwners`）：`id`、`isPinned`、`title` 是顶层任务的，`step` 与 `isDone` 是会话做的那一步（叶子）的。
public struct SessionTask: Sendable, Equatable {
  public var id: UUID
  public var isPinned: Bool
  public var title: String
  public var step: String?
  public var isDone: Bool

  public init(id: UUID, isPinned: Bool, title: String, step: String? = nil, isDone: Bool = false) {
    self.id = id
    self.isPinned = isPinned
    self.title = title
    self.step = step
    self.isDone = isDone
  }
}

public struct SessionListPage: Sendable, Equatable {
  public var items: [SessionListItem]
  public var total: Int
}
