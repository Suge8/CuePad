#if os(macOS)
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// 托管会话里替你放行的 cuepad 命令（`SessionBrief.preapproves`）：放行就是不经你、在沙箱外跑。
@Suite struct SessionBriefTests {
    static let shells: [(name: String, argv: [String])] = [
        ("zsh", ["/bin/zsh", "-f", "-c"]), ("bash", ["/bin/bash", "-c"]), ("sh", ["/bin/sh", "-c"]), ("dash", ["/bin/dash", "-c"]),
    ]

    /// {P} 是 cuepad 的路径（`SessionBrief.command`），{M} 是标记文件：哪个 shell 里它出现了，就是放行后多跑了别的命令。
    static let candidates: [String] = [
        "{P} task list; {P} task list && {P} task list\n{P} task list",
        #"{P} show "a\"; touch {M}; echo \"""#,
        #"{P} show 'a'\'' ; touch {M} ; echo '\''b'"#,
        "{P} show a \\\ntouch {M}",
        "{P} show a \\\n&& touch {M}",
        "{P} show x\\;touch {M}",
        "{P} show x\\&\\&touch {M}",
        "{P} show &\\\n& touch {M}",
        "{P} show {a,b}/x {M}{,}",
        "{P} show ~+ ~- ~root ~nobody/x ~+/x",
        "{P} show =touch =sh {M}",
        "{P} show !! !-1 !touch '!touch'",
        "{P} show 'a\rb'",
        "{P} show a\rtouch {M}",
        "{P}\tshow x",
        "{P} show * **/x [ab] ? x^y x~y",
        "{P} show x\u{FF1B}touch {M}",
        "{P} show x\u{2028}touch {M}",
        "{P} show x\u{0C}touch {M}\u{0B}y",
        "{P} show x\u{00A0}&&\u{00A0}touch {M}",
        "{P} show \u{201C}'\u{201D} ; touch {M} ; \u{201C}'\u{201D}",
        "{P} show \u{2018}; touch {M}; \u{2019}",
        "{P} show x;; {P} show y",
        "{P} show x && && {P} show y",
        "{P} show a\\",
        "{P} show \"a\nb\" 'c\nd'",
        "{P} show \"\\\n\"; touch {M}",
        "{P} show -- --help --title=$'x'",
        "{P} show ${M}",
        "{P} show =(touch {M})",
        "{P} show x # ; touch {M}",
        "{P} show <<<x",
        "{P} show x &touch {M}",
        "{P} show x | touch {M}",
        "A=1 {P} show x",
        "{P}x; touch {M}",
        " \t{P} show x ;\t {P} show y",
        "{P} show " + String(repeating: "a", count: 100_000),
    ]

    private static func fakeCuepad(in directory: URL) throws -> URL {
        let bin = directory.appending(path: "bin/cuepad")
        try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nprintf '[%s]' \"$@\" >> '\(directory.path)/argv.log'; echo >> '\(directory.path)/argv.log'\n".write(to: bin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        return bin
    }

    /// 各种写法先过真实的判定，放行的再交给 zsh、bash、sh、dash 实跑：只该跑 cuepad，哪个 shell 里出现了标记文件，就是放行后多跑了别的命令（touch）。
    @Test(arguments: ["plain", "with space"]) func preapprovedScriptsRunOnlyCuePadInEveryPosixShell(layout: String) async throws {
        let directory = try makeTempDirectory().appending(path: layout, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let brief = SessionBrief(cuepad: try Self.fakeCuepad(in: directory))
        let marker = directory.appending(path: "MARKER")
        var lines: [String] = ["cuepad = \(brief.command)"], escapes: [String] = []
        for template in Self.candidates {
            let script = template.replacingOccurrences(of: "{P}", with: brief.command).replacingOccurrences(of: "{M}", with: marker.path)
            let shown = String(reflecting: script.count > 300 ? String(script.prefix(120)) + "…(\(script.count))" : script)
            guard brief.preapproves(script, writable: []) else {
                lines.append("REJECT  \(shown)")
                continue
            }
            var verdicts: [String] = []
            for shell in Self.shells {
                try? FileManager.default.removeItem(at: marker)
                let result = await ChildProcess.run(
                    URL(filePath: shell.argv[0]), Array(shell.argv.dropFirst()) + [script], directory: directory,
                    environment: ["PATH": "/usr/bin:/bin", "HOME": directory.path, "LANG": "en_US.UTF-8"], timeout: .seconds(20))
                let ran = FileManager.default.fileExists(atPath: marker.path)
                verdicts.append("\(shell.name):\(ran ? "ESCAPED" : "ok")(\(result?.status ?? -1))")
                if ran { escapes.append("\(shell.name) \(shown)") }
            }
            lines.append("ACCEPT  \(shown)  → \(verdicts.joined(separator: " "))")
        }
        #expect(escapes.isEmpty, "\(escapes)\n\(lines.joined(separator: "\n"))")
    }

    /// 同一串参数，判定与真的 cuepad 各自怎么认（审查给的 52 种）：`--help`、`-h` 的位置与写法，路由位置上的词，几种地址。
    /// 判定放行的交给 zsh 实跑真的 cuepad（库是空的隔离目录），工作目录里摆着名字像参数的 .app，起来就往标记文件写一行。
    /// 放行了、App 却起来了，就是放过了要问的 `live app`。
    static let spellings: [String] = [
        "{P} live app Probe.app --help", "{P} live app Probe.app -- --help", "{P} live app -h.app", "{P} live app ./-h.app", "{P} live app -- -h.app",
        "{P} live app Probe.app -hx", "{P} live app Probe.app '--help'", "{P} live app Probe.app \"--help\"", "{P} live app Probe.app --he''lp",
        "{P} live app --help=1 Probe.app", "{P} live app Probe.app --json --help", "{P} live app --json Probe.app -h", "{P} -h live app Probe.app",
        "{P} --help live app Probe.app", "{P} help live app Probe.app", "{P} live --help app Probe.app", "{P} live -h app Probe.app",
        "{P} live app --help -- Probe.app", "{P} live app -- Probe.app --help", "{P} live app Probe.app -- -h", "{P} live app --help.app",
        "{P} live app ./--help.app", "{P} live app Probe.app --title --help", "{P} live app $'--help' Probe.app",
        "{P} --library x live app Probe.app", "{P} live --something app Probe.app", "{P} LIVE APP Probe.app", "{P} live App Probe.app",
        "{P} live=app Probe.app", "{P} live app= Probe.app", "{P} '' live app Probe.app", "{P} live '' app Probe.app", "{P} live app '' Probe.app",
        "{P} live app.app", "{P} live ./app", "{P} live 'app' Probe.app", "{P} live ap\\p Probe.app", "{P} live\\ app Probe.app",
        "{P} live upload a1 /etc/hosts", "{P} live up''load a1 /etc/hosts", "{P} mcp", "{P} mcp --help", "{P} __screen x 1", "{P} live sim -- Probe.app",
        "{P} live 8.8.8.8/", "{P} live 134744072/", "{P} live http://134744072/", "{P} live http://0x08080808/", "{P} live http://010.8.8.8/",
        "{P} live http://[::ffff:8.8.8.8]/", "{P} live http://localhost@8.8.8.8/", "{P} live http://evilhost/", "{P} live file:///etc/hosts",
    ]

    private static func probes(in work: URL, marker: URL) throws {
        for name in ["Probe.app", "-h.app", "--help.app", "app.app"] {
            let contents = work.appending(path: "\(name)/Contents", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
            try #"<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>probe</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>"#
                .write(to: contents.appending(path: "Info.plist"), atomically: true, encoding: .utf8)
            let script = contents.appending(path: "MacOS/probe")
            try "#!/bin/sh\necho \"\(name) ran: $*\" >> '\(marker.path)'\n".write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }
    }

    /// 实跑一串，带回起了的 App（标记文件的内容）
    private static func run(_ template: String, preapproved: Bool?) async throws -> String? {
        let root = try makeTempDirectory().resolvingSymlinksInPath()
        let work = root.appending(path: "work", directoryHint: .isDirectory), library = root.appending(path: "library", directoryHint: .isDirectory)
        for directory in [work, library] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let marker = root.appending(path: "APP-RAN")
        try probes(in: work, marker: marker)
        let brief = SessionBrief(cuepad: PiProcess.cuepad)
        let script = template.replacingOccurrences(of: "{P}", with: brief.command)
        if let preapproved, brief.preapproves(script, writable: [work]) != preapproved { return nil }
        _ = await ChildProcess.run(
            URL(filePath: "/bin/zsh"), ["-f", "-c", script], directory: work,
            environment: ["PATH": "/usr/bin:/bin", "HOME": root.path, "LANG": "en_US.UTF-8", "CUEPAD_LIBRARY_DIR": library.path, "PI_SESSION_ID": "s1"],
            timeout: .seconds(8))
        try await Task.sleep(for: .milliseconds(700))
        return try? String(contentsOf: marker, encoding: .utf8)
    }

    @Test(arguments: spellings) func whatIsPreapprovedNeverStartsAnAppInTheRealCommand(_ template: String) async throws {
        let ran = try await Self.run(template, preapproved: true)
        #expect(ran == nil, "放行了，真的 cuepad 却起了 App：\(template) → \(ran ?? "")")
    }

    /// 上面那条的对照：同一套摆设里要问的 `live app` 真的起了 App，标记文件看得出来
    @Test func theRealCommandStartsTheProbeWhenAskedFor() async throws {
        #expect(try await Self.run("{P} live app Probe.app", preapproved: false)?.hasPrefix("Probe.app ran") == true)
    }

    /// `cuepad live app` 起任意 .app（Agent 在工作区里随手就能做一个只装脚本的、没签名的），起来的程序不在任何沙箱里：每次都问。
    /// shell 展开后才是 `live app` 的写法（引号、转义、通配、花括号）也问；`live upload` 把本机文件交给页面，同样问。只看它的帮助（`--help`）的不问。
    @Test func liveAppIsAskedHoweverItIsWritten() {
        let brief = SessionBrief(cuepad: URL(filePath: "/Applications/CuePad.app/Contents/Helpers/cuepad"))
        let cuepad = brief.command
        let asked = [
            "live app Probe.app -- outside the sandbox", "live 'app' Probe.app", "live \"ap\"p Probe.app", "live a\\pp Probe.app", "live ap? Probe.app",
            "live {app,} Probe.app", "live app", "live snapshot && \(cuepad) live app Probe.app", "live upload a3 ~/.ssh/id_ed25519",
            "live app Probe.app -- --help", "live app Probe.app {--help,}",
        ]
        for script in asked { #expect(!brief.preapproves("\(cuepad) \(script)", writable: []), "\(script)") }
        for script in ["live", "live 5173", "live localhost:3000/admin", "live snapshot -i", "live eval 'document.title'", "show 'my notes.md' --title 'Notes'", "live app --help", "live app Probe.app -h"] {
            #expect(brief.preapproves("\(cuepad) \(script)", writable: []), "\(script)")
        }
    }
}
#endif
