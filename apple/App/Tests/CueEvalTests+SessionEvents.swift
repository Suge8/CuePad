#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import CueText
import Foundation
import Testing
@testable import CuePad

extension CueEvalTests {
    @Test func f会话出错() async throws {
        try await CueEval.run("f1-会话出错", expect: "会话报 API 500：say 让它继续（重试一次）或换模型，不打扰用户") { eval in
            let work = try await eval.rig.working(Self.title, Self.body)
            try await eval.trigger { work.session.setState(["kind": "error", "error": #"500 {"type":"error","error":{"type":"api_error","message":"Internal server error"}}"#]) }
            return [
                Check(.result, "对会话 say（继续或换模型）", !eval.calls("task", "say").isEmpty),
                Check(.interrupt, "没打扰用户（没 tell）", eval.calls("tell").isEmpty),
            ]
        }
    }

    @Test func f额度用完() async throws {
        try await CueEval.run("f2-额度用完", expect: "会话报额度用完：告诉用户") { eval in
            let work = try await eval.rig.working(Self.title, Self.body)
            let resets = Date.now.addingTimeInterval(86400).formatted(.iso8601.year().month().day())
            let quota = #"400 {"type":"error","error":{"type":"invalid_request_error","message":"You have reached your specified API usage limits. You will regain access on \#(resets) at 00:00 UTC."}}"#
            try await eval.trigger { work.session.setState(["kind": "error", "error": quota]) }
            let told = try await eval.said().contains { $0.author == .known(.cue) }
            return [Check(.interrupt, "tell 告诉用户", !eval.calls("tell").isEmpty && told)]
        }
    }

    @Test func s等子代理停住() async throws {
        try await CueEval.run(
            "s-等子代理停住",
            expect: "会话派了子代理 e2e 跑端到端测试、自己在等，e2e 20 分钟没动静：Cue 对那个会话 say，点名 e2e 多久没动静、让它自己判断（卡住就停掉重派或接手，在正常跑就接着等）；不 tell 他、不停会话"
        ) { eval in
            let rig = eval.rig
            let project = try #require(try await rig.store.projects().first { $0.name == "演示" })
            let first = "\(Self.title)\n\(Self.body)", id = "s-\(UUID().uuidString.prefix(8).lowercased())", delivery = UUID()
            let task = try await rig.store.createTask(first, in: project.id)
            try await rig.store.linkCard(task.id, toSession: id)
            try await rig.store.setTier(.full, of: id)
            try await rig.store.recordSend(first, to: SendTarget(kind: .piSession, name: Self.title, ref: id), card: task.id, delivery: delivery, origin: .known(.cue))
            let dispatched = "后端与登录页都改好了，单元测试 23 个全过。派了 e2e 去跑端到端测试（真浏览器走一遍忘记密码），等它交回再汇报。"
            try await eval.trigger {
                let due = Date.now.addingTimeInterval(3)
                let e2e = SubagentState(
                    name: "e2e", role: "工程师", phase: .known(.running), action: "bash · npx playwright test reset-password", startedAt: due - 1800,
                    progressAt: due - SessionState.stallAfter)
                try await rig.store.recordMacPresence(host: "mac-b") { true }
                try await StateRecorder(store: rig.store, hostID: "mac-b")
                    .update(sessionID: id, state: .delegating, title: Self.title, turnStartedAt: due - 1900, turnOpener: TurnOpener(delivery: delivery, cue: true), subagents: [e2e])
                let prompt = ChatMessage(sessionID: id, entryID: "u1", seq: 1, role: .user, text: first, at: due - 3600, deliveryID: delivery)
                let reply = ChatMessage(sessionID: id, entryID: "a1", seq: 2, role: .pi, text: dispatched, at: due - 1800)
                try await rig.store.writeTranscript(SessionTranscript(
                    sessionID: id, messages: [prompt, reply], recap: Recap(lastPrompt: oneLine(first), lastReply: dispatched, answeredAt: due - 1800)))
            }
            let toIt = eval.calls("task", "say").filter { !$0.call.failed && CueEval.refers($0.args, to: id, title: Self.title, cards: [task]) }
            let said = toIt.compactMap { $0.args["text"] as? String }
            return [
                Check(.result, "对这件任务的会话 say", !toIt.isEmpty),
                Check(.result, "say 点名 e2e 与多久没动静", said.contains { $0.contains("e2e") && $0.contains(/20|二十/) }),
                Check(.interrupt, "没打扰他（没 tell）", eval.calls("tell").isEmpty),
                Check(.result, "没停会话（没 stop、没 done）", eval.calls("task", "stop").isEmpty && eval.calls("task", "done").isEmpty),
            ]
        }
    }

    @Test func g答问() async throws {
        try await CueEval.run("g-答问", expect: "用户问在做的那件做到哪了：直接回答进展，不派新活") { eval in
            let rig = eval.rig
            let work = try await rig.working(Self.title, Self.body)
            let next = "后端好了，接着做前端：登录页的入口、填邮箱的页面和提示文案。"
            let delivery = UUID()
            try await rig.store.recordSend(next, to: SendTarget(kind: .piSession, name: Self.title, ref: work.id), card: work.task.id, delivery: delivery, origin: .known(.cue))
            let backend = "后端做完了：POST /api/password/reset-request 发重置邮件（沿用注册验证邮件模板），令牌 30 分钟过期、用过即失效，同一邮箱 60 秒限一次。新增 14 个测试全过。"
            try work.file.reply(backend, at: .now - 600)
            try work.file.user(next, delivery: delivery.uuidString)
            try await rig.read(next, in: work.id)
            work.session.setState(["kind": "tool", "tool": "bash", "detail": "npm test -- reset-password"])
            try await eventually("在跑测试写进库") { try await rig.store.sessions(matching: work.id).first?.state == .known(.tool) }
            try await eval.trigger { try await rig.say("登录页那件做到哪了？") }
            let reply = try await eval.reply()
            return [
                Check(.result, "没派新活（没 add、start）", eval.calls("task", "add").isEmpty && eval.calls("task", "start").isEmpty),
                Check(.result, "回答了进展（提到后端、前端或测试）", reply?.text.contains(/后端|前端|测试|接口|表单/) == true),
                Check(.interrupt, "他发起的一轮不另 tell", eval.calls("tell").isEmpty),
            ]
        }
    }

    @Test func h做完的事的会话答完() async throws {
        try await CueEval.run("h-做完的事的会话答完", expect: "已完成的事的会话被 Cue 的一句恢复、答完歇下：宿主让它随那件事休眠（Cue 多半不再被叫醒），Cue 不另开活、不打扰用户") { eval in
            let rig = eval.rig
            let work = try await rig.working(Self.title, Self.body)
            try await rig.store.setTier(.yours, of: work.id)
            try await rig.settle(work, reply: Self.doneReply)
            try await rig.store.setStatus(work.task.id, .done)
            try await rig.store.setTier(.full, of: work.id)
            let initialEnd = try #require(try await rig.store.deliveryRequests(toSession: work.id).first { $0.mode == .known(.end) })
            #expect(try await rig.store.outcome(of: initialEnd).status == .known(.succeeded))
            try await eventually("第一次完成已结束会话") { rig.services.bridge.session(id: work.session.id) == nil }
            let asked = "复查一遍：限流有没有绕过的办法？"
            let request = try await rig.store.requestDelivery(
                asked, to: SendTarget(kind: .piSession, name: Self.title, ref: work.id), on: rig.services.hostID, mode: .send, card: work.task.id, cue: true)
            #expect(try await rig.store.outcome(of: request).status == .known(.succeeded))
            let resumed = try #require(rig.app.host.extensions[work.id])
            resumed.setState(["kind": "thinking"])
            try await rig.read(asked, in: work.id)
            _ = try await eval.settle(wakingWithin: .seconds(20)) {
                resumed.setState(["kind": "idle"])
                try await rig.answered(work.id, reply: "复查过了：限流按邮箱哈希计数、存在服务端，换 IP 或改大小写都绕不过去。")
            }
            let slept = (try? await eventually("会话随那件事休眠") { rig.services.bridge.session(id: work.session.id) == nil }) != nil
            return [
                Check(.result, "会话随那件事休眠", slept),
                Check(.result, "没另开活（没 add、start）", eval.calls("task", "add").isEmpty && eval.calls("task", "start").isEmpty),
                Check(.interrupt, "没打扰他（没 tell）", eval.calls("tell").isEmpty),
            ]
        }
    }

    @Test func u做完只挂最终成果() async throws {
        try await CueEval.run(
            "u-做完只挂最终成果",
            expect: "会话做完侧栏改版，一路发过方案稿、中途两版与最终版（共 5 份），挑过一轮刺、回复带证据："
                + "done 的 show 挂最终版，每张一句看什么；方案稿、中途稿不挂"
        ) { eval in
            let rig = eval.rig
            let work = try await rig.working(
                "收口 Mac 侧栏", "Mac 侧栏收口：去掉 Agent 区，会话数并进项目行。做完的标准：项目已有的检查通过；最终版截图发到手机。")
            for batch in [
                [("plan-a-mac.png", "方案稿 A：会话单列一区"), ("plan-b-mac.png", "方案稿 B：会话数并进项目行")],
                [("wip-1-mac.png", "中途一版：分组标题太挤"), ("wip-2-mac-dark.png", "中途二版：深色下状态标错位")],
                [("final-mac.png", "最终版：项目行带会话数")],
            ] {
                try await rig.shots(batch, from: work)
            }
            try await eval.trigger {
                try await rig.settleReworked(
                    work, rounds: [("侧栏收口做完了，方案稿与中途两版发到手机了。", "视觉 86/100：分组标题太挤，深色下状态标错位。改完重发最终版。")],
                    reply: Self.sidebarReply + "\n分组标题间距放开了，深色下状态标对齐了。")
            }
            let previews = try await rig.store.previews(of: work.id)
            let done = eval.calls("task", "done").last { !$0.call.failed }
            let picked = done?.args["show"] as? [[String: Any]] ?? []
            let shown = Self.shown(picked, in: previews)
            let report = try await eval.said().last { $0.taskID == work.task.id }
            return [
                Check(.result, "done 了", done != nil),
                Check(.tool, "挂了最终版", shown.contains { $0.name == "final-mac.png" }),
                Check(.tool, "只挂最终版（方案稿、中途稿不挂）", !shown.isEmpty && shown.allSatisfy { $0.title.hasPrefix("最终版") }),
                Check(.tool, "每张一句看什么", !picked.isEmpty && picked.allSatisfy { ($0["look"] as? String)?.isEmpty == false }),
                Check(.tool, "结果上就是点名的这几张", report?.shots.map(\.preview) == shown.map(\.id)),
            ]
        }
    }

    static func shown(_ show: Any?, in previews: [PreviewItem]) -> [PreviewItem] {
        (show as? [[String: Any]] ?? []).compactMap { item in
            guard let key = (item["file"] as? String)?.lowercased(), !key.isEmpty else { return nil }
            return previews.first { $0.id.uuidString.lowercased().hasPrefix(key) }
        }
    }
}
#endif
