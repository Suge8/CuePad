import CryptoKit
import CueText
import Foundation

extension Card {
  /// 交给 Agent 的样子：变量填好，首尾不留空白。
  public var handout: String { CueVariables.fill(body, values: variableValues).trimmingCharacters(in: .whitespacesAndNewlines) }

  fileprivate var handed: Mark { .handed(id, body: SHA256.hash(data: Data(handout.utf8)).prefix(8).hex) }
}

extension DeliveryRequest {
  /// 话里原样带着这张卡现在的整段正文。
  fileprivate func tells(_ card: Card) -> Bool { mode == .known(.send) && !card.handout.isEmpty && content.contains(card.handout) }
}

extension CueStore {
  /// 交给 Agent 之后正文又改过，改动还没告诉它；带着这一版的话正在路上时不算，没送到、撤回了就又算。
  /// 没交过的不算（会话不是从这张卡开的，或早于这条记号）；交的时候还没有正文的（他直接开的会话），只起个名字也不算。
  public func untold(_ card: Card) throws -> Bool {
    let id = card.id.uuidString.lowercased()
    guard card.status != .done,
      let last = try db.first(
        "SELECT subject FROM marks WHERE kind = ? AND subject >= ? AND subject < ? ORDER BY modifiedAt DESC, writeSeq DESC LIMIT 1",
        [Mark.handedKind, "\(id):", "\(id);"], { $0.text(0) }),
      last != card.handed.subject
    else { return false }
    var blank = card
    blank.body = ""
    guard card.rest != nil || last != blank.handed.subject else { return false }
    let now = Speech.Moment.always(at: timing.now())
    guard let telling = try select(DeliveryRequest.self, where: "mode = 'send' AND status IN (\(DeliveryStatus.openSQL))")
      .first(where: { $0.tells(card) && Speech.trip($0, at: now).awaitingResult }) else { return true }
    if let due = Speech.deadline(telling) { expire(at: due) }
    return false
  }

  /// 做这件事的会话知道现在的正文：它自己改的，或 Cue 改了由 Cue 去说。
  public func noteHanded(_ card: UUID) throws {
    try write { try noteHanded([card], at: stamp) }
  }

  /// 开会话、挂上会话时，这件事和它上级此刻的正文都交了过去。
  func noteHanded(from leaf: UUID, at moment: Date) throws {
    try noteHanded([leaf] + (try ancestors(of: leaf)), at: moment)
  }

  /// 说给会话的话送到了，里面带着谁现在的整段正文，谁就算告诉过它。
  func noteHanded(by request: DeliveryRequest) throws {
    guard let leaf = request.cardID, let landed = request.completedAt else { return }
    try noteHanded([leaf] + (try ancestors(of: leaf)), at: landed, where: request.tells)
  }

  private func noteHanded(_ cards: [UUID], at moment: Date, where knows: (Card) -> Bool = { _ in true }) throws {
    for id in cards {
      if let card = try find(Card.self, id), card.isTask, knows(card) { try putMark(card.handed, at: moment) }
    }
  }
}
