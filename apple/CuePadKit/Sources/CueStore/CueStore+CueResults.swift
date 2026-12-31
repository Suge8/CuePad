import Foundation

/// Cue 判定一件事做完时交的结果：几条结论，与挂在上面的图；它自己没有会话时，是在哪条会话里做成的。
public struct CueResult: Equatable, Sendable {
  public fileprivate(set) var evidence: [String] = []
  public fileprivate(set) var shots: [CueShot] = []
  public fileprivate(set) var solved: CueSolved?
}

extension CueStore {
  /// 做完一件事时交的结果。只按这几行认变没变：Cue 干着活时它那一轮的经过几秒写一次，读结果的（看板、会话页）不跟着重读。
  static let reports = "author = 'cue' AND (askShots IS NOT NULL OR shownText IS NOT NULL)"

  private func reports<T: Sendable>(_ condition: String, _ argument: String, _ read: (_ rows: String) throws -> T) throws -> T {
    try narrow(.cueMessages, column: "author", candidates: "\(Self.reports) AND \(condition)", arguments: [argument], to: { _ in true }) {
      try read(JSONColumn.encode($0.sorted()))
    }
  }

  /// 重开又做完的只认最后一次做完之后交的；同一次里分几条说的，各取最新那条带着的。
  public func cueResults(of tasks: [Card]) throws -> [UUID: CueResult] {
    let since = Dictionary(uniqueKeysWithValues: tasks.compactMap { task in task.completedAt.map { (task.id, $0) } })
    guard !since.isEmpty else { return [:] }
    let reports = try reports("taskID IN (SELECT value FROM json_each(?))", Self.idList(since.keys)) { rows in
      try select(CueMessage.self, where: "rowid IN (SELECT value FROM json_each(?))", [rows], orderBy: "createdAt DESC, rowid DESC")
    }
    var results: [UUID: CueResult] = [:]
    for report in reports {
      guard let task = report.taskID, let done = since[task], report.createdAt >= done else { continue }
      var result = results[task] ?? CueResult()
      if result.shots.isEmpty { result.shots = report.shots }
      if result.evidence.isEmpty, let shown = report.shownText { result.evidence = CueReport.evidence(in: shown) }
      if result.solved == nil { result.solved = report.solved }
      results[task] = result
    }
    return results
  }

  /// 结果上记着是在这条会话里做成的那几件（`CueSolved`）
  func tasksSolved(in session: String) throws -> [UUID] {
    try reports("taskID IS NOT NULL AND instr(places, ?) > 0", CuePlace.key(session: session)) { rows in
      try db.query("SELECT DISTINCT taskID FROM cueMessages WHERE rowid IN (SELECT value FROM json_each(?))", [rows]) { $0.uuid(0) }
    }
  }
}
