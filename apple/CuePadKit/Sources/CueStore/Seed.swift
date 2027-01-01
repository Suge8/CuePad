#if DEBUG
import Foundation

public struct SeedProject: Sendable {
  public var name: String, icon: String, color: String, pinned: Bool

  public init(name: String, icon: String, color: String, pinned: Bool) {
    (self.name, self.icon, self.color, self.pinned) = (name, icon, color, pinned)
  }
}

public struct SeedCard: Sendable {
  public enum Kind: Sendable { case idea, task, doneTask }

  public var project: Int?
  public var body: String
  public var pinned: Bool
  public var modifiedAt: Date
  public var kind: Kind
  public var folder: String?

  public init(project: Int?, body: String, pinned: Bool = false, modifiedAt: Date, kind: Kind = .idea, folder: String? = nil) {
    (self.project, self.body, self.pinned, self.modifiedAt, self.kind, self.folder) = (project, body, pinned, modifiedAt, kind, folder)
  }
}

public struct SeedCueLine: Sendable {
  public var text: String, said: String?, source: CueLineSource, createdAt: Date
  public var remindAt: Date?, repeats: CueRepeat?, task: UUID?

  public init(
    _ text: String, said: String? = nil, source: CueLineSource, createdAt: Date, remindAt: Date? = nil, repeats: CueRepeat? = nil, task: UUID? = nil
  ) {
    (self.text, self.said, self.source, self.createdAt) = (text, said, source, createdAt)
    (self.remindAt, self.repeats, self.task) = (remindAt, repeats, task)
  }
}

extension CueStore {
  public func seed(cueLines: [SeedCueLine]) throws {
    try write {
      for line in cueLines {
        try insert(
          CueMemoryLine(
            id: UUID(), text: line.text, said: line.said, pinned: line.remindAt == nil, source: .known(line.source), remindAt: line.remindAt,
            repeats: line.repeats, task: line.task, createdAt: line.createdAt,
            modifiedAt: line.createdAt, deletedAt: nil))
      }
    }
  }

  public func seed(projects: [SeedProject], cards: [SeedCard]) throws {
    let now = stamp
    try write {
      let ids = try projects.enumerated().map { index, project in
        let id = UUID()
        let created = now.addingTimeInterval(-Double(index) / 1000)
        try insert(
          Project(
            id: id, name: project.name, icon: project.icon, color: project.color, isPinned: project.pinned, intro: nil, deletedAt: nil,
            createdAt: created, modifiedAt: created))
        return id
      }
      var folders: [[String]: UUID] = [:]
      for card in cards {
        let project = card.project.map { ids[$0] } ?? Project.defaultID
        guard let name = card.folder, folders[[project.uuidString, name]] == nil else { continue }
        folders[[project.uuidString, name]] = try insertCard(name, project: project, parent: nil, todo: false, sortKey: SortKey.before(firstTopKey(in: project)), isFolder: true).id
      }
      for kind in [SeedCard.Kind.idea, .task] {
        let group = cards.filter { ($0.kind == .idea) == (kind == .idea) }
        for (card, key) in zip(group, SortKey.sequence(count: group.count)) {
          let project = card.project.map { ids[$0] } ?? Project.defaultID
          try insert(
            Card(
              id: UUID(), projectID: project, body: card.body, isPinned: card.pinned, variableValues: [:],
              conflictOf: nil, sortKey: key, deletedAt: nil, createdAt: card.modifiedAt, modifiedAt: card.modifiedAt,
              todoAt: card.kind == .idea ? nil : card.modifiedAt, completedAt: card.kind == .doneTask ? card.modifiedAt : nil,
              folderID: card.folder.flatMap { folders[[project.uuidString, $0]] }))
        }
      }
    }
  }

  /// 会话答了一段，里面写到这几份文件；交回随它存下的作品。`seq`：排在第几条，不给就是最后。
  @discardableResult
  public func seedAnswer(_ session: String, _ text: String = "", showing shown: [(url: URL, name: String)], at: Date? = nil, seq: Int64? = nil) async throws -> [PreviewItem] {
    let last = try db.first("SELECT MAX(seq) FROM piMessages WHERE sessionID = ?", [session]) { $0.int(0) } ?? 0
    let reply = ChatMessage(
      sessionID: session, entryID: UUID().uuidString, seq: seq ?? last + 1, role: .pi,
      text: ([text] + shown.map { "![\($0.name)](\($0.url.path))" }).filter { !$0.isEmpty }.joined(separator: "\n"), at: at ?? stamp)
    let works = reply.spoken.flatMap { files.works(in: $0, of: session, from: nil) }
    try await write(showing: works) {
      _ = try insertMessage(reply)
      try insertWorks(works)
    }
    return works
  }

  /// 演示：这几件其实是那时做完的。
  public func seedDone(_ times: [UUID: Date]) throws {
    try write { for (id, time) in times { try db.run("UPDATE cards SET completedAt = ? WHERE id = ?", [time, id]) } }
  }

  /// 演示：这几句已经送到。`said`：早先说的，不给就是刚才。
  public func seedLanded(_ ids: [UUID], said: Date? = nil) throws {
    try write {
      for id in ids {
        try db.run(
          "UPDATE deliveryRequests SET status = '\(DeliveryStatus.succeeded.rawValue)', createdAt = COALESCE(?1, createdAt), completedAt = COALESCE(?1, ?2) WHERE id = ?3",
          [said, stamp, id])
      }
    }
  }

  /// 一段和 Cue 的来回在一次写入里落库：按给的顺序一毫秒一条、排到此刻为止，你说的都算已交给 Cue。
  public func seed(cueChat: [(author: CueAuthor, text: String)]) throws {
    let start = stamp.addingTimeInterval(-Double(cueChat.count) / 1000)
    try write {
      for (index, line) in cueChat.enumerated() {
        let at = start.addingTimeInterval(Double(index) / 1000)
        let message = try insertCueMessage(line.author, text: line.text, at: at)
        if line.author == .you { try db.run("UPDATE cueMessages SET deliveredAt = ? WHERE id = ?", [at, message.id]) }
      }
    }
  }

  public func seedAgeCueMessages(by seconds: TimeInterval) throws {
    let ms = Int64(seconds * 1000)
    try write {
      try db.exec(
        """
        UPDATE cueMessages SET createdAt = createdAt - \(ms), deliveredAt = deliveredAt - \(ms);
        UPDATE marks SET modifiedAt = modifiedAt - \(ms) WHERE kind = 'cueRead';
        UPDATE cards SET completedAt = completedAt - \(ms) WHERE id IN (SELECT taskID FROM cueMessages WHERE shownText IS NOT NULL);
        """)
    }
  }
}

extension StateRecorder {
  @discardableResult
  public func update(
    sessionID: String, state: WorkState, detail: String? = nil, fault: Fault? = nil, title: String? = nil, directory: String? = nil,
    projectID: UUID? = nil, question: Question? = nil, times: SessionTimes? = nil, turnStartedAt: Date? = nil, turnOpener: TurnOpener? = nil, launchToken: String? = nil, hosted: Bool? = nil,
    subagents: [SubagentState]? = nil, modelState: ModelState? = nil, context: ContextUsage? = nil, commands: [SlashCommand]? = nil,
    agent: AgentKind? = nil, process: SessionProcess? = nil
  ) async throws -> AlertKind? {
    var snapshot = latest(sessionID) ?? SessionSnapshot(sessionID: sessionID, state: state, times: SessionTimes(stateSince: timing.now(), busySince: nil))
    if snapshot.state != state { snapshot.times.stateSince = timing.now() }
    snapshot.state = state
    snapshot.detail = detail
    snapshot.fault = fault
    snapshot.question = question
    if let title { snapshot.title = title }
    if let directory { snapshot.directory = directory }
    if let projectID { snapshot.projectID = projectID }
    if let times { snapshot.times = times }
    if let turnStartedAt { snapshot.turnStartedAt = turnStartedAt }
    if let turnOpener { snapshot.turnOpener = turnOpener }
    if let launchToken { snapshot.launchToken = launchToken }
    if let hosted { snapshot.hosted = hosted }
    if let subagents { snapshot.subagents = subagents }
    if let modelState { snapshot.modelState = modelState }
    if let context { snapshot.context = context }
    if let commands { snapshot.commands = commands }
    if let agent { snapshot.agent = agent }
    if let process { snapshot.process = process }
    return try await update(snapshot)
  }
}
#endif
