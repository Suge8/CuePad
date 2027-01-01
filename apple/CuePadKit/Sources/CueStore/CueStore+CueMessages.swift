import CueText
import Foundation

extension CueStore {
  @discardableResult
  public func addCueMessage(
    _ author: CueAuthor, text: String, shots: [CueShot] = [], urgent: Bool = false, task: UUID? = nil, answeredRequests: [UUID]? = [], id: UUID = UUID()
  ) throws -> CueMessage {
    try write {
      try putCueMessage(author, text: text, shots: shots, urgent: urgent, task: task, answeredRequests: answeredRequests, id: id)
    }
  }

  func putCueMessage(
    _ author: CueAuthor, text: String, shots: [CueShot] = [], urgent: Bool = false,
    task: UUID? = nil, answeredRequests: [UUID]? = [], id: UUID = UUID()
  ) throws -> CueMessage {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CueStoreError.blankDeliveryContent }
    try checkShots(shots)
    return try insertCueMessage(author, text: text, shots: shots, urgent: urgent, task: task, answeredRequests: answeredRequests, id: id)
  }

  @discardableResult
  public func addCueMessage(_ author: CueAuthor, shown: ShownText, urgent: Bool = false) throws -> CueMessage {
    try write { try insertCueMessage(author, shown: shown, urgent: urgent) }
  }

  func checkShots(_ shots: [CueShot]) throws {
    for shot in shots where try find(PreviewItem.self, shot.preview) == nil { throw CueStoreError.shotMissing(shot.preview.uuidString.lowercased()) }
  }

  func insertCueMessage(
    _ author: CueAuthor, text: String = "", shown: ShownText? = nil, shots: [CueShot] = [],
    urgent: Bool = false, task: UUID? = nil, tools: ChatMessage.Tools? = nil, wake: CueWake? = nil, solved: CueSolved? = nil, at time: Date? = nil,
    answeredRequests: [UUID]? = [], id: UUID = UUID()
  ) throws -> CueMessage {
    let now = stamp
    var message = CueMessage(
      id: id, author: .known(author), text: shown?.text ?? text, shownText: shown, shots: shots, urgent: urgent, taskID: task,
      deliveredAt: nil, createdAt: try time ?? after("1", now), modifiedAt: now, tools: tools, answeredRequests: author == .cue ? answeredRequests : nil, wake: wake,
      places: try places(task: task, wake: wake, solved: solved), notify: nil)
    if author == .cue { message.notify = try message.alerts && reach(.cue) != .wake ? .alert : .wake }
    try insert(message)
    try registerAttachments(in: text)
    return message
  }

  /// 记在哪一刻：`moment`，但总在库里已有的那几行（`rows`）后面。几台设备的钟差几秒时，各照各的钟记的话，
  /// 后说的会排到先说的前面：你在这台说的不算"你最后说的那句"，Cue 答得快的那句排在问它的前面、也不算新消息。
  private func after(_ rows: String, _ moment: Date) throws -> Date {
    let next = try db.first("SELECT createdAt + 1 FROM cueMessages WHERE \(rows) ORDER BY createdAt DESC LIMIT 1") { $0.date(0) }
    return next.map { max(moment, $0) } ?? moment
  }

  /// 答你的那一轮，经过排在交给它的话后面：干到一半也会再收下几句。排到那句前面的话，办完了没另外说话的一轮不算答过它（`cueTalkSettled`）。
  private static let heard = "author = 'you' AND deliveredAt IS NOT NULL"

  @discardableResult
  public func recordCueRound(
    _ id: UUID?, startedAt: Date, answersYou: Bool, tools: ChatMessage.Tools?, wake: CueWake? = nil
  ) throws -> UUID {
    try write { try putCueRound(id, startedAt: startedAt, answersYou: answersYou, tools: tools, wake: wake) }
  }

  private func putCueRound(_ id: UUID?, startedAt: Date, answersYou: Bool, tools: ChatMessage.Tools?, wake: CueWake? = nil) throws -> UUID {
    let author: CueAuthor = answersYou ? .round : .note
    guard let id else { return try insertCueMessage(author, text: "", tools: tools, wake: wake, at: answersYou ? after(Self.heard, startedAt) : startedAt).id }
    try db.run(
      "UPDATE cueMessages SET author = ?1, tools = ?2, modifiedAt = ?3 WHERE id = ?4 AND (author IS NOT ?1 OR tools IS NOT ?2)",
      [author.rawValue, tools?.stored, stamp, id])
    return id
  }

  @discardableResult
  public func finishCueRound(
    _ id: UUID?, startedAt: Date, answersYou: Bool, tools: ChatMessage.Tools?, reply: String?, as author: CueAuthor, context: CueContext?, answeredRequests: [UUID] = [], hostID: String? = nil, bootID: String? = nil
  ) throws -> UUID? {
    try write {
      var row = try tools.map { try putCueRound(id, startedAt: startedAt, answersYou: answersYou, tools: $0) } ?? id
      let answer = try reply.flatMap { try putCueReply(startedAt: startedAt, reply: $0, as: author, answersYou: answersYou, answeredRequests: answeredRequests) }
      if answer == nil {
        row = try putCueRound(row, startedAt: startedAt, answersYou: answersYou, tools: tools)
        try db.run(
          "UPDATE cueMessages SET answeredRequests = ?, createdAt = ?, modifiedAt = ? WHERE id = ?",
          [JSONColumn.encode(answeredRequests), answersYou ? after(Self.heard, startedAt) : startedAt, stamp, row])
      }
      try putCueState(.settled, detail: nil, step: nil, round: nil, context: context, hostID: hostID, bootID: bootID)
      return row
    }
  }

  public func replyCueRound(startedAt: Date, reply: ShownText, as author: CueAuthor, answersYou: Bool, answeredRequests: [UUID] = []) throws {
    try write { _ = try putCueReply(startedAt: startedAt, reply: "", shown: reply, as: author, answersYou: answersYou, answeredRequests: answeredRequests) }
  }

  private func putCueReply(startedAt: Date, reply: String, shown: ShownText? = nil, as author: CueAuthor, answersYou: Bool, answeredRequests: [UUID]? = []) throws -> UUID? {
    guard !(shown?.text ?? reply).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    let said = try select(CueMessage.self, where: "author = 'cue' AND \(CueMessage.written(since: "?1"))", [startedAt])
    guard answersYou || said.isEmpty else { return nil }
    return try insertCueMessage(author, text: reply, shown: shown, urgent: answersYou && !said.contains(where: \.alerts), answeredRequests: answeredRequests).id
  }

  static let toDeliver = "author = 'you' AND deliveredAt IS NULL"

  /// 别的设备写来的（`arrived`）只在这台开着手机遥控时交（`RemoteControl`）。`again`：读过、没答上，要再交一次的。
  public func cueMessagesToDeliver(again: Set<UUID> = []) throws -> [CueMessage] {
    try select(
      CueMessage.self, where: "((\(Self.toDeliver)) OR (author = 'you' AND id IN (SELECT value FROM json_each(?)))) AND (arrived IS NULL OR (arrived = 1 AND ?))",
      [Self.idList(again), remote.allowed], orderBy: "createdAt, rowid")
  }

  /// 它读到了（`TurnEvent.received`）。只记不抹：没答上再交一次，读到的时刻往后挪。
  public func markCueMessagesDelivered(_ ids: [UUID], at time: Date? = nil) throws {
    guard !ids.isEmpty else { return }
    let now = stamp
    try write {
      try db.run(
        "UPDATE cueMessages SET deliveredAt = ?1, modifiedAt = ?2 WHERE id IN (SELECT value FROM json_each(?3)) AND author = 'you'",
        [time ?? now, now, Self.idList(ids)])
    }
  }

  public func withdrawCueMessage(_ id: UUID) throws -> Bool {
    try write {
      try db.run("DELETE FROM cueMessages WHERE id = ? AND author = 'you' AND deliveredAt IS NULL", [id])
      return db.changes > 0
    }
  }

  /// 读了没答的话。一句话答了 = 读到之后，有一轮在收尾时把它记成自己答的（`answeredRequests`）：记在答复上，
  /// 或者这一轮没说话时记在它的经过那一行（round）上。没说话的一轮记不记由值班收尾时判：做了他看得到的事才记，
  /// 不然写一条出错的答复来答。值班认领、混沌用例的判定、
  /// 各台设备上它是不是还在想（`CuePresence`）都读这里。`since`：只看这一刻起说的，答它的都排在它后面（`after`），不用扫整张表。
  public func cueMessagesUnanswered(since: Date = .distantPast) throws -> [UUID] {
    try db.query(
      """
      WITH answered AS (
        SELECT lower(j.value) AS id, max(r.modifiedAt) AS at FROM cueMessages r, json_each(r.answeredRequests) j
        WHERE r.createdAt >= ?1 AND r.author IN ('cue', 'round') AND r.answeredRequests IS NOT NULL GROUP BY lower(j.value))
      SELECT m.id FROM cueMessages m LEFT JOIN answered a ON a.id = m.id
      WHERE m.createdAt >= ?1 AND m.deliveredAt IS NOT NULL AND (a.at IS NULL OR a.at < m.deliveredAt)
        AND m.author = 'you'
        AND NOT EXISTS (SELECT 1 FROM cueMessages r WHERE r.author = 'cue' AND r.answeredRequests IS NULL AND \(CueMessage.written(since: "m.deliveredAt", "r")))
      """, [since]
    ) { $0.uuid(0) }
  }

  /// 他说了、还没答的话，不论记没记上它读到：Cue 读了就动手，它的工具会赶在那一笔前面来问。
  public func cueSaidInHand() throws -> [String] {
    let ids = try cueMessagesUnanswered() + cueMessagesToDeliver().map(\.id)
    return try select(CueMessage.self, where: "id IN (SELECT value FROM json_each(?))", [Self.idList(ids)], orderBy: "createdAt, rowid").map(\.text)
  }

  /// 他对 Cue 说过的话，新的在前。
  public func cueHeard() throws -> [String] {
    try db.query("SELECT text FROM cueMessages WHERE author = 'you' ORDER BY createdAt DESC, rowid DESC") { $0.text(0) }
  }

  /// 最近的几条，照对话里的先后（`inTalkOrder`）。
  public func cueMessages(limit: Int = 200) throws -> [CueMessage] {
    try select(CueMessage.self, orderBy: "createdAt DESC, rowid DESC", limit: limit).reversed().inTalkOrder()
  }

  /// 从那一刻起 Cue 说的、要提醒他的（`CueMessage.alerts`），先说的在前。
  public func cueAlerts(since: Date) throws -> [CueMessage] {
    try select(CueMessage.self, where: "\(CueMessage.written(since: "?1")) AND author = 'cue' AND urgent", [since], orderBy: "createdAt, rowid")
  }

  /// 这几句 Cue 的话里他看过的。库里还没有的不算：推送先到、那句话还没同步来，他还没看过。
  public func cueRead(among messages: [UUID]) throws -> Set<UUID> {
    let here = try db.query("SELECT id FROM cueMessages WHERE id IN (SELECT value FROM json_each(?))", [Self.idList(messages)]) { $0.uuid(0) }
    return Set(here).subtracting(try cueUnread())
  }

  public func cueUnread() throws -> [UUID] {
    try db.query(
      """
      SELECT id FROM cueMessages
      WHERE author = 'cue'
        AND createdAt > MAX(
          IFNULL((SELECT modifiedAt FROM marks WHERE id = ?1), 0),
          IFNULL((SELECT createdAt FROM cueMessages WHERE author = 'you' ORDER BY createdAt DESC LIMIT 1), 0))
      ORDER BY createdAt, rowid
      """, [Mark.cueRead.id]
    ) { $0.uuid(0) }
  }

  /// 你最后说的那句有着落了：答它的最后一行（`answeredRequests`）你读过，或那一轮办完了没另外答话（记在经过上）。你没说过话时，Cue 开过口就算。
  /// 只看你说完之后的那几行，不扫整张表：这份读数每次变化都重读。
  public func cueTalkSettled() throws -> Bool {
    let mine = try db.first("SELECT id, createdAt FROM cueMessages WHERE author = 'you' ORDER BY createdAt DESC, rowid DESC LIMIT 1") { ($0.text(0), $0.date(1)) }
    guard let (id, said) = mine else { return try db.first("SELECT 1 FROM cueMessages WHERE author = 'cue' LIMIT 1") { _ in true } ?? false }
    return try db.first(
      """
      SELECT r.author = 'round' OR r.createdAt <= IFNULL((SELECT modifiedAt FROM marks WHERE id = ?1), 0)
      FROM cueMessages r, json_each(r.answeredRequests) j
      WHERE r.createdAt >= ?2 AND r.author IN ('cue', 'round') AND lower(j.value) = ?3
      ORDER BY r.createdAt DESC, r.rowid DESC LIMIT 1
      """, [Mark.cueRead.id, said, id]
    ) { $0.bool(0) } ?? false
  }
}
