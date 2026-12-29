import CueStore
import Foundation

extension Command {
  static let card: [Command] = [
    Command(
      path: ["card", "list"], summary: "list ideas and the folders they are in (not tasks or ideas under tasks; all projects by default, manual order within a project)",
      options: [
        .project("only this project"), .allProjects, Opt("folder", "only ideas in this folder", value: "folder"), Opt("pinned", "only pinned ideas (long-term references)"),
        Opt("archived", "list archived ideas and tasks"), Opt("trash", "list ideas and tasks deleted on their own, in Trash"),
      ],
      notes: Schema.defaultScope(otherwise: "lists all projects") + "\n" + Schema.output("[Card]", Schema.card),
      preapproved: true
    ) { call in
      try call.args.expect()
      let scope = try await call.scope()
      let folder = try await call.folder(in: scope)
      let cards = try await listedCards(call, in: scope).filter {
        scope.contains($0.projectID) && (!call.args.has("pinned") || $0.isPinned) && folder?.holds($0) != false
      }
      let views = try await call.cardViews(cards)
      return listReply(views.map(\.line), json: views.map(\.json))
    },
    Command(
      path: ["card", "show"], summary: "show one idea or task", arguments: "<card>",
      options: [Opt("body", "print only the text, verbatim (for pipes)")],
      notes: Schema.output("Card", Schema.card) + "\n--body with --json still prints JSON.",
      preapproved: true
    ) { call in
      try call.args.expect("card")
      let card = try await call.card(call.args.positionals[0])
      try await call.store.noteRead(card, by: reader(call))
      let view = try await call.cardViews([card])[0]
      return Reply(text: call.args.has("body") ? card.body : view.detail + "\n", json: view.json)
    },
    Command(
      path: ["card", "add"], summary: "add an idea (at the top of the project)",
      options: [.project("put it in this project"), Opt("folder", "put it in this folder", value: "folder"), .body],
      notes: Schema.defaultScope(otherwise: Schema.defaultTarget) + "\n"
        + "The text is Markdown; images are ![](cuepad://file/<key>), other files [name](cuepad://file/<key>). Example: printf 'first part\\n---\\nsecond part' | cuepad card add\n"
        + Schema.output("the new Card", Schema.card),
      preapproved: true
    ) { call in
      try call.args.expect()
      let scope = try await call.scope()
      let folder = try await call.folder(in: scope)
      let body = try call.bodyInput()
      let card = try await call.store.createCard(in: folder?.projectID ?? scope.target, folder: folder?.id, body: body)
      try await call.store.noteRead(card, by: reader(call))
      return reply(try await call.cardViews([card])[0])
    },
    Command(
      path: ["card", "folder"], summary: "make a folder for ideas (one level: folders hold ideas only)", arguments: "<name>",
      options: [.project("make it in this project")],
      notes: Schema.defaultScope(otherwise: Schema.defaultTarget) + "\nRename it with cuepad card edit; trashing it puts its ideas back in the project.\n" + Schema.output("the new Card (kind folder)", Schema.card),
      preapproved: true
    ) { call in
      try call.args.expect("name")
      let scope = try await call.scope()
      return reply(try await call.cardViews([call.store.createFolder(call.args.positionals[0], in: scope.target).folder])[0])
    },
    Command(
      path: ["card", "edit"], summary: "replace the text", arguments: "<card>",
      options: [.body],
      notes: "Replaces only the version you last read or wrote with cuepad (counted per agent session; outside one, for the terminal as a whole). If someone changed the text since, nothing is written and the error carries the current text: make your change on that text and run it again.\n"
        + Schema.output("the updated Card", Schema.card),
      preapproved: true
    ) { call in
      try call.args.expect("card")
      let card = try await call.card(call.args.positionals[0])
      let body = try call.bodyInput()
      if card.isFolder {
        try await call.store.renameFolder(card.id, body)
        return reply(try await call.freshView(card.id))
      }
      if let current = try await call.store.replaceCard(card.id, by: reader(call), { $0.body = body }) { throw CLIError.changed(current) }
      return reply(try await call.freshView(card.id))
    },
    Command(
      path: ["card", "move"], summary: "move an idea into a folder, or an idea, folder or task to another project", arguments: "<card>",
      options: [
        .project("target project; an idea leaves its folder"), Opt("folder", "target folder (ideas only)", value: "folder"), Opt("after", "place it after this card (must be in the target project); top when omitted", value: "card"),
      ],
      notes: "Needs --project or --folder (move never guesses the target); with both, the folder is looked up in that project. A folder takes its ideas along.\n" + Schema.output("the moved Card", Schema.card),
      preapproved: true
    ) { call in
      try call.args.expect("card")
      let scope = try await call.scope(implicit: false)
      let card = try await call.card(call.args.positionals[0])
      if let folder = try await call.folder(in: scope) {
        if call.args.has("after") { throw CLIError.usage("--after can't be used with --folder") }
        try await call.store.moveCard(card.id, to: .folder(folder.id), after: nil)
        return reply(try await call.freshView(card.id))
      }
      if case .any = scope { throw CLIError.usage("needs --project <project> or --folder <folder>") }
      var previous: UUID?
      if let after = call.args.value("after") { previous = try await call.card(after).id }
      try await call.store.moveCard(card.id, to: .top(project: scope.target), after: previous)
      return reply(try await call.freshView(card.id))
    },
    Command(
      path: ["card", "archive"], summary: "archive it with everything under it: off the lists, still searchable; --off brings it back", arguments: "<card>",
      options: [Opt("off", "unarchive; it returns to where it was with everything under it")],
      notes: Schema.output("the updated Card (archivedAt set means archived)", Schema.card),
      preapproved: true
    ) { call in
      try call.args.expect("card")
      let card = try await call.card(call.args.positionals[0])
      if call.args.has("off") { try await call.store.unarchive(card.id) } else { try await call.store.archive(card.id) }
      return reply(try await call.freshView(card.id))
    },
    Command(
      path: ["card", "trash"], summary: "move to Trash (what was under it moves up into its place, ideas in a folder go back to the project)", arguments: "<card>",
      notes: Schema.output("Card (deletedAt set)", Schema.card),
      preapproved: true
    ) { call in
      try call.args.expect("card")
      let card = try await call.card(call.args.positionals[0])
      try await call.store.trashCard(card.id)
      return reply(try await call.freshView(card.id))
    },
    Command(
      path: ["card", "restore"], summary: "restore from Trash (into the default project if its project is still in Trash)", arguments: "<card>",
      notes: Schema.output("the restored Card", Schema.card),
      preapproved: true
    ) { call in
      try call.args.expect("card")
      let card = try await call.card(call.args.positionals[0])
      try await call.store.restoreCard(card.id)
      return reply(try await call.freshView(card.id))
    },
  ]

  private static func listedCards(_ call: Call, in scope: Scope) async throws -> [Card] {
    if call.args.has("trash") { return try await call.store.trashedCards() }
    if call.args.has("archived") { return try await call.store.archived() }
    switch scope {
    case .project(let project): return try await call.store.cards(in: project.id)
    case .any:
      var cards: [Card] = []
      for project in try await call.store.projects() { cards += try await call.store.cards(in: project.id) }
      return cards
    }
  }
}
