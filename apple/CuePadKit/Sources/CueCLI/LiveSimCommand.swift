#if os(macOS)
import CueScreen
import CueStore
import Foundation

extension Command {
  static let liveSim = Command(
    path: ["live", "sim"], summary: "open a running iOS Simulator in a live preview: the user sees its screen in CuePad and taps it directly (on Mac, iPhone, or iPad)", arguments: "[device]",
    notes: """
      When to use: you're building an iOS app, it's installed and running in the Simulator, and the user should see and try it. The picture is live, so there's nothing to resend after rebuilding or reinstalling; when the Simulator shuts down the preview stops, so run this again after booting it.
      Device: a UDID or name (iPhone 17); without one, the booted device is used, and with several booted it's an error listing them.
      Then as with cuepad live: it opens next to this session, and a tall screen gets the phone-width layout. To see the screen yourself, use cuepad live screenshot; snapshot, click, and fill work on web elements, and this page is a single canvas, so they can't reach anything inside the Simulator.
      What the user can do: tap, drag, scroll (wheel and trackpad become finger drags), and swipe up from the bottom edge to go home; on a Mac, click the screen once and type on the keyboard; on a phone, use the Simulator's on-screen keyboard. Landscape shows sideways.
      Simulators use a lot of memory (several GB each); when this Mac runs short, simslim (github.com/MobAI-App/simslim) can stop system services the Simulator doesn't need. Keep what this app uses (push, iCloud, widgets, and the like); stopping is persistent, so ask the user first.
      \(Schema.output(LiveOutput.fields.description("Live"), "found is always false"))
      """,
    preapproved: true
  ) { call in
    let session = try agentSession(call, "live sim runs only from a command the agent executes; the preview opens next to that session")
    guard call.args.positionals.count <= 1 else { throw CLIError.usage("at most one device (got \(call.args.positionals.count))") }
    let booted = try SimScreen.booted()
    let listed = booted.map { "\($0.name) (\($0.udid))" }.joined(separator: ", ")
    let device: SimScreen.Device
    if let wanted = call.args.positionals.first {
      guard let match = booted.first(where: { $0.udid.caseInsensitiveCompare(wanted) == .orderedSame || $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) else {
        throw CLIError.invalid("no booted simulator named \"\(wanted)\". " + (booted.isEmpty ? "None is booted: boot one and install the app first" : "Booted: \(listed)"))
      }
      device = match
    } else {
      guard let only = booted.first else { throw CLIError.invalid("no booted simulator: boot one and install the app, then run cuepad live sim") }
      guard booted.count == 1 else { throw CLIError.invalid("\(booted.count) simulators are booted; pick one: cuepad live sim <UDID or name>. Booted: \(listed)") }
      device = only
    }
    let url = URL(string: "http://localhost:\(try await SimServe.ensure(device))")!
    let (opened, _) = try openLive(call, url, session: session, name: "live sim")
    let text = "Simulator \"\(device.name)\" screen: " + opened + "No need to resend after rebuilding or reinstalling.\n"
    return Reply(text: text, json: LiveOutput.fields.json(LiveOutput(session: session, url: url.absoluteString, found: false)))
  }
}

enum SimServe {
  static let entry = "__screen"

  static func ensure(_ device: SimScreen.Device) async throws -> UInt16 {
    let first = UInt16(47_600 + device.udid.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) % 300 })
    let log = FileManager.default.temporaryDirectory.appending(path: "cuepad-screen-\(UUID().uuidString).log")
    defer { try? FileManager.default.removeItem(at: log) }
    for port in first..<first + 8 {
      if await ScreenServer.identity(port: port) == device.udid { return port }
      let pid = try launch([entry, device.udid, String(port)], log: log)
      for _ in 0..<50 {
        try await Task.sleep(for: .milliseconds(100))
        if await ScreenServer.identity(port: port) == device.udid { return port }
        // 没起来只按它退出了算：系统框架往 stderr 写的诊断不算
        var status: Int32 = 0
        guard waitpid(pid, &status, WNOHANG) == pid else { continue }
        let said = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        guard said.contains(taken) else { throw CLIError.invalid("can't connect to the screen of simulator \"\(device.name)\": \(said.trimmingCharacters(in: .whitespacesAndNewlines))") }
        try await Task.sleep(for: .milliseconds(300))
        if await ScreenServer.identity(port: port) == device.udid { return port }
        break
      }
    }
    throw CLIError.invalid("can't connect to the screen of simulator \"\(device.name)\": the server didn't start (nothing listening on ports \(first)–\(first + 7))")
  }

  private static let taken = "port taken"

  /// 自成一个会话组、不接终端：起它的命令结束、Agent 收掉那条命令的进程组，它都留着。出错写进 `log`，它退出后 `ensure` 读了报给 Agent。
  private static func launch(_ arguments: [String], log: URL) throws -> pid_t {
    guard let executable = Bundle.main.executablePath else { throw CLIError.invalid("can't find cuepad's own path") }
    FileManager.default.createFile(atPath: log.path, contents: nil)
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_init(&attributes)
    defer {
      posix_spawn_file_actions_destroy(&actions)
      posix_spawnattr_destroy(&attributes)
    }
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, log.path, O_WRONLY | O_TRUNC, 0)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
    var argv = ([executable] + arguments).map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var pid: pid_t = 0
    let status = posix_spawn(&pid, executable, &actions, &attributes, &argv, environ)
    guard status == 0 else { throw CLIError.invalid("can't start the simulator screen server: \(String(cString: strerror(status)))") }
    return pid
  }

  static func run(_ arguments: [String]) async -> Never {
    func fail(_ message: String) -> Never {
      FileHandle.standardError.write(Data((message + "\n").utf8))
      exit(1)
    }
    guard arguments.count == 2, let port = UInt16(arguments[1]) else { fail("usage: cuepad \(entry) <UDID> <port>") }
    do {
      let screen = try SimScreen(udid: arguments[0])
      let server = try ScreenServer(source: screen, port: port, identity: screen.device.udid, page: ScreenPage.html(title: screen.device.name, kind: .touchscreen(tall: screen.tall)))
      do { try await server.start() } catch { fail("\(taken): \(error)") }
      let executable = Bundle.main.executablePath ?? ""
      let born = try? FileManager.default.attributesOfItem(atPath: executable)[.systemFileNumber] as? Int
      while screen.isBooted, (try? FileManager.default.attributesOfItem(atPath: executable)[.systemFileNumber] as? Int) == born {
        try? await Task.sleep(for: .seconds(2))
      }
      _ = server
      exit(0)
    } catch {
      fail("\(error)")
    }
  }
}
#endif
