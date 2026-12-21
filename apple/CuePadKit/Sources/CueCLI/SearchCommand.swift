import CueStore
import Foundation

private let defaultLimit = 20

struct SearchOutput {
  let total: Int
  let projects: [ProjectView]
  let cards: [CardView]
  static let fields = OutputFields<SearchOutput>(fields: [
    ("total", { $0.total }), ("projects", { $0.projects.map(\.json) }), ("cards", { $0.cards.map(\.json) }),
  ])
}

extension Command {
  static let search = Command(
    path: ["search"], summary: "search ideas and tasks (every word must match, as a case-insensitive substring of the text)", arguments: "[word...]",
    options: [
      .project("limit to this project; repeatable"), .allProjects,
      Opt("attachments", "only with attachments (images or files)"), Opt("no-attachments", "only without attachments"),
      Opt("sent", "only ones sent to an agent"), Opt("unsent", "only ones never sent to an agent"),
      Opt("to", "only ones sent to this agent session", value: "session name"),
      Opt("days", "only ones modified in the last N days", value: "N"),
      Opt("trash", "search Trash"),
      Opt("limit", "return at most N results (default \(defaultLimit))", value: "N"),
      Opt("offset", "skip the first N results", value: "N"),
    ],
    notes: Schema.defaultScope(otherwise: "searches all projects") + """

      With no words and no filters, lists every idea and task (most recently modified first). Projects whose names match are in projects (first page only, with words and no filters);
      total is the number of matches regardless of --limit.

      """ + Schema.output(Schema.search, Schema.card, Schema.project),
    preapproved: true
  ) { call in
    try await runSearch(call)
  }

  private static func runSearch(_ call: Call) async throws -> Reply {
    let args = call.args
    let query = try await searchQuery(call)
    let limit = try args.integer("limit", minimum: 1) ?? defaultLimit
    let offset = try args.integer("offset", minimum: 0) ?? 0
    let results = try await call.store.search(query, limit: limit, offset: offset)

    let projects = try await call.projectViews(results.projects)
    let cards = try await call.cardViews(results.cards)

    var lines = projects.map { "project  \($0.line)" } + cards.map(\.line)
    if lines.isEmpty { lines = ["(no matches)"] }
    if results.totalCards > offset + cards.count {
      lines.append("\(offset + 1)–\(offset + cards.count) of \(results.totalCards) shown (--offset for more)")
    }
    let json = SearchOutput.fields.json(SearchOutput(total: results.totalCards, projects: projects, cards: cards))
    return Reply(text: lines.joined(separator: "\n") + "\n", json: json)
  }

  private static func searchQuery(_ call: Call) async throws -> SearchQuery {
    let args = call.args
    var query = SearchQuery(text: args.positionals.joined(separator: " "), inTrash: args.has("trash"))

    if args.has("all-projects"), !args.all("project").isEmpty { throw CLIError.usage("--all-projects can't be used with --project") }
    var owners = Set<UUID>()
    for ref in args.all("project") { owners.insert(try await call.project(ref).id) }
    if owners.isEmpty, case .project(let project) = try await call.scope() { owners.insert(project.id) }
    if !owners.isEmpty { query.projects = owners }

    if args.has("attachments") && args.has("no-attachments") { throw CLIError.usage("use only one of --attachments and --no-attachments") }
    if args.has("attachments") || args.has("no-attachments") { query.hasAttachments = args.has("attachments") }

    query.sent = try sentCondition(args)
    if let days = try args.integer("days", minimum: 1) {
      let now = Date()
      query.modifiedIn = now.addingTimeInterval(-Double(days) * 86_400)...now
    }
    return query
  }

  private static func sentCondition(_ args: Arguments) throws -> SendCondition {
    let wantsSent = args.has("sent") || args.value("to") != nil
    if args.has("unsent") {
      if wantsSent { throw CLIError.usage("--unsent can't be used with --sent or --to") }
      return .never
    }
    guard let name = args.value("to") else { return wantsSent ? .sent() : .any }
    return .sent(kind: .known(.piSession), name: name)
  }
}
