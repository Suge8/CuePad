import Foundation

/// Cue 判定一件事做完时交的结果：几条结论，与挂在上面的图。
public struct CueResult: Equatable, Sendable {
  public fileprivate(set) var evidence: [String] = []
  public fileprivate(set) var shots: [CueShot] = []
}

extension CueStore {
  /// 重开又做完的只认最后一次做完之后交的；同一次里分几条说的，各取最新那条带着的。
  public func cueResults(of tasks: [Card]) throws -> [UUID: CueResult] {
    let since = Dictionary(uniqueKeysWithValues: tasks.compactMap { task in task.completedAt.map { (task.id, $0) } })
    guard !since.isEmpty else { return [:] }
    let reports = try select(
      CueMessage.self, where: "author = 'cue' AND (askShots IS NOT NULL OR shownText IS NOT NULL) AND taskID IN (SELECT value FROM json_each(?))",
      [Self.idList(since.keys)], orderBy: "createdAt DESC, rowid DESC")
    var results: [UUID: CueResult] = [:]
    for report in reports {
      guard let task = report.taskID, let done = since[task], report.createdAt >= done else { continue }
      var result = results[task] ?? CueResult()
      if result.shots.isEmpty { result.shots = report.shots }
      if result.evidence.isEmpty, let shown = report.shownText { result.evidence = CueReport.evidence(in: shown) }
      results[task] = result
    }
    return results
  }
}
