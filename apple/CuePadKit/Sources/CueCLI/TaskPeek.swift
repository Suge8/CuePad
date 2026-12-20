import CueAgent
import CueStore
import CueText
import Foundation

struct TaskPeekView {
  let task: CardView
  let steps: [StepView]

  static let fields = OutputFields<TaskPeekView>(fields: [("task", { $0.task.json }), ("steps", { $0.steps.map(\.json) })])

  var json: JSONObject { Self.fields.json(self) }

  var text: String { ([task.line] + steps.flatMap(\.lines)).joined(separator: "\n") + "\n" }
}

struct StepView {
  let step: Card
  let session: SessionState?
  let reply: ReplyView?
  let previews: [PreviewView]

  static let fields = OutputFields<StepView>(fields: [
    ("id", { uuid($0.step.id) }), ("title", { $0.step.heading }), ("status", { nullable($0.step.status?.rawValue) }),
    ("startedAt", { iso($0.step.startedAt) }), ("completedAt", { iso($0.step.completedAt) }),
    ("session", { $0.session.map { StepView.sessionFields.json($0) } ?? NSNull() }),
    ("reply", { $0.reply.map { ReplyView.fields.json($0) } ?? NSNull() }),
    ("previews", { $0.previews.map { PreviewView.fields.json($0) } }),
  ])

  static let sessionFields = OutputFields<SessionState>(fields: [
    ("id", { $0.sessionID }), ("title", { $0.title }), ("state", { $0.state.rawValue }), ("agent", { $0.agent.rawValue }),
  ])

  var json: JSONObject { Self.fields.json(self) }

  var lines: [String] {
    var lines = ["- \(step.status.flatMap { CardView.mark[$0] } ?? "")\(step.id.shortID)  \(step.heading)"]
    guard let session else { return lines + ["  no session"] }
    lines.append("  session \"\(session.title)\" · \(CueTools.agentName(session)) · \(session.state.rawValue)")
    if let reply {
      lines.append("  reply (\(minutes(reply.at))):")
      lines += reply.text.split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 }
    } else {
      lines.append(step.completedAt == nil ? "  no reply yet" : "  no reply before it was done")
    }
    guard !previews.isEmpty else { return lines }
    return lines + ["  sent to the user:"] + previews.map { preview in
      "    - \(preview.item.id.shortID) \"\(preview.item.title)\" \(preview.item.kind?.rawValue ?? preview.item.name) · \(minutes(preview.item.createdAt)) · "
        + (preview.path ?? "not synced to this Mac yet")
    }
  }
}

struct ReplyView {
  let text: String
  let at: Date
  let cut: Int

  static let limit = CueTools.latestReplyLimit

  init(_ message: ChatMessage) {
    let plain = CueFormat.plainText(message.text)
    text = CueTools.clippedReply(plain) { "(\($0) characters cut from the middle)" }
    cut = max(0, plain.count - Self.limit)
    at = message.at
  }

  static let fields = OutputFields<ReplyView>(fields: [("text", { $0.text }), ("at", { iso($0.at) }), ("cut", { $0.cut })])
}

struct PreviewView {
  let item: PreviewItem
  let path: String?

  static let fields = OutputFields<PreviewView>(fields: [
    ("id", { uuid($0.item.id) }), ("title", { $0.item.title }), ("name", { $0.item.name }), ("kind", { nullable($0.item.kind?.rawValue) }),
    ("createdAt", { iso($0.item.createdAt) }), ("path", { nullable($0.path) }),
  ])
}

extension Call {
  func taskPeek(_ ref: String?) async throws -> TaskPeekView {
    let task = if let ref { try await self.task(ref).id } else { try await callingTask() }
    let (detail, steps) = try await store.cueStepOutcomes(of: task)
    return TaskPeekView(
      task: try await cardViews([detail.task])[0],
      steps: steps.map { step in
        StepView(
          step: step.leaf, session: step.session, reply: step.reply.map(ReplyView.init),
          previews: step.previews.map { PreviewView(item: $0, path: store.files.fileURL(for: $0.key)?.path) })
      })
  }

  private func callingTask() async throws -> UUID {
    guard let session = Command.callingSession(self) else {
      throw CLIError.usage("give a <task>: without one, peek shows the task of the agent session it runs in, and none of \(AgentKind.sessionVariables.joined(separator: ", ")) is set")
    }
    let bound = try await store.tasks(boundTo: session)
    guard let mine = bound.last(where: { $0.task.completedAt == nil }) ?? bound.last else {
      throw CLIError.usage("give a <task>: this session (\(session)) isn't on any task (cuepad task list shows who is on what)")
    }
    return mine.task.id
  }
}
