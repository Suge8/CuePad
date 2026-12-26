import CryptoKit
import CueText
import Foundation

extension Card {
  /// 交出去的样子（给 Agent、复制、分享）：变量填好，首尾不留空白。
  public var handout: String { CueVariables.fill(body, values: variableValues).trimmingCharacters(in: .whitespacesAndNewlines) }

  /// 正文是哪一版（摘要）
  fileprivate var version: String { Self.version(of: handout) }

  /// 这段话以此刻的正文开头（后面可以另加几段）时，是哪一版。重发的旧话、另写的话不是。
  func version(leading words: String) -> String? {
    handout.isEmpty || (words + "\n\n").hasPrefix(handout + "\n\n") ? version : nil
  }

  fileprivate static func version(of text: String) -> String { SHA256.hash(data: Data(text.utf8)).prefix(8).hex }

  /// 读到 `version` 那一版的会话，还差着现在的内容。没有内容的没什么可读；读到时任务还空着的，之后只起了个名字不算。
  fileprivate func changed(since version: String) -> Bool {
    !handout.isEmpty && version != self.version && (rest != nil || version != Self.blank)
  }

  fileprivate static let blank = version(of: "")
}

/// 会话读到它那件任务（那一步和上级）的哪一版，只记在 `taskReadings`：一条会话、一张卡一行，只在跑这条会话的 Mac 上，随会话记录删掉。
/// 版本变了、还没提醒过就是欠它一次提醒；领走（`claimTaskChange`）之后到它读到之前，再改几次都不再提醒。
extension Schema {
  static let taskReadings = """
    CREATE TABLE taskReadings (
      sessionID TEXT NOT NULL, cardID TEXT NOT NULL, version TEXT NOT NULL, reminded INTEGER NOT NULL, PRIMARY KEY (sessionID, cardID)
    ) STRICT;
    CREATE TRIGGER taskReadings_dropped AFTER DELETE ON piSessionStates
      BEGIN DELETE FROM taskReadings WHERE sessionID = old.sessionID; END;
    """
}

/// 领走的一次提醒（`CueStore.claimTaskChange`）。
public struct TaskChange: Sendable {
  struct Reading: Equatable, Sendable {
    /// 空的是交给了它、它还没收到
    var version: String
    var reminded = false
  }

  /// 要它去读的几张卡
  public var cards: [UUID] = []
  let session: String
  var records: [(card: UUID, before: Reading, after: Reading)] = []
}

extension CueStore {
  /// 改完歇了这么久才算改完：边打字边存的，不拿半句去提醒。
  public static let editingPause: TimeInterval = 5

  /// 这台 Mac 上正做着的会话，各自那件任务此刻的几版（改完歇下了的）。
  public func tasksInHand(on host: String) throws -> [String: [String]] {
    let states = [WorkState.thinking, .tool].map(\.rawValue)
    let working = try narrow(
      .piSessionStates, column: "state", candidates: "+hostID = ? AND state IN (SELECT value FROM json_each(?))",
      arguments: [host, JSONColumn.encode(states)], to: { states.contains($0) }
    ) { try db.query("SELECT sessionID FROM piSessionStates WHERE rowid IN (SELECT value FROM json_each(?))", [JSONColumn.encode($0.sorted())]) { $0.text(0) } }
    let now = timing.now()
    return try taskCards(of: working).compactMapValues { cards in
      let due = cards.map(\.modifiedAt).max()!.addingTimeInterval(Self.editingPause)
      if due > now {
        expire(at: due)
        return nil
      }
      return cards.map(\.version)
    }
  }

  /// 领走欠这条会话的那次提醒。`request` 是正要交给它的那句话：它就是卡上此刻的内容时，算它读到了。
  public func claimTaskChange(of session: String, saying request: DeliveryRequest? = nil) throws -> TaskChange {
    try write {
      var change = TaskChange(session: session)
      let cards = try taskCards(of: session, with: request), told = try carried(by: request, among: cards)
      for card in cards {
        let handed = hands(request, card, to: session) ? request?.sessionBindingRevision?.handed : nil
        let before = try handed.map { TaskChange.Reading(version: $0) } ?? reading(card.id, by: session) ?? firstReading(of: card, by: session, with: request)
        var after = before
        if told.contains(card.id) {
          after = TaskChange.Reading(version: card.version)
        } else if !before.reminded, card.changed(since: before.version) {
          after.reminded = true
          change.cards.append(card.id)
        }
        try record(after, of: card.id, by: session)
        change.records.append((card.id, before, after))
      }
      return change
    }
  }

  /// 没交到它手里：退回领之前的样子。这期间它自己读过、又领过别的一次的，以后来的为准。
  public func returnTaskChange(_ change: TaskChange) throws {
    try write {
      for (card, before, after) in change.records where try reading(card, by: change.session) == after {
        try record(before, of: card, by: change.session)
      }
    }
  }

  /// 会话自己读了这张卡、或自己写了它：是它那件任务的才记，没有新内容的不写库（Codex 的沙箱里写不了）。
  public func noteRead(_ card: Card, by session: String) throws {
    let read = TaskChange.Reading(version: card.version)
    guard try taskCards(of: session).contains(where: { $0.id == card.id }), try reading(card.id, by: session) != read else { return }
    try write { try record(read, of: card.id, by: session) }
  }

  /// 会话挂上了这件任务（`request` 是开出它的那条）：头一次见到的从这里算起。
  func noteTaken(by session: String, from request: DeliveryRequest? = nil) throws {
    for card in try taskCards(of: session, with: request) where try reading(card.id, by: session) == nil {
      try record(firstReading(of: card, by: session, with: request), of: card.id, by: session)
    }
  }

  /// 没记过的卡：由这句话交给它的，还没收到（那时还没有内容的，是空的那一版）；已经在做的，从此刻算起。
  private func firstReading(of card: Card, by session: String, with request: DeliveryRequest?) -> TaskChange.Reading {
    if let launch = request?.launch {
      let wasBlank = card.handout.isEmpty || launch.prompt == nil || launch.prompt == launch.said
      return TaskChange.Reading(version: wasBlank ? Card.blank : "")
    }
    return TaskChange.Reading(version: hands(request, card, to: session) ? "" : card.version)
  }

  /// 这句话把这张卡交给一条已有的、还没挂上它的会话。
  private func hands(_ request: DeliveryRequest?, _ card: Card, to session: String) -> Bool {
    guard let request else { return false }
    return request.launch == nil && request.cardID == card.id && card.piSessionID != session
  }

  /// 这句话就是哪几张卡此刻的内容。要整句一样：排队时改过的，话里仍是旧的。
  private func carried(by request: DeliveryRequest?, among cards: [Card]) throws -> Set<UUID> {
    guard let request, let leaf = cards.first else { return [] }
    if let launch = request.launch {
      let now = [try opening(of: leaf.id, true), launch.said].filter { !$0.isEmpty }.joined(separator: "\n\n")
      return launch.prompt == now ? Set(cards.map(\.id)) : []
    }
    let words = request.content.trimmingCharacters(in: .whitespacesAndNewlines)
    return Set(cards.filter { $0.handout == words }.map(\.id))
  }

  private func taskCards(of session: String, with request: DeliveryRequest? = nil) throws -> [Card] {
    guard request?.caller == nil else { return [] }
    if let id = request?.cardID, let leaf = try find(Card.self, id), leaf.isTask { return try [leaf] + ancestors(of: id).compactMap { try find(Card.self, $0) } }
    return try taskCards(of: [session])[session] ?? []
  }

  /// 叫来帮忙的不在内：它只照叫它的那条说的做。
  private func taskCards(of sessions: [String]) throws -> [String: [Card]] {
    try boundOwners(sessions).mapValues { $0.leaf.id == $0.task.id ? [$0.leaf] : [$0.leaf, $0.task] }
  }

  private func reading(_ card: UUID, by session: String) throws -> TaskChange.Reading? {
    try db.first("SELECT version, reminded FROM taskReadings WHERE sessionID = ? AND cardID = ?", [session, card]) {
      TaskChange.Reading(version: $0.text(0), reminded: $0.bool(1))
    }
  }

  private func record(_ reading: TaskChange.Reading, of card: UUID, by session: String) throws {
    try db.run(
      "INSERT OR REPLACE INTO taskReadings (sessionID, cardID, version, reminded) VALUES (?, ?, ?, ?)", [session, card, reading.version, reading.reminded])
  }
}
