enum Help {
  static let root: String = {
    let examples = [
      ("cuepad search deploy script", "search ideas and tasks (every word must match)"),
      ("cuepad card list", "list ideas"),
      ("printf 'text' | cuepad card add", "add an idea (or pass the text with --body)"),
      ("cuepad task add Write release notes", "add a task"),
      ("cuepad task list", "list open tasks"),
      ("cuepad show a.png --title 'New home page'", "send a file to the user's CuePad (run from the agent's commands)"),
    ]
    let width = examples.map(\.0.displayWidth).max() ?? 0
    return """
      cuepad — read and write the local CuePad library (projects, ideas, tasks) and send files to the user's CuePad

      Common:
      \(examples.map { "  \($0.padded(to: width))  \($1)" }.joined(separator: "\n"))

      Commands: \(Command.nouns.joined(separator: ", ")); options and output fields: cuepad <command> --help (e.g. cuepad card add --help).
      Default scope: run inside a project bound to a directory, commands read and write only that project; --project picks one, --all-projects lifts the limit; anything added elsewhere goes to the default project.
      In a sandbox, the library and CuePad are both outside it: request to run writing commands (show, live, add, move, etc.) and the live verbs (snapshot, click, etc., which connect to CuePad) outside the sandbox.
      --json prints JSON (on failure stderr is {"error":{"code","message"}}); exit code 0 success, 1 runtime error, 2 usage error.
      Isolated library: CUEPAD_LIBRARY_DIR=<absolute path>; the default is CuePad.app's library (open the app once first); builds from source use ~/Library/Application Support/CuePad Dev.
      """
  }()

  static func group(_ noun: String, _ commands: [Command]) -> String {
    let width = commands.map { $0.name.displayWidth }.max() ?? 0
    let lines = commands.map { "  \($0.name.padded(to: width))  \($0.summary)" }.joined(separator: "\n")
    return "cuepad \(noun) commands:\n\(lines)\n\nOptions and output fields: cuepad \(noun) <verb> --help\n"
  }

  static func command(_ command: Command) -> String {
    let options = command.options + [Opt("json", "print JSON")]
    let labels = options.map { ($0.short.map { "-\($0), " } ?? "") + "--\($0.name)" + ($0.value.map { " <\($0)>" } ?? "") }
    let width = labels.map(\.displayWidth).max() ?? 0
    let rows = zip(labels, options).map { "  \($0.padded(to: width))  \($1.help)" }.joined(separator: "\n")
    let usage = ["cuepad", command.name, command.arguments, command.options.isEmpty ? "" : "[options]"]
      .filter { !$0.isEmpty }.joined(separator: " ")
    let kinds = ["<card>", "<task>", "<copy>", "<folder>"]
    let takesReference = ([command.arguments] + options.compactMap { $0.value.map { "<\($0)>" } })
      .contains { text in kinds.contains { text.contains($0) } }
    let reference = takesReference ? "\nGive an id or a unique prefix of at least 4 characters (the 8-character short ids in text output work).\n" : ""
    return "\(command.summary)\n\nUsage: \(usage)\n\nOptions:\n\(rows)\n\(reference)"
      + (command.notes.isEmpty ? "" : "\n\(command.notes)\n")
  }
}

enum Schema {
  static let project = ProjectView.fields.description("Project") + " (cardCount is the number of ideas, including those in folders)"
  static let card = CardView.fields.description("Card") + " (kind: idea, task, or folder (a folder holds ideas, its body is its name); folderId and folder are the folder an idea is in, null when it is loose in its project; only tasks have a status: todo, inProgress (an agent session has it, awake or asleep, or one is being opened for it; a parent is in progress when a session has one of its subtasks), done; parentId is the parent task, null at the top level, and a task under a task is a subtask; pinned true means an idea pinned in its project; sessionId is the session the task is bound to, session is the title of that session while it is working on an in-progress task: null once the session has gone to sleep, when nobody is on the task and its conversation can be picked up again)"
  static let search = SearchOutput.fields.description("Search")
  static let conflict = ConflictOutput.fields.description("Conflict")

  static func output(_ shape: String, _ types: String...) -> String {
    "Output (--json): \(shape)\n" + types.map { "  \($0)" }.joined(separator: "\n")
      + "\n  ids are lowercase UUIDs; times are UTC ISO 8601 with milliseconds; a missing value is null."
  }

  static func defaultScope(otherwise fallback: String) -> String {
    "Default scope: when omitted, the project bound to the current directory (or a parent of it); without one, \(fallback)."
  }

  static let defaultTarget = "it goes to the default project (fixed id, renamable)"
}

extension String {
  var displayWidth: Int { unicodeScalars.reduce(0) { $0 + ($1.value >= 0x2E80 ? 2 : 1) } }
  func padded(to width: Int) -> String { self + String(repeating: " ", count: max(0, width - displayWidth)) }
}
