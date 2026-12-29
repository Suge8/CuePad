import CueStore

extension Command {
  static let task: [Command] = [
    Command(
      path: ["task", "list"], summary: "list tasks (open ones by default: in progress and to do, grouped by project, then by nesting and manual order)",
      options: [
        .project("only tasks in this project"), .allProjects, Opt("done", "only finished tasks (most recently finished first)"),
        Opt("all", "open and finished tasks"),
      ],
      notes: Schema.defaultScope(otherwise: "lists tasks in all projects") + "\n" + Schema.output("[Card]", Schema.card),
      preapproved: true
    ) { call in
      try call.args.expect()
      let args = call.args
      if args.has("done") && args.has("all") { throw CLIError.usage("use only one of --done and --all") }
      let scope = try await call.scope()
      var tasks: [Card] = []
      if !args.has("done") { tasks += try await call.store.tasks(.inProgress, .todo).flatMap(\.tasks) }
      if args.has("done") || args.has("all") { tasks += try await call.store.tasks(.done).flatMap(\.tasks) }
      let views = try await call.cardViews(tasks.filter { scope.contains($0.projectID) })
      return listReply(views.map(\.line), json: views.map(\.json))
    },
    Command(
      path: ["task", "peek"], summary: "read-only look at a whole task: each step's status, the session on it, that session's final reply for the step and the files it showed the user (wakes no one, changes nothing)", arguments: "[<task>]",
      notes: """
        <task> can be any step of it; the top-level task and all its steps are shown (a task without subtasks is its own single step). Without <task>, run from an agent session, it shows the task this session belongs to (the same one the session list and Cue show for it); a session on no task is a usage error.
        The reply is the step's session's final reply for that step: for a finished step its last reply up to the moment the step was finished, for an unfinished step its latest reply since the same session finished its previous step of this task (null until it has replied for this step). Replies over \(ReplyView.limit) characters keep the start and the end and say how much was cut from the middle (cut).
        Previews are the files the step's session showed the user in its replies for this task, each listed under one step: when one session did several steps, under the first step it finished after showing it, or the unfinished one. path is the file on this Mac, null until it has synced here.
        \(Schema.output(
          TaskPeekView.fields.description("TaskPeek"), "task: " + Schema.card,
          StepView.fields.description("Step") + " (title is the step's first line; status as in Card)",
          StepView.sessionFields.description("Session") + " (state: \(WorkState.allCases.map(\.rawValue).joined(separator: ", ")); ended means asleep; agent: \(AgentKind.allCases.map(\.rawValue).joined(separator: ", ")))",
          ReplyView.fields.description("Reply") + " (cut: characters cut from the middle, 0 when whole)",
          PreviewView.fields.description("Preview") + " (kind: \(PreviewKind.allCases.map(\.rawValue).joined(separator: ", ")))"))
        """,
      preapproved: true
    ) { call in
      guard call.args.positionals.count <= 1 else { throw CLIError.usage("takes at most one <task>, got \(call.args.positionals.count)") }
      let peek = try await call.taskPeek(call.args.positionals.first)
      return Reply(text: peek.text, json: peek.json)
    },
    Command(
      path: ["task", "add"], summary: "add a task (top-level ones at the top of the project, subtasks last under their parent)", arguments: "<text...>",
      options: [
        .project("put it in this project"),
        Opt("parent", "make it a subtask of this task (same project; task → subtask, at most \(Card.maxTaskDepth) levels)", value: "task"),
      ],
      notes: Schema.defaultScope(otherwise: Schema.defaultTarget) + " --parent and --project can't be used together.\n"
        + "The text is all positional arguments joined by spaces: the first line is the title, the rest is its body (Cue sends both to the agent when the task starts).\n"
        + Schema.output("the new Card", Schema.card),
      preapproved: true
    ) { call in
      let args = call.args
      guard !args.positionals.isEmpty else { throw CLIError.usage("needs <text...>") }
      let body = args.positionals.joined(separator: " ")
      let task: Card
      if let ref = args.value("parent") {
        if args.value("project") != nil { throw CLIError.usage("use only one of --parent and --project") }
        task = try await call.store.createTask(body, under: try await call.task(ref).id)
      } else {
        task = try await call.store.createTask(body, in: try await call.scope().target)
      }
      try await call.store.noteRead(task, by: reader(call))
      return reply(try await call.cardViews([task])[0])
    },
    Command(path: ["task", "start"], summary: "claim a task for the agent session this runs in: the task is in progress with that session on it (shown in task list, so other sessions don't duplicate it; once the session goes to sleep the list says asleep)", arguments: "<task>",
      notes: "Outside an agent session there is nothing to put on the task, so it is refused: a task is in progress only while an agent has it. "
        + "A task that belongs to another session, working or asleep, can't be claimed: to take it over, confirm with the user first, then rebind it with task bind. A task with subtasks can't be claimed itself; claim one of its subtasks, and it is in progress too. "
        + "A session works on one top-level task at a time: while its current task is unfinished, claiming a task under another top-level task is refused, unless the current one is still unnamed (it is then merged into the claimed task).\n"
        + Schema.output("the updated Card", Schema.card), preapproved: true) { call in
      try call.args.expect("task")
      let task = try await call.task(call.args.positionals[0])
      guard let session = callingSession(call) else {
        throw CLIError.invalid("not claimed: this isn't running in an agent session. Run it from one, or link a session with cuepad task bind")
      }
      if task.status != .done, let other = task.piSessionID, other != session {
        let holder = try await call.store.sessionState(other)
        let state = holder?.state == .known(.ended) ? "belongs to session \"%@\", which is asleep"
          : task.status == .todo ? "belongs to session \"%@\"" : "is already in progress in session \"%@\""
        throw CLIError.invalid("this task \(state.replacing("%@", with: holder?.title ?? other)); not claimed. To take it over, confirm with the user first, then rebind it with cuepad task bind")
      }
      do {
        try await call.store.bindSession(session, to: task.id)
      } catch CueStoreError.notALeaf {
        throw CLIError.invalid("this task has subtasks; not claimed. Claim one of its subtasks instead")
      } catch CueStoreError.notFound {
        throw CLIError.invalid("CuePad doesn't know this session; not claimed. Go on with the work: nothing shows who is on the task")
      } catch CueStoreError.invalidProject {
        throw CLIError.invalid("this task and this session are in different projects; not claimed")
      } catch CueStoreError.sessionTaken(let current) {
        throw CLIError.invalid("this session is working on \"\(current)\"; not claimed. Finish that task first, or start this one in a new session")
      }
      return reply(try await call.freshView(task.id))
    },
    Command(path: ["task", "bind"], summary: "link an existing task to a session (sends nothing)", arguments: "<task> <session>",
      notes: "Give the full session id. A session belongs to one unfinished top-level task at a time: if it is on an unnamed task, that task is merged into this one; "
        + "if it is on a named one, binding is refused. The session is renamed after the task.\n" + Schema.output("the updated Card", Schema.card), preapproved: true) { call in
      try call.args.expect("task", "session")
      let task = try await call.task(call.args.positionals[0])
      try await call.store.bindSession(call.args.positionals[1], to: task.id)
      return reply(try await call.freshView(task.id))
    },
    Command(path: ["task", "unbind"], summary: "unlink a task from its session", arguments: "<task>",
      notes: "The Mac running the session then decides for it: a session still in use (working, a message on its way, something waiting for you) "
        + "gets a new unnamed task of its own; an idle one goes to sleep.\n" + Schema.output("the updated Card", Schema.card), preapproved: true) { call in
      try call.args.expect("task")
      let task = try await call.task(call.args.positionals[0])
      try await call.store.unbindSession(from: task.id)
      return reply(try await call.freshView(task.id))
    },
    setStatus("undo", "back to to-do (undo done or in progress)", .todo),
  ]

  private static func setStatus(_ verb: String, _ summary: String, _ mark: TaskMark) -> Command {
    Command(path: ["task", verb], summary: summary, arguments: "<task>", notes: Schema.output("the updated Card", Schema.card), preapproved: true) { call in
      try call.args.expect("task")
      let task = try await call.task(call.args.positionals[0])
      try await call.store.setStatus(task.id, mark)
      return reply(try await call.freshView(task.id))
    }
  }
}
