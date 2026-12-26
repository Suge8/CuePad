import CryptoKit
import CueText
import Foundation

extension Card {
  /// 交出去的样子（给 Agent、复制、分享）：变量填好，首尾不留空白。
  public var handout: String { CueVariables.fill(body, values: variableValues).trimmingCharacters(in: .whitespacesAndNewlines) }

  /// 正文是哪一版（摘要）
  fileprivate var version: String { SHA256.hash(data: Data(handout.utf8)).prefix(8).hex }

  /// 还没有正文时的那一版
  fileprivate var blankVersion: String {
    var blank = self
    blank.body = ""
    return blank.version
  }
}

extension CueStore {
  /// 交给 Agent 之后正文又改过，改动还没告诉它。没交过的不算（会话不是从这张卡开的，或早于这条记号）；
  /// 交的时候还没有正文的（他直接开的会话），只起个名字也不算。
  public func untold(_ card: Card) throws -> Bool {
    guard card.status != .done, let told = try told(card.id), told != card.version else { return false }
    return card.rest != nil || told != card.blankVersion
  }

  /// Agent 最近知道的是哪一版。由话带去的看那句话的下场：在路上、送到了的算，没送到、撤回了的不算、接着看更早的。
  private func told(_ card: UUID) throws -> String? {
    let id = card.uuidString.lowercased(), now = Speech.Moment.always(at: timing.now())
    let handed = try db.query(
      "SELECT subject FROM marks WHERE kind = ? AND subject >= ? AND subject < ? ORDER BY modifiedAt DESC, writeSeq DESC",
      [Mark.handedKind, "\(id):", "\(id);"]) { Mark.handed(subject: $0.text(0)) }
    return try handed.first { try $0.by.map { try reaches($0, at: now) } ?? true }?.version
  }

  private func reaches(_ delivery: UUID, at now: Speech.Moment) throws -> Bool {
    if try hasSendRecord(of: delivery) { return true }
    guard let request = try deliveryRequest(delivery) else { return false }
    let trip = Speech.trip(request, at: now)
    if trip.awaitingResult, let due = Speech.deadline(request) { expire(at: due) }
    return trip.awaitingResult || trip == .delivered
  }

  /// 它当场就知道现在的正文：它自己改的，或 Cue 改了由 Cue 去说。
  public func noteHanded(_ card: UUID) throws {
    try write { try noteHanded([card], by: nil, at: stamp) }
  }

  /// 挂上会话时，这件事和它上级此刻的正文都交了过去。
  func noteHanded(from leaf: UUID) throws {
    try noteHanded([leaf] + (try ancestors(of: leaf)), by: nil, at: stamp)
  }

  /// 按下时就记下这句话带的是哪一版：开会话带着这件事和它上级的正文（手机上发之前改过几个字的也算），说的话要原样带着整段才算。
  func noteHanded(by request: DeliveryRequest) throws {
    guard let leaf = request.cardID, let mode = request.mode.known, mode == .send || mode == .start && request.launch?.prompt != nil else { return }
    try noteHanded([leaf] + (try ancestors(of: leaf)), by: request.id, at: request.createdAt) { card in
      mode == .start || !card.handout.isEmpty && request.content.contains(card.handout) ? card.version : nil
    }
  }

  /// 会话开出来、挂到这件事上了。空着开的没有话要送、也就没有发送记录可认：它知道的是还没有正文的那一版。
  func noteOpened(_ session: String, by request: DeliveryRequest) throws {
    guard request.launch?.prompt == nil, let leaf = request.cardID, try find(Card.self, leaf)?.piSessionID == session else { return }
    try noteHanded([leaf] + (try ancestors(of: leaf)), by: nil, at: request.createdAt, version: \.blankVersion)
  }

  private func noteHanded(_ cards: [UUID], by delivery: UUID?, at moment: Date, version: (Card) -> String? = \.version) throws {
    for id in cards {
      guard let card = try find(Card.self, id), card.isTask, let version = version(card) else { continue }
      try putMark(.handed(id, version: version, by: delivery), at: moment)
    }
  }
}
