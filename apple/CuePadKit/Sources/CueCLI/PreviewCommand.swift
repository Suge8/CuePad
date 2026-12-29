import CueStore
import Foundation

private struct PreviewOutput {
  let id: String
  let session: String
  let title: String
  let name: String
  let kind: String
  let bytes: Int
  let outsideReferences: [String]
  static let fields = OutputFields<PreviewOutput>(fields: [
    ("id", { $0.id }), ("session", { $0.session }), ("title", { $0.title }), ("name", { $0.name }),
    ("kind", { $0.kind }), ("bytes", { $0.bytes }), ("outsideReferences", { $0.outsideReferences }),
  ])
}

extension Command {

  static func agentSession(_ call: Call, _ why: String) throws -> String {
    guard let session = callingSession(call) else {
      throw CLIError.invalid("not in an agent session: none of \(AgentKind.sessionVariables.joined(separator: ", ")) is set. \(why)")
    }
    return session
  }

  /// 整份换掉一张卡前读到哪一版记在谁名下（`CueStore.replaceCard`）：在会话里是那条会话，不在的都是终端这一个
  static func reader(_ call: Call) -> String { callingSession(call) ?? "terminal" }

  static func callingSession(_ call: Call) -> String? {
    AgentKind.sessionVariables.lazy.compactMap { call.environment[$0] }.first { !$0.isEmpty }
  }

  static let show = Command(
    path: ["show"], summary: "send files to the user's CuePad (viewable on phone and computer): a card appears in the current agent session's conversation", arguments: "<file…> --title <title>…",
    options: [Opt("title", "one per file, in file order; \(PreviewItem.titleRule)", value: "title")],
    notes: """
      The user follows this conversation in CuePad, on their phone or their computer. Of a finished turn they see your last reply and the previews you send; everything before that reply, images in tool results included, is folded into one line. Local paths don't open on the phone. Send what they should see, and say in your last reply what you sent.
      When to send: only when they should take a look or decide: a page, document, plan, or UI result you made. Don't send pure code changes (say in your reply what changed), and don't take screenshots just to prove you're done.
      What to send: the real thing, not a screenshot of it. Documents as .md, code changes for them to review as a .diff saved from git diff, pages as .html, plus PDFs, images, and screen recordings; send a screenshot only when they need to see how the UI itself looks.
      When their reply quotes `Preview “title”: …` (or `预览「title」：…`), it means the file you sent with that title.
      Make HTML pages for viewing on a phone: the phone's top bar already shows the title, so the page has no title, header, intro, or explanatory footer and starts with the content; lay out for phone width, follow light and dark mode (prefers-color-scheme); use native controls (button, input, select, details) instead of drawing your own; one file, no network: styles and scripts inline in the same HTML, images inlined as data: URLs.
      Other commands (ideas, tasks, search) and running in a sandbox: cuepad --help.
      The session is the first set variable among those the agent passes to every command: \(AgentKind.sessionVariables.joined(separator: ", ")). \(AgentKind.watchedSessionVariable) comes from CuePad's Pi extension and is the session the user is watching; files sent by subagents land in its conversation too. With none set it's an error; it never guesses.
      Several files in one call make one card, swiped through when opened; the user sees the titles, not the file names.
      Sendable: \(PreviewKind.supportedList); at most \(PreviewItem.maxBytes / 1_000_000) MB each. Markdown is typeset as a document; diff and patch show additions and deletions.
      Web pages are read-only, offline, and can't read other files; outsideReferences lists addresses the page refers to that are therefore missing in the preview. Delivered through iCloud sync; CuePad.app must be running.
      \(Schema.output("[\(PreviewOutput.fields.description("Preview"))]", "kind: \(PreviewKind.allCases.map(\.rawValue).joined(separator: ", "))"))
      """,
    preapproved: true
  ) { call in
    let paths = call.args.positionals
    guard !paths.isEmpty else { throw CLIError.usage("needs at least one <file>") }
    let session = try agentSession(call, "show runs only from a command the agent executes; the card goes into that session's conversation")
    let titles = call.args.all("title")
    guard titles.count == paths.count else {
      throw CLIError.usage("\(paths.count) files need \(paths.count) --title (got \(titles.count)), one per file in file order; \(PreviewItem.titleRule)")
    }
    let directory = URL(filePath: call.directory, directoryHint: .isDirectory)
    let urls = paths.map { URL(filePath: $0, relativeTo: directory).standardizedFileURL }
    let added = try await call.store.addPreviews(Array(zip(urls, titles)).map { (url: $0, title: $1) }, sessionID: session)
    var text = "Sent to CuePad: " + added.map { "“\($0.preview.title)” \($0.preview.name) (\($0.preview.byteCount) bytes)" }.joined(separator: ", ") + "\n"
    for item in added where !item.outsideReferences.isEmpty {
      text += "Note: \(item.preview.name) refers to \(item.outsideReferences.joined(separator: ", ")), which the preview can't load (it reads only this one file, offline); inline them into the same file and send again.\n"
    }
    let json: [JSONObject] = added.map { item in
      let preview = item.preview
      return PreviewOutput.fields.json(PreviewOutput(
        id: preview.id.uuidString.lowercased(), session: session, title: preview.title, name: preview.name,
        kind: preview.kind?.rawValue ?? "", bytes: preview.byteCount, outsideReferences: item.outsideReferences))
    }
    return Reply(text: text, json: json)
  }
}
