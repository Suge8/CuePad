#if os(macOS)
import CueStore
import Observation
import SwiftUI
import WebKit

extension Workspace {
    func openLivePreview(_ session: SessionState) {
        if !shownSessions.contains(where: { $0.id == session.id }) { openSession(session.id, sessionID: session.sessionID, in: .main) }
        if !showsLivePreview(session.id) { toggleLivePreview(of: SessionRoute(id: session.id, sessionID: session.sessionID)) }
    }

    func livesHere(_ session: SessionState) -> Bool { Self.liveHosts(services).contains(session.hostID) }

    static func liveHosts(_ services: AppServices) -> [String] { [services.hostID] + DebugHooks.liveHosts }

    /// Agent 交来的地址（`cuepad live`、`live app`、`live sim`；不给地址时用这里认出的这个会话的服务）：后台照开着的载入，照此刻的排布滑开或只亮钮，
    /// 回执说的是实际是哪一种、开的是哪个地址。交来的只开本机与局域网的：命令行查过，这里照同一个规则再查（连上通道的不一定是命令行）。
    func openLive(_ sessionID: String, url given: URL?) async throws -> LiveChannel.Reply {
        let id = SessionState.recordID(sessionID: sessionID)
        let url: URL
        if let given {
            guard LiveAddress.isLocal(given) else {
                throw LiveRefusal("\(given.absoluteString) isn’t a local address: the preview opens only dev servers on this Mac or the local network (localhost, 127.0.0.1, LAN IPs, .local)")
            }
            url = given
        } else {
            try await scanLive(only: [sessionID])
            guard let first = livePreviews.entries[id]?.found.first else {
                throw LiveRefusal("Found no web server started by this session (listening locally, serving HTML, started in this session or in its working directory). If it isn’t up yet, run this again once it is; for one started elsewhere, give the port: cuepad live 5173")
            }
            url = first
        }
        let reply = try await openLive(sessionID, id, url: url, found: given == nil)
        return .done(reply, LiveChannel.Info(url: url.absoluteString))
    }

    private func openLive(_ sessionID: String, _ id: UUID, url: URL, found: Bool) async throws -> String {
        let here = try await services.store.sessionState(sessionID).map(livesHere) ?? false
        let shown = LiveAddress.shown(url)
        let wasShowing = showsLivePreview(id)
        let phones = "iPhone and iPad can see it too when on the same network as this Mac."
        switch livePreviews.receive(.init(url: url, found: found, at: .now), for: id, sessionID: sessionID, showing: showsLivePreview(id)) {
        case .held(let typed):
            return "The user has this session’s preview open on an address they typed, \(LiveAddress.shown(typed)), so it wasn’t replaced: it switches to \(shown) when they close and reopen it. Until then, cuepad live snapshot and other actions work on their page."
        case .loaded(let preview):
            preview.start()
            preview.engage()
        }
        if session(in: .main)?.id == id, !isSplit { toggleLivePreview() }
        if wasShowing { return "Switched to \(shown) in CuePad on this Mac: it’s the preview the user has open. \(phones)" }
        if showsLivePreview(id) { return "Opened \(shown) in CuePad on this Mac: the session is in the main area and the preview slid open. \(phones)" }
        guard here else { return "Handed to CuePad on this Mac: \(shown). This session isn’t in CuePad on this Mac, so the user can’t see the page; it’s loading in the background and you can still operate it." }
        return "Handed to CuePad on this Mac: \(shown). The session isn’t in the main area (or the right half shows something else), so the preview button in the session header lights up for the user to open; the page is loading in the background. \(phones)"
    }

    func watchLiveServers() async {
        var failing = false
        while !Task.isCancelled {
            let everyone = services.viewer.present
            let phones = Set(livePhones.keys.map(\.sessionID))
            guard everyone || !phones.isEmpty else {
                for await busy in Observations({ self.services.viewer.present || !self.livePhones.isEmpty }) where busy { break }
                continue
            }
            do {
                try await scanLive(only: everyone ? nil : phones)
                try await answerLivePhones()
                failing = false
            } catch {
                // 每 2 秒一遍：同一次故障只报一回，好了再坏再报
                if !failing { fail(error) }
                failing = true
            }
            try? await Task.sleep(for: Self.liveScan)
        }
    }

    func liveOwners() async throws -> [String: LiveServers.Owner] {
        var owners = try await services.store.liveOwners(hosts: Self.liveHosts(services))
        for (sessionID, owner) in owners where owner.directory?.isEmpty != false {
            owners[sessionID]?.directory = services.bridge.session(sessionID: sessionID)?.cwd.path
        }
        return owners
    }

    func scanLive(only sessionIDs: Set<String>? = nil) async throws {
        let before = liveScanning
        let scan = Task {
            _ = await before?.result
            try await self.scanLiveNow(only: sessionIDs)
        }
        liveScanning = scan
        try await scan.value
    }

    private func scanLiveNow(only sessionIDs: Set<String>?) async throws {
        let owners = try await liveOwners()
        var scanner = liveScanner
        let found = await scanner.find(for: owners, only: sessionIDs).reduce(into: [UUID: [URL]]()) { $0[SessionState.recordID(sessionID: $1.key)] = $1.value }
        liveScanner = scanner
        livePreviews.found(found, scanned: sessionIDs.map { Set($0.map(SessionState.recordID(sessionID:))) })
    }

    /// 2 秒：服务起来到钮出现等得住。实测本机约 1,600 个进程时一遍 10 个会话中位 3.7 ms、50 个 4.7 ms，大头是读全部监听口，不随会话数涨。
    static let liveScan = Duration.seconds(2)
}
#endif
