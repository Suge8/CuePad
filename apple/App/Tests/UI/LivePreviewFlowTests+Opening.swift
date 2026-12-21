#if os(macOS)
import CoreServices
import CueStore
import Foundation
import Testing
@testable import CuePad

extension LivePreviewFlowTests {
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
        #expect(!FileManager.default.fileExists(atPath: UserHome.directory.appending(path: "Downloads/\(command.lastPathComponent)").path))
        let console = await agent(workspace, .console(all: true))
        #expect(console.text.contains("wasn’t opened") == way.refusedByPreview, "\(console.text)")
    }
}
#endif
