import CryptoKit
import CueText
import Foundation

extension Card {
  /// 交给 Agent 的样子：变量填好，首尾不留空白。
  public var handout: String { CueVariables.fill(body, values: variableValues).trimmingCharacters(in: .whitespacesAndNewlines) }

  fileprivate var handed: Mark { .handed(id, body: SHA256.hash(data: Data(handout.utf8)).prefix(8).hex) }
}

extension CueStore {
  /// 交给 Agent 之后正文又改过，改动还没告诉它。没交过的不算（会话不是从这张卡开的，或早于这条记号）；
  /// 交的时候还没有正文的（他直接开的会话），只起个名字也不算。
  public func untold(_ card: Card) throws -> Bool {
    guard card.status != .done, let last = try lastHanded(card.id), last.subject != card.handed.subject else { return false }
    var blank = card
    blank.body = ""
    return card.rest != nil || last.subject != blank.handed.subject
  }

  private func lastHanded(_ card: UUID) throws -> (subject: String, at: Date)? {
    let id = card.uuidString.lowercased()
    return try db.first(
      "SELECT subject, modifiedAt FROM marks WHERE kind = ? AND subject >= ? AND subject < ? ORDER BY modifiedAt DESC, writeSeq DESC LIMIT 1",
      [Mark.handedKind, "\(id):", "\(id);"]) { ($0.text(0), $0.date(1)) }
  }

  /// 做这件事的会话知道现在的正文：它自己改的，或 Cue 改了由 Cue 去说。
  public func noteHanded(_ card: UUID) throws {
    try write { try noteHanded([card], at: stamp) }
  }

  func noteHanded(_ cards: [UUID], at moment: Date, where knows: (Card) -> Bool = { _ in true }) throws {
    for id in cards {
      if let card = try find(Card.self, id), card.isTask, knows(card) { try putMark(card.handed, at: moment) }
    }
  }

  /// 开场带着这件事和它上级的正文（手机上发之前改过几个字的也算，之后再改的才是没告诉它）；说的话要原样带着整段正文才算。
  func noteHanded(by request: DeliveryRequest, to leaf: UUID) throws {
    let chain = [leaf] + (try ancestors(of: leaf))
    switch request.mode.known {
    case .start?: try noteHanded(chain, at: request.createdAt)
    case .send?: try noteHanded(chain, at: request.createdAt) { !$0.handout.isEmpty && request.content.contains($0.handout) }
    default: break
    }
  }

  /// 那句话没送到、或被他撤回了：它带的那一版 Agent 没听见，改动照旧算没告诉它。之后又告诉过的不动。
  func retractHanded(to leaf: UUID, saidAt: Date) throws {
    for id in [leaf] + (try ancestors(of: leaf)) where try lastHanded(id)?.at == saidAt { try putMark(.handed(id, body: ""), at: stamp) }
  }
}
