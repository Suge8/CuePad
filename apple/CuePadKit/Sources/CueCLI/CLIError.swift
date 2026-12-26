import CueStore
import Foundation

struct CLIError: Error {
  enum Kind: String {
    case usage, notFound = "not_found", ambiguous, invalid, noLibrary = "no_library", readOnly = "read_only", store
  }

  let kind: Kind
  let message: String

  var exitCode: Int32 { kind == .usage ? 2 : 1 }

  static func usage(_ message: String) -> CLIError { CLIError(kind: .usage, message: message) }
  static func notFound(_ message: String) -> CLIError { CLIError(kind: .notFound, message: message) }
  static func invalid(_ message: String) -> CLIError { CLIError(kind: .invalid, message: message) }
}

extension CLIError {
  init(_ error: any Error) {
    switch error {
    case let error as CLIError:
      self = error
    case CueStoreError.notFound:
      self = .notFound("not found or permanently deleted (move --after must name a card in the target project)")
    case CueStoreError.blankTaskContent:
      self = .invalid("task text can't be empty")
    case CueStoreError.invalidProject:
      self = .invalid("project doesn't exist or is in Trash (see cuepad project list)")
    case CueStoreError.notAConflictCopy:
      self = .invalid("not a conflict copy (see cuepad conflicts list for copy ids)")
    case CueStoreError.readOnlyLibrary:
      self = CLIError(kind: .readOnly, message: "the library is read-only: most likely the agent's sandbox blocks writes (e.g. Codex); rerun this command outside the sandbox")
    case LibraryLocationError.relativePath(let key, let value):
      self = .invalid("\(key) must be an absolute path, got \"\(value)\"")
    case LibraryLocationError.releasedLibrary(let key):
      self = .invalid("\(key) points at the release library, which local builds don't open: opening it would upgrade its schema, rewrite data, and sync it out. Use a copy to look at real data")
    case LibraryLocationError.appGroupUnavailable(let id):
      self = .invalid("can't access the shared container \(id)")
    case let rejection as PreviewRejection:
      self = .invalid(Self.message(rejection))
    case let refusal as AskRefusal:
      self = .invalid(Self.message(refusal))
    case let refusal as CallRefusal:
      self = .invalid(Self.message(refusal))
    default:
      self = CLIError(kind: .store, message: "\(error)")
    }
  }
}

extension CLIError {
  private static func message(_ refusal: CallRefusal) -> String {
    switch refusal {
    case .unknownTicket: "no message with this ticket: copy it exactly from the command CuePad gave you with the user's message; not called"
    case .helping: "you were called in to help yourself, so you can't call another agent; not called. Tell the user to ask for it in the session that called you"
    case .notMentioned(let agent): "the user didn't mention @\(agent.handle) in that message: only an agent the user names can be called; not called"
    case .notInstalled(let agent): "\(agent.name) isn't available on this Mac; not called. Tell the user"
    case .busy(let agent): "\(agent.name) is still on your last request: run this again without the text to wait for its answer; not sent"
    case .occupied(let agent): "\(agent.name) is on something else right now, probably talking with the user directly; not sent. Run the same command again in a minute"
    case .neverCalled(let agent): "you haven't called \(agent.name) with this ticket yet: add what you want it to do"
    }
  }

  private static func message(_ refusal: AskRefusal) -> String {
    switch refusal {
    case .notInSession(let session):
      "this command isn't running inside session \(session)'s agent (the session variable names it, the process doesn't): ask from a command that session's agent runs; not asked"
    case .sharedProcess(let agent):
      "\(agent)'s sessions share one process, so CuePad can't tell which session runs this command; asking and reading answers aren't supported for \(agent) yet"
    case .askingItself: "that is this session; ask another one"
    case .cueTurn: "Cue started this turn, not the user: only a turn the user started can ask another session; not asked"
    case .askedTurn(let by): "this turn answers a question from \"\(by)\": a session answering a peer can't ask on; answer it from what you have; not asked"
    case .unconfirmedTurn: "CuePad can't tell who started this turn: only a turn the user started can ask; not asked"
    case .alreadyAsked: "this turn has already asked once: one question per turn; read that answer with cuepad ask --reply, or tell the user"
    case .otherProject(let name): "\"\(name)\" is in another project: only sessions in this project can be asked"
    case .otherMac(let name):
      "\"\(name)\" runs on another Mac: only sessions on this Mac can be asked (CuePad there might be an older version that would hand your question over as the user's words); not asked"
    case .asleep(let name): "\"\(name)\" is asleep or about to sleep; not woken, not asked. Look at what it left (cuepad task list, cuepad search) instead"
    case .unconfirmed(let name): "can't confirm \"\(name)\"'s state (CuePad isn't running on this Mac, or the session reports a state this version doesn't know); not asked"
    case .busy(let name): "\"\(name)\" is working; not interrupted, not queued. Ask again once it's idle"
    case .asking(let name): "\"\(name)\" is waiting for its user's answer (your question would be taken as the answer); not asked"
    case .stopped(let name):
      "\"\(name)\" stopped on an error or was interrupted and its user hasn't moved on yet; your question would cover that up, not asked"
    case .talking(let name): "a message to \"\(name)\" is on its way or has just landed and its turn hasn't started; not queued. Ask again once it's idle"
    }
  }

  private static func message(_ rejection: PreviewRejection) -> String {
    switch rejection {
    case .unreadable(let path): "can't read this file (missing, not a file, or no permission): \(path)"
    case .tooLarge(let path, let bytes):
      "file is \((Double(bytes) / 1_000_000).formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en")))) MB, over the \(PreviewItem.maxBytes / 1_000_000) MB limit per file: \(path). Compress or trim it and send again"
    case .unsupported(let ext): "can't preview \(ext.isEmpty ? "files without an extension" : ".\(ext) files"); sendable: \(PreviewKind.supportedList)"
    case .title(let name, let problem): "the title for \(name) \(phrase(problem)). A title should \(PreviewItem.titleRule), e.g. “After: session list group headers”"
    }
  }

  private static func phrase(_ problem: PreviewRejection.TitleProblem) -> String {
    switch problem {
    case .blank: "is empty"
    case .multiline: "has more than one line"
    case .tooWide(let width): "is \(width) wide, over \(PreviewItem.titleLimit)"
    case .repeated: "repeats another title in the same send"
    }
  }
}
