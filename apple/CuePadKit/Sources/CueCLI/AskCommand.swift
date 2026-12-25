#if os(macOS)
import CueStore
import Darwin
import Foundation

struct AskOutput {
  static let fields = OutputFields<AskReply>(fields: [
    ("id", { $0.request.uuidString.lowercased() }), ("session", { $0.session }), ("name", { $0.name }), ("status", { $0.stage.rawValue }),
    ("reply", { $0.reply }), ("detail", { $0.detail.map { $0 as any Sendable } ?? NSNull() }),
  ])
}

extension Command {
  static let ask = Command(
    path: ["ask"], summary: "ask another session in this project on this Mac one question and get its answer to it (run from the agent's commands)",
    arguments: "<task|session> <text…>",
    options: [
      Opt("wait", "wait up to this many seconds for the answer, then print it (or where it stands)", value: "seconds"),
      Opt(
        "reply", "read the answer to an earlier ask from this session instead: what that session said after the question and before the next user message",
        value: "request"),
    ],
    notes: """
      Ask only when you need another session's judgment; first look at what it left behind (tasks, steps, files). The asking session is the one this command runs in (the agent's session variable, checked against the process running this command); it can't be named, and only it can read the answer. Agents whose sessions share one process (OpenCode) can't ask: CuePad can't tell which session is asking.
      Refused, never queued: a session that is working, waiting for its user's answer, stopped on an error or was interrupted, asleep or about to sleep, or has a message on its way or just landed (its turn not started yet); a session in another project or on another Mac; your own session. A reply its user hasn't read yet stays unread after it answers you.
      Only a turn the user started can ask, and only once: not a turn Cue started, nor a turn another session's question started (a session answering you can't ask on).
      CuePad puts a line before your text telling the other agent this is a peer's question, not the user's instruction. That is only a convention: the other agent keeps all its tools and may act on what you ask. The checks on the asking side are a convention too: any process of this user can write the library directly, so they only stop an agent that goes through cuepad ask. It answers in that turn and nothing is sent back to you: read it with --wait, or later with --reply <request>.
      In a sandbox: this command writes the library and makes another agent act, so it runs outside the sandbox only once the user approves it.
      \(Schema.output(AskOutput.fields.description("Ask"), "status: \(AskReply.Stage.allCases.map(\.rawValue).joined(separator: ", ")) (answerPending: the turn stopped but its answer isn't read in yet, read it again with --reply; noAnswer: the turn ended without saying anything; waitingForUser: detail is its question; failed, notDelivered: detail is the reason)"))
      """
  ) { call in
    let wait = try call.args.integer("wait", minimum: 0)
    if let ref = call.args.value("reply") {
      try call.args.expect()
      let reader = try agentSession(call, "ask --reply runs only from a command the agent executes; it reads what that session asked")
      let id: UUID
      do { id = try await call.store.askRequest(matching: ref, by: reader, caller: getpid()) } catch CueStoreError.notFound {
        throw CLIError.notFound("no ask \(ref) from this session: give the request id cuepad ask printed (or a unique prefix of at least 4 characters)")
      } catch AskRefusal.notInSession(let session) {
        throw CLIError.invalid(
          "this command isn't running inside session \(session)'s agent (the session variable names it, the process doesn't): only the session that asked can read the answer, from a command its agent runs; not read")
      }
      return Self.reply(try await call.answer(to: id, waiting: wait))
    }
    guard call.args.positionals.count >= 2 else { throw CLIError.usage("needs <task|session> and the text to ask") }
    let asker = try agentSession(call, "ask runs only from a command the agent executes; it asks on behalf of that session")
    let target = try await call.session(asked: call.args.positionals[0])
    let text = call.args.positionals.dropFirst().joined(separator: " ")
    let request = try await call.store.ask(text, to: target, from: asker, caller: getpid())
    guard let wait else {
      let asked = try await call.store.askReply(request.id)
      let id = request.id.uuidString.lowercased()
      return Reply(
        text: "Asked \"\(asked.name)\" (request \(id)). Read its answer: cuepad ask --reply \(id) --wait <seconds>\n", json: AskOutput.fields.json(asked))
    }
    return Self.reply(try await call.answer(to: request.id, waiting: wait))
  }

  private static func reply(_ answer: AskReply) -> Reply {
    let id = answer.request.uuidString.lowercased()
    let more = answer.isSettled ? "" : "Read again: cuepad ask --reply \(id) --wait <seconds>\n"
    let said = answer.reply.isEmpty ? "" : answer.reply + "\n"
    return Reply(text: "\"\(answer.name)\" (request \(id)): \(answer.standing)\n" + said + more, json: AskOutput.fields.json(answer))
  }
}

extension AskReply {
  var standing: String {
    switch stage {
    case .sending: "not delivered yet"
    case .notDelivered: "not delivered: \(detail ?? "")"
    case .working: "still working on it"
    case .answerPending: "stopped, but its answer isn't read in yet; read it again shortly"
    case .waitingForUser: "stopped to ask its user: \(detail ?? "")"
    case .answered: "answered"
    case .noAnswer: "the turn ended without an answer"
    case .failed: "the turn failed: \(detail ?? "")"
    case .interrupted: "the turn was stopped"
    case .ended: "the session ended"
    }
  }
}

extension Call {
  fileprivate func answer(to id: UUID, waiting seconds: Int?) async throws -> AskReply {
    guard let seconds else { return try await store.askReply(id) }
    return try await store.awaitAskReply(id, upTo: seconds)
  }

  /// 被问的会话：会话 id（或前缀、标题），或任务（它在做的那一步的会话）。
  fileprivate func session(asked ref: String) async throws -> String {
    if try await store.sessionState(ref) != nil { return ref }
    if let task = try? await task(ref) {
      do { return try await store.leafSession(try await store.workingLeaf(of: task.id).id) } catch {
        throw CLIError.invalid("task \(task.id.shortID) has no session to ask yet")
      }
    }
    let sessions = try await store.sessions(matching: ref)
    guard sessions.count <= 1 else {
      throw CLIError(kind: .ambiguous, message: "\"\(ref)\" matches \(sessions.count) sessions; give the session id:\n"
        + sessions.map { "  \($0.sessionID)  \($0.title)" }.joined(separator: "\n"))
    }
    guard let session = sessions.first else { throw CLIError.notFound("no task or session \(ref) (see cuepad task list)") }
    return session.sessionID
  }
}
#endif
