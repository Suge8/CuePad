#if os(macOS)
import CueScreen
import CueStore
import Foundation
import Security

extension Command {
  static let liveApp = Command(
    path: ["live", "app"], summary: "launch a Mac app into a live preview: the user sees its window in CuePad and clicks it directly (on Mac, iPhone, or iPad)", arguments: "<app.app> [-- launch arguments…]",
    notes: """
      When to use: you're building a native Mac app (AppKit, SwiftUI, Catalyst), the debug build is ready, and the user should see and try it. This launches a fresh instance in the background (it doesn't take the foreground and its window stays off screen until the user clicks its Dock icon); its window is the page in the preview.
      After rebuilding, run this again: it quits the instance this session launched last time and starts the new one, and the user's preview reconnects on its own.
      The picture is the app's frontmost main window with its sheets, popovers, and menus; opening a new window (Settings) switches to it, and closing it switches back. Covered windows and windows on other desktops still show; minimized or hidden ones don't.
      What the user can do: click, drag, scroll, right-click, type (with their own input method), and use shortcuts; on a phone a tap clicks, a drag scrolls, press-and-drag drags, pinch zooms and pans, and tapping a field brings up the keyboard. Moving windows by the title bar, resizing by the edges, and hover effects don't work.
      To check it yourself, use the cuepad live verbs: snapshot lists the window's buttons, fields, and text from the app's accessibility tree (sheets, popovers, and open menus each as their own block); click, fill, press, wait --text, and screenshot work as usual.
      click really clicks the center of the element; fill replaces a field's text and the reply says if the app didn't take it; press without a ref goes to whatever has keyboard focus, and press PageDown|PageUp <ref> scrolls the area holding that element.
      Not in snapshots: custom-drawn controls without accessibility labels (add labels; VoiceOver users need them too); views that take clicks only through gestures have no refs (they're listed as text; marking them as buttons gives them refs, in SwiftUI accessibilityAddTraits(.isButton)); rows scrolled out of view (scroll to them first); a window under a sheet can't be clicked (reported as covered). eval, upload, and console are about web pages, not apps.
      What can't be launched: builds with Hardened Runtime (Xcode Debug builds have it off; release builds and installed apps have it on). For web-shell apps (Electron, Tauri), use cuepad live on their dev server instead.
      When the app must be launched by your own script (a debugger, a launch script with its environment): add DYLD_INSERT_LIBRARIES=\(AppServe.library) and CUEPAD_SCREEN_PORT=<port> to its environment, then run cuepad live <port> once it's up.
      \(Schema.output(LiveOutput.fields.description("Live"), "found is always false"))
      """
  ) { call in
    let session = try agentSession(call, "live app runs only from a command the agent executes; the preview opens next to that session")
    guard let path = call.args.positionals.first else { throw CLIError.usage("needs <app.app>") }
    let app = URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: call.directory, isDirectory: true)).standardizedFileURL
    guard let bundle = Bundle(url: app), let executable = bundle.executableURL else { throw CLIError.invalid("\"\(path)\" isn't a Mac app (.app)") }
    let name = app.deletingPathExtension().lastPathComponent
    guard FileManager.default.fileExists(atPath: AppServe.library) else {
      throw CLIError.invalid("can't show \"\(name)\" in a preview: this cuepad is a build without the screen capture library (\(AppServe.library) isn't there; it ships only inside CuePad.app). Run the cuepad inside an installed CuePad.app (CuePad.app/Contents/Helpers/cuepad) instead")
    }
    guard !AppServe.refusesLibraries(app) else {
      throw CLIError.invalid("\"\(name)\" has Hardened Runtime on (or is a system app), so the screen capture library can't load: use your own debug build (Xcode Debug has it off; in build scripts it's ENABLE_HARDENED_RUNTIME=NO)")
    }
    let (port, pid) = try await AppServe.launch(app, executable: executable, arguments: Array(call.args.positionals.dropFirst()), session: session)
    let url = URL(string: "http://localhost:\(port)")!
    let (opened, _) = try openLive(call, url, session: session, name: "live app")
    let text = "Launched \"\(name)\" (pid \(pid)). " + opened + "After rebuilding, run this again; this instance gets quit and replaced.\n"
    return Reply(text: text, json: LiveOutput.fields.json(LiveOutput(session: session, url: url.absoluteString, found: false)))
  }
}

enum AppServe {
  /// 取画面的库，起应用时注入进去（`DYLD_INSERT_LIBRARIES`）：在 CuePad.app 里挨着 cuepad（`Contents/Helpers` 旁边的 `Frameworks`）。
  /// 开发构建的 cuepad 旁边没有它：注入载不到，dyld 当场中止那个应用
  static let library = URL(fileURLWithPath: Bundle.main.executablePath ?? "").resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Frameworks/CueScreenHost.dylib").path

  /// 开了 Hardened Runtime 的进程里 dyld 不理 `DYLD_INSERT_LIBRARIES`，也不载别家签名的库（两项豁免都声明了的除外）；系统自带的应用一律不理。
  static func refusesLibraries(_ app: URL) -> Bool {
    var code: SecStaticCode?
    var copied: CFDictionary?
    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
          SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &copied) == errSecSuccess, let info = copied as? [CFString: Any] else { return false }
    let hardened = ((info[kSecCodeInfoFlags] as? NSNumber)?.uint32Value ?? 0) & SecCodeSignatureFlags.runtime.rawValue != 0
    let entitlements = info[kSecCodeInfoEntitlementsDict] as? [String: Any] ?? [:]
    let exempt = ["com.apple.security.cs.allow-dyld-environment-variables", "com.apple.security.cs.disable-library-validation"].allSatisfy { entitlements[$0] as? Bool == true }
    return hardened && !exempt || info[kSecCodeInfoPlatformIdentifier] as? Int ?? 0 != 0
  }

  static func launch(_ app: URL, executable: URL, arguments: [String], session: String) async throws -> (port: UInt16, pid: pid_t) {
    let name = app.deletingPathExtension().lastPathComponent
    let first = UInt16(48_000 + (session + app.path).utf8.reduce(0) { ($0 &* 31 &+ Int($1)) % 300 })
    func serving(_ port: UInt16) async -> pid_t? {
      let identity = (await ScreenServer.identity(port: port) ?? "").split(separator: " ", maxSplits: 1)
      guard identity.count == 2, identity[1] == session, let pid = pid_t(identity[0]) else { return nil }
      var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
      let length = proc_pidpath(pid, &path, UInt32(path.count))
      guard length > 0 else { return nil }
      return URL(fileURLWithPath: String(decoding: path[..<Int(length)], as: UTF8.self)).resolvingSymlinksInPath() == executable.resolvingSymlinksInPath() ? pid : nil
    }
    for port in first..<first + 8 {
      if let old = await serving(port) {
        kill(old, SIGTERM)
        for _ in 0..<50 where kill(old, 0) == 0 { try await Task.sleep(for: .milliseconds(100)) }
        guard kill(old, 0) != 0 else { throw CLIError.invalid("the \"\(name)\" launched last time (pid \(old)) won't quit: end it first, then run this again") }
      }
      guard free(port) else { continue }
      // 经 LaunchServices 起（同在访达里双击）：不是这条命令的子进程，命令结束、Agent 收掉它的进程组，应用都留着
      let open = Process()
      open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      open.arguments = ["-n", "-g", app.path, "--env", "DYLD_INSERT_LIBRARIES=\(library)", "--env", "CUEPAD_SCREEN_PORT=\(port)", "--env", "CUEPAD_SCREEN_OWNER=\(session)"]
        + (arguments.isEmpty ? [] : ["--args"] + arguments)
      let said = Pipe()
      open.standardError = said
      try open.run()
      let complaint = String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      open.waitUntilExit()
      guard open.terminationStatus == 0 else { throw CLIError.invalid("can't launch \"\(name)\": \(complaint)") }
      for _ in 0..<200 {
        try await Task.sleep(for: .milliseconds(100))
        if let pid = await serving(port) { return (port, pid) }
      }
      throw CLIError.invalid("\"\(name)\" launched, but its window didn't connect within 20 s: it may have quit right away, or isn't an AppKit app (a command-line tool or web shell)")
    }
    throw CLIError.invalid("can't start a preview for \"\(name)\": ports \(first)–\(first + 7) are all taken")
  }

  private static func free(_ port: UInt16) -> Bool {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(descriptor) }
    var reuse: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: port.bigEndian, sin_addr: in_addr(s_addr: INADDR_LOOPBACK.bigEndian), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
    return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
  }
}
#endif
