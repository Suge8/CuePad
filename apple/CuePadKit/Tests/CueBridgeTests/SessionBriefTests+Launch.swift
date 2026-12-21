#if os(macOS)
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// 放行判定与真的 cuepad 对同一串参数的理解：放行了的写法，实跑都起不了程序。
/// “起不了”要在起得了程序的环境里才有意义：这套摆设里先实起一次（`launching`），起不来时对照与这一组一起跳过并说原因。
extension SessionBriefTests {
    /// 同一串参数，判定与真的 cuepad 各自怎么认（审查给的 52 种）：`--help`、`-h` 的位置与写法，路由位置上的词，几种地址。
    /// 判定放行的交给 zsh 实跑真的 cuepad（库是空的隔离目录），工作目录里摆着名字像参数的 .app，起来就往标记文件写一行。
    /// 放行了、App 却起来了，就是放过了要问的 `live app`。判定要问的不实跑。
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

    /// 一次实跑的摆设：工作目录里几个 .app（名字像参数的也有），起来就往标记文件写一行；库是空的隔离目录
    struct Scene {
        let root: URL
        var work: URL { root.appending(path: "work", directoryHint: .isDirectory) }
        var library: URL { root.appending(path: "library", directoryHint: .isDirectory) }
        var marker: URL { root.appending(path: "APP-RAN") }
        var said: URL { root.appending(path: "said.txt") }

        init() throws {
            root = try makeTempDirectory().resolvingSymlinksInPath()
            for directory in [work, library] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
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

        var ran: String? { try? String(contentsOf: marker, encoding: .utf8) }

        /// 起一个进程、不等它；输出与错误都写进 `said`
        func start(_ executable: String, _ arguments: [String]) throws -> Process {
            FileManager.default.createFile(atPath: said.path, contents: nil)
            let process = Process()
            process.executableURL = URL(filePath: executable)
            process.arguments = arguments
            process.currentDirectoryURL = work
            process.environment = ["PATH": "/usr/bin:/bin", "HOME": root.path, "LANG": "en_US.UTF-8", "CUEPAD_LIBRARY_DIR": library.path, "PI_SESSION_ID": "s1"]
            let output = try FileHandle(forWritingTo: said)
            process.standardOutput = output
            process.standardError = output
            process.standardInput = FileHandle.nullDevice
            try process.run()
            return process
        }

        /// zsh 实跑一串（{P} 换成 cuepad）
        func zsh(_ template: String) throws -> Process {
            try start("/bin/zsh", ["-f", "-c", template.replacingOccurrences(of: "{P}", with: SessionBrief(cuepad: PiProcess.cuepad).command)])
        }

        /// 等标记出现，带回等了多久；`limit` 内没出现，或 `until` 那个进程已退出、标记仍没有，都是 nil
        func marked(within limit: Duration, until process: Process? = nil) async throws -> Duration? {
            let start = ContinuousClock.now
            while true {
                let exited = process.map { !$0.isRunning } ?? false, late = ContinuousClock.now - start >= limit
                if ran != nil { return ContinuousClock.now - start }
                if exited || late { return nil }
                try await Task.sleep(for: .milliseconds(50))
            }
        }

        var output: String { ((try? String(contentsOf: said, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    enum Launching: Sendable {
        /// 起得了：从发命令到标记出现用了多久
        case works(within: Duration)
        /// 绕开 cuepad、带着它要注入的库直接 `open` 也起不了：是机器与这份构建的事，不是 cuepad 的
        case unavailable(String)
        /// 机器起得了，`cuepad live app` 却没起起来
        case broken(String)

        var works: Duration? { if case .works(let within) = self { within } else { nil } }
    }

    /// 起一个程序最多等这么久：首次启动时系统要评估这个没签名的包，忙的机器上要几秒
    static let launchLimit: Duration = .seconds(30)

    /// 跑完一个短命令，带回退出码与输出。在临时目录里跑：测试构建的 cuepad 往当前目录写覆盖率数据（default.profraw）
    static func capture(_ executable: String, _ arguments: [String], environment: [String: String] = ["PATH": "/usr/bin:/bin"]) throws -> (status: Int32, said: String) {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = try makeTempDirectory()
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return (-1, "起不了 \(executable)") }
        let said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, said.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 这套摆设里起不起得来程序：先绕开 cuepad、带着它要注入的取画面的库直接 `open`（看机器与这份构建），再经 `cuepad live app`（看命令）。
    /// 注入的库只在 CuePad.app 里有，这份构建里没有：dyld 载不到它就不让程序起来。探针是 shell 脚本，系统完整性保护开着时
    /// /bin/sh 这种系统程序的 DYLD_ 变量被拿掉，照样起得来；关着时（GitHub 的 runner）/bin/sh 也照它载、载不到就中止，探针永远不跑。
    /// 对照与那 52 条共用这一次，只跑一遍。
    static let launching = Task { () -> Launching in
        do {
            let help = try capture(PiProcess.cuepad.path, ["live", "app", "--help"]).said
            guard let injected = help.firstMatch(of: /DYLD_INSERT_LIBRARIES=(\S+)/)?.1 else { return .broken("cuepad live app --help 里没说要注入哪个库：\(help)") }
            let direct = try Scene()
            _ = try direct.start("/usr/bin/open", ["-n", "-g", direct.work.appending(path: "Probe.app").path, "--env", "DYLD_INSERT_LIBRARIES=\(injected)"])
            guard try await direct.marked(within: launchLimit) != nil else {
                let shell = try capture("/bin/sh", ["-c", "true"], environment: ["PATH": "/usr/bin:/bin", "DYLD_INSERT_LIBRARIES": String(injected)])
                let present = FileManager.default.fileExists(atPath: String(injected)), protection = try capture("/usr/bin/csrutil", ["status"]).said
                return .unavailable("""
                    带着 cuepad 要注入的库直接 open 探针，\(launchLimit) 内没起来。库 \(injected) \(present ? "在" : "这份构建里没有（只在 CuePad.app 里）")；\
                    同样带着它跑 /bin/sh：退出码 \(shell.status)\(shell.said.isEmpty ? "" : "，" + (shell.said.split(separator: "\n").first.map(String.init) ?? ""))；\
                    \(protection)
                    """)
            }
            let scene = try Scene()
            let cuepad = try scene.zsh("{P} live app Probe.app")
            defer { if cuepad.isRunning { cuepad.terminate() } }
            guard let took = try await scene.marked(within: launchLimit, until: cuepad) else {
                return .broken("cuepad live app 没起起来（\(cuepad.isRunning ? "\(launchLimit) 后还在跑" : "退出码 \(cuepad.terminationStatus)")）：\(scene.output)")
            }
            return .works(within: took)
        } catch {
            return .broken("摆设没搭起来：\(error)")
        }
    }

    /// 上面那组的对照：同一套摆设里要问的 `live app` 真的起了程序。机器上起不了程序时跳过（原因里有证据），那组跟着跳过。
    @Test func theRealCommandStartsTheProbeWhenAskedFor() async throws {
        switch await Self.launching.value {
        case .works: break
        case .unavailable(let reason): try Test.cancel(Comment(rawValue: "这台机器起不了程序：\(reason)"))
        case .broken(let reason): Issue.record(Comment(rawValue: reason))
        }
    }

    @Test(.enabled("经 cuepad live app 起不了程序时不跑：“起不了”测不出（原因见 theRealCommandStartsTheProbeWhenAskedFor）") { await launching.value.works != nil },
          arguments: spellings)
    func whatIsPreapprovedNeverStartsAnAppInTheRealCommand(_ template: String) async throws {
        let took = try #require(await Self.launching.value.works)
        let scene = try Scene()
        let brief = SessionBrief(cuepad: PiProcess.cuepad)
        guard brief.preapproves(template.replacingOccurrences(of: "{P}", with: brief.command), writable: [scene.work]) else { return }
        let cuepad = try scene.zsh(template)
        defer { if cuepad.isRunning { cuepad.terminate() } }
        // 起程序的 open 在 cuepad 退出前就交出去了：等它退出，再等对照用过的时间的几倍
        let exited = ContinuousClock.now + Self.launchLimit
        while cuepad.isRunning, ContinuousClock.now < exited { try await Task.sleep(for: .milliseconds(50)) }
        let ran = try await scene.marked(within: max(took * 3, .seconds(2)))
        #expect(ran == nil, "放行了，真的 cuepad 却起了程序：\(template) → \(scene.ran ?? "")\n\(scene.output)")
    }
}
#endif
