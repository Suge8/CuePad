#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 被问的会话他眼里的那一停（`SessionState.yourStop`）：他没读的、留给他的，同伴问过答完照旧，同伴那一轮的回答不算进去。
extension AskTests {
    /// 他眼里的这条会话：状态、没读到什么时候（读过了是空）、它的任务在看板上排在哪一档。
    func looks(_ session: String) async throws -> (status: SessionShown.Status, unreadUntil: Date?, tier: BoardPulse.Tier) {
        let state = try #require(try await services.store.sessionState(session))
        let marks = try await services.store.sessionMarks()[session]
        let shown = SessionShown(state, marks: marks, cue: try await services.store.cueDuty(), at: .always())
        let tier = await MainActor.run { BoardPulse(shown: shown, session: state).tier }
        return (shown.status, state.isUnread(marks, at: .now) ? state.unreadUntil(marks) : nil, tier)
    }

    @Test func 他没读的回复_同伴问过答完后仍没读_看板上位置不变_他读过之后同没被问过一样() async throws {
        let sessions = try await hosted("asker", "target")
        try await userTalks("看看日志", to: "target")
        try answers("日志没问题", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.answered == true }
        let before = try await looks("target")
        #expect(before.status == .unread && before.unreadUntil != nil && before.tier == .needsYou, "\(before)")

        try await userTalks("问问 target", to: "asker")
        let asking = try agentRuns("ask", "target", "日志放哪了？", "--wait", "60", "--json", in: "asker")
        try await eventually("对方收到这句") { sessions["target"]?.messages.count == 2 }
        try answers("在 /var/log", in: "target")
        let answer = try await asking.json()
        #expect(answer["status"] as? String == "answered" && answer["reply"] as? String == "在 /var/log", "\(answer)")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.askedBy == "asker" && $0?.answered == true }

        let after = try await looks("target")
        #expect(after.status == before.status && after.unreadUntil == before.unreadUntil && after.tier == before.tier, "同伴的回答不算进去：\(after)")

        try await userReads("target")
        let read = try await looks("target")
        #expect(read.status == .idle && read.unreadUntil == nil && read.tier == .resting, "\(read)")
        try await services.store.mark(.sessionUnread("target"), at: .now.addingTimeInterval(1))
        #expect(try await looks("target").status == .unread, "照样能标成没读")
    }

    /// Cue 留给他的那条被问、同伴那一轮出错：Cue 这时改名单不清掉它（仍按问之前那一停认）。他在失败卡上点重跑：出错结束了同伴那一段，
    /// 重跑的一轮还给他那句，答完是他的新一停，同他自己的一轮一样报给 Cue。
    @Test func Cue留给你的那条被问_那一轮出错时Cue改名单也不丢_他点重跑的一轮还给他() async throws {
        _ = try await services.store.updateCueProfile {
            $0.hostID = "mac-cue"
            $0.enabledAt = .now
        }
        try await services.store.recordMacPresence(host: "mac-cue") { true }
        let sessions = try await hosted("asker", "handed", "other")
        var mine: [String: DeliveryRequest] = [:]
        for session in ["handed", "other"] {
            try await services.store.setTier(.push, of: session)
            mine[session] = try await userTalks("你说说", to: session)
            try answers("说完了", in: session)
            _ = try await eventually(services.store, { try $0.sessionState(session) }) { $0?.state == .known(.settled) && $0?.answered == true }
        }
        try await services.store.leaveToYou("handed")

        try await userTalks("问问 handed", to: "asker")
        _ = try await agentRuns("ask", "handed", "你那边呢？", "--json", in: "asker").json()
        let handed = try #require(sessions["handed"])
        try await eventually("handed 收到") { handed.messages.count == 2 }
        handed.setState(["kind": "thinking"])
        handed.setState(["kind": "error", "error": "模型挂了"])
        let failed = try await eventually(services.store, { try $0.sessionState("handed") }) { $0?.state == .known(.error) && $0?.askedBy == "asker" }
        try await services.store.leaveToYou("other")
        let waiting = try await Set(services.store.sessionsAwaitingReply().map(\.sessionID)).subtracting(["asker"])
        #expect(waiting == ["handed", "other"], "出错时 Cue 改名单把留给他的那条清掉了：\(waiting)")

        let stopped = try #require(failed)
        _ = await Workspace(services: services).retry(stopped).value
        try await eventually("重跑交到 handed") { handed.commands.contains { $0.json["t"] as? String == "retry" } }
        try answers("好了", in: "handed")
        let done = try #require(try await eventually(services.store, { try $0.sessionState("handed") }) {
            $0?.state == .known(.settled) && $0?.lastReply == "好了" && $0?.answered == true
        })
        #expect(done.askedBy == nil && done.turnOpener?.delivery == mine["handed"]?.id, "重跑的一轮：\(String(describing: done.turnOpener))")
        let reported = try await services.store.cueChanges(after: CueMarks(0)).filter { $0.session?.sessionID == "handed" && $0.kind == .settled }
        #expect(reported.map(\.at) == [done.stateSince], "重跑答完没像他自己的一轮那样报给 Cue：\(reported.map(\.at))")
    }

    @Test func Cue值班时留给你的回复_同伴问过答完后仍留给你_不再推一次() async throws {
        _ = try await services.store.updateCueProfile {
            $0.hostID = "mac-cue"
            $0.enabledAt = .now
        }
        try await services.store.recordMacPresence(host: "mac-cue") { true }
        let sessions = try await hosted("asker", "mine", "handed")
        try await services.store.setTier(.push, of: "handed")
        try await userTalks("你说说", to: "mine")
        try answers("说完了", in: "mine")
        try await userTalks("你也说说", to: "handed")
        try answers("也说完了", in: "handed")
        _ = try await eventually(services.store, { try $0.sessionState("handed") }) { $0?.state == .known(.settled) && $0?.answered == true }
        try await services.store.leaveToYou("handed")
        let waiting = try await eventually(services.store, { try Set($0.sessionsAwaitingReply().map(\.sessionID)) }) { $0 == ["mine", "handed"] }
        func stops() async throws -> [String: YourStop] {
            Dictionary(uniqueKeysWithValues: try await services.store.allSessionStates().filter { waiting.contains($0.sessionID) }.map { ($0.sessionID, $0.yourStop) })
        }
        let before = try await stops()

        for (session, question) in [("mine", "你那边好了吗？"), ("handed", "你那边呢？")] {
            try await userTalks("问问 \(session)", to: "asker")
            let asking = try agentRuns("ask", session, question, "--wait", "60", "--json", in: "asker")
            try await eventually("\(session) 收到") { sessions[session]?.messages.count == 2 }
            try answers("好了", in: session)
            #expect(try await asking.json()["status"] as? String == "answered")
            _ = try await eventually(services.store, { try $0.sessionState(session) }) { $0?.askedBy == "asker" && $0?.answered == true }
            try answers("问完了", in: "asker")
        }

        let mineNow = try await Set(services.store.sessionsAwaitingReply().map(\.sessionID)).subtracting(["asker"])
        #expect(mineNow == waiting, "仍留给你")
        #expect(try await stops() == before, "还是问之前那一停")
        for session in waiting {
            #expect(try await looks(session).status == .awaitsReply)
            let entry = CueLeft(stopOf: try #require(try await services.store.sessionState(session)))
            #expect(try await services.store.flagLeftToYou(entry, host: TestApp.hostID) == nil, "那一停报过了，不再推")
            #expect(try await services.store.sessionState(session)?.notify == nil)
        }
    }

    /// 审查（12-25）：交给 Cue 的会话被他叫停，不报给 Cue、进「等你」；同伴问过、答完，仍按他叫停的那一停算。
    @Test func 他叫停的会话_进等你不报给Cue_同伴问过答完后仍是() async throws {
        try await cueOnDuty()
        let sessions = try await hosted("asker", "target"), target = try #require(sessions["target"])
        try await services.store.setTier(.full, of: "target")
        try await userTalks("数到一百", to: "target")
        let ack = target.onCommand
        target.onCommand = { [weak target] connection, command in
            if command["t"] as? String == "abort" { target?.setState(["kind": "idle"]) }
            return ack(connection, command)
        }
        _ = try await services.store.requestStop(of: SendTarget(kind: .piSession, name: "target", ref: "target"), on: TestApp.hostID)
        try await eventually("停下") { try await services.store.sessionState("target")?.state == .known(.settled) }
        try #require(rig.host.sessionFiles["target"]).reply("数到三")
        func yours() async throws -> Bool {
            let told = try await services.store.cueChanges(after: CueMarks(0)).contains { $0.session?.sessionID == "target" }
            let waiting = try await services.store.sessionsAwaitingReply().contains { $0.sessionID == "target" }
            return waiting && !told
        }
        try await eventually("进「等你」，不报给 Cue") { try await yours() }
        try await askedOnce(sessions)
        #expect(try await yours(), "同伴问过之后仍是他叫停的那一停")
    }

    /// Cue 面板（灵动岛、小组件读同一份）里留给他回的那一项，时刻按他眼里那一停：同伴问过、答完，不挪到同伴歇下那一刻。
    @Test func Cue留给他回的那条被问过_Cue面板那一项的时刻仍是问之前那一停() async throws {
        try await cueOnDuty()
        let sessions = try await hosted("asker", "handed")
        try await services.store.setTier(.push, of: "handed")
        try await userTalks("你说说", to: "handed")
        try answers("说完了", in: "handed")
        let stopped = try #require(try await eventually(services.store, { try $0.sessionState("handed") }) {
            $0?.state == .known(.settled) && $0?.answered == true
        })
        try await services.store.leaveToYou("handed")
        func shown() async throws -> CueNow.Item? {
            CueNow(try await CueDigest.read(from: services.store), at: .always(), local: .init(waiting: nil, here: nil)).items.first { $0.kind == .reply }
        }
        #expect(try await shown()?.since == stopped.stateSince, "前提：留给他回的那一项")
        try await Task.sleep(for: .milliseconds(5))
        try await askedOnce(sessions, target: "handed")
        let item = try await shown()
        #expect(item?.since == stopped.stateSince, "那一项的时刻：\(String(describing: item?.since))，问之前那一停 \(stopped.stateSince)")
    }

    /// Cue 把这条会话停下的事交给了别处（近况那一行写"等「X」做完"，`CueHandoff`）：同伴随后来问、答完，那一行仍在，
    /// 按问之前那一停找到交出去的那一轮。
    @Test func Cue把这一停交给别处之后被问过_等别处做完那一行仍在() async throws {
        let sessions = try await hosted("asker", "handed", "worker")
        try await userTalks("你说说", to: "handed")
        try answers("说完了", in: "handed")
        let stopped = try #require(try await eventually(services.store, { try $0.sessionState("handed") }) {
            $0?.state == .known(.settled) && $0?.answered == true
        })
        try await userTalks("接着做", to: "worker")
        let worker = try #require(try await services.store.sessionState("worker"))
        try await Task.sleep(for: .milliseconds(5))
        try await services.store.recordCueRound(nil, startedAt: .now, answersYou: false, tools: ChatMessage.Tools(steps: 2, items: [
            .init(kind: .read, target: "handed", name: "handed", session: stopped.id),
            .init(kind: .talk, target: "worker", name: "worker", session: worker.id),
        ]))
        func handoff() async throws -> CueHandoff? { try await SessionFeed.Page.read(from: services.store).handoffs["handed"] }
        #expect(try await handoff()?.place == worker.id, "前提：Cue 把它交给了 worker")
        try await askedOnce(sessions, target: "handed")
        #expect(try await handoff()?.place == worker.id, "同伴问过之后，等 worker 做完那一行没了")
    }

    /// Cue 醒来时这条停着、这一轮没给它去处；收尾时（`leaveUnattended`）同伴问出的一轮正在跑。替他留下的那一条按问之前那一停记，
    /// 同伴那一轮答完它仍留给他。
    @Test func Cue这一轮没给去处的那条_收尾时同伴那一轮在跑_问完仍留给他() async throws {
        try await cueOnDuty()
        let sessions = try await hosted("asker", "handed")
        try await services.store.setTier(.push, of: "handed")
        try await userTalks("你说说", to: "handed")
        try answers("说完了", in: "handed")
        let stopped = try #require(try await eventually(services.store, { try $0.sessionState("handed") }) {
            $0?.state == .known(.settled) && $0?.answered == true
        })
        #expect(try await !services.store.sessionsAwaitingReply().map(\.sessionID).contains("handed"), "前提：还没留给他")
        let stop = CueLeft(stopOf: stopped)
        try await userTalks("问问 handed", to: "asker")
        let asking = try agentRuns("ask", "handed", "你那边呢？", "--wait", "60", "--json", in: "asker")
        try await eventually("handed 收到") { sessions["handed"]?.messages.count == 2 }
        sessions["handed"]?.setState(["kind": "thinking"])
        try await eventually("handed 在答同伴") { try await services.store.sessionState("handed")?.askedBy == "asker" }
        #expect(try await services.store.leaveUnattended(stop, given: []) != nil, "收尾时替他留下")
        try answers("好了", in: "handed")
        #expect(try await asking.json()["status"] as? String == "answered")
        _ = try await eventually(services.store, { try $0.sessionState("handed") }) {
            $0?.state == .known(.settled) && $0?.askedBy == "asker" && $0?.answered == true
        }
        let waiting = try await Set(services.store.sessionsAwaitingReply().map(\.sessionID))
        #expect(waiting.contains("handed"), "替他留下的那条问完没了：\(waiting)")
    }
}
#endif
