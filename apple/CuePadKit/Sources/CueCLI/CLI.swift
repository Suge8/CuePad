import CueAgent
import CueStore
import Foundation

struct CLIResult {
  var code: Int32
  var out: String
  var err: String
}

typealias StdinReader = @Sendable () -> String?

enum CLI {
  private enum Route {
    case help(String)
    case command(Command, [String])
  }

  static func run(
    _ arguments: [String], environment: [String: String], directory: String, stdin: @escaping StdinReader
  ) async -> CLIResult {
    var hint = "cuepad --help"
    var json = arguments.contains("--json")
    do {
      if arguments.first == "mcp" {
        let wait = arguments.count == 3 && arguments[1] == "--wait" ? TimeInterval(arguments[2]) : nil
        let dream = arguments == ["mcp", "--dream"]
        guard arguments.count == 1 || wait != nil || dream else { throw CLIError.usage("usage: cuepad mcp [--wait <seconds> | --dream]") }
        let server = CueMCPServer(store: try openStore(environment: environment), wait: wait ?? Speech.cueWait, toolset: dream ? .dream : .cue)
        try await server.serve(FileHandle.standardInput.bytes.lines) { line in
          try FileHandle.standardOutput.write(contentsOf: Data((line + "\n").utf8))
        }
        return CLIResult(code: 0, out: "", err: "")
      }
      switch try route(arguments) {
      case .help(let text):
        return CLIResult(code: 0, out: text + "\n", err: "")
      case .command(let command, let rest):
        hint = "cuepad \(command.name) --help"
        let args = try Arguments(rest, options: command.options)
        json = args.json
        if args.help { return CLIResult(code: 0, out: Help.command(command), err: "") }
        let call = Call(args: args, store: try openStore(environment: environment), environment: environment, directory: directory, stdin: stdin)
        return CLIResult(code: 0, out: try render(await command.run(call), json: json), err: "")
      }
    } catch {
      return failure(CLIError(error), json: json, hint: hint)
    }
  }

  private static func openStore(environment: [String: String]) throws -> CueStore {
    let location: LibraryLocation
    location = try .resolve(environment: environment)
    guard location.isIsolated || FileManager.default.fileExists(atPath: location.databaseURL.path) else {
      throw CLIError(
        kind: .noLibrary,
        message: "no CuePad library at \(location.databaseURL.path): open CuePad.app once first, or point \(LibraryLocation.environmentKey) at an isolated directory")
    }
    do { return try CueStore(location: location, host: environment[CueStore.hostEnvironmentKey]) } catch {
      throw CLIError(kind: .store, message: "can't open the library at \(location.databaseURL.path): \(error)")
    }
  }

  private static func route(_ tokens: [String]) throws -> Route {
    guard let first = tokens.first, !["--help", "-h", "help"].contains(first) else { return .help(Help.root) }
    if tokens.count > 1, let verb = Command.all.first(where: { $0.path == [first, tokens[1]] }) {
      return .command(verb, Array(tokens.dropFirst(2)))
    }
    if let single = Command.all.first(where: { $0.path == [first] }) {
      return .command(single, Array(tokens.dropFirst()))
    }
    let verbs = Command.all.filter { $0.path.count == 2 && $0.path[0] == first }
    guard !verbs.isEmpty else { throw CLIError.usage("unknown command \"\(first)\"; available: \(Command.nouns.joined(separator: " / "))") }
    guard tokens.count > 1, !tokens[1].hasPrefix("-") else { return .help(Help.group(first, verbs)) }
    guard let verb = verbs.first(where: { $0.path[1] == tokens[1] }) else {
      let known = verbs.map { $0.path[1] }.joined(separator: " / ")
      throw CLIError.usage("unknown command \"\(first) \(tokens[1])\"; available: \(known)")
    }
    return .command(verb, Array(tokens.dropFirst(2)))
  }

  private static func render(_ reply: Reply, json: Bool) throws -> String {
    guard json else { return reply.text }
    let data = try JSONSerialization.data(withJSONObject: reply.json, options: [.sortedKeys, .withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self) + "\n"
  }

  private static func failure(_ error: CLIError, json: Bool, hint: String) -> CLIResult {
    let text: String
    if json {
      let body: JSONObject = ["error": ["code": error.kind.rawValue, "message": error.message] as JSONObject]
      let data = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
      text = String(decoding: data, as: UTF8.self)
    } else {
      text = "cuepad: \(error.message)" + (error.kind == .usage ? "\nsee: \(hint)" : "")
    }
    return CLIResult(code: error.exitCode, out: "", err: text + "\n")
  }
}
