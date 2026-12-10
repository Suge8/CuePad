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
    case CueStoreError.previewUnreadable, CueStoreError.previewTooLarge, CueStoreError.previewUnsupported, CueStoreError.previewTitle:
      self = .invalid(error.localizedDescription)
    default:
      self = CLIError(kind: .store, message: "\(error)")
    }
  }
}
