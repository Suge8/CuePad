import CueStore
import Foundation

struct CLIError: Error {
  enum Kind: String {
    case usage, notFound = "not_found", ambiguous, changed, invalid, noLibrary = "no_library", readOnly = "read_only", store
  }

  let kind: Kind
  let message: String

  var exitCode: Int32 { kind == .usage ? 2 : 1 }

  static func usage(_ message: String) -> CLIError { CLIError(kind: .usage, message: message) }
  static func notFound(_ message: String) -> CLIError { CLIError(kind: .notFound, message: message) }
  static func invalid(_ message: String) -> CLIError { CLIError(kind: .invalid, message: message) }
  static func changed(_ card: Card) -> CLIError {
    CLIError(kind: .changed, message: "not written: the text isn't the version you last read (the user or another session changed it, or you haven't read it). Current text, now counted as read; make your change on it and run this again:\n\n\(card.body)")
  }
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
    case CueStoreError.onlyIdeasInFolders:
      self = .invalid("only ideas go into folders, not tasks or other folders")
    case CueStoreError.blankFolderName:
      self = .invalid("a folder needs a name")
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
    case let refusal as CallRefusal:
      self = .invalid(Self.message(refusal))
    case let refusal as TellRefusal:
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

  private static func message(_ refusal: TellRefusal) -> String {
    switch refusal {
    case .off: "Cue is off, so nobody can pass this on; not sent. Tell the user in your reply"
    case .unknownSession: "this session isn't open in CuePad, so Cue couldn't answer it; not sent. Tell the user in your reply"
    case .helping: "another session called you in, so your answer goes to it; not sent. Say what you need in your answer, and that session asks Cue"
    case .tooLong(let limit): "over \(limit) characters; not sent. Say it in a few sentences, put the details in a file and give its path"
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
