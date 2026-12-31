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

    @Test func 对Cue说的话没交到之前活动一直在路上_交到后按真实状态继续() async throws {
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
        let waiting = try await now()
        #expect(waiting.isBusy && !waiting.unconfirmed && waiting.isLive)
        #expect(try await store.cueMessagesToDeliver().map(\.id) == [message.id])
        try await store.markCueMessagesDelivered([message.id], at: clock.now)
        try await cueRecorder.updateCue(.tool, detail: "read · deploy.log")
        let confirmed = try await now()
        #expect(confirmed.isBusy && confirmed.hasConfirmedActivity && !confirmed.unconfirmed)
        try await cueRecorder.finishCueRound(nil, startedAt: clock.now, answersYou: true, tools: nil, reply: "部署成功", as: .cue, context: nil, answeredRequests: [message.id])
        #expect(try await !now().isLive)
    }

    private func island() async throws -> CueNow {
        CueNow(try await CueDigest.read(from: store), at: .always(), local: .init(waiting: nil, here: nil))
    }

    private func rail(_ workspace: Workspace) async throws -> [SessionRailRows.Item] {
        SessionRailRows(try await SessionFeed.Page.read(from: store).rail, pulse: workspace.pulse, at: .always()).waiting
    }

    @Test func 岛上第一件等你的是等得最久的那件_同会话条最上面那张() async throws {
        let recorder = try await rig.runtimeRecorder(on: "mac-a"), workspace = Workspace(services: rig.services)
        for (id, title, minutes) in [("newer", "刚问的", 1.0), ("older", "等了二十分钟的", 20.0)] {
            try await recorder.update(sessionID: id, state: .thinking, title: id)
            try await store.bindSession(id, to: store.createTask(title).id)
            try await recorder.update(
                sessionID: id, state: .waitingForUser, question: Question(promptID: id, kind: .confirm, text: "可以吗？"),
                times: SessionTimes(stateSince: .now.addingTimeInterval(-minutes * 60), busySince: nil))
        }
        let now = try await island(), waiting = try await rail(workspace)
        #expect(waiting.map(\.name.title) == ["等了二十分钟的", "刚问的"])
        #expect(now.first?.title == "等了二十分钟的" && now.items.map(\.name) == waiting.map(\.name.title), "\(now.items.map(\.name))")
    }

    /// 会话条顶上一件一张卡（`waitCards`），岛、锁屏卡与小组件一件一行：名字、先后、状态、那句话、点开哪条会话都同那张卡，个数就是行数。
    @Test func 一件任务几步都在等你_岛上合成一行_同会话条那张卡_个数就是行数() async throws {
        let recorder = try await rig.runtimeRecorder(on: "mac-a"), workspace = Workspace(services: rig.services)
        _ = try await store.updateCueProfile {
            $0.hostID = "mac-cue"
            $0.enabledAt = .now
        }
        _ = try await rig.runtimeRecorder(on: "mac-cue")
        let release = try await store.createTask("发版 1.5"), login = try await store.createTask("修登录"), site = try await store.createTask("官网改版")
        let steps: [(id: String, step: String, task: UUID, state: WorkState, minutes: Double)] = [
            ("notes", "写更新说明", release.id, .waitingForUser, 20), ("branch", "挪到新分支", release.id, .waitingForUser, 5),
            ("review", "复查", login.id, .error, 30), ("login", "改回调", login.id, .waitingForUser, 10),
            ("hero", "首屏", site.id, .error, 40), ("footer", "页脚", site.id, .interrupted, 3),
        ]
        for step in steps {
            try await recorder.update(sessionID: step.id, state: .thinking, title: step.id)
            try await store.bindSession(step.id, to: store.createTask(step.step, under: step.task).id)
            try await recorder.update(
                sessionID: step.id, state: step.state, question: step.state == .waitingForUser ? Question(promptID: step.id, kind: .confirm, text: "\(step.step)可以吗？") : nil,
                times: SessionTimes(stateSince: .now.addingTimeInterval(-step.minutes * 60), busySince: nil))
        }
        let sent = try JSONEncoder().encode(try ActivityPush.fitted(CueActivityState(now: try await island())))
        let now = try JSONDecoder().decode(CueActivityState.self, from: sent).now
        let cards = SessionRailRows(try await SessionFeed.Page.read(from: store).rail, pulse: workspace.pulse, at: .always()).waitCards
        #expect(now.items.map(\.name) == ["发版 1.5", "修登录", "官网改版"] && now.items.map(\.name) == cards.map(\.items[0].name.title), "\(now.items.map(\.name))")
        #expect(now.items.map(\.label) == ["等你回答", "等你回答", "出错"])
        #expect(now.items.map(\.status) == cards.map(\.items[0].shown.status))
        #expect(now.items.map { Int(-$0.since.timeIntervalSinceNow / 60) } == [20, 10, 40], "等了多久从最先等你的那一步算")
        #expect(now.reading.kind == .waiting && now.reading.count == now.items.count)
        let first = try #require(now.first), top = try #require(cards.first?.items.first)
        #expect(first.title == top.name.title && first.detail == top.ask && first.detail == "写更新说明可以吗？")
        #expect(first.open == DeepLink.session(top.session.id).url)
    }

    @Test func 出错_被打断_一句没说就停下留给你的_岛上照实说_不写成新回复() async throws {
        let recorder = try await rig.runtimeRecorder(on: "mac-a")
        _ = try await store.updateCueProfile {
            $0.hostID = "mac-cue"
            $0.enabledAt = .now
        }
        _ = try await rig.runtimeRecorder(on: "mac-cue")
        for (id, state, fault) in [("quota", WorkState.error, Fault?.some(Fault(.quota, at: Fault.Source(agent: .claudeCode, provider: "claude")))), ("cut", .interrupted, nil), ("halt", .settled, nil)] {
            try await recorder.update(sessionID: id, state: .thinking, title: id, turnStartedAt: .now)
            try await store.bindSession(id, to: store.createTask(id).id)
            try await recorder.update(sessionID: id, state: state, fault: fault)
        }
        try await store.writeTranscript(SessionTranscript(sessionID: "halt", messages: [], recap: Recap(lastPrompt: "跑", lastReply: "", answeredAt: .now)))
        let sent = try JSONEncoder().encode(try ActivityPush.fitted(CueActivityState(now: try await island())))
        let shown = try JSONDecoder().decode(CueActivityState.self, from: sent).now
        #expect(Dictionary(uniqueKeysWithValues: shown.items.map { ($0.name, $0.label) }) == ["Claude 额度用完": nil, "quota": "额度用完", "cut": "已中断", "halt": "已停止"])
    }

    /// 以后的 Mac 不再算、不再发子代理数（没有界面读它）：装着这一版的手机照样解得出。
    @Test func Mac不发子代理数_手机的岛照样解得出() async throws {
        let recorder = try await rig.runtimeRecorder(on: "mac-a")
        try await recorder.update(sessionID: "zoom", state: .thinking, title: "canvas-zoom", subagents: [SubagentState(name: "ui", role: "工程师", phase: .known(.running))])
        try await store.bindSession("zoom", to: store.createTask("画布缩放").id)
        let now = try await island()
        #expect(!now.decay.isEmpty)
        func without(_ value: Any) -> Any {
            if let list = value as? [Any] { return list.first as? Int == 0 && list.count == 5 ? Array(list.dropLast()) : list.map(without) }
            guard var fields = value as? [String: Any] else { return value }
            fields["subagents"] = nil
            if fields["t"] != nil { fields["s"] = nil }
            return fields.mapValues(without)
        }
        let sent = try JSONSerialization.data(withJSONObject: without(try JSONSerialization.jsonObject(with: JSONEncoder().encode(CueActivityState(now: now)))))
        let shown = try JSONDecoder().decode(CueActivityState.self, from: sent).now
        let later = now.at.addingTimeInterval(601)
        #expect(shown.items.map(\.name) == ["画布缩放"] && shown.counts == now.counts)
        #expect(shown.shown(at: later).items.map(\.kind) == now.shown(at: later).items.map(\.kind))
    }
}
