import CueText
import Foundation

public struct Recap: Sendable, Equatable, Codable {
  public var lastPrompt: String?
  public var lastReply: String?
  public var pendingPrompt: String?
  public var pendingTools: ChatMessage.Tools?
  public var answeredAt: Date?

  public static let promptLimit = 500
  public static let replyLimit = 1_200

  public init(
    lastPrompt: String? = nil, lastReply: String? = nil, pendingPrompt: String? = nil, pendingTools: ChatMessage.Tools? = nil, answeredAt: Date? = nil
  ) {
    self.lastPrompt = lastPrompt
    self.lastReply = lastReply
    self.pendingPrompt = pendingPrompt
    self.pendingTools = pendingTools
    self.answeredAt = answeredAt
  }
}

public struct SessionTranscript: Equatable, Sendable {
  public var sessionID: String
  public var messages: [ChatMessage]
  /// 说的话里写到的文件，在跑的这一轮也算
  public var works: [PreviewItem]
  public var recap: Recap
  /// 会话记录说已经开跑、这句本身还没写全的那句（投送编号）
  public var running: UUID?

  public init(sessionID: String, messages: [ChatMessage], works: [PreviewItem] = [], recap: Recap, running: UUID? = nil) {
    self.sessionID = sessionID
    self.messages = messages
    self.works = works
    self.recap = recap
    self.running = running
  }
}

extension CueStore {
  /// 在跑的这一轮说完了的各拍不在里面（`withProcess`）。
  public func chatMessages(of sessionID: String) throws -> [ChatMessage] {
    let condition = "sessionID = ? AND role != '\(ChatRole.beat.rawValue)'"
    return try narrow(.piMessages, column: "sessionID", candidates: condition, arguments: [sessionID], to: { _ in true }) { _ in
      try gather(ChatMessage.self, where: condition, [sessionID], orderBy: "seq, role, id")
    }
  }

  private static let beats = "sessionID = ? AND role = '\(ChatRole.beat.rawValue)'"

  /// `since`：只要从那时起的那一轮的
  private func beats(of sessionID: String, since: Date? = nil) throws -> [ChatMessage.Tools] {
    try narrow(.piMessages, column: "sessionID", candidates: Self.beats, arguments: [sessionID], to: { _ in true }) { _ in
      try gather(ChatMessage.self, where: Self.beats, [sessionID], orderBy: "rowid")
        .filter { beat in since.map { $0.stored == beat.roundStartedAt?.stored } ?? true }.compactMap(\.tools)
    }
  }

  /// 会话那一行只带着在跑的这一轮最后两拍（`ChatMessage.Tools.say`）：接上说完了的各拍，是整轮的过程。
  /// 手机上那一行与对话分两条队列到：回答先到的，这一轮已经不在跑；又起了一轮、前一轮的回答还在路上的，前一轮的各拍不算它的。
  func withProcess(_ session: SessionState) throws -> SessionState {
    guard let last = session.pendingTools else { return session }
    let answers = "sessionID = ? AND role = '\(ChatRole.pi.rawValue)'"
    let answered = try narrow(.piMessages, column: "sessionID", candidates: answers, arguments: [session.sessionID], to: { _ in true }) { _ in
      try db.first("SELECT MAX(at), MAX(roundStartedAt) FROM piMessages WHERE \(answers)", [session.sessionID]) { (at: $0.dateOrNil(0), round: $0.dateOrNil(1)) }
    }
    var session = session
    session.pendingTools = last.landed(by: answered?.at, of: answered?.round) ? nil : last.following(try beats(of: session.sessionID, since: last.since))
    return session
  }

  /// 同 `sessionState`，在跑的这一轮带着整轮的过程。
  public func sessionWithProcess(_ sessionID: String) throws -> SessionState? { try sessionState(sessionID).map(withProcess) }

  public func latestCaches(in sessions: [String]) throws -> [String: ChatMessage.Tools.Cache] {
    try sessions.reduce(into: [:]) { caches, session in
      let stored = try db.first(
        "SELECT tools FROM piMessages WHERE sessionID = ? AND role = '\(ChatRole.pi.rawValue)' ORDER BY seq DESC LIMIT 1", [session]
      ) { $0.textOrNil(0) }
      caches[session] = (stored ?? nil).flatMap(ChatMessage.Tools.init(stored:))?.cache
    }
  }

  public func requestTranscript(of session: SessionState) throws -> DeliveryRequest {
    let waiting = try deliveryRequests(toSession: session.sessionID).last { $0.mode == .known(.transcript) && $0.isWithdrawable }
    if let waiting { return waiting }
    return try requestDelivery(
      session.sessionID, to: SendTarget(kind: .piSession, name: session.title, ref: session.sessionID), on: session.hostID,
      mode: .transcript)
  }

  public func requestStep(_ item: Int, of message: UUID, in session: SessionState) throws -> DeliveryRequest {
    try requestDelivery(
      StepRequest(message: message, item: item).stored, to: SendTarget(kind: .piSession, name: session.title, ref: session.sessionID),
      on: session.hostID, mode: .step)
  }

  public func requestStep(calls: [String], in session: SessionState) throws -> DeliveryRequest {
    try requestDelivery(
      LiveStepRequest(session: session.sessionID, calls: calls).stored,
      to: SendTarget(kind: .piSession, name: session.title, ref: session.sessionID), on: session.hostID, mode: .liveStep)
  }

  public func stepCalls(_ step: StepAddress) throws -> (session: String, calls: [String])? {
    switch step {
    case .answered(let message, let item):
      guard let message = try find(ChatMessage.self, message), let items = message.tools?.items, items.indices.contains(item),
            let calls = items[item].calls else { return nil }
      return (message.sessionID, calls)
    case .running(let session, let calls):
      guard let first = calls.first, let place = try liveStep(first, of: session), let current = place.tools.items[place.index].calls else { return nil }
      return (session, current)
    }
  }

  /// `request`：要这份详情的那条请求。在跑的一步只在会话就在办它的那台 Mac（请求上记的那台，执行器只领自己的）上时记进本机那一栏（`openedSteps`）：
  /// 手机按旧数据发给会话原来那台时，那台记下的没人清（`Schema.openedStepsCleared` 只认得出状态与所在的 Mac 变了）
  public func fillStep(_ step: StepAddress, calls: [String], with detail: ToolCallDetail, for request: DeliveryRequest.ID) throws -> StepWrite {
    try write {
      switch step {
      case .answered(let message, let item):
        guard var tools = try find(ChatMessage.self, message)?.tools, tools.items.indices.contains(item), tools.items[item].calls == calls else {
          return .gone
        }
        tools.open(item, with: detail, at: stamp)
        try db.run("UPDATE piMessages SET tools = ?1, modifiedAt = ?2 WHERE id = ?3", [tools.stored, stamp, message])
      case .running(let session, _):
        guard let first = calls.first, var place = try liveStep(first, of: session) else { return .gone }
        guard place.tools.items[place.index].calls == calls else { return .changed }
        switch place.owner {
        case .running:
          var opened = try openedSteps(of: session) ?? ChatMessage.Tools()
          let index = opened.items.firstIndex { $0.calls == calls } ?? opened.items.count
          if index == opened.items.count { opened.items.append(place.tools.items[place.index]) }
          opened.open(index, with: detail, at: stamp)
          opened.items.removeAll { $0.detail == nil }
          try db.run(
            "UPDATE piSessionStates SET openedSteps = ? WHERE id = ? AND hostID = (SELECT hostID FROM deliveryRequests WHERE id = ?)",
            [opened.stored, SessionState.recordID(sessionID: session), request])
        case .answer(let message):
          place.tools.open(place.index, with: detail, at: stamp)
          try db.run("UPDATE piMessages SET tools = ?1, modifiedAt = ?2 WHERE id = ?3", [place.tools.stored, stamp, message])
        }
      }
      return .written
    }
  }

  private struct StepPlace {
    enum Owner { case running, answer(UUID) }
    var owner: Owner
    var tools: ChatMessage.Tools
    var index: Int
  }

  private func liveStep(_ call: String, of session: String) throws -> StepPlace? {
    func place(_ owner: StepPlace.Owner, _ tools: ChatMessage.Tools?) -> StepPlace? {
      guard let tools, let index = tools.items.firstIndex(where: { $0.calls?.contains(call) == true }) else { return nil }
      return StepPlace(owner: owner, tools: tools, index: index)
    }
    let last = try db.first("SELECT pendingTools FROM piSessionStates WHERE id = ?", [SessionState.recordID(sessionID: session)]) { $0.textOrNil(0) }
    if let found = place(.running, try last?.flatMap(ChatMessage.Tools.init(stored:))?.following(beats(of: session))) { return found }
    let answers = try db.query(
      "SELECT id, tools FROM piMessages WHERE sessionID = ? AND role = '\(ChatRole.pi.rawValue)' AND instr(tools, ?) > 0 ORDER BY seq DESC",
      [session, JSONColumn.encode(call)]) { ($0.uuid(0), $0.text(1)) }
    for (id, tools) in answers { if let found = place(.answer(id), ChatMessage.Tools(stored: tools)) { return found } }
    return nil
  }

  /// 演示与测试写对话用：话里写到的文件照读会话记录时那样存一份（`History.Transcript`）
  public func writeTranscript(_ transcript: SessionTranscript) async throws {
    var transcript = transcript
    let spoken = transcript.messages.flatMap(\.spoken) + (transcript.recap.pendingTools?.spoken ?? [])
    transcript.works += spoken.flatMap { files.works(in: $0, of: transcript.sessionID, from: nil) }
    try await write(showing: transcript.works) { try applyTranscript(transcript) }
  }

  /// Mac 上这一轮里点开过的步骤与详情，只在本机：这一轮落成回答时带到回答的同一步上（`applyTranscript`）。
  /// 合计受 `ChatMessage.Tools.detailBudget` 管，带到回答上也就不超预算。
  private func openedSteps(of session: String) throws -> ChatMessage.Tools? {
    let stored = try db.first("SELECT openedSteps FROM piSessionStates WHERE id = ?", [SessionState.recordID(sessionID: session)]) { $0.textOrNil(0) }
    return (stored ?? nil).flatMap(ChatMessage.Tools.init(stored:))
  }

  func applyTranscript(_ transcript: SessionTranscript) throws {
    let id = SessionState.recordID(sessionID: transcript.sessionID)
    let opened = try openedSteps(of: transcript.sessionID)
    try applyMessages(landing(transcript.messages, in: transcript.sessionID), running: transcript.running, session: transcript.sessionID, opened: opened)
    try insertWorks(transcript.works)
    let recap = transcript.recap
    if let opened {
      var still = try recap.pendingTools?.following(beats(of: transcript.sessionID)).keepingDetails(of: opened)
      still?.items.removeAll { $0.detail == nil }
      try db.run("UPDATE piSessionStates SET openedSteps = ? WHERE id = ?", [still.flatMap { $0.items.isEmpty ? nil : $0.stored }, id])
    }
    for key in recap.pendingTools?.images ?? [] { try registerAttachment(key) }
    try db.run(
      """
      UPDATE piSessionStates SET lastPrompt = ?1, lastReply = ?2, pendingPrompt = ?3, pendingTools = ?4, answeredAt = ?7, modifiedAt = ?5
      WHERE id = ?6 AND (lastPrompt IS NOT ?1 OR lastReply IS NOT ?2 OR pendingPrompt IS NOT ?3 OR pendingTools IS NOT ?4 OR answeredAt IS NOT ?7)
      """,
      [recap.lastPrompt, recap.lastReply, recap.pendingPrompt, recap.pendingTools?.stored, stamp,
       id, recap.answeredAt])
  }

  /// 来了回答，库里原有的各拍都是它那一轮说完的：收进回答，不再自成一条。
  private func landing(_ messages: [ChatMessage], in sessionID: String) throws -> [ChatMessage] {
    guard messages.contains(where: { $0.role == .known(.pi) }) else { return messages }
    let beats = try beats(of: sessionID)
    try db.run("DELETE FROM piMessages WHERE \(Self.beats) AND id NOT IN (SELECT value FROM json_each(?))", [sessionID, Self.idList(messages.map(\.id))])
    return messages.map { message in
      var message = message
      if message.role == .known(.pi), message.tools?.earlier != nil { message.tools = message.tools?.following(beats) }
      return message
    }
  }

  /// 只写对账要的：带编号的几句。
  public func writeDeliveryReceipts(_ transcript: SessionTranscript) throws {
    let receipts = transcript.messages.filter { $0.deliveryID != nil && [.known(.user), .known(.machine)].contains($0.role) }
    try write { try applyMessages(receipts, running: transcript.running, session: transcript.sessionID) }
  }

  private func applyMessages(_ messages: [ChatMessage], running: UUID?, session: String, opened: ChatMessage.Tools? = nil) throws {
    for var message in messages {
      try registerAttachments(in: message.text)
      for key in message.tools?.images ?? [] { try registerAttachment(key) }
      if let opened { message.tools = message.tools?.keepingDetails(of: opened) }
      if try insertMessage(message) { continue }
      let written = try db.first("SELECT tools FROM piMessages WHERE id = ? AND instr(tools, '\"detail\"') > 0", [message.id]) { $0.textOrNil(0) }
      if let kept = written?.flatMap(ChatMessage.Tools.init(stored:)) { message.tools = message.tools?.keepingDetails(of: kept) }
      try db.run(
        "UPDATE piMessages SET text = ?1, tools = ?2, modifiedAt = ?3 WHERE id = ?4 AND (text IS NOT ?1 OR tools IS NOT ?2)",
        [message.text, message.storedTools.sqlValue, stamp, message.id])
    }
    try reconcileDeliveries(in: messages, running: running, session: session)
  }

  func insertMessage(_ message: ChatMessage) throws -> Bool {
    var message = message
    let now = stamp
    (message.createdAt, message.modifiedAt) = (now, now)
    return try insert(message, ignoringExisting: true)
  }

  func reconcileDeliveries(in messages: [ChatMessage], running: UUID? = nil, session: String) throws {
    let ids = Set([running].compactMap(\.self) + messages.compactMap { message in
      [.known(.user), .known(.machine)].contains(message.role) ? message.deliveryID : nil
    })
    guard !ids.isEmpty else { return }
    let list = Self.idList(ids)
    let requests = try select(
      DeliveryRequest.self,
      where: "id IN (SELECT value FROM json_each(?)) AND mode IN (\(DeliveryMode.landsAsMessageSQL))", [list])
    let recorded = Set(try db.query(
      "SELECT deliveryID FROM sendRecords WHERE deliveryID IN (SELECT value FROM json_each(?))", [list]) { $0.uuid(0) })
    for request in requests where !recorded.contains(request.id) {
      guard request.target.kind == .known(.piSession), request.mode == .known(.start) || request.target.ref == session else { continue }
      let content = request.launch?.prompt ?? request.content
      let target = SendTarget(kind: .piSession, name: request.target.name, ref: session)
      try insertSendRecord(content, to: target, card: request.cardID, delivery: request.id, origin: request.origin, said: request.createdAt)
    }
    try confirmDeliveries(among: ids, session: session)
  }

  public func pruneMessages(olderThan window: TimeInterval, now: Date? = nil) throws {
    let cutoff = (now ?? stamp).addingTimeInterval(-window)
    try removingFiles {
      try write {
        let quiet = try db.query(
          """
          SELECT m.sessionID FROM (SELECT sessionID, MAX(at) AS at, MAX(createdAt) AS createdAt FROM piMessages GROUP BY sessionID) m
            LEFT JOIN piSessions s ON s.id = m.sessionID
          WHERE COALESCE(s.lastActivityAt, m.at) < ?1 AND m.createdAt < ?1
          """, [cutoff]) { $0.text(0) }
        var keys = Set<String>()
        if !quiet.isEmpty {
          let sessions = JSONColumn.encode(quiet)
          let said = try db.query(
            "SELECT text FROM piMessages WHERE \(Self.userAttachments) AND sessionID IN (SELECT value FROM json_each(?2))",
            [CueFormat.referencePrefix, sessions]) { $0.text(0) }
          keys.formUnion(said.flatMap(CueFormat.attachmentKeys(in:)))
          let shown = try db.query(
            "SELECT tools FROM piMessages WHERE \(Self.toolImages) AND sessionID IN (SELECT value FROM json_each(?2))",
            [ChatMessage.Tools.imagesField, sessions]) { $0.text(0) }
          keys.formUnion(shown.flatMap { ChatMessage.Tools(stored: $0)?.images ?? [] })
          try db.run("DELETE FROM piMessages WHERE sessionID IN (SELECT value FROM json_each(?))", [sessions])
        }
        let expired = "createdAt < ? AND sessionID NOT IN (SELECT sessionID FROM piMessages)"
        keys.formUnion(try db.query("SELECT hash, name FROM previews WHERE \(expired)", [cutoff]) { AttachmentKey.make(hash: $0.text(0), name: $0.text(1)) })
        try db.run("DELETE FROM previews WHERE \(expired)", [cutoff])
        return try reclaimAttachments(keys)
      }
    }
  }
}
