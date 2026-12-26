import Foundation

public struct SessionUpsert: Sendable {
  public var session: IndexedSession
  public var checkpoint: Data?
  public var transcript: SessionTranscript?
  /// 从头读出的整段；不是的只有新得的几句，接在库里那段后面
  public var whole: Bool
  /// 之前有内容没写成，库里那段缺着它
  public var missed: Bool

  public init(session: IndexedSession, checkpoint: Data?, transcript: SessionTranscript?, whole: Bool = false, missed: Bool = false) {
    self.session = session
    self.checkpoint = checkpoint
    self.transcript = transcript
    self.whole = whole
    self.missed = missed
  }
}

public struct IndexedSessionStart: Equatable, Sendable {
  public var id: String
  public var checkpoint: Data?
  public var transcribed: Bool

  public init(id: String, checkpoint: Data?, transcribed: Bool) {
    self.id = id
    self.checkpoint = checkpoint
    self.transcribed = transcribed
  }
}

public struct IndexedSession: Identifiable, Equatable, Sendable {
  public let id: String
  public var path: String
  public var cwd: String
  public var title: String
  public var lastActivityAt: Date
  public var agent: AgentKind
  public var model: ModelKey?
  public var thinking: String?

  public init(
    id: String, path: String, cwd: String, title: String = "", lastActivityAt: Date, agent: AgentKind = .pi, model: ModelKey? = nil, thinking: String? = nil
  ) {
    self.id = id
    self.path = path
    self.cwd = cwd
    self.title = title
    self.lastActivityAt = lastActivityAt
    self.agent = agent
    self.model = model
    self.thinking = thinking
  }
}

/// 会话历史的索引，只在本机：checkpoint 是服务层的不透明字节（读取偏移与解析状态）；transcribed 是读到那里为止，库里的对话是整段（`Schema.transcriptBroken`）。
extension IndexedSession: Record {
  static let table = Table.piSessions
  static let columns = RecordColumns<IndexedSession>(
    .id(\.id), .local("path", \.path), .local("cwd", \.cwd), .local("title", \.title), .local("lastActivityAt", \.lastActivityAt),
    .maintained("checkpoint", "BLOB"), .local("agent", \.agent, nullable: true), .local("model", \.model), .local("thinking", \.thinking),
    .maintained("transcribed", "INTEGER"),
  )
  init(row: RecordRow<IndexedSession>) {
    self.init(
      id: row[\.id], path: row[\.path], cwd: row[\.cwd], title: row[\.title], lastActivityAt: row[\.lastActivityAt], agent: row[\.agent],
      model: row[\.model], thinking: row[\.thinking])
  }
}
