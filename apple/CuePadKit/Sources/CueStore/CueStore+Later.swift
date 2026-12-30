import Foundation

/// 他先放着的几件，各放到哪一停为止（`Mark.later`）。之后又停一次的不算：那是新的一问、新的回答。
public struct Laters: Equatable, Sendable {
  private let until: [UUID: Date]

  public init(_ until: [UUID: Date] = [:]) { self.until = until }

  public func covers(_ session: SessionState, of task: UUID) -> Bool { until[task].map { session.waitsSince <= $0 } ?? false }
}

extension CueStore {
  /// 每件只看最近一次选的：`MAX` 所在的那一行给出 `kind`（SQLite 的规矩）。
  func laters() throws -> Laters {
    let kinds = "kind IN ('\(Mark.later(on: true))', '\(Mark.later(on: false))')"
    let latest = try narrow(.marks, column: "kind", candidates: kinds, to: { _ in true }) { _ in
      try db.query("SELECT subject, kind, MAX(modifiedAt) FROM marks WHERE \(kinds) GROUP BY subject") { (UUID(uuidString: $0.text(0)), $0.text(1), $0.date(2)) }
    }
    return Laters(latest.reduce(into: [:]) { until, choice in
      if let task = choice.0, choice.1 == Mark.later(on: true) { until[task] = choice.2 }
    })
  }

  /// 把等你的这一件放到稍后，或拿回来。已经不在等你的不记，交回 false。
  @discardableResult
  public func setLater(_ task: UUID, _ on: Bool) throws -> Bool {
    try write {
      guard let work = try cueTally().waitingWorks.first(where: { $0.id == task }), work.later != on, let stop = work.sessions.map(\.waitsSince).max() else { return false }
      let mark = Mark.later(task, on: on)
      let chosen = try db.first("SELECT MAX(modifiedAt) FROM marks WHERE kind IN (?, ?) AND subject = ?", [Mark.later(on: true), Mark.later(on: false), mark.subject]) { $0.dateOrNil(0) } ?? nil
      try putMark(mark, at: max(stop, (chosen ?? .distantPast).addingTimeInterval(0.001)))
      return true
    }
  }
}
