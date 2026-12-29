import CueStore
import Foundation

struct ConflictOutput {
  let original: CardView
  let copy: CardView
  static let fields = OutputFields<ConflictOutput>(fields: [
    ("original", { $0.original.json }), ("copy", { $0.copy.json }),
  ])
}

private struct ResolutionOutput {
  let resolved: String
  let kept: String
  let card: CardView
  static let fields = OutputFields<ResolutionOutput>(fields: [
    ("resolved", { $0.resolved }), ("kept", { $0.kept }), ("card", { $0.card.json }),
  ])
}

extension Command {
  static let conflicts: [Command] = [
    Command(
      path: ["conflicts", "list"], summary: "list unresolved text conflicts (the same passage was edited in two places at once)",
      notes: "original is the card itself (newer text), copy is the conflict copy (older text); newest first.\n"
        + Schema.output("[Conflict]", Schema.conflict, Schema.card),
      preapproved: true
    ) { call in
      try call.args.expect()
      var lines: [String] = []
      var json: [JSONObject] = []
      for conflict in try await call.store.conflicts() {
        let views = try await call.cardViews([conflict.original, conflict.copy])
        lines += ["copy      \(views[1].line)", "original  \(views[0].line)"]
        json.append(ConflictOutput.fields.json(ConflictOutput(original: views[0], copy: views[1])))
      }
      return listReply(lines, json: json)
    },
    Command(
      path: ["conflicts", "resolve"], summary: "pick the version to keep and delete the copy", arguments: "<copy>",
      options: [Opt("keep", "original (keep the card's text) or copy (replace it with the copy's text)", value: "version")],
      notes: "<copy> is the copy id from conflicts list.\n"
        + Schema.output(ResolutionOutput.fields.description(""), Schema.card) + "\n  resolved is the copy id; card is the one that stays.",
      preapproved: true
    ) { call in
      try call.args.expect("copy")
      guard let choice = call.args.value("keep") else { throw CLIError.usage("needs --keep original|copy") }
      guard let keep = ["original": ConflictChoice.original, "copy": .copy][choice] else {
        throw CLIError.usage("--keep must be original or copy, got \"\(choice)\"")
      }
      let copy = try await call.card(call.args.positionals[0])
      try await call.store.resolveConflict(copy: copy.id, keep: keep)
      var survivor = try await call.store.card(copy.id)
      if survivor == nil, let original = copy.conflictOf { survivor = try await call.store.card(original) }
      guard let survivor else { throw CLIError.notFound("the original no longer exists") }
      let view = try await call.cardViews([survivor])[0]
      let json = ResolutionOutput.fields.json(ResolutionOutput(resolved: copy.id.uuidString.lowercased(), kept: choice, card: view))
      return Reply(text: "kept the \(choice == "original" ? "original" : "copy's") text: \(view.line)\n", json: json)
    },
  ]
}
