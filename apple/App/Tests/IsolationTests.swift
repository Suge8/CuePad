#if os(macOS)
import CueStore
import AppKit
import Foundation
import Testing
@testable import CuePad

/// 测试宿主的 `UserDefaults.standard` 是本机构建共用的偏好域（`<前缀>.dev`，各检出、Xcode 起的都写在里面），这里连读也不读：偏好要落在库目录里那份具名的域（文件里看得到），
/// 窗口位置只存进设置，AppKit 自己写标准域的途径（窗口的自动保存名）必须是空的。
@Suite(.releasesLibraries)
struct IsolationTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "cuepad-isolation-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @Test func 隔离目录下偏好落在目录内() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let location = try LibraryLocation.resolve(environment: ["CUEPAD_LIBRARY_DIR": directory.path])

        let settings = AppSettings(defaults: location.makeDefaults(), soundsByDefault: false)
        settings.theme = .dark
        settings.navigationPane = .progress
        settings.setWindowFrame("10 20 300 200 0 0 1440 900", for: "main")

        let reread = AppSettings(defaults: location.makeDefaults(), soundsByDefault: false)
        #expect(reread.theme == .dark)
        #expect(reread.navigationPane == .progress)
        #expect(reread.windowFrame(for: "main") == "10 20 300 200 0 0 1440 900")
        let plist = directory.appending(path: "preferences.plist")
        try await eventually("隔离偏好落在库目录里") {
            let saved = NSDictionary(contentsOf: plist)
            return saved?[AppSettings.Key.theme] != nil && saved?[AppSettings.Key.navigationPane] != nil
        }
    }

    /// 上一次启动留下的偏好文件在：按路径开的域会把盘上的值当成设备管理下发的强制值，之后写什么，向它读都是旧值。
    @Test func 隔离库再次启动_设置照样改得动_改的写进盘() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let location = try LibraryLocation.resolve(environment: ["CUEPAD_LIBRARY_DIR": directory.path])
        let plist = directory.appending(path: "preferences.plist")
        let before: NSDictionary = [
            "remoteDevices": ["studio": "enc-old"], "remoteLastHost": "studio", "remoteBinding": ["nonce": "n", "host": "studio"],
            "remoteViewing": ["live": "studio"], HotkeySlot.main.key: "Alt+KeyQ", "NSWindow Frame main": "10 20 300 200 0 0 1440 900",
        ]
        try before.write(to: plist)

        let settings = AppSettings(defaults: location.makeDefaults(), soundsByDefault: false)
        #expect(settings.remoteDevices == ["studio": "enc-old"] && settings.remoteLastHost == "studio" && settings.remoteViewing == ["live": "studio"])
        #expect(settings.remoteBinding == .init(nonce: "n", host: "studio", viewing: nil))
        #expect(settings.accelerator(.main) == "Alt+KeyQ" && settings.windowFrame(for: "main") == "10 20 300 200 0 0 1440 900")

        settings.remoteDevices["studio"] = nil
        settings.remoteLastHost = "air"
        settings.remoteBinding = nil
        settings.remoteViewing = [:]
        settings.setAccelerator("Alt+KeyW", for: .main)
        settings.setWindowFrame("1 2 640 480 0 0 1440 900", for: "main")
        #expect(settings.remoteDevices.isEmpty)
        #expect(settings.remoteLastHost == "air")
        #expect(settings.remoteBinding == nil)
        #expect(settings.remoteViewing.isEmpty)
        #expect(settings.accelerator(.main) == "Alt+KeyW")
        #expect(settings.windowFrame(for: "main") == "1 2 640 480 0 0 1440 900")
        try await eventually("改的写进盘") {
            let saved = NSDictionary(contentsOf: plist)
            return saved?["remoteLastHost"] as? String == "air" && (saved?["remoteDevices"] as? [String: String])?.isEmpty == true && saved?["remoteBinding"] == nil
                && saved?[HotkeySlot.main.key] as? String == "Alt+KeyW" && saved?["NSWindow Frame main"] as? String == "1 2 640 480 0 0 1440 900"
        }
    }

    @Test func 窗口位置存进设置_不写系统的自动保存域() async throws {
        let settings = AppSettings(defaults: TempDefaults(), soundsByDefault: false)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 120, width: 640, height: 480), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        let keeper = WindowFrameKeeper(window: window, name: "main", settings: settings)

        window.setFrame(NSRect(x: 200, y: 220, width: 700, height: 500), display: false)
        try await eventually("窗口位置存进设置") {
            NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: window)
            return settings.windowFrame(for: "main") != nil
        }

        #expect(window.frameAutosaveName.isEmpty)
        let other = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        _ = WindowFrameKeeper(window: other, name: "main", settings: settings)
        #expect(other.frame.size == CGSize(width: 700, height: 500))
        #expect(other.frameAutosaveName.isEmpty)
        withExtendedLifetime(keeper) {}
    }
}
#endif
