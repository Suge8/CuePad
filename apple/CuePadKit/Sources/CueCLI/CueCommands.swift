import CueStore
import Foundation

extension Command {
  private static let channel = """
    Sessions don't talk to each other. Cue is the user's assistant: it sees every session and task, finds the right one and talks to it for you, so the user doesn't have to carry messages between sessions.
    Say which session or task you mean if you know it (cuepad task list shows them), what you need from it and why. Cue sees your last few turns, not your whole conversation, and nothing you don't tell it reaches the other session. When you pass on what the user said, quote them.
    At most \(CueStore.heardLimit) characters: put details in a file and give its path. The session is the one whose agent runs this command.
    """

  static let cue: [Command] = [
    Command(
      path: ["cue", "ask"], summary: "ask Cue for something you need from another session before you can go on: wait for its merge, have it change or check something, find out who did what",
      arguments: "<text…>",
      notes: """
        \(channel)
        Cue takes it up when your turn ends, together with your reply, and its answer comes into this session as a message. So first do whatever doesn't depend on it, then ask and end your turn: don't wait, poll or sleep. While Cue is there, it is told that you stopped, not the user (the output says when it isn't); what you need the user to decide still goes in your reply.
        \(Schema.cueOutput)
        """,
      preapproved: true
    ) { call in try await tell(call, asking: true) },
    Command(
      path: ["cue", "tell"], summary: "tell Cue something to pass on or to know, with no answer needed: what another session is waiting for is done, the user wants something passed on, the answer to what Cue asked you",
      arguments: "<text…>",
      notes: """
        \(channel)
        Cue sees it at once. Use cuepad cue ask when you need an answer.
        \(Schema.cueOutput)
        """,
      preapproved: true
    ) { call in try await tell(call, asking: false) },
  ]

  private static func tell(_ call: Call, asking: Bool) async throws -> Reply {
    let text = call.args.positionals.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw CLIError.usage("needs what you want to \(asking ? "ask" : "tell") Cue") }
    let session = try agentSession(call, "cue runs only from a command the agent executes: Cue answers into that session")
    let shift = try await call.store.tellCue(text, from: session, asking: asking)
    let next = asking ? " It takes this up when your turn ends, and its answer will come here as a message: finish what doesn't depend on it, then end your turn." : ""
    let late = shift == .on ? "" : " Cue can't act right now and will see this when it's back. If it can't wait, say so to the user in your reply."
    return Reply(text: "Cue has it.\(next)\(late)\n", json: ["session": session, "cue": shift.rawValue])
  }
}

extension Schema {
  fileprivate static let cueOutput = "Output (--json): {session, cue}; cue is on, asleep (the Mac it runs on is asleep or off) or down (it can't start)."
}
