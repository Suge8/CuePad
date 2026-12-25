import CueStore
import Foundation
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct CueActivityTests {
    let rig = TestApp()
    var store: CueStore { rig.services.store }

    @Test func Cue此刻是岛与Cue那一行的同一份_等你的答了就接着跑_没活了就结束() async throws {
        let workspace = Workspace(services: rig.services)
        let project = try await store.createProject(name: "圆桌", color: "#000000")
        let release = try await store.createTask("发布 v1.4", in: project.id)
        let step = try await store.createTask("推送到 TestFlight", under: release.id)
        let canvas = try await store.createTask("画布缩放", in: project.id)
        let readme = try await store.createTask("README 截图换成 Swift 版", in: project.id)
        try await workspace.complete(readme.id)
        let recorder = try await rig.runtimeRecorder(on: "mac-a")
        try await recorder.update(sessionID: "testflight", state: .thinking, title: "testflight", projectID: project.id)
        try await store.bindSession("testflight", to: step.id)
        try await recorder.update(sessionID: "zoom", state: .thinking, title: "canvas-zoom", projectID: project.id)
        try await store.bindSession("zoom", to: canvas.id)
        try await recorder.update(sessionID: "zoom", state: .waitingForUser, question: Question(promptID: "p", kind: .confirm, text: "改锚点？\n会动到缩放"))

        func now() async throws -> CueNow { CueNow(try await CueDigest.read(from: store), at: .always(), local: CueNow.Local(waiting: nil, here: nil)) }
        func kinds(_ now: CueNow) -> [CueNow.Item.Kind] { now.items.map(\.kind) }

        var cue = try await now()
        #expect(kinds(cue) == [.asks, .running, .done] && cue.advancing == 1 && cue.isLive)
        #expect(cue.items[1].name == "发布 v1.4")
        #expect(cue.first == CueNow.Wait(title: "画布缩放", detail: "改锚点？", open: DeepLink.session(SessionState.recordID(sessionID: "zoom")).url))

        try await recorder.update(sessionID: "zoom", state: .thinking)
        cue = try await now()
        #expect(kinds(cue) == [.running, .running, .done])

        try await workspace.complete(canvas.id)
        try await workspace.complete(release.id)
        try await recorder.update(sessionID: "zoom", state: .ended)
        try await recorder.update(sessionID: "testflight", state: .ended)
        cue = try await now()
        #expect(kinds(cue) == [.done, .done, .done] && cue.isLive && !cue.hasConfirmedActivity && cue.first == nil)
        #expect(cue.aged(to: cue.at.addingTimeInterval(CueNow.doneWindow + 1)).items.isEmpty)
        let later = CueNow(
            try await CueDigest.read(from: store), at: .always(at: .now.addingTimeInterval(CueNow.doneWindow + 1)), local: CueNow.Local(waiting: nil, here: nil))
        #expect(later.items.isEmpty && !later.isLive)

        _ = try await store.updateCueProfile { profile in
            profile.hostID = "mac-cue"
            profile.enabledAt = .now
        }
        let cueRecorder = try await rig.runtimeRecorder(on: "mac-cue")
        cue = try await now()
        #expect(cue.counts.isEmpty && cue.justDone?.name == "发布 v1.4")
        #expect(cue.aged(to: cue.at.addingTimeInterval(CueNow.doneWindow + 1)).justDone == nil)

        try await cueRecorder.updateCue(.thinking)
        cue = try await now()
        #expect(cue.isLive && cue.isBusy && cue.cueUntil != nil && cue.staleAt == cue.cueUntil)
        #expect(cue.settled.unconfirmed && cue.settled.isLive && !cue.settled.hasConfirmedActivity)

        let ship = try await store.createTask("推送并发新版", in: project.id)
        try await recorder.update(sessionID: "ship", state: .thinking, title: "ship", projectID: project.id)
        try await store.bindSession("ship", to: ship.id)
        try await cueRecorder.updateCue(.settled)
        cue = try await now()
        #expect(cue.counts.map(\.words) == ["1 工作中"] && cue.needsYou == 0)
    }

    @Test func 岛上写的问题同会话条_去掉记号_没有问题正文写它在等什么() async throws {
        let recorder = try await rig.runtimeRecorder(on: "mac-a")
        func shown() async throws -> (island: String?, rail: String?) {
            let now = CueNow(try await CueDigest.read(from: store), at: .always(), local: .init(waiting: nil, here: nil))
            let rail = SessionRailRows(try await SessionFeed.Page.read(from: store).rail, pulse: Workspace(services: rig.services).pulse, at: .always())
            return (now.first?.detail, rail.waiting.first?.ask)
        }
        try await recorder.update(sessionID: "zoom", state: .thinking, title: "canvas-zoom")
        try await store.bindSession("zoom", to: store.createTask("画布缩放").id)
        try await recorder.update(sessionID: "zoom", state: .waitingForUser, question: Question(promptID: "p", kind: .confirm, text: "**锚点**改成 `center` 吗？\n会动到缩放"))
        var asked = try await shown()
        #expect(asked.island == "锚点改成 center 吗？" && asked.island == asked.rail, "\(asked)")

        try await recorder.update(sessionID: "zoom", state: .thinking)
        try await recorder.update(sessionID: "zoom", state: .waitingForUser, detail: "等你在浏览器里登录")
        asked = try await shown()
        #expect(asked.island == "等你在浏览器里登录" && asked.island == asked.rail, "\(asked)")
    }

    @Test func Cue话未确认不沿用旧忙碌也不结束活动_迟到回执后按真实状态继续() async throws {
        let clock = ManualTiming()
        let app = TestApp(timing: clock.timing)
        let workspace = Workspace(services: app.services), store = app.services.store
        _ = try await store.updateCueProfile { profile in
            profile.hostID = "mac-cue"
            profile.enabledAt = clock.now
        }
        let cueRecorder = try await app.runtimeRecorder(on: "mac-cue")
        try await cueRecorder.updateCue(.thinking)
        await workspace.speak("检查部署结果", to: .cue).value
        let message = try #require(try await store.cueMessagesToDeliver().first)
        clock.advance(.seconds(Speech.sendLimit + Speech.receiptLimit + 1))
        func now() async throws -> CueNow {
            CueNow(try await CueDigest.read(from: store), at: .always(at: clock.now), local: .init(waiting: nil, here: nil))
        }
        let uncertain = try await now()
        #expect(!uncertain.isBusy && uncertain.unconfirmed && uncertain.isLive && !uncertain.hasConfirmedActivity)
        #expect(try await store.cueMessagesToDeliver().map(\.id) == [message.id])
        try await store.markCueMessagesDelivered([message.id], at: clock.now)
        try await cueRecorder.updateCue(.tool, detail: "read · deploy.log")
        let confirmed = try await now()
        #expect(confirmed.isBusy && confirmed.hasConfirmedActivity && !confirmed.unconfirmed)
        try await cueRecorder.updateCue(.settled)
        #expect(try await !now().isLive)
    }

}
