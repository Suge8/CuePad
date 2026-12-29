import Foundation

public enum TellRefusal: Error, Equatable {
  /// Cue 没启用，没人转
  case off
  /// CuePad 里没有这条会话，Cue 回不了它
  case unknownSession
  /// 它自己是叫来帮忙的（`CueStore.call`）：停下就是交回，等不了 Cue，该由叫它的那条去问
  case helping
  case tooLong(limit: Int)
}

/// 会话之间不直接说话：要别的会话配合、替他转句话，都告诉 Cue（`cuepad cue`），由它去说。
/// 话记在 Cue 的对话里，当作一条变化叫醒它（`cueChanges`）；它回话同平常对会话说话，在跑的不打断、歇着的开新一轮。
extension CueStore {
  public static let heardLimit = 2000

  /// Cue 还没接过去的：看过它的那一轮做完了才算接过去（`hear`），那一轮没成，下一轮照样看得到。
  static let unheard = "author = '\(CueAuthor.session.rawValue)' AND deliveredAt IS NULL"

  /// `asking`：要等回话才接着做，这一轮停下来等的就是 Cue（`CueDuty.Wait`）。它停下时才叫醒 Cue（`owed`）：问的话与交回一起看，交回里常另有要他定的。
  /// 不等回话的当场叫醒。交回 Cue 此刻接不接得了活：接不了的，它一起来就看得到这句。
  public func tellCue(_ text: String, from sessionID: String, asking: Bool) throws -> CueDuty.Shift {
    try write {
      let shift = try cueDuty().shift
      guard shift != .off else { throw TellRefusal.off }
      guard let session = try sessionState(sessionID) else { throw TellRefusal.unknownSession }
      guard session.calledBy == nil else { throw TellRefusal.helping }
      guard text.count <= Self.heardLimit else { throw TellRefusal.tooLong(limit: Self.heardLimit) }
      let stir = CueStir(kind: asking ? .asked : .told, session: sessionID, work: asking ? session.turnOpener?.delivery : nil)
      _ = try insertCueMessage(.session, text: text, wake: .sessionActivity([stir]))
      return shift
    }
  }

  func cueAsks() throws -> [String: [CueHeard]] {
    let heard = try narrow(.cueMessages, column: "author", candidates: Self.unheard, to: { _ in true }) { _ in
      try select(CueMessage.self, where: Self.unheard, orderBy: "createdAt, rowid")
    }
    var asks: [String: [CueHeard]] = [:]
    for message in heard {
      guard let stir = message.heard, stir.kind == .asked, let session = stir.session else { continue }
      asks[session, default: []].append(CueHeard(id: message.id, text: message.text, work: stir.work))
    }
    return asks
  }

  func cueTold(_ duty: CueDuty) throws -> [CueChange] {
    try selectWritten(CueMessage.self, where: Self.unheard, [], orderBy: "createdAt, rowid").compactMap { message, written in
      guard let stir = message.heard, stir.kind == .told, let id = stir.session, let session = try sessionState(id) else { return nil }
      let owner = try sessionOwners([id])[id]
      return CueChange(
        kind: .told, task: owner?.task, leaf: owner?.leaf, session: session, at: message.createdAt, seq: written, recap: session.recap,
        tier: duty.tier(of: session), heard: [CueHeard(id: message.id, text: message.text, work: nil)])
    }
  }

  /// 看过这几句的一轮做完了，就算接过去。还停在那儿等回话的留着；他来说话的那一轮（`his`）不一定顾得上会话问的，
  /// 问的那条它还没动过的也留着：下一轮再叫醒它。
  public func hear(_ heard: [UUID], his: Bool) throws {
    guard !heard.isEmpty else { return }
    try write {
      let duty = try cueAssignment(), asking = try sessionStates(Array(duty.asks.keys))
      let open = try owed(Array(asking.values), at: stamp).filter { id, _ in his || asking[id].map { duty.wait(of: $0) == .cue } == true }
      try take(Set(heard).subtracting(open.values.flatMap(\.heard).map(\.id)))
    }
  }

  func take(_ heard: some Collection<UUID>) throws {
    try db.run(
      "UPDATE cueMessages SET deliveredAt = ?1, modifiedAt = ?1 WHERE id IN (SELECT value FROM json_each(?2)) AND \(Self.unheard)", [stamp, Self.idList(heard)])
  }
}
