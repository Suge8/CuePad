import CueText
import Foundation

public struct Card: Identifiable, Equatable, Sendable {
  public let id: UUID
  public internal(set) var projectID: UUID
  public var body: String
  public var isPinned: Bool
  public var variableValues: [String: String]
  public internal(set) var conflictOf: UUID?
  public internal(set) var sortKey: String
  public internal(set) var deletedAt: Date?
  public var createdAt: Date
  /// 同步按它比先后，挪个地方、置顶也会变。给人看的日期是 `edited`。
  package var modifiedAt: Date
  public internal(set) var parentID: UUID?
  public internal(set) var todoAt: Date?
  public internal(set) var startedAt: Date?
  public internal(set) var completedAt: Date?
  public internal(set) var piSessionID: String?
  public internal(set) var sessionBindingRevision: SessionBindingRevision?
  public internal(set) var archivedAt: Date?
  public internal(set) var formerSessionIDs: [String] = []
  public internal(set) var folderAt: Date?
  public internal(set) var folderID: UUID?
  var editedAt: Date?
  /// 它的某一步有 Agent 接手（做完的那一步也算：下一步由同一条会话接着做，`continuableSession`）；读出时算，不存
  var stepHeld = false

  public static let maxTaskDepth = 2

  public var isTask: Bool { todoAt != nil }
  public var isFolder: Bool { folderAt != nil }
  public var edited: Date { editedAt ?? modifiedAt }
  static let edited = "COALESCE(editedAt, modifiedAt)"
  public var isBlank: Bool { body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  /// 有 Agent 接手：挂着会话（歇着、休眠了也算），或正有请求要给它一条。
  private var isHeld: Bool { piSessionID != nil || sessionBindingRevision?.fulfilled == false || stepHeld }

  /// 进行中是交出去了（`startedAt`）、没收回、有 Agent 接手，不是谁标上去的：看板的列、项目页、命令行、导出与 Cue 读的都是这一条。
  public var status: TaskStatus? {
    guard isTask else { return nil }
    return completedAt != nil ? .done : startedAt != nil && isHeld ? .inProgress : .todo
  }
}

/// 一件任务能直接标成的样子。
public enum TaskMark: Sendable {
  case todo, done
}

public enum TaskStatus: String, Sendable, CaseIterable {
  case todo, inProgress, done
}

public struct TaskGroup: Equatable, Sendable {
  public let projectID: UUID
  public internal(set) var tasks: [Card]
}

/// 项目页的任务：开着的任务连同它们所在整棵树里做完的（`trees`，先序；缩进与拖放要量做完的子任务有多深），
/// 最近做完的顶层任务（`done`，至多取几件）与做完的总数，开着的任务的子任务进度。
public struct ProjectTasks: Equatable, Sendable {
  public let trees: [Card]
  public let done: [Card]
  public let doneCount: Int
  public let progress: [UUID: TaskProgress]
}

public struct LeafTask: Identifiable, Equatable, Sendable {
  public let task: Card
  public let parent: Card?
  public var id: UUID { task.id }
}

public struct TaskCounts: Equatable, Sendable {
  public var open: Int
  public var done: Int

  public init(open: Int, done: Int) {
    self.open = open
    self.done = done
  }

  public static let zero = TaskCounts(open: 0, done: 0)
}

public struct TaskProgress: Equatable, Sendable {
  public let done: Int
  public let total: Int
  public let stepTime: TimeInterval?

  public init(done: Int, total: Int, stepTime: TimeInterval? = nil) {
    self.done = done
    self.total = total
    self.stepTime = stepTime
  }
}

public enum AgentHandoff: Hashable, Sendable {
  case session(String)
  case launching(AgentKind)
}

public enum CardSlot: Hashable, Sendable {
  case top(project: UUID)
  case under(UUID)
  case folder(UUID)
}

public enum CardChange: Sendable, Equatable {
  case trash(id: UUID, lifted: [UUID], schedules: [UUID])
  case archive(id: UUID, at: Date, schedules: [UUID])
  case move(id: UUID, from: CardSlot, after: UUID?)
  case merge(idea: UUID, task: UUID, body: String, modifiedAt: Date)
  case spawn(idea: UUID, task: UUID, modifiedAt: Date)
  case folder(UUID)
  case shelve(id: UUID, started: [UUID: Date])
}

extension Card {
  public var heading: String { CueSummary.title(of: body) }

  public var rest: String? {
    get { CueLines.split(body).rest }
    set { body = CueLines.joined(title: CueLines.split(body).title, rest: newValue) }
  }
}

extension UUID {
  public var shortID: String { String(uuidString.lowercased().prefix(8)) }
}

/// conflictOf：冲突副本指向原卡。todoAt 有值是任务（灵感为 NULL），parentID 是上级任务。
/// formerSessionIDs：叶子以前用过的会话（换下来的仍属于它），记着的卡只占一小部分（部分索引）。
/// folderAt 有值是装灵感的文件夹，正文就是它的名字；folderID 是这条灵感放在哪个文件夹里，算不算数看 `CueStore.filed`。
/// editedAt 是灵感的正文最后改动的时刻，由触发器记（`CueStore.editedAt`）；空的就是 modifiedAt：写下后没动过的，与任务（它的日期跟着状态走）。
extension Card: Record {
  static let table = Table.cards
  static let columns = RecordColumns<Card>(
    .id(\.id), .plain("projectID", \.projectID, nullable: true), .encrypted("body", \.body), .plain("isPinned", \.isPinned),
    .encrypted("variableValues", \.variablesJSON), .plain("sortKey", \.sortKey), .plain("conflictOf", \.conflictOf),
    .plain("deletedAt", \.deletedAt), .plain("createdAt", \.createdAt), .plain("modifiedAt", \.modifiedAt), .plain("parentID", \.parentID),
    .plain("todoAt", \.todoAt), .plain("startedAt", \.startedAt), .plain("completedAt", \.completedAt), .plain("piSessionID", \.piSessionID),
    .plain("archivedAt", \.archivedAt), .plain("formerSessionIDs", \.formerSessionIDs),
    .plain("sessionBindingRevision", \.sessionBindingRevision), .plain("folderAt", \.folderAt), .plain("folderID", \.folderID),
    .plain("editedAt", \.editedAt),
    .maintained("writeSeq", "INTEGER NOT NULL DEFAULT 0"),
  )
  static var selection: String { selection(as: "cards") }

  static func selection(as alias: String) -> String {
    columns.names.map { "\(alias).\($0)" }.joined(separator: ", ") + ", \(stepHeld(alias)) AS stepHeld"
  }

  /// 与 `isHeld` 同一条，问的是它的几步。
  private static func stepHeld(_ alias: String) -> String {
    """
    (\(alias).startedAt IS NOT NULL AND \(alias).completedAt IS NULL AND EXISTS (SELECT 1 FROM cards step
      WHERE step.parentID = \(alias).id AND step.todoAt IS NOT NULL AND step.deletedAt IS NULL AND step.startedAt IS NOT NULL
        AND (step.piSessionID IS NOT NULL OR json_extract(step.sessionBindingRevision, '$.fulfilled') = 0)))
    """
  }

  private var variablesJSON: String { JSONColumn.encode(variableValues) }

  init(row: RecordRow<Card>) {
    self.init(
      id: row[\.id], projectID: row[\.projectID], body: row[\.body], isPinned: row[\.isPinned], variableValues: Self.variables(row[\.variablesJSON]),
      conflictOf: row[\.conflictOf], sortKey: row[\.sortKey], deletedAt: row[\.deletedAt], createdAt: row[\.createdAt],
      modifiedAt: row[\.modifiedAt], parentID: row[\.parentID], todoAt: row[\.todoAt], startedAt: row[\.startedAt],
      completedAt: row[\.completedAt], piSessionID: row[\.piSessionID], sessionBindingRevision: row[\.sessionBindingRevision],
      archivedAt: row[\.archivedAt], formerSessionIDs: row[\.formerSessionIDs], folderAt: row[\.folderAt], folderID: row[\.folderID],
      editedAt: row[\.editedAt],
      stepHeld: row.extra("stepHeld"))
  }

  private static func variables(_ stored: String) -> [String: String] {
    stored == "{}" ? [:] : (try? JSONDecoder().decode([String: String].self, from: Data(stored.utf8))) ?? [:]
  }
}

public struct CardConflict: Equatable, Sendable {
  public var original: Card
  public var copy: Card
}

public enum ConflictChoice: Sendable {
  case original
  case copy
}
