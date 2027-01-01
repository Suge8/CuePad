import Foundation

/// 在一条会话里做完的一件事，或其中一步：叫什么、第几步、做完时的结论与图、接在对话的哪一条后面。
public struct FinishedTask: Sendable, Equatable, Identifiable {
  public let id: UUID
  public let name: String
  /// 是其中一步时，第几步
  public let nth: Int?
  public let evidence: [String]
  public let shots: [CueShot]
  public let at: Date
  /// 说到它做成了的那一条（`CueSolved`）；没记下的排在做完的那一刻
  public let passage: UUID?
}

/// 一件事分的各步，与会话在做的是第几步（从 1 数）。
public struct TaskSteps: Sendable, Equatable {
  public let all: [Card]
  public let nth: Int
}

/// 点一件任务进哪条对话（`CueStore.talk`）。
public struct TaskTalk: Sendable, Equatable {
  public let session: SessionState
  /// 停在对话里它做完的那一行（`FinishedTask.id`）。会话标题上写着的就是它时没有：做没做完标题自己说
  public let finish: UUID?
}

extension CueStore {
  /// 一件任务（或其中一步）的对话：在做、做过它的那条会话，话还在路上的也算；自己没有会话、在别的会话里顺手做成的，是 Cue 点完成时记下的那条（`CueSolved`）。
  /// 点任务去哪只在这里定。还没有对话的（没开工，或不经会话就做完了）是 nil。
  public func talk(of task: UUID) throws -> TaskTalk? {
    guard let card = try find(Card.self, task), card.isTask else { return nil }
    let item = try boardItems([card]).first
    guard let session = try item?.session ?? item?.handed.flatMap(sessionState) ?? latestSession(of: task) else {
      guard card.status == .done, let solved = try cueResults(of: [card])[task]?.solved, let session = try sessionState(solved.session) else { return nil }
      return TaskTalk(session: session, finish: task)
    }
    guard card.status == .done else { return TaskTalk(session: session, finish: nil) }
    let own = try leaves(of: card).filter { $0.piSessionID == session.sessionID }, titled = try sessionOwners([session.sessionID])[session.sessionID]?.leaf.id
    return TaskTalk(session: session, finish: own.contains { $0.id == titled } ? nil : own.max { ($0.completedAt ?? .distantPast) < ($1.completedAt ?? .distantPast) }?.id)
  }

  /// 在这条会话里做完的别的事，先做完的在前：先做完的那几件、前面的那几步、顺手做成的。标题上写着的那一件（`titled`）不在里面。
  public func finishedTasks(in session: String, titled: UUID?) throws -> [FinishedTask] {
    let done = try select(
      Card.self, where: "completedAt IS NOT NULL AND \(Self.taskKept()) AND (piSessionID = ? OR piSessionID IS NULL AND id IN (SELECT value FROM json_each(?)))",
      [session, Self.idList(try tasksSolved(in: session))], orderBy: "completedAt, id"
    ).filter { $0.id != titled }
    let results = try cueResults(of: done)
    return try done.compactMap { card in
      let solved = results[card.id]?.solved
      // 重开过、又在别处做完的：先前那一次记着的不算
      if card.piSessionID == nil, solved?.session != session { return nil }
      return try finished(card, results[card.id], passage: solved.flatMap { $0.session == session ? $0.passage : nil })
    }
  }

  /// 做完了、没有对话的那件做完时是什么样。
  public func finish(of card: Card) throws -> FinishedTask? {
    card.completedAt == nil ? nil : try finished(card, cueResults(of: [card])[card.id], passage: nil)
  }

  private func finished(_ card: Card, _ result: CueResult?, passage: UUID?) throws -> FinishedTask {
    let steps = try card.parentID.flatMap { try find(Card.self, $0) }.map(leaves)
    return FinishedTask(
      id: card.id, name: try label(of: card), nth: steps?.firstIndex { $0.id == card.id }.map { $0 + 1 }, evidence: result?.evidence ?? [],
      shots: result?.shots ?? [], at: card.completedAt!, passage: passage)
  }

  /// 会话做的那件事分了几步时，各步；没分的没有。
  public func steps(of task: SessionTask) throws -> TaskSteps? {
    guard task.leaf != task.id, let top = try find(Card.self, task.id) else { return nil }
    let steps = try leaves(of: top)
    return steps.firstIndex { $0.id == task.leaf }.map { TaskSteps(all: steps, nth: $0 + 1) }
  }
}
