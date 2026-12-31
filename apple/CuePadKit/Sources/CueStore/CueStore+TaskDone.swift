import CueText
import Foundation

extension CueStore {
  /// Cue 做完一件事，它自己做完的不算要告诉它的变化（`cueChanges`）。`solved`：它自己没有会话时，是在哪条会话里做成的；早已完成的补记在它的结果上。
  /// `sleeping`：随它休眠的会话（宿主按规则 A 收，在干活的干完这一轮）。
  @discardableResult
  public func finishTask(
    _ task: UUID, evidence: [String], shots: [CueShot] = [], solved: CueSolved? = nil, answeredRequests: [UUID]? = []
  ) throws -> (report: CueMessage?, sleeping: [SessionState]) {
    try write {
      try checkStepsDone(task)
      try checkShots(shots)
      guard let card = try find(Card.self, task) else { throw CueStoreError.notFound }
      let finished = card.status != .done
      let sleeping = try sessionsFreed(byCompleting: task)
      _ = try applyStatus(task, .done)
      if finished { try db.run("UPDATE cards SET writeSeq = 0 WHERE id = ?", [task]) }
      guard finished, card.parentID == nil else {
        if let solved, !finished { try noteSolved(card, solved) }
        return (nil, sleeping)
      }
      let report = try insertCueMessage(
        .cue, shown: CueReport.text(task: try label(of: card), evidence: evidence), shots: shots, task: task, solved: solved, answeredRequests: answeredRequests)
      return (report, sleeping)
    }
  }

  /// 补记早已完成的那件是在哪做成的：写在它最后一次做完时的结果上。
  private func noteSolved(_ card: Card, _ solved: CueSolved) throws {
    guard let done = card.completedAt, var report = try select(
      CueMessage.self, where: "author = 'cue' AND taskID = ? AND shownText IS NOT NULL AND createdAt >= ?", [card.id, done], orderBy: "createdAt DESC, rowid DESC", limit: 1).first
    else { throw CueStoreError.notFound }
    report.places = try report.places.filter { $0.value.solved == nil }.merging(places(task: nil, wake: nil, solved: solved)) { $1 }
    report.modifiedAt = stamp
    try update(report)
  }

  private func checkStepsDone(_ task: UUID) throws {
    let card = try requireTask(task)
    let remaining = try leaves(of: card).filter { $0.id != task && $0.completedAt == nil }.count
    guard remaining == 0 else { throw CueStoreError.stepsRemaining(remaining) }
  }

  /// `stoppingBusy`：他在界面上点完成。随它休眠的会话由宿主收（规则 A）；其中正在干活的，他在"Agent 还在做这件事"那一问里确认过，当场点名结束。
  @discardableResult
  public func completeTask(_ id: UUID, stoppingBusy: Bool = false) throws -> TaskStatus {
    try write {
      guard let card = try find(Card.self, id) else { throw CueStoreError.notFound }
      guard let current = card.status else { throw CueStoreError.notATask }
      let freed = stoppingBusy ? try sessionsFreed(byCompleting: id) : []
      let status = current == .done ? .done : try applyStatus(id, .done)
      guard status == .done else { return status }
      for session in freed where session.state.isWorking {
        _ = try requestControl(
          .end, of: SendTarget(kind: .piSession, name: session.title, ref: session.sessionID), on: session.hostID, cue: false,
          content: DeliveryRequest.EndKind.explicit.stored)
      }
      return status
    }
  }

  public func uncompleteTask(_ id: UUID, completedAt time: Date) throws {
    try write {
      guard let card = try find(Card.self, id), card.completedAt == time, card.archivedAt == nil, card.deletedAt == nil else {
        throw CueStoreError.changedSinceUndo
      }
      try db.run(
        "UPDATE cards SET completedAt = NULL, modifiedAt = ?1 WHERE id IN (\(Self.subtree(from: "SELECT ?2"))) AND completedAt = ?3 AND archivedAt IS NULL",
        [stamp, id, time])
    }
  }

  /// 他对会话说的话让哪件事回到进行中：带着任务卡的话（斜杠命令也算）是给那张卡的，只重开那张卡自己；不带卡的给它手上那件（拖回待办的随之开始），
  /// 手上没有没做完的事时重开它最近做完的那一件（`reopenLast`）。Cue 的话、叫它来的那条说的话与改设置不算；不带卡的斜杠命令要等它真开了一轮（`commandOpened`）。
  /// `before`：Mac 领取时只重开说这句话之前做完的（之后才完成、拖回待办的是他说完话又点的）；
  /// 同一毫秒的算之前，与去向里"说话在离开之后"同一个认法（`latestDeparture`）。
  func reopenTasks(spokenBy request: DeliveryRequest, before: Date? = nil) throws {
    guard !request.isFromCue, request.caller == nil, let mode = request.mode.known, DeliveryMode.occupying.contains(mode), request.target.kind == .known(.piSession),
      let session = request.target.ref else { return }
    if let card = request.cardID {
      guard try link(of: card)?.isTask == true, let done = try find(Card.self, card)?.completedAt, before.map({ done <= $0 }) ?? true else { return }
      try resume(card)
    } else if mode != .command {
      if let before { try reopenLast(in: session, before: before) } else { try resumeWork(of: session) }
    }
  }

  /// `before`：这之后他又动过的（点了完成、拖回待办、改绑）听后来那一下。
  private func resumeWork(of session: String, before: Date? = nil) throws {
    if let held = try sessionOwners([session])[session]?.leaf, held.completedAt == nil {
      if let before, let moved = held.sessionBindingRevision?.at, moved > before { return }
      try beginTask(held.id, at: stamp)
    } else {
      try reopenLast(in: session, before: before)
    }
  }

  /// 他的斜杠命令让 Agent 开了一轮（扩展命令、模板；是不是它开的由 Agent 报，`SessionState.turnOpener`）：算他发命令那一刻对它说了一句，
  /// 一条命令只认一次。不开轮的（/reload、/compact、/model）一直不算，哪张卡都不动。
  func commandOpened(_ session: SessionState) throws {
    guard session.state.isWorking, let opener = session.turnOpener, !opener.cue,
      let command = try deliveryRequest(opener.delivery), command.mode == .known(.command), command.cardID == nil else { return }
    try putMark(.spokenTo(session.sessionID), at: command.createdAt)
    guard db.changes > 0 else { return }
    try resumeWork(of: session.sessionID, before: command.createdAt)
  }

  /// 要接着做（他对它说话），或要他看（一轮停下来问他、出错、被打断，Cue 留给他回）的会话，手上却没有没做完的事：最近离开它的那件是做完的
  /// （`departure`）就重开它；被解绑的不重开（宿主随后补一件），交走、删了、归档的不重开（随后休眠）。
  func reopenLast(in session: String, before: Date? = nil) throws {
    guard try db.first("SELECT 1 FROM cards WHERE piSessionID = ? AND \(Self.taskOpen)", [session], { _ in true }) == nil,
      let state = try sessionState(session), case .done(let task) = try departure(of: state),
      let done = try find(Card.self, task)?.completedAt, before.map({ done <= $0 }) ?? true else { return }
    try resume(task)
  }

  /// 做完了、没有对话的那件接着说：说的写在它正文后面，回到待办，再同没开始的一样交出去。话都在任务上，没开成也不丢。
  public func reopen(_ task: UUID, saying words: String) throws {
    try write {
      try reopen([try workingLeaf(of: task).id])
      _ = try rewrite(try workingLeaf(of: task)) { $0 = $0.adding(words) }
    }
  }

  /// 回到进行中：做完的重开，没开始的开始。
  func resume(_ task: UUID) throws {
    try reopen([task])
    try beginTask(task, at: stamp)
  }

  /// 做完的事重开就回到待办，它的上级也是；有会话接着做的，由调用的人随后让它开始（`beginTask`）。
  func reopen(_ tasks: [UUID]) throws {
    let chains = try tasks.map { [$0] + (try ancestors(of: $0)) }
    let done = try select(
      Card.self, where: "id IN (SELECT value FROM json_each(?)) AND todoAt IS NOT NULL AND completedAt IS NOT NULL",
      [Self.idList(chains.flatMap { $0 })])
    guard !done.isEmpty else { return }
    let reopened = Set(done.map(\.id))
    try db.run(
      "UPDATE cards SET completedAt = NULL, startedAt = NULL, modifiedAt = ? WHERE id IN (SELECT value FROM json_each(?))",
      [stamp, Self.idList(reopened)])
    try setArchived(chains.filter { !reopened.isDisjoint(with: $0) }.map { $0.last! }, at: nil)
  }

  public func workingLeaf(of task: UUID) throws -> Card {
    try requireTask(task)
    guard let leaf = try find(Card.self, try homeLeaf(task)) else { throw CueStoreError.notFound }
    return leaf
  }

  public func topTask(of task: UUID) throws -> UUID {
    try requireTask(task)
    return try top(of: task)
  }

  func requireLeaf(_ leaf: UUID) throws -> Card {
    let card = try requireTask(leaf)
    guard try homeLeaf(leaf) == leaf else { throw CueStoreError.notALeaf }
    return card
  }

  @discardableResult
  private func requireTask(_ id: UUID) throws -> Card {
    guard let card = try find(Card.self, id), card.deletedAt == nil else { throw CueStoreError.notFound }
    guard card.isTask else { throw CueStoreError.notATask }
    return card
  }

  func leaves(of task: Card) throws -> [Card] {
    let steps = try select(Card.self, where: "parentID = ? AND todoAt IS NOT NULL AND deletedAt IS NULL", [task.id], orderBy: "sortKey, id")
    return steps.isEmpty ? [task] : steps
  }
}
