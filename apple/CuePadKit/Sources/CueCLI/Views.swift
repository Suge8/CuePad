import CueStore
import CueText
import Foundation

typealias JSONObject = [String: any Sendable]

struct OutputFields<Value>: Sendable {
  let fields: [(String, @Sendable (Value) -> any Sendable)]

  func json(_ value: Value) -> JSONObject {
    Dictionary(uniqueKeysWithValues: fields.map { ($0.0, $0.1(value)) })
  }

  func description(_ name: String) -> String {
    (name.isEmpty ? "" : name + " ") + "{\(fields.map(\.0).joined(separator: ", "))}"
  }
}

func nullable<T: Sendable>(_ value: T?) -> any Sendable {
  guard let value else { return NSNull() }
  return value
}

func uuid(_ id: UUID?) -> any Sendable { nullable(id?.uuidString.lowercased()) }

func iso(_ date: Date?) -> any Sendable {
  nullable(date?.ISO8601Format(.init(includingFractionalSeconds: true)))
}

func minutes(_ date: Date) -> String {
  date.formatted(
    .verbatim(
      "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
      timeZone: .current, calendar: .current))
}

private func clipped(_ title: String) -> String {
  guard !title.isEmpty else { return "(empty)" }
  return title.count > 60 ? title.prefix(60) + "…" : title
}

struct ProjectView {
  let project: Project
  let cardCount: Int
  let directory: String?

  static let fields = OutputFields<ProjectView>(fields: [
    ("id", { uuid($0.project.id) }), ("name", { $0.project.name }), ("intro", { nullable($0.project.intro) }),
    ("icon", { nullable($0.project.icon) }), ("color", { $0.project.color }), ("pinned", { $0.project.isPinned }),
    ("directory", { nullable($0.directory) }), ("cardCount", { $0.cardCount }),
    ("createdAt", { iso($0.project.createdAt) }), ("modifiedAt", { iso($0.project.modifiedAt) }),
  ])

  var json: JSONObject { Self.fields.json(self) }

  var line: String {
    "\(project.id.shortID)  \(project.isPinned ? "★ " : "")\(project.name)  \(cardCount) idea\(cardCount == 1 ? "" : "s")"
      + (directory.map { "  \($0)" } ?? "")
  }
}

/// `session` 是这张卡自己的会话：在做的卡标出它在不在做；名字（`TaskName`）也按它，卡没起名时用它的标题。
struct CardView {
  let card: Card
  let project: String
  var folder: IdeaFolder?
  var session: SessionState?
  var launch: DeliveryRequest?

  private var asleep: Bool { session?.state == .known(.ended) }
  private var working: SessionState? { card.status == .inProgress ? session : nil }
  private var title: String { card.isTask ? TaskName(task: card, session: session?.title, launch: launch).title : CueSummary.title(of: card.body) }

  static let mark: [TaskStatus: String] = [.todo: "[ ] ", .inProgress: "[~] ", .done: "[x] "]

  static let fields = OutputFields<CardView>(fields: [
    ("id", { uuid($0.card.id) }), ("kind", { $0.card.isTask ? "task" : $0.card.isFolder ? "folder" : "idea" }), ("status", { nullable($0.card.status?.rawValue) }),
    ("projectId", { uuid($0.card.projectID) }), ("project", { $0.project }), ("parentId", { uuid($0.card.parentID) }),
    ("folderId", { uuid($0.folder?.id) }), ("folder", { nullable($0.folder?.name) }),
    ("body", { $0.card.body }), ("pinned", { $0.card.isPinned }), ("conflictOf", { uuid($0.card.conflictOf) }),
    ("startedAt", { iso($0.card.startedAt) }), ("completedAt", { iso($0.card.completedAt) }),
    ("archivedAt", { iso($0.card.archivedAt) }), ("deletedAt", { iso($0.card.deletedAt) }),
    ("createdAt", { iso($0.card.createdAt) }), ("modifiedAt", { iso($0.card.modifiedAt) }),
    ("sessionId", { nullable($0.card.piSessionID) }), ("session", { nullable($0.asleep ? nil : $0.working?.title) }),
  ])

  var json: JSONObject { Self.fields.json(self) }

  var line: String {
    "\(card.status.flatMap { Self.mark[$0] } ?? "")\(card.id.shortID)  \(project)\(folder.map { " / \($0.name)" } ?? "")  \(card.isPinned ? "★ " : "")\(clipped(title))\(card.isFolder ? "/" : "")"
      + (card.parentID.map { "  ↳ \($0.shortID)" } ?? "") + (working.map { _ in "  ← session \(asleep ? "asleep" : "on it")" } ?? "")
  }

  var detail: String {
    var rows = ["id: \(card.id.uuidString.lowercased())", "project: \(project)"]
    if let status = card.status { rows.append("task: \(status.rawValue)") }
    if let parent = card.parentID { rows.append("parent: \(parent.uuidString.lowercased())") }
    if card.isFolder { rows.append("folder: yes") }
    if let folder { rows.append("in folder: \(folder.name)") }
    if card.isPinned { rows.append("pinned: yes") }
    if let original = card.conflictOf { rows.append("conflict copy of: \(original.uuidString.lowercased())") }
    if let deleted = card.deletedAt { rows.append("deleted: \(minutes(deleted))") }
    rows.append("modified: \(minutes(card.modifiedAt))")
    return rows.joined(separator: "\n") + "\n\n" + card.body
  }
}

extension Call {
  func projectNames() async throws -> [UUID: String] {
    let all = try await store.projects() + store.trashedProjects()
    return Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.name) })
  }

  func projectViews(_ projects: [Project]) async throws -> [ProjectView] {
    guard !projects.isEmpty else { return [] }
    let counts = Dictionary(uniqueKeysWithValues: try await store.projectSummaries().map { ($0.projectID, $0.cardCount) })
    let directories = try await store.projectDirectories()
    return projects.map { ProjectView(project: $0, cardCount: counts[$0.id] ?? 0, directory: directories[$0.id]) }
  }

  func cardViews(_ cards: [Card]) async throws -> [CardView] {
    let names = try await projectNames(), folders = try await store.folders()
    var sessions: [String: SessionState] = [:]
    for id in Set(cards.filter { $0.status == .inProgress || $0.isTask && CueSummary.plainTitle(of: $0.body).isEmpty }.compactMap(\.piSessionID)) {
      sessions[id] = try await store.sessionState(id)
    }
    let launches = try await store.pendingLaunches(of: cards.filter { $0.isTask && $0.piSessionID == nil }.map(\.id))
    return cards.map {
      CardView(card: $0, project: names[$0.projectID] ?? "", folder: folders.holding($0), session: $0.piSessionID.flatMap { sessions[$0] }, launch: launches[$0.id])
    }
  }

  func freshView(_ id: UUID) async throws -> CardView {
    guard let card = try await store.card(id) else { throw CLIError.notFound("\(id.uuidString.lowercased()) no longer exists") }
    return try await cardViews([card])[0]
  }
}

func listReply(_ lines: [String], json: [JSONObject]) -> Reply {
  Reply(text: lines.isEmpty ? "(none)\n" : lines.joined(separator: "\n") + "\n", json: json)
}

func reply(_ view: CardView) -> Reply { Reply(text: view.line + "\n", json: view.json) }
