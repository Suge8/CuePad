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
        #"{P} search "a\"; touch {M}; echo \"""#,
        #"{P} search 'a'\'' ; touch {M} ; echo '\''b'"#,
        "{P} search a \\\ntouch {M}",
        "{P} search a \\\n&& touch {M}",
        "{P} search x\\;touch {M}",
        "{P} search x\\&\\&touch {M}",
        "{P} search &\\\n& touch {M}",
        "{P} search {a,b}/x {M}{,}",
        "{P} search ~+ ~- ~root ~nobody/x ~+/x",
        "{P} search =touch =sh {M}",
        "{P} search !! !-1 !touch '!touch'",
        "{P} search 'a\rb'",
        "{P} search a\rtouch {M}",
        "{P}\tsearch x",
        "{P} search * **/x [ab] ? x^y x~y",
        "{P} search x\u{FF1B}touch {M}",
        "{P} search x\u{2028}touch {M}",
        "{P} search x\u{0C}touch {M}\u{0B}y",
        "{P} search x\u{00A0}&&\u{00A0}touch {M}",
        "{P} search \u{201C}'\u{201D} ; touch {M} ; \u{201C}'\u{201D}",
        "{P} search \u{2018}; touch {M}; \u{2019}",
        "{P} search x;; {P} search y",
        "{P} search x && && {P} search y",
        "{P} search a\\",
        "{P} search \"a\nb\" 'c\nd'",
        "{P} search \"\\\n\"; touch {M}",
        "{P} search -- --help --title=$'x'",
        "{P} search ${M}",
        "{P} search =(touch {M})",
        "{P} search x # ; touch {M}",
        "{P} search <<<x",
        "{P} search x &touch {M}",
        "{P} search x | touch {M}",
        "A=1 {P} search x",
        "{P}x; touch {M}",
        " \t{P} search x ;\t {P} search y",
        "{P} search " + String(repeating: "a", count: 100_000),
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
        for script in ["live", "live 5173", "live localhost:3000/admin", "live snapshot -i", "live eval 'document.title'", "search 'my notes' --project 'Notes'", "live app --help", "live app Probe.app -h"] {
            #expect(brief.preapproves("\(cuepad) \(script)", writable: []), "\(script)")
        }
    }
}
#endif
