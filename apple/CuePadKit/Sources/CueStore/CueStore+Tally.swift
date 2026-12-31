import Foundation

public struct CueTally: Equatable, Sendable {
  public struct Wait: Identifiable, Equatable, Sendable {
    public var session: SessionState
    public var task: UUID?
    public var name: TaskName

    init(session: SessionState, owner: (task: Card, leaf: Card)?) {
      self.session = session
      task = owner?.task.id
      name = TaskName(owner: owner, session: session)
    }

    public var id: String { "session/\(session.sessionID)" }
  }

  public struct Reply: Identifiable, Equatable, Sendable {
    public var session: SessionState
    public var task: UUID?
    public var name: TaskName

    init(session: SessionState, owner: (task: Card, leaf: Card)?) {
      self.session = session
      task = owner?.task.id
      name = TaskName(owner: owner, session: session)
    }

    public var id: String { "reply/\(session.sessionID)" }
  }

  public var works: [CueBoardItem]
  public var advancing: [CueBoardItem] { works.filter { held(of: $0) == 0 } }

  public func held(of work: CueBoardItem) -> Int {
    waiting.count { $0.task == work.id } + replies.count { $0.task == work.id }
  }
  public var waiting: [Wait]
  public var replies: [Reply]
  public var held: Set<UUID> {
    Set(waiting.compactMap(\.task) + replies.compactMap(\.task))
  }

  /// 断了、要他动手的几处：一处一件，不分停了几条会话
  public var outages: [Outage]
  var laters: Laters

  public init(works: [CueBoardItem], waiting: [Wait], replies: [Reply], outages: [Outage] = [], laters: Laters = Laters()) {
    self.works = works
    self.waiting = waiting
    self.replies = replies
    self.outages = outages
    self.laters = laters
  }

  public static let empty = CueTally(works: [], waiting: [], replies: [])
}

extension CueStore {
  public func cueTally() throws -> CueTally {
    let waiting = try cueWaiting()
    let replying = try sessionsAwaitingReply()
    let owners = try sessionOwners(replying.map(\.sessionID))
    let board = try cueBoard()
    return CueTally(
      works: board.inProgress, waiting: waiting, replies: replying.map { CueTally.Reply(session: $0, owner: owners[$0.sessionID]) },
      outages: try outages().filter(\.needsYou), laters: try laters())
  }

  public func cueWaiting() throws -> [CueTally.Wait] {
    let sessions = try sessionsAskingYou()
    let owners = try sessionOwners(sessions.map(\.sessionID))
    return sessions.map { CueTally.Wait(session: $0, owner: owners[$0.sessionID]) }
  }

  /// 会话归哪件事：挂着它的任务；叫来帮忙的归叫它的那条的（`SessionState.calledBy`）。
  public func sessionOwners(_ sessionIDs: [String]) throws -> [String: (task: Card, leaf: Card)] {
    guard !sessionIDs.isEmpty else { return [:] }
    let callers = Dictionary(uniqueKeysWithValues: try db.query(
      "SELECT sessionID, calledBy FROM piSessionStates WHERE calledBy IS NOT NULL AND sessionID IN (SELECT value FROM json_each(?))",
      [JSONColumn.encode(sessionIDs)]) { ($0.text(0), $0.text(1)) })
    let bound = try boundOwners(Array(Set(sessionIDs + callers.values)))
    return Dictionary(uniqueKeysWithValues: Set(sessionIDs).compactMap { id in bound[callers[id] ?? id].map { (id, $0) } })
  }

  func boundOwners(_ sessionIDs: [String]) throws -> [String: (task: Card, leaf: Card)] {
    let rows = try db.query(Self.sessionOwnerTops(where: "piSessionID IN (SELECT value FROM json_each(?1))"), [JSONColumn.encode(sessionIDs)]) { (session: $0.text(0), leaf: $0.uuid(1), task: $0.uuid(2)) }
    let cards = Dictionary(uniqueKeysWithValues: try select(
      Card.self, where: "id IN (SELECT value FROM json_each(?))", [Self.idList(rows.flatMap { [$0.leaf, $0.task] })]).map { ($0.id, $0) })
    return Dictionary(uniqueKeysWithValues: rows.compactMap { row in
      guard let task = cards[row.task], let leaf = cards[row.leaf] else { return nil }
      return (row.session, (task: task, leaf: leaf))
    })
  }

  static func sessionOwnerRows(where condition: String) -> String {
    """
    SELECT sessionID, leaf FROM (
      SELECT piSessionID AS sessionID, id AS leaf,
        ROW_NUMBER() OVER (PARTITION BY piSessionID ORDER BY completedAt IS NULL DESC, startedAt DESC, id) AS rank
      FROM cards WHERE piSessionID IS NOT NULL AND \(taskOnBoard()) AND (\(condition)))
    WHERE rank = 1
    """
  }

  static func sessionOwnerTops(where condition: String) -> String {
    """
    WITH owner(sessionID, leaf) AS MATERIALIZED (\(sessionOwnerRows(where: condition)))
    SELECT o.sessionID, o.leaf, up.top FROM owner o JOIN (\(tops(of: "SELECT leaf FROM owner"))) up ON up.start = o.leaf
    """
  }
}
