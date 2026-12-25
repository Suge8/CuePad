#if os(macOS)
import CueStore
import Foundation
import Synchronization
import Testing

@testable import CueCLI

@Suite struct PreviewCommandTests {
  private func page(_ sb: Fixture, _ name: String = "demo.html", _ text: String = "<h1>登录页</h1>") throws -> String {
    let url = sb.directory.appending(path: name)
    try Data(text.utf8).write(to: url)
    return url.path
  }

  @Test func showStoresTheFilesTogetherForTheSessionFromTheEnvironmentAndReportsEach() async throws {
    let sb = try Fixture()
    // .ts 是 TypeScript（系统认作视频流）：按文本发
    let files = [try page(sb, "demo.html", "<link rel=\"stylesheet\" href=\"a.css\">"), try page(sb, "beep.m4a", "m4a"), try page(sb, "notes.docx", "docx"), try page(sb, "app.ts", "let a = 1")]
    let titles = ["登录页：首屏", "提示音", "需求文稿", "入口"]
    let reply = try array(try await sb.jsonValue(["show"] + files + titles.flatMap { ["--title", $0] }, environment: ["PI_SESSION_ID": "s1"]))

    let stored = try await sb.store.previews(of: "s1")
    #expect(stored.map(\.name) == ["demo.html", "beep.m4a", "notes.docx", "app.ts"] && Set(stored.map(\.createdAt)).count == 1)
    #expect(reply.map { $0.string("id") } == stored.map { $0.id.uuidString.lowercased() })
    #expect(reply.map { $0.string("kind") } == ["web", "audio", "document", "text"] && reply.allSatisfy { $0.string("session") == "s1" })
    #expect(reply.map { $0.string("title") } == titles && stored.map(\.title) == titles)
    #expect(reply[0]["bytes"] as? Int == "<link rel=\"stylesheet\" href=\"a.css\">".utf8.count && reply[0]["outsideReferences"] as? [String] == ["a.css"])
  }

  @Test func withoutASessionInTheEnvironmentItRefusesAndSaysWhy() async throws {
    let sb = try Fixture()
    let result = await sb.run("show", try page(sb))
    #expect(result.code != 0 && result.err.contains("PI_SESSION_ID"))
    let blank = await sb.run("show", try page(sb), environment: ["PI_SESSION_ID": ""])
    #expect(blank.code != 0 && blank.err.contains("PI_SESSION_ID"))
    #expect(try await sb.store.previews(of: "").isEmpty)
  }

  @Test func showRefusesWhatCannotBePreviewedWithAReasonAndExitCode() async throws {
    let sb = try Fixture()
    let env = ["PI_SESSION_ID": "s1"]
    let untitled = await sb.run("show", try page(sb), try page(sb, "b.html"), "--title", "登录页", environment: env)
    #expect(untitled.code != 0 && untitled.err.contains("--title"))
    let repeated = await sb.run("show", try page(sb), try page(sb, "b.html"), "--title", "登录页", "--title", "登录页", environment: env)
    #expect(repeated.code != 0 && repeated.err.contains("each different"))
    let missing = await sb.run("show", sb.directory.appending(path: "nope.html").path, "--title", "x", environment: env)
    #expect(missing.code != 0 && missing.err.contains("nope.html"))
    let archive = await sb.run("show", try page(sb, "a.zip", "zip"), "--title", "x", environment: env)
    #expect(archive.code != 0 && archive.err.contains("zip"))
    let compressed = await sb.run("show", try page(sb, "a.svgz", "svgz"), "--title", "x", environment: env)
    #expect(compressed.code != 0 && compressed.err.contains(".svgz") && !compressed.err.contains(", svgz"))
    #expect(try await sb.store.previews(of: "s1").isEmpty)
  }

  @Test func liveWithoutCuePadOpenOnThisLibraryFailsAndHandsNothingOver() async throws {
    let sb = try Fixture()
    let result = await sb.run("live", "5173", environment: ["PI_SESSION_ID": "s1"])
    #expect(result.code == 1 && result.err.contains("CuePad isn't open") && result.out.isEmpty)
  }

  /// 网页引擎读成公网地址的数字写法（十进制、十六进制、八进制、省略段）、没有点的主机名（经搜索域、顶级域能解析到公网）都不算本机
  @Test(arguments: [
    "https://example.com", "http://8.8.8.8:3000", "github.com/login", "https://16843009/", "https://0x01010101/", "http://134744072/", "http://0x08080808/",
    "http://010.8.8.8/", "http://1.1/", "http://evilhost/", "devbox:8000", "http://localhost@8.8.8.8/", "http://[::ffff:8.8.8.8]/", "http://[64:ff9b::808:808]/",
    "http://08.0.0.1/", "http://4294967296/", "http://100.128.0.1/", "http://100.63.255.255/", "http://myhost.lan/", "http://router.home.arpa/",
  ])
  func liveRefusesAnAddressOffThisMac(address: String) async throws {
    let sb = try Fixture()
    let (server, received) = try listen(sb)
    defer { withExtendedLifetime(server) {} }
    let result = await sb.run("live", address, environment: ["PI_SESSION_ID": "s1"])
    #expect(result.code == 2 && result.err.contains("isn't a local address") && result.err.contains("use its IP address or its .local name"))
    #expect(received.all.isEmpty)
  }

  @Test(arguments: [
    "localhost:3000", "192.168.1.20:5173", "myapp.local:8080", "http://[::1]:3000", "http://2130706433:3000", "http://0x7f000001/", "http://0177.0.0.1/",
    "http://127.1/", "http://0300.0250.1.20/", "http://user@127.0.0.1:8080/", "http://[::ffff:192.168.1.20]/", "localhost.:3000", "http://myapp.local./",
    "http://100.64.0.1:8080/", "100.101.102.103:5173",
  ])
  func liveTakesTheLocalAddressesOfThisMac(address: String) async throws {
    let sb = try Fixture()
    let url = try #require(LiveAddress.url(from: address))
    let (server, received) = try listen(sb, answer: .done("The preview slid open. ", .init(url: url.absoluteString)))
    defer { withExtendedLifetime(server) {} }
    let result = await sb.run("live", address, environment: ["PI_SESSION_ID": "s1"])
    #expect(result.code == 0 && result.out.hasPrefix("The preview slid open. "), "\(result.err)")
    #expect(received.all == [LiveChannel.Request(session: "s1", op: .open(url))])
  }

  @Test func liveActionsWithoutCuePadOpenFailAndAskForIt() async throws {
    let sb = try Fixture()
    let result = await sb.run("live", "snapshot", environment: ["PI_SESSION_ID": "s1"])
    #expect(result.code == 1 && result.err.contains("CuePad isn't open") && result.out.isEmpty)
  }

  private final class Received: Sendable {
    private let box = Mutex<[LiveChannel.Request]>([])
    func add(_ request: LiveChannel.Request) { box.withLock { $0.append(request) } }
    var all: [LiveChannel.Request] { box.withLock { $0 } }
  }

  private func listen(_ sb: Fixture, answer: LiveChannel.Reply = .done("Clicked button \"登录\"")) throws -> (server: LiveChannel.Server, received: Received) {
    let received = Received()
    let server = try LiveChannel.Server(path: LiveChannel.socketPath(databasePath: sb.store.databasePath), store: sb.store) { request in
      received.add(request)
      return answer
    }
    return (server, received)
  }

  @Test func liveActionGoesToTheAppAsTheSessionInTheEnvironment() async throws {
    let sb = try Fixture()
    let (server, received) = try listen(sb)
    defer { withExtendedLifetime(server) {} }

    let result = await sb.run("live", "click", "a5", environment: ["CUEPAD_SESSION_ID": "s1"])
    #expect(result.code == 0 && result.out == "Clicked button \"登录\"\n")
    #expect(received.all == [LiveChannel.Request(session: "s1", op: .click(ref: "a5"))])

    let nobody = await sb.run("live", "click", "a5")
    #expect(nobody.code != 0 && nobody.err.contains("CUEPAD_SESSION_ID"))
    #expect(received.all.count == 1)
  }

  /// 文件只在命令行的进程里读写：截图 App 把 PNG 交回来、命令行写盘，要交的文件命令行读出内容交过去，请求里没有路径
  /// （沙箱里的 Agent 借不到 App 的权限往沙箱外写、从沙箱外读）。
  @Test func liveFilesAreReadAndWrittenByTheCommandItselfNotByPath() async throws {
    let sb = try Fixture()
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 7])
    let (server, received) = try listen(sb, answer: .done("710×848, 166 KB", .init(width: 710, height: 848, bytes: png.count), file: png))
    defer { withExtendedLifetime(server) {} }
    let work = sb.directory.appending(path: "work", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    try Data("头像".utf8).write(to: work.appending(path: "avatar.png"))

    let shot = await sb.run("live", "screenshot", "--out", "page.png", cwd: work.path, environment: ["CUEPAD_SESSION_ID": "s1"])
    #expect(shot.code == 0 && shot.out.hasSuffix("/work/page.png (710×848, 166 KB)\n"), "\(shot.out)\(shot.err)")
    #expect(try Data(contentsOf: work.appending(path: "page.png")) == png)

    let sent = await sb.run("live", "upload", "a3", "avatar.png", cwd: work.path, environment: ["CUEPAD_SESSION_ID": "s1"])
    #expect(sent.code == 0, "\(sent.err)")
    let missing = await sb.run("live", "upload", "a3", "nope.png", cwd: work.path, environment: ["CUEPAD_SESSION_ID": "s1"])
    #expect(missing.code != 0 && missing.err.contains("can't read ") && missing.err.contains("/work/nope.png"))
    #expect(received.all == [
      LiveChannel.Request(session: "s1", op: .screenshot()),
      LiveChannel.Request(session: "s1", op: .upload(ref: "a3", files: [.init(name: "avatar.png", data: Data("头像".utf8))])),
    ])
  }

  /// 库里登记一条会话（工作目录、承载它的 Agent 进程）
  private func register(_ sb: Fixture, _ session: String, in directory: URL, process: SessionProcess?) async throws {
    try await sb.store.upsertSession(IndexedSession(id: session, path: directory.appending(path: "\(session).jsonl").path, cwd: directory.path, lastActivityAt: .now), host: "mac")
    if let process { try RawDB(sb.url).exec("INSERT INTO piProcesses (sessionID, pid, startedAt) VALUES ('\(session)', \(process.pid), \(process.startedAt))") }
  }

  /// 命令行在测试进程里跑：它是父进程的后代，父进程当作承载会话的 Agent
  private func agent() throws -> SessionProcess { try #require(SessionProcess.running(pid: getppid())) }

  /// `live screenshot --out` 不问就跑，只写进这条会话在库里登记的工作目录与临时目录；会话目录只给挂在那条会话的 Agent 进程下面的命令。
  /// 不看进程在哪个目录跑：Agent 能给 shell 另指目录（OpenCode 的 workdir）。会话取自环境变量：换成库里另一条会话（它的 Agent 没在跑，通道不查来路）
  /// 也写不进那一条的目录。库里没有这条会话时只写临时目录；TMPDIR 挪不动临时目录（系统给的那个，不看环境）。
  /// 会话目录放在临时目录之外，才测得出它与临时目录各自放行了什么。
  @Test func screenshotSavesOnlyUnderTheCallersSessionDirectoryAndTheTemporaryOnes() async throws {
    let sb = try Fixture()
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 7])
    let (server, _) = try listen(sb, answer: .done("1×1", .init(width: 1, height: 1, bytes: png.count), file: png))
    defer { withExtendedLifetime(server) {} }
    let root = UserHome.directory.appending(path: "Library/Caches/cuepad-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    let work = root.appending(path: "work", directoryHint: .isDirectory), other = root.appending(path: "other", directoryHint: .isDirectory)
    let elsewhere = root.appending(path: "elsewhere", directoryHint: .isDirectory)
    for directory in [work, other, elsewhere] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    defer { try? FileManager.default.removeItem(at: root) }
    let victims = [elsewhere.appending(path: ".zshrc"), other.appending(path: "notes.md")]
    for victim in victims { try "ORIGINAL".write(to: victim, atomically: true, encoding: .utf8) }
    try await register(sb, "s1", in: work, process: agent())
    try await register(sb, "s2", in: other, process: nil)

    let refused = [
      await sb.run("live", "screenshot", "--out", ".zshrc", cwd: elsewhere.path, environment: ["CUEPAD_SESSION_ID": "s1"]),
      await sb.run("live", "screenshot", "--out", victims[0].path, cwd: work.path, environment: ["CUEPAD_SESSION_ID": "s1", "TMPDIR": elsewhere.path]),
      await sb.run("live", "screenshot", "--out", "page.png", cwd: work.path, environment: ["CUEPAD_SESSION_ID": "unknown"]),
      await sb.run("live", "screenshot", "--out", victims[1].path, cwd: work.path, environment: ["CUEPAD_SESSION_ID": "s2", "PI_SESSION_ID": "s1"]),
    ]
    for result in refused { #expect(result.code == 1 && result.err.contains("is outside the directories a screenshot can be saved to"), "\(result.err)") }
    for victim in victims { #expect(try String(contentsOf: victim, encoding: .utf8) == "ORIGINAL") }
    #expect(!FileManager.default.fileExists(atPath: work.appending(path: "page.png").path))

    let saved = await sb.run("live", "screenshot", "--out", work.appending(path: "page.png").path, cwd: elsewhere.path, environment: ["CUEPAD_SESSION_ID": "s1"])
    #expect(saved.code == 0, "\(saved.err)")
    #expect(try Data(contentsOf: work.appending(path: "page.png")) == png)
  }

  /// 会话目录里先摆好指向外面的链接、换着写法给 --out：外面那份文件都不变（认真打开的目录，在里面写好再换名）。
  @Test func screenshotOutCannotReachOutsideThroughLinksOrSpellings() async throws {
    let sb = try Fixture()
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 7])
    let (server, _) = try listen(sb, answer: .done("1×1", .init(width: 1, height: 1, bytes: png.count), file: png))
    defer { withExtendedLifetime(server) {} }
    let fm = FileManager.default
    let root = UserHome.directory.appending(path: "Library/Caches/cuepad-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    let work = root.appending(path: "work", directoryHint: .isDirectory), outside = root.appending(path: "outside", directoryHint: .isDirectory)
    for directory in [work, outside] { try fm.createDirectory(at: directory, withIntermediateDirectories: true) }
    defer { try? fm.removeItem(at: root) }
    try await register(sb, "s1", in: work, process: agent())
    let victim = outside.appending(path: "victim.txt")
    try fm.createSymbolicLink(at: work.appending(path: "linkdir"), withDestinationURL: outside)
    try fm.createSymbolicLink(at: work.appending(path: "linkfile.png"), withDestinationURL: victim)
    let cases: [[String]] = [
      ["--out", "linkdir/victim.txt"], ["--out", "linkfile.png"], ["--out", "hard.png"], ["--out", "../outside/victim.txt"],
      ["--out", victim.path], ["--out=\(victim.path)"], ["--out", "a.png", "--out", victim.path], ["--out", victim.path, "--out", "a.png"],
      ["--out", "new\nline.png"], ["--out", "linkdir/../x.png"],
    ]
    for args in cases {
      try "ORIGINAL".write(to: victim, atomically: false, encoding: .utf8)
      try? fm.removeItem(at: work.appending(path: "hard.png"))
      try fm.linkItem(at: victim, to: work.appending(path: "hard.png"))
      let result = await sb.call(["live", "screenshot"] + args, cwd: work.path, environment: ["CUEPAD_SESSION_ID": "s1"])
      #expect(try String(contentsOf: victim, encoding: .utf8) == "ORIGINAL", "\(args) → \(result.out)\(result.err)")
    }
  }

  @Test func liveActionFromOutsideTheSessionsAgentIsRefused() async throws {
    let sb = try Fixture()
    let (server, received) = try listen(sb)
    defer { withExtendedLifetime(server) {} }
    let stranger = Process()
    stranger.executableURL = URL(filePath: "/bin/sleep")
    stranger.arguments = ["60"]
    try stranger.run()
    defer { stranger.terminate() }
    let other = try #require(SessionProcess.running(pid: stranger.processIdentifier))
    let parent = try #require(SessionProcess.running(pid: getppid()))
    for (session, process) in [("theirs", other), ("mine", parent)] {
      try RawDB(sb.url).exec("INSERT INTO piProcesses (sessionID, pid, startedAt) VALUES ('\(session)', \(process.pid), \(process.startedAt))")
    }

    let refused = await sb.run("live", "snapshot", environment: ["CUEPAD_SESSION_ID": "theirs"])
    #expect(refused.code == 1 && refused.err.contains("act only on your own session's live preview"))
    #expect(received.all.isEmpty)

    let allowed = await sb.run("live", "snapshot", environment: ["CUEPAD_SESSION_ID": "mine"])
    #expect(allowed.code == 0)
    #expect(received.all.map(\.session) == ["mine"])
  }

  @Test(arguments: ["ftp://localhost:5173", "localhost:99999", "0"])
  func liveRefusesAnAddressThePreviewCannotOpen(address: String) async throws {
    let sb = try Fixture()
    let result = await sb.run("live", address, environment: ["PI_SESSION_ID": "s1"])
    #expect(result.code == 2 && result.err.contains("isn't a web address that can be opened"))
  }
}
#endif
