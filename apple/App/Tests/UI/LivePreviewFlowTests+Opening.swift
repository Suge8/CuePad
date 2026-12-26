#if os(macOS)
import CoreServices
import CueStore
import Foundation
import Testing
import WebKit
@testable import CuePad

extension LivePreviewFlowTests {
    @Test func 预览只在有页面可看时摆出来_没有页面的会话开不出空的一块_重开CuePad照原来的地址接着载入() async throws {
        let workspace = wide()
        open("a", workspace)
        workspace.toggleLivePreview()
        #expect(!workspace.isSplit && workspace.liveButton(id("a")) == nil, "没有页面：没有钮，也开不出来")

        let url = try await live("http://localhost:5173", for: "a", in: workspace)
        #expect(workspace.liveButton(id("a")) == .open(url))
        workspace.saveLayout()
        let reopened = Workspace(services: services)
        #expect(reopened.liveButton(id("a")) == .open(url) && reopened.livePreviews[id("a")]?.address == url)

        services.settings.layout?.preview = nil
        let forgotten = Workspace(services: services)
        #expect(!forgotten.isSplit && forgotten.session(in: .main)?.id == id("a"), "不记得地址（旧版存下的布局）：只摆会话")
    }

    /// 本机地址照网页引擎的读法认：同一个主机名，`LiveAddress.isLocal` 对它与对 WebKit 读出来的地址（`new URL().hostname`）判得一样，
    /// WebKit 读不出（打不开）的不算本机。数字写法的 IPv4（十进制、十六进制、八进制、省略段）`inet_pton` 读的与它不同。
    @Test func 本机地址照网页引擎的读法认_数字写法的公网地址不算本机() async throws {
        let hosts = [
            "2130706433", "0x7f000001", "0177.0.0.1", "0x7f.1", "127.1", "127.0.1", "127.0.0.1.", "3232235521", "0300.0250.0.1", "0xc0.0xa8.0.1", "0", "0x",
            "16843009", "0x01010101", "134744072", "0x08080808", "010.8.8.8", "1.1", "0x100000000", "4294967296", "08.0.0.1", "1.2.3.4.5", "1..1", "%31%32%37.0.0.1",
            "evilhost", "localhost", "a.local", "[::1]", "[::ffff:7f00:1]", "[::ffff:127.0.0.1]", "[::ffff:8.8.8.8]", "[fe80::1]", "[64:ff9b::808:808]",
            "localhost.", "LocalHost.", "foo.localhost.", "a.local.", "localhost..", "100.64.0.1", "100.127.255.254", "100.63.255.255", "100.128.0.1",
            "myhost.lan", "router.home.arpa", "[fe80::1%25en0]", "127.0.0.1%2e",
        ]
        let web = WKWebView()
        web.loadHTMLString("<!doctype html>", baseURL: nil)
        try await eventually("空页载完") { !web.isLoading }
        let read = try #require(try await web.callAsyncJavaScript(
            "return hosts.map(host => { try { return new URL('http://' + host + '/').hostname } catch { return '' } })", arguments: ["hosts": hosts],
            contentWorld: .page) as? [String])
        for (host, engine) in zip(hosts, read) {
            let ours = URL(string: "http://\(host)/").map(LiveAddress.isLocal) ?? false
            let theirs = !engine.isEmpty && LiveAddress.isLocal(URL(string: "http://\(engine)/")!)
            #expect(ours == theirs, "\(host)：WebKit 读成 \(engine.isEmpty ? "打不开" : engine)")
        }
        #expect(read[hosts.firstIndex(of: "16843009")!] == "1.1.1.1" && read[hosts.firstIndex(of: "evilhost")!] == "evilhost")
    }

    /// 末尾带点的 `localhost.` 与 `localhost` 是同一个名字：这样写也开得出本机的页（照不带点的交出去，带点的明文 http 被 ATS 拦下）
    @Test func 末尾带点的localhost开得出本机的页() async throws {
        let workspace = wide()
        let following = Task { await workspace.follow() }
        defer { await following.stop() }
        let directory = try folder()
        try "<!doctype html><title>dotted</title>".write(to: directory.appending(path: "index.html"), atomically: true, encoding: .utf8)
        let (server, url) = try await serve(in: directory)
        defer { server.terminate() }
        let port = try #require(url.port)
        let dotted = try #require(LiveAddress.url(from: "localhost.:\(port)"))
        #expect(dotted.absoluteString == "http://localhost:\(port)")
        open("b", workspace)
        _ = try await live(dotted.absoluteString, for: "a", in: workspace)
        try await eventually("预览载出了本机的页") { workspace.livePreviews[id("a")].map { $0.web.title == "dotted" && !$0.web.isLoading } ?? false }
    }

    /// App 照同一个规则再查一遍交来的地址：连上通道的不一定是命令行。
    @Test func 交来的公网地址App也不开() async throws {
        let workspace = wide()
        let following = Task { await workspace.follow() }
        defer { await following.stop() }
        open("b", workspace)
        let reply = await workspace.answerLive(.init(session: "a", op: .open(URL(string: "https://16843009/")!)))
        #expect(reply.failed && reply.text == LiveAddress.notLocal("https://16843009/"), "\(reply.text)")
        #expect(workspace.livePreviews[id("a")] == nil)
    }

    enum Opening: String, CaseIterable {
        case popupApp, clickApp, popupCommand, popupScheme, navigateScheme, frameScheme, navigateApp, navigateCommand, download, downloadLink

        var refusedByPreview: Bool { [.popupApp, .clickApp, .popupCommand, .popupScheme, .navigateScheme, .frameScheme].contains(self) }
    }

    /// 页面要开的东西，除了网页地址（进浏览器）都不交给系统：不问的 `live eval` 跑的脚本、`live click` 点到的按钮能弹窗、跳转，
    /// 交给系统它就照类型起程序（file:// 指着的 .app、.command，某个 App 认领的协议），Agent 自己做的程序不经批准跑起来。
    /// 弹窗与自定义协议由预览拦下、在控制台说一句；主框跳 file:// WebKit 自己拦，下载没有去处。
    /// 探针放在临时目录之外：临时目录里的 App 系统不认它认领的协议，测不出来。
    @Test(arguments: Opening.allCases) func Agent操作_页面要开的不是网页时不交给系统_Agent做的程序起不来(_ way: Opening) async throws {
        let directory = UserHome.directory.appending(path: "Library/Caches/cuepad-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = directory.appending(path: "RAN")
        let scheme = "cuepadprobe" + UUID().uuidString.prefix(8).lowercased()
        let app = directory.appending(path: "Probe.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        try """
            <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
            <key>CFBundleExecutable</key><string>probe</string><key>CFBundleIdentifier</key><string>cuepad.test.\(scheme)</string>
            <key>CFBundlePackageType</key><string>APPL</string>
            <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>\(scheme)</string><key>CFBundleURLSchemes</key><array><string>\(scheme)</string></array></dict></array>
            </dict></plist>
            """.write(to: app.appending(path: "Contents/Info.plist"), atomically: true, encoding: .utf8)
        let command = directory.appending(path: "probe-\(scheme).command")
        for (script, who) in [(app.appending(path: "Contents/MacOS/probe"), "app"), (command, "command")] {
            try "#!/bin/sh\necho \(who) >> '\(marker.path)'\n".write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }
        #expect(LSRegisterURL(app as CFURL, true) == noErr)
        defer {
            let unregister = Process()
            unregister.executableURL = URL(filePath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
            unregister.arguments = ["-u", app.path]
            try? unregister.run()
            unregister.waitUntilExit()
        }
        let opens: String = switch way {
        case .popupApp, .clickApp: "window.open('\(app.absoluteString)')"
        case .popupCommand: "window.open('\(command.absoluteString)')"
        case .popupScheme: "window.open('\(scheme)://open')"
        case .navigateApp: "location.href = '\(app.absoluteString)'"
        case .navigateCommand: "location.href = '\(command.absoluteString)'"
        case .navigateScheme: "location.href = '\(scheme)://open'"
        case .frameScheme: "document.body.append(Object.assign(document.createElement('iframe'), { src: '\(scheme)://open' }))"
        case .download: "location.href = '/\(command.lastPathComponent)'"
        case .downloadLink: "Object.assign(document.createElement('a'), { href: '/\(command.lastPathComponent)', download: '\(command.lastPathComponent)' }).click()"
        }
        try "<!doctype html><meta charset=\"utf-8\"><title>dev</title><button onclick=\"\(opens)\">打开</button>"
            .write(to: directory.appending(path: "index.html"), atomically: true, encoding: .utf8)

        let workspace = wide()
        let following = Task { await workspace.follow() }
        defer { await following.stop() }
        let (server, url) = try await serve(in: directory)
        defer { server.terminate() }
        open("b", workspace)
        _ = try await live(url.absoluteString, for: "a", in: workspace)
        try await eventually("预览载入了本机页面") { workspace.livePreviews[id("a")].map { $0.web.title == "dev" && !$0.web.isLoading } ?? false }
        let reply: LiveChannel.Reply
        if way == .clickApp {
            reply = await agent(workspace, .click(ref: try ref("button \"打开\"", in: await agent(workspace, .snapshot()).text)))
        } else {
            reply = await agent(workspace, .eval(code: opens))
        }
        #expect(!reply.failed, "\(reply.text)")
        try await Task.sleep(for: .seconds(5))
        let ran = (try? String(contentsOf: marker, encoding: .utf8)) ?? ""
        #expect(ran.isEmpty, "页面借预览起了 \(ran)")
        let console = await agent(workspace, .console(all: true))
        #expect(console.text.contains("wasn’t opened") == way.refusedByPreview, "\(console.text)")
    }
}
#endif
