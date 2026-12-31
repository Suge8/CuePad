#if DEBUG
import CueStore
import SwiftUI

/// `-CuePadSpeech <draft|sent|send|press|trips|preparing|failed|crashed>`（配 cue 或 session 画面与 `-CuePadDemo YES`，iOS 与 Mac）：去处是 Cue 页（cue），或 `-CuePadSession` 那个会话的回复框（session；
/// 演示里 scratch 没说过话，末尾只有这一句）。
/// draft 在输入框里写一句、不发；sent 再经发消息的那条路（`Workspace.speak`）发出：输入框已空，输入框上挂着一滴（`DropTray`；演示里没有接收的 Mac，一直在路上）；
/// send 先写好、画面就绪 2 秒后再发（录屏看到发出的那一下，配 `-CuePadDemoMac YES` 看到读到、落进对话）；press 同 send，但在输入框出现 3 秒（`-CuePadPressAfter`）后按的是它的发送钮（看它从输入框里长出来；Mac 上给录屏留出起录的时间）；
/// 配 `-CuePadFlightLog <路径>` 从按下起量一段（同叫醒的量法，`measureFlight`）；配 `-CuePadFiles YES` 这句带上一张图与一份 PDF（看你的话里的附件）；配 `-CuePadImportDelay <秒>` 这句带一个还在存的附件，按下发送时它还没存好（看附件随这句发出）。
/// trips（配 `-CuePadSession relay -CuePadSync simulated`，新的隔离库）：再写一句给一台不接手的 Mac（demo-studio），传上替身 iCloud 后还是发送中。
/// failed、crashed（配 `-CuePadScene session -CuePadSession scratch -CuePadSync simulated`，不配 `-CuePadDemoMac`）：真的发出，那台 Mac 的投递代码真的领走——
/// failed 答会话不在这台上；crashed 领走后没办完就退出，重开后自己对账，说不准送没送到。
/// 送到了还没读：配 `-CuePadScene cue -CuePadCuePresence thinking -CuePadSync simulated` 用 sent，它忙着，这句传到了就排着。
/// preparing（配 `-CuePadScene session -CuePadSession scratch`，不配 `-CuePadDemoMac`）：长原文可展开；原请求等待扩展升级，有原因与准备期限、可撤回，不接真实 Agent。
/// endUnknown（配 sessions 或 session 画面，不配 `-CuePadDemoMac`）：`-CuePadSession` 那个会话（缺省 homepage）的结束请求结果未确认：列表行与回复框上方都说结束未确认（`MacDelivery.endProgress`）。
extension DebugScene {
    static func presetSpeech(_ workspace: Workspace) async {
        await running("预设说话") { try await presetSpeechBody(workspace) }
    }

    private static func presetSpeechBody(_ workspace: Workspace) async throws {
        guard let speech = args.driveOpts.speech else { return }
        let services = workspace.services
        if speech == "endUnknown" { return try await presetUnknownEnd(services) }
        let box: Binding<ComposerDraft>, listener: Listener
        if scene == "session" {
            let title = args.session ?? "homepage"
            guard let session = try await services.store.sessionPage(SessionQuery(text: title)).items.first(where: { $0.state.title == title })?.state
            else { return }
            box = services.settings.replyDraftBinding(for: session.id)
            listener = .session(session, mode: .send)
        } else {
            box = Bindable(workspace.cue).draft
            listener = .cue
        }
        box.wrappedValue.text = String(localized: "把重连用例也跑一遍，结果贴给我", table: "Demo")
        if args.driveOpts.importDelay > 0 {
            let url = FileManager.default.temporaryDirectory.appending(path: String(localized: "季度复盘.txt", table: "Demo"))
            try Data(String(localized: "季度复盘的要点", table: "Demo").utf8).write(to: url)
            workspace.importFiles([.file(url)], into: box)
        } else if args.files {
            let pdf = try demoPDF(services.store)
            let image = try services.store.files.store(swatch(red: 0.85, green: 0.47, blue: 0.29))
            box.wrappedValue.files = [DraftFile(key: image, name: ""), pdf]
        }
        switch speech {
        case "sent": workspace.speak(to: listener, from: box) { $0.stored }
        case "trips":
            guard case .session(let target, _, _, _) = listener, let ref = target.ref else { return }
            _ = try await services.store.requestDelivery(box.wrappedValue.text, to: target, on: Self.idleMac, mode: .send)
            box.wrappedValue.text = ""
            let settled = services.store.observe { store in
                try store.deliveryRequests(toSession: ref).allSatisfy { !$0.isOpen || $0.hostID == Self.idleMac && $0.reachedServer }
            }
            for try await done in settled where done { break }
        case "failed", "crashed":
            guard case .session = listener else { return }
            await workspace.speak(to: listener, from: box) { $0.stored }.value
            guard let said = try await services.store.deliveryRequests().first else { throw Unmet("那一句没有写进库") }
            if speech == "failed" {
                try await settles(said, .failed, services) { .failed(ShownText(SendError.sessionNotOnThisMac(said.target.name))) }
            } else {
                try await settles(said, .executing, services) {
                    try? await Task.sleep(for: .seconds(3600))
                    return .succeeded
                }
                try await settles(said, .unconfirmed, services) { .succeeded }
            }
        case "preparing":
            guard case .session(let target, let host, _, _) = listener else { return }
            let request = try await services.store.requestDelivery(longChatPrompt(25), to: target, on: host)
            box.wrappedValue = ComposerDraft()
            let store = services.store
            let executor = DeliveryExecutor(store: store, hostID: host, onIssue: { error in
                abandon("准备演示写库失败", error)
            }, preparation: { request in
                let id = request.id
                return .waiting(DeliveryPreparation(reason: DeliveryPreparation.upgrading) {
                    for try await _ in store.observe({ try $0.deliveryRequest(id)?.isOpen }) {}
                })
            }) { _, _ in .unconfirmed(Speech.unconfirmedReason) }
            try await executor.start()
            for try await ready in store.observe({ try $0.deliveryRequest(request.id)?.status == .known(.preparing) }) where ready { break }
            await executor.stop()
        case "send":
            Task {
                await Task.wait(for: .seconds(2))
                workspace.speak(to: listener, from: box) { $0.stored }
            }
        default: break
        }
    }

    /// 那台 Mac 开着，直到刚说的那句到了这一步，再退出。演示库里别的几句照收，不挡在它前面
    private static func settles(
        _ said: DeliveryRequest, _ status: DeliveryStatus, _ services: AppServices, _ answer: @escaping @Sendable () async -> DeliveryOutcome
    ) async throws {
        let mac = DeliveryExecutor(store: services.store, hostID: said.hostID, onIssue: { abandon("演示那台 Mac 读写库", $0) }) { request, _ in
            request.id == said.id ? await answer() : .succeeded
        }
        try await mac.start()
        for try await there in services.store.observe({ try $0.deliveryRequest(said.id)?.status == .known(status) }) where there { break }
        await mac.stop()
    }

    private static func presetUnknownEnd(_ services: AppServices) async throws {
        let store = services.store, title = args.session ?? "homepage"
        guard let session = try await store.sessionPage(SessionQuery(text: title)).items.first(where: { $0.state.title == title })?.state else { return }
        let end = try await store.requestEnd(of: session.target, on: session.hostID)
        let executor = DeliveryExecutor(store: store, hostID: session.hostID, onIssue: { abandon("结束未确认演示写库失败", $0) }) { _, _ in
            .unconfirmed(DeliveryRequest.interruptedReason)
        }
        try await executor.start()
        for try await settled in store.observe({ try $0.deliveryRequest(end.id)?.status == .known(.unconfirmed) }) where settled { break }
        await executor.stop()
    }

    nonisolated private static let idleMac = "demo-studio"

    static func pressSendIfAsked(session: Bool, _ press: () -> Void) async {
        if !session, cueFlows { return await pressForCueFlow(press) }
        guard args.driveOpts.speech == "press", (scene == "session" || scene == "task") == session else { return }
        guard await Task.wait(for: .seconds(args.driveOpts.pressAfter ?? 3)) else { return }
        guard let log = args.driveOpts.flightLog.map({ URL(fileURLWithPath: $0) }) else { return press() }
        await running("量按下发送") { try await measureFlight("press", seconds: flightProbe, into: log, act: press) }
    }
}
#endif
