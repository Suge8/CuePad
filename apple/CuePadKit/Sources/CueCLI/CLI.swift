import CueAgent
import CueStore
import Foundation

struct CLIResult {
  var code: Int32
  var out: String
  var err: String
}

typealias StdinReader = @Sendable () -> String?

public enum CLI {
  /// `cuepad` 进程的入口
  public static func main() async -> Never {
    let arguments = Array(CommandLine.arguments.dropFirst())
    #if os(macOS)
    if arguments.first == SimServe.entry { await SimServe.run(Array(arguments.dropFirst())) }
    #endif
    let result = await run(
      arguments,
      environment: ProcessInfo.processInfo.environment,
      directory: FileManager.default.currentDirectoryPath,
      stdin: {
        guard isatty(STDIN_FILENO) == 0 else { return nil }
        return String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
      })
    emit(Data(result.out.utf8), to: .standardOutput)
    emit(Data(result.err.utf8), to: .standardError)
    exit(result.code)
  }

  /// 输出写进调用方的管道：调用方先退了（Agent 关掉钩子、大脑退出）就写不进去，此时已无人可告，结果只剩退出码。
  /// 不用 `write(_: Data)`：它对断了的管道抛 ObjC 异常，整个进程崩掉并留下崩溃报告。
  private static func emit(_ data: Data, to handle: FileHandle) { try? handle.write(contentsOf: data) }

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

  /// cuepad 后面这几个词（shell 展开后的样子）运行的命令用不用用户批准：命令标了 `Command.preapproved` 的、只打印帮助的不用。
  /// 跑哪个命令看第一个词，它下面还有命令时再看第二个（`route`）；这几个词里有展开后是什么说不准的（`nil`）就要批准。
  /// 带 `--help` 的只打印那个命令的帮助（`run`）：要每个词都看得准，照它的参数读出来是这样才算。
  public static func preapproved(_ words: [String?]) -> Bool {
    let branches = Command.all.contains { $0.path.count == 2 && $0.path[0] == words.first }
    let head = words.prefix(branches ? 2 : 1)
    guard !head.contains(nil), let route = try? route(head.compactMap(\.self)) else { return false }
    switch route {
    case .help: return true
    case .command(let command, _):
      let rest = words.dropFirst(command.path.count)
      return command.preapproved || !rest.contains(nil) && (try? Arguments(rest.compactMap(\.self), options: command.options))?.help == true
    }
  }

  /// 各命令的词（`task list`、`live` …）与它用不用批准
  public static let verbs: [(path: [String], preapproved: Bool)] = Command.all.map { ($0.path, $0.preapproved) }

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
