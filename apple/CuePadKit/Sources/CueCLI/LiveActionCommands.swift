#if os(macOS)
import CueStore
import Foundation

extension Command {
  static let liveActions: [Command] = [
    action(
      "snapshot", "read the page: visible content listed by accessibility role and name, with refs [ref=a5] on what can be acted on", arguments: "[ref]",
      options: [
        Opt("interactive", "only elements you can act on, one per line", short: "i"),
        Opt("find", "only lines containing this text, with their ancestors (case-insensitive)", value: "text"),
      ],
      notes: """
        With a ref, reads only that part. Output over 20 KB is cut, with a note at the end; on big pages start with -i or --find.
        A ref stays the same while its element stays on the page; an element the page re-renders gets its old ref back when its role and name are unique.
        iframe content follows the iframe's line, starting with the frame's origin; refs inside work as usual. Password fields show no value.
        """
    ) { call in
      guard call.args.positionals.count <= 1 else { throw CLIError.usage("at most one ref") }
      return .snapshot(ref: call.args.positionals.first, interactive: call.args.has("interactive"), find: call.args.value("find"))
    },
    action(
      "click", "click an element", arguments: "<ref>",
      notes: """
        Clicks with a real mouse event (isTrusted is true in the page) without moving the user's pointer or taking focus. When the real event doesn't reach the page (e.g. an element in a cross-origin iframe can't be targeted), it falls back to a scripted click and says so in the reply.
        A covered, disabled, or zero-size element is an error and isn't clicked.
        """
    ) { call in
      try call.args.expect("ref")
      return .click(ref: call.args.positionals[0])
    },
    action(
      "fill", "replace a field's value with this text (works with controlled inputs like React's); a select picks by value or label", arguments: "<ref> <text>",
      notes: "To clear: fill <ref> ''. Checkboxes, radio buttons, and buttons aren't fields; use click. Password fields report only a character count."
    ) { call in
      try call.args.expect("ref", "text")
      return .fill(ref: call.args.positionals[0], text: call.args.positionals[1])
    },
    action(
      "press", "press a key: Enter, Tab, Escape, Backspace, an arrow key (ArrowDown, etc.), or a single character; with a ref, focus it first", arguments: "<key> [ref]",
      notes: """
        Keys are scripted (isTrusted is false in the page): the page's own keydown handlers receive them as usual, and CuePad performs the browser defaults itself: Enter in a field submits the form, Enter on a button or link clicks it, Tab moves to the next focusable element, single characters and Backspace edit the field.
        Not possible: native keys like shortcuts and input methods, hover (CSS :hover), drag.
        """
    ) { call in
      guard (1...2).contains(call.args.positionals.count) else { throw CLIError.usage("needs <key> [ref]") }
      return .press(key: call.args.positionals[0], ref: call.args.positionals.dropFirst().first)
    },
    action(
      "wait", "wait for text, a selector, or a URL fragment to appear: returns when it does, fails on timeout",
      options: [
        Opt("text", "wait for this text (inside iframes too)", value: "text"), Opt("selector", "wait for a visible element matching this CSS selector", value: "selector"),
        Opt("url", "wait for the page URL to contain this", value: "fragment"), Opt("timeout", "seconds to wait, default 10, at most 120", value: "seconds"),
      ]
    ) { call in
      try call.args.expect()
      let given: [LiveChannel.Awaited] = [
        call.args.value("text").map { .text($0) }, call.args.value("selector").map { .selector($0) }, call.args.value("url").map { .url($0) },
      ].compactMap(\.self)
      guard given.count == 1 else { throw CLIError.usage("give exactly one of --text, --selector, --url") }
      var timeout = 10.0
      if let text = call.args.value("timeout") {
        guard let seconds = Double(text), seconds > 0, seconds <= 120 else { throw CLIError.usage("--timeout needs seconds between 0 and 120, got \"\(text)\"") }
        timeout = seconds
      }
      return .wait(given[0], timeout: timeout)
    },
    action(
      "screenshot", "save the page as it looks now to a PNG (with a ref, only that element)", arguments: "[ref]",
      options: [Opt("out", "save to this path (relative to the current directory); default is a temporary directory", value: "path")],
      notes: "The reply gives the path and size; open it with your image-reading tool. CuePad's highlights aren't in the image. This command writes the file itself: in a sandbox, --out must be somewhere you can write.",
      saves: { call in
        call.args.value("out").map { URL(filePath: $0, relativeTo: URL(filePath: call.directory, directoryHint: .isDirectory)).standardizedFileURL }
          ?? URL.temporaryDirectory.appending(path: "cuepad-live-\(Int(Date().timeIntervalSince1970 * 1000)).png")
      }
    ) { call in
      guard call.args.positionals.count <= 1 else { throw CLIError.usage("at most one ref") }
      return .screenshot(ref: call.args.positionals.first)
    },
    action(
      "console", "the page's console errors and warnings, uncaught exceptions, failed requests, and dialogs: by default only what's new since the last read",
      options: [Opt("all", "everything since the page loaded, log and info included (last 200)")]
    ) { call in
      try call.args.expect()
      return .console(all: call.args.has("all"))
    },
    action(
      "upload", "give files to a file input (input type=file, marked [file] in the snapshot)", arguments: "<ref> <file…>",
      notes: "Paths are relative to the current directory; this command reads the files and hands them to the page, at most \(LiveChannel.uploadLimit / 1_000_000) MB in total."
    ) { call in
      guard call.args.positionals.count >= 2 else { throw CLIError.usage("needs <ref> <file…>") }
      let directory = URL(filePath: call.directory, directoryHint: .isDirectory)
      let files = try call.args.positionals.dropFirst().map { path in
        let url = URL(filePath: path, relativeTo: directory).standardizedFileURL
        guard let data = try? Data(contentsOf: url) else { throw CLIError.invalid("can't read \(url.path)") }
        return LiveChannel.Upload(name: url.lastPathComponent, data: data)
      }
      guard files.reduce(0, { $0 + $1.data.count }) <= LiveChannel.uploadLimit else {
        throw CLIError.invalid("files total over \(LiveChannel.uploadLimit / 1_000_000) MB; not sent")
      }
      return .upload(ref: call.args.positionals[0], files: files)
    },
    action(
      "eval", "run a JavaScript function body in the page: await works, and the returned value comes back as JSON (cut at 8 KB); reads stdin when no code is given", arguments: "[code]",
      notes: "Runs in the page's own context, with access to its globals and localStorage. Use click and fill for what they can do."
    ) { call in
      guard call.args.positionals.count <= 1 else { throw CLIError.usage("give the code as one (quoted) argument, or on stdin") }
      guard let code = call.args.positionals.first ?? call.stdin(), !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw CLIError.usage("give [code] or pipe it on stdin")
      }
      return .eval(code: code)
    },
  ]

  private static func action(
    _ name: String, _ summary: String, arguments: String = "", options: [Opt] = [], notes: String = "",
    saves: (@Sendable (Call) -> URL)? = nil, _ build: @escaping @Sendable (Call) throws -> LiveChannel.Op
  ) -> Command {
    Command(path: ["live", name], summary: summary, arguments: arguments, options: options, notes: notes) { call in
      let session = try agentSession(call, "live \(name) runs only from a command the agent executes; it acts on that session's live preview")
      let reply = try askLive(call, LiveChannel.Request(session: session, op: try build(call)), name: "live \(name)")
      if reply.failed { throw CLIError.invalid(reply.text) }
      var text = reply.text, saved: String?
      if let file = reply.file, let saves {
        let url = saves(call)
        do { try file.write(to: url) } catch { throw CLIError.invalid("can't save to \(url.path): \(error.localizedDescription)") }
        saved = url.path
        text = "saved to \(url.path) (\(reply.text))"
      }
      var json: JSONObject = ["text": text]
      if let info = reply.info {
        let fields: [(String, (any Sendable)?)] = [
          ("url", info.url), ("title", info.title), ("path", saved), ("width", info.width), ("height", info.height), ("bytes", info.bytes),
        ]
        for case let (key, value?) in fields { json[key] = value }
      }
      return Reply(text: text.hasSuffix("\n") ? text : text + "\n", json: json)
    }
  }
}
#endif
