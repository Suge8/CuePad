import CueStore

extension Command {
  static let project: [Command] = [
    Command(
      path: ["project", "list"], summary: "list projects (pinned first, then by latest activity)",
      notes: Schema.output("[Project]", Schema.project),
      preapproved: true
    ) { call in
      try call.args.expect()
      let views = try await call.projectViews(try await call.store.projects())
      return listReply(views.map(\.line), json: views.map(\.json))
    }
  ]
}
