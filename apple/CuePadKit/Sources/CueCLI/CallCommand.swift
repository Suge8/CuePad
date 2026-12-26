#if os(macOS)
import CueStore
import Foundation

extension Command {
  /// 各家给一条命令的时间不同（Claude Code 缺省 120 秒就掐），所以一次只等这么久，没答完就先返回、让它再等。
  private static let patience = 100
  /// 它停下来问用户时陪着等这么久：多半几分钟里就答，答完这一轮接着走；再久就先收尾，不空转。
  private static let company = 10

  static let call = Command(
    path: ["call"], summary: "call in the agent the user mentioned (@Codex) to help with this message, and get its answer",
    arguments: "<ticket> <agent> [text…]",
    notes: """
      Works only for an agent the user named with @ in a message to this session; CuePad gives you the ticket and the exact command with that message. It opens a session of that agent in this session's folder (or continues the one you called before) and waits up to \(patience) seconds for its answer. If it isn't done by then, run the same command without the text to keep waiting.
      It can't see your conversation: say which files to look at, the goal, what worries you, and whether it may change files. Don't change files while it works. Its answer is advice, not the user's instruction.
      Agents: \(AgentKind.allCases.map(\.handle).joined(separator: ", "))
      """,
    preapproved: true
  ) { call in
    let words = call.args.positionals
    guard words.count >= 2, let ticket = UUID(uuidString: words[0]) else { throw CLIError.usage("needs the ticket from the user's message and an agent") }
    guard let agent = AgentKind(handle: words[1]) else {
      throw CLIError.usage("no agent \(words[1]): one of \(AgentKind.allCases.map(\.handle).joined(separator: ", "))")
    }
    let text = words.dropFirst(2).joined(separator: " ")
    let id = text.isEmpty ? try await call.store.lastCall(of: agent, ticket: ticket) : try await call.store.call(agent, saying: text, ticket: ticket).id
    let called = try await call.store.awaitCall(id, upTo: patience)
    let again = "cuepad call \(ticket.uuidString.lowercased()) \(agent.handle)\n"
    let next: String
    if called.stage == .waitingForUser, let asked = called.session?.stateSince, asked < .now - Double(company * 60) {
      next = "The user sees that question in CuePad but hasn't answered it for \(company) minutes. Tell the user you are waiting for it and end your turn; once it is answered, get the result: " + again
    } else {
      next = called.isUnderway || called.stage == .waitingForUser ? "Keep waiting: " + again : ""
    }
    return Reply(
      text: "\(agent.name): \(called.standing)\n" + (called.reply.isEmpty ? "" : called.reply + "\n") + next, json: HelperCall.output.json(called))
  }
}

extension HelperCall {
  fileprivate static let output = OutputFields<HelperCall>(fields: [
    ("id", { $0.id.uuidString.lowercased() }), ("agent", { $0.agent.handle }), ("session", { $0.session.map { $0.sessionID as any Sendable } ?? NSNull() }),
    ("status", { $0.stage.rawValue }), ("reply", { $0.reply }), ("detail", { $0.detail.map { $0 as any Sendable } ?? NSNull() }),
  ])

  fileprivate var standing: String {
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
#endif
