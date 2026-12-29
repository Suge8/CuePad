import CueStore
import Foundation

extension Call {
  func project(_ ref: String) async throws -> Project {
    let live = try await store.projects()
    if let id = UUID(uuidString: ref), let hit = live.first(where: { $0.id == id }) { return hit }
    let named = live.filter { $0.name.caseInsensitiveCompare(ref) == .orderedSame }
    if named.count > 1 {
      throw CLIError(
        kind: .ambiguous,
        message: "\(named.count) projects are named \"\(ref)\"; use an id:\n"
          + named.map { "  \($0.id.uuidString.lowercased())  \($0.name)" }.joined(separator: "\n"))
    }
    if let hit = named.first { return hit }
    let byPrefix = live.filter { matches(ref, $0.id) }
    if byPrefix.count == 1 { return byPrefix[0] }
    throw CLIError.notFound("no project \"\(ref)\". Projects: \(live.map(\.name).joined(separator: ", ")) (cuepad project list)")
  }

  func card(_ ref: String) async throws -> Card {
    if let id = UUID(uuidString: ref) {
      guard let card = try await store.card(id) else { throw CLIError.notFound("no card \(ref) (find it with cuepad search)") }
      return card
    }
    return try await unique(ref, kind: "card", lister: "cuepad search", describe: { $0.body }) { try await store.cards(idPrefix: ref) }
  }

  func folder(in scope: Scope) async throws -> IdeaFolder? {
    guard let ref = args.value("folder") else { return nil }
    let live = try await store.folders().filter { !$0.isArchived && scope.contains($0.projectID) }
    let hits = live.filter { $0.name.caseInsensitiveCompare(ref) == .orderedSame }
    let found = hits.isEmpty ? live.filter { matches(ref, $0.id) } : hits
    if found.count == 1 { return found[0] }
    guard found.isEmpty else {
      throw CLIError(
        kind: .ambiguous, message: "\(found.count) folders match \"\(ref)\"; use an id or add --project:\n" + found.map { "  \($0.id.shortID)  \($0.name)" }.joined(separator: "\n"))
    }
    throw CLIError.notFound(
      "no folder \"\(ref)\". Folders: \(live.isEmpty ? "none" : live.map(\.name).joined(separator: ", ")) (make one with cuepad card folder <name>)")
  }

  func task(_ ref: String) async throws -> Card {
    let all = try await store.tasks(.todo, .inProgress, .done).flatMap(\.tasks)
    if let id = UUID(uuidString: ref) {
      guard let task = all.first(where: { $0.id == id }) else { throw CLIError.notFound("no task \(ref) (see cuepad task list --all)") }
      return task
    }
    return try await unique(ref, kind: "task", lister: "cuepad task list --all", describe: { $0.body }) { all.filter { matches(ref, $0.id) } }
  }

  private func unique<T: Identifiable>(
    _ ref: String, kind: String, lister: String, describe: (T) -> String, candidates: () async throws -> [T]
  ) async throws -> T where T.ID == UUID {
    let hits = ref.count >= 4 ? try await candidates() : []
    if hits.count == 1 { return hits[0] }
    guard hits.count > 1 else { throw CLIError.notFound("no \(kind) \(ref): give an id or a unique prefix of at least 4 characters (see \(lister))") }
    let lines = hits.map { "  \($0.id.uuidString.lowercased())  \(describe($0).prefix(30))" }
    throw CLIError(kind: .ambiguous, message: "prefix \"\(ref)\" matches \(hits.count) \(kind)s; give a longer one:\n" + lines.joined(separator: "\n"))
  }

  private func matches(_ ref: String, _ id: UUID) -> Bool {
    ref.count >= 4 && id.uuidString.lowercased().hasPrefix(ref.lowercased())
  }
}

enum Scope {
  case any, project(Project)

  var target: UUID {
    if case .project(let project) = self { return project.id }
    return Project.defaultID
  }

  func contains(_ projectID: UUID) -> Bool {
    switch self {
    case .any: true
    case .project(let project): projectID == project.id
    }
  }
}

extension Call {
  func scope(implicit: Bool = true) async throws -> Scope {
    let ref = args.value("project")
    if ref != nil, args.has("all-projects") { throw CLIError.usage("use only one of --project and --all-projects") }
    if let ref { return .project(try await project(ref)) }
    if args.has("all-projects") || !implicit { return .any }
    return try await store.project(containing: URL(filePath: directory)).map(Scope.project) ?? .any
  }

  func bodyInput() throws -> String {
    if let body = args.value("body") { return body }
    guard let piped = stdin() else {
      throw CLIError.usage("needs text: --body <text>, or pipe it on stdin (e.g. printf '...' | cuepad card add)")
    }
    guard !piped.isEmpty else { throw CLIError.invalid("stdin is empty, no text to write; pass --body '' for empty text") }
    return piped
  }
}
