#if os(iOS)
import CueSync
import Foundation
import Testing
@testable import CuePad

extension LivePhoneFlowTests {
    /// 页面载出后切出去再回来：会话页那一问也停了，回来时重新问 Mac，这一问发不发得出去看此刻的中转
    func cameBack(_ workspace: Workspace, _ route: SessionRoute) async throws -> LivePreview {
        try await eventually("页头出现预览钮") { workspace.liveButton(route.id) != nil }
        workspace.toggleLivePreview()
        let preview = try #require(workspace.livePreviews[route.id])
        let open = shown(preview, in: workspace)
        try await eventually("页面载出") { preview.phase == .live && preview.revealed }
        await open.stop()
        await page.task?.stop()
        return preview
    }

    func reconnects(_ preview: LivePreview, _ mac: Mac) async throws {
        app.services.liveRemote.receive(.availability(.ready(endpoint: mac.local)))
        try await eventually("中转连上，经隧道载出页面") { preview.link?.state == .ready && preview.phase == .live && preview.revealed }
    }

    func says(_ preview: LivePreview) -> String? { preview.link?.trouble.map { String(localized: $0.title) } }

    @Test func 回来时中转还在连_说正在连Mac_连上自己载出() async throws {
        try await phone { workspace, mac, _, route, _ in
            let preview = try await cameBack(workspace, route)
            mac.connected = false
            let open = shown(preview, in: workspace)
            try await eventually("这一问没发出去") { app.services.liveRemote.unreached("live") != nil }
            await quietPeriod(.milliseconds(300))
            #expect(preview.link?.trouble == .asking, "第一次连接还没出结果，不说连不上中转")
            #expect(says(preview) == "正在连 Mac")

            mac.connected = true
            try await reconnects(preview, mac)
            await open.stop()
        }
    }

    @Test func 回来时中转连接失败了_说连不上中转_连回来自己载出() async throws {
        try await phone { workspace, mac, _, route, _ in
            let preview = try await cameBack(workspace, route)
            (mac.connected, mac.isDown) = (false, true)
            let open = shown(preview, in: workspace)
            try await eventually("说连不上中转服务器") { preview.link?.trouble == .relayDown }
            #expect(says(preview) == "连不上中转服务器，稍后再试")

            (mac.connected, mac.isDown) = (true, false)
            try await reconnects(preview, mac)
            await open.stop()
        }
    }

    @Test func 回来时中转不支持远看信令_说更新CuePad_不说连不上中转() async throws {
        try await phone { workspace, mac, _, route, _ in
            let preview = try await cameBack(workspace, route)
            mac.supported = false
            let open = shown(preview, in: workspace)
            try await eventually("说当前连接不支持") { preview.link?.trouble == .relayUnsupported }
            #expect(says(preview) == "当前连接不支持活预览，请更新手机和 Mac 上的 CuePad")

            mac.supported = true
            try await reconnects(preview, mac)
            await open.stop()
        }
    }

    @Test func 回来时这台iCloud不可用_说iCloud_登上后回到正在连Mac() async throws {
        try await phone { workspace, mac, _, route, _ in
            let preview = try await cameBack(workspace, route)
            mac.connected = false
            app.services.startSync()
            app.sync.emit(SyncState(status: .noAccount, issues: []))
            let open = shown(preview, in: workspace)
            try await eventually("说这台的 iCloud 不可用") { preview.link?.trouble == .noICloud }
            #expect(says(preview) == "这台设备的 iCloud 不可用，连不上 Mac")

            app.sync.emit(SyncState(status: .idle, issues: []))
            try await eventually("登上后中转去取密钥，说正在连 Mac") { preview.link?.trouble == .asking }
            mac.connected = true
            try await reconnects(preview, mac)
            await open.stop()
        }
    }

    /// iOS 离开前台久了再回来要重新认 iCloud 账号，认不成（`.accountUnconfirmed`，超时、出错）时按中转的实情说，不说 iCloud 不可用
    @Test func 回来时认账号没成_说连不上中转_不说iCloud不可用() async throws {
        try await phone { workspace, mac, _, route, _ in
            let preview = try await cameBack(workspace, route)
            (mac.connected, mac.isDown) = (false, true)
            app.services.startSync()
            app.sync.emit(SyncState(status: .accountUnconfirmed, issues: []))
            let open = shown(preview, in: workspace)
            try await eventually("说连不上中转服务器") { preview.link?.trouble == .relayDown }
            await quietPeriod(.milliseconds(300))
            #expect(says(preview) == "连不上中转服务器，稍后再试")

            (mac.connected, mac.isDown) = (true, false)
            try await reconnects(preview, mac)
            await open.stop()
        }
    }

    /// 没网时冷启动：中转取密钥前在等账号认成，一次都没连、也没失败过（`isDown` 不为真）；照实说没网，网回来自己连上。
    /// 不起同步：它跟着的是这台真的网络（`followNetwork`），会把这里设的没网盖掉
    @Test func 没网_中转还没失败过_说这台没联网_网回来自己载出() async throws {
        try await phone { workspace, mac, _, route, _ in
            let preview = try await cameBack(workspace, route)
            mac.connected = false
            app.services.online = false
            let open = shown(preview, in: workspace)
            try await eventually("说这台没联网") { preview.link?.trouble == .noNetwork }
            #expect(says(preview) == "这台设备没联网，连不上 Mac")

            app.services.online = true
            try await eventually("网回来，回到正在连 Mac") { preview.link?.trouble == .asking }
            mac.connected = true
            try await reconnects(preview, mac)
            await open.stop()
        }
    }

    /// iCloud 确定答了账号暂时不可用（`CKAccountStatus.temporarilyUnavailable`）：取不到中转的密钥，照旧说 iCloud；好了回到正在连 Mac
    @Test func iCloud答账号暂时不可用_说iCloud不可用_好了回到正在连Mac() async throws {
        try await phone { workspace, mac, _, route, _ in
            let preview = try await cameBack(workspace, route)
            mac.connected = false
            app.services.startSync()
            app.sync.emit(SyncState(status: .accountUnavailable, issues: []))
            let open = shown(preview, in: workspace)
            try await eventually("说这台的 iCloud 不可用") { preview.link?.trouble == .noICloud }
            #expect(says(preview) == "这台设备的 iCloud 不可用，连不上 Mac")

            app.sync.emit(SyncState(status: .idle, issues: []))
            try await eventually("好了之后说正在连 Mac") { preview.link?.trouble == .asking }
            mac.connected = true
            try await reconnects(preview, mac)
            await open.stop()
        }
    }

    /// 只有中转连着而对面不懂远看信令才叫人更新；手机上没有中转对象不是版本问题
    @Test func 回来时手机上没有中转_说连不上中转_不说更新CuePad() async throws {
        try await phone { workspace, mac, _, route, _ in
            let preview = try await cameBack(workspace, route)
            app.services.liveSignaling = nil
            let open = shown(preview, in: workspace)
            try await eventually("说连不上中转服务器") { preview.link?.trouble == .relayDown }
            #expect(says(preview) == "连不上中转服务器，稍后再试")

            app.services.liveSignaling = mac
            try await reconnects(preview, mac)
            await open.stop()
        }
    }
}
#endif
