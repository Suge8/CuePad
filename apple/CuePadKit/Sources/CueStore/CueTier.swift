import Foundation

/// 会话交给 Cue 到哪一步：停下时叫不叫醒 Cue、Cue 能替他定什么都只看它。
public enum CueTier: String, CaseIterable, Comparable, Sendable {
  case yours, push, full

  public static func < (a: CueTier, b: CueTier) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

/// 一条会话交给了 Cue 哪一档，与选它的那一刻。
public struct TierChoice: Equatable, Sendable {
  public var tier: CueTier
  public var at: Date

  public init(_ tier: CueTier, at: Date) {
    self.tier = tier
    self.at = at
  }
}

extension CueStore {
  /// `cue`：Cue 自己换的，不算要告诉它的变化（`cueChanges`），写入序号留在他上次选这一档时。
  public func setTier(_ tier: CueTier, of sessionID: String, cue: Bool = false) throws {
    try write {
      if let session = try sessionState(sessionID), session.calledBy != nil { throw CueStoreError.helperTier(session.title) }
      let mark = Mark.tier(sessionID, tier)
      let his = try db.first("SELECT writeSeq FROM marks WHERE id = ?", [mark.id]) { $0.int(0) } ?? 0
      try putMark(mark, at: choosing(sessionID))
      if cue { try db.run("UPDATE marks SET writeSeq = ? WHERE id = ?", [his, mark.id]) }
    }
  }

  /// 他对这条会话新做的选择（换档、叫停）记在何时：晚于已有的每一次，设备的钟有快有慢也算后选。
  func choosing(_ sessionID: String) throws -> Date {
    let latest = try db.first(
      """
      SELECT MAX(modifiedAt) FROM marks
      WHERE (kind LIKE '\(Mark.tierPrefix)%' AND subject = ?1) OR (kind = '\(Mark.stoppedKind)' AND subject LIKE '%:' || ?1)
      """, [sessionID]) { $0.dateOrNil(0) } ?? nil
    return max(stamp, (latest ?? .distantPast).addingTimeInterval(0.001))
  }

  public func chosenTiers() throws -> [String: CueTier] { try chosen().tiers.mapValues(\.tier) }

  /// 每条会话的这一停归谁，除了会话自己的样子还看三样：他交给 Cue 到哪一步，叫停过它的哪几件活（`Mark.stopped`），Cue 收回过没有（`Mark.takenBack`）。
  /// 每一档各是一条记录：两台设备各选各的，同步时不会盖掉同一行，以最后选的为准；同一刻选的取交出去少的那档。
  /// 叫停之后又选过一档的，那次叫停不算：那是重新交给 Cue。
  /// 叫来帮忙的（`SessionState.calledBy`）不单独交给 Cue，旧版选过的也不算：它的事 Cue 收不到，算了就两头都没人管。
  func chosen() throws -> (tiers: [String: TierChoice], stops: [String: Set<UUID?>], takenBack: [String: Date]) {
    var tiers: [String: TierChoice] = [:], stops: [String: Set<UUID?>] = [:], takenBack: [String: Date] = [:]
    let choices = "kind LIKE '\(Mark.tierPrefix)%' OR kind IN ('\(Mark.stoppedKind)', '\(Mark.takenBackKind)')"
    let rows = try narrow(.marks, column: "kind", candidates: choices, to: { _ in true }) { _ in
      try db.query(
        "SELECT subject, kind, modifiedAt FROM marks WHERE (\(choices)) AND subject NOT IN (SELECT sessionID FROM piSessionStates WHERE calledBy IS NOT NULL)"
      ) { ($0.text(0), $0.text(1), $0.date(2)) }
    }
    for row in rows {
      guard let tier = CueTier(rawValue: String(row.1.dropFirst(Mark.tierPrefix.count))) else { continue }
      if let kept = tiers[row.0], kept.at > row.2 || (kept.at == row.2 && kept.tier < tier) { continue }
      tiers[row.0] = TierChoice(tier, at: row.2)
    }
    for row in rows where row.1 == Mark.stoppedKind {
      let (session, work) = Mark.stopped(subject: row.0)
      if tiers[session].map({ $0.at > row.2 }) != true { stops[session, default: []].insert(work) }
    }
    for row in rows where row.1 == Mark.takenBackKind { takenBack[row.0] = row.2 }
    return (tiers, stops, takenBack)
  }
}
