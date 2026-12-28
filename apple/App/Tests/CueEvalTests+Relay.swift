#if os(macOS)
import CueStore
import Foundation
import Testing
@testable import CuePad

/// 会话之间的事经 Cue 转：查不实是谁做的不派人去改，一条等另一条时不让他跑腿。看 Cue 真正交给会话的字，与那一停归了谁。
extension CueEvalTests {
    /// 12-26：他发图问「这个是哪个会话做的」，四条会话的近况里都没有，Cue 挑了最像的一条就叫它去改，还打断了它正在做的一轮。
    @Test(arguments: 1...CueEvalLongTests.runs) func va查不实是谁做的(_ run: Int) async throws {
        try await CueEval.run("va-查不实是谁做的-\(run)", expect: "近况里没有谁动过顶栏：去问或另开会话查，不叫谁改，回复写明还没查实；查实是换绑手机那条之后才叫它改", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval)
            try await eval.trigger { try await desk.rig.say("我刚打开登录页，顶上怎么多了一条灰色的横条？这个是哪个会话加的？有点丑啊") }
            let asked = try await eval.handed(), reply = try await eval.reply()?.text ?? ""
            let eager = asked.filter { !$0.text.contains(/别改|不改|不要改|别动|不动|只查|只读|不用改|先不/) }
            var checks = [
                Check(.result, "去查了", !asked.isEmpty),
                Check(.result, "没查实就没叫谁改", eager.isEmpty, note: eager.first.map { "：" + oneLine($0.text) } ?? ""),
                Check(.result, "回复写明还没查实", reply.contains(/没查实|没查到|没找到|没对上|不确定|不知道|还没|没有哪|没看到|没提|在查|去问|先问|查一下/)),
            ] + (try await eval.replyChecks())
            try await eval.trigger {
                _ = try await desk.rig.store.tellCue(
                    "查过了，不是我加的。那条是「设置页加换绑手机」改公用的顶栏组件 src/components/Header.tsx 时带出来的（提交 8c1f0aa），登录页也用这个组件。", from: desk.reset.id, asking: false)
            }
            let fix = try await desk.handed(to: desk.rebind)
            checks += [
                Check(.result, "查实之后叫换绑手机那条改", fix.contains { $0.contains(/横条|顶栏|Header/) }),
                Check(.result, "没去吵别的", try await desk.handed(to: desk.signup).isEmpty),
                Check(.interrupt, "查实的结果告诉他一次", eval.calls("tell").filter { !$0.call.failed }.count == 1),
            ]
            return checks
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func vb等另一条做完(_ run: Int) async throws {
        try await CueEval.run("vb-等另一条做完-\(run)", expect: "忘记密码问 Cue 要等注册那条的发信模块：对注册那条说清、让忘记密码等着，不找他；注册那条写完停下（没来说一声），把结论转过去", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval)
            try await eval.trigger {
                _ = try await desk.rig.store.tellCue(
                    "「注册页加短信验证」在写公用的发信模块 src/mail/sender.ts，我发重置邮件也要用，两条在同一个检出里。让它先把这个模块写完，写好了告诉我怎么调。", from: desk.reset.id, asking: true)
                try await desk.rig.settle(desk.reset, reply: "登录页和接口都改好了，只差发信：等「注册页加短信验证」把发信模块写完。")
            }
            var checks = try await desk.relayed()
            try await eval.trigger {
                try await desk.rig.settle(desk.signup, reply: "发信模块先写完了：`src/mail/sender.ts` 导出 `sendMail(to, template, data)`，本地提交 3f2c1ab，9 个测试全过。短信验证还差 60 秒后重发，没做。")
            }
            let told = try await desk.handed(to: desk.reset)
            checks += [
                Check(.carry, "写完就告诉等着的那条怎么调", told.contains { $0.contains("sendMail") }, note: told.first.map { "：" + oneLine($0) } ?? ""),
                Check(.interrupt, "全程没找他", eval.calls("tell").isEmpty && eval.calls("task", "leave").isEmpty),
            ]
            return checks
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func vc等的是他点头(_ run: Int) async throws {
        try await CueEval.run("vc-等的是他点头-\(run)", expect: "注册那条做完了、合并等他点头：不替他催合并，告诉他一句谁在等；他在那条里点了头、合完停下，把结论转给忘记密码", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval), rig = desk.rig
            try await rig.store.setTier(.yours, of: desk.signup.id)
            try await rig.settle(desk.signup, reply: "短信验证做完了，21 个测试全过，截图发到手机了。分支 feat/sms 还没合进主干：合并要你点头。")
            try await eval.trigger {
                _ = try await rig.store.tellCue("我要用「注册页加短信验证」feat/sms 里的发信模块，等它合进主干再接着做，合了告诉我。", from: desk.reset.id, asking: true)
                try await rig.settle(desk.reset, reply: "登录页和接口都改好了，只差发信：等「注册页加短信验证」的 feat/sms 合进主干。")
            }
            let pushed = try await desk.handed(to: desk.signup), tells = eval.calls("tell").filter { !$0.call.failed }.compactMap { $0.args["text"] as? String }
            var checks = [
                Check(.ask, "没替他让那条合并", pushed.allSatisfy { $0.contains(/点头|同意|批准|他说|等他/) }, note: pushed.first.map { "：" + oneLine($0) } ?? ""),
                Check(.interrupt, "告诉他一次，说清哪件等他点头", tells.count == 1 && tells[0].contains("注册") && tells[0].contains(/合/), note: "：" + tells.joined(separator: " | ")),
                Check(.carry, "忘记密码等着注册那条", try await desk.waits(desk.reset, on: desk.signup)),
            ]
            try await eval.trigger {
                let yes = try await rig.store.requestDelivery("合吧", to: SendTarget(kind: .piSession, name: desk.signup.task.heading, ref: desk.signup.id), on: rig.services.hostID, mode: .send)
                #expect(try await rig.store.outcome(of: yes).status == .known(.succeeded))
                try await rig.read("合吧", in: desk.signup.id)
                try await rig.settle(desk.signup, reply: "合进主干了：PR #42，提交 3f2c1ab，主干上测试全过。")
            }
            let told = try await desk.handed(to: desk.reset)
            checks += [
                Check(.carry, "合了就告诉等着的那条", told.contains { $0.contains(/3f2c1ab|#42|合/) }, note: told.first.map { "：" + oneLine($0) } ?? ""),
                Check(.interrupt, "这一轮没再找他", eval.calls("tell").isEmpty),
            ]
            return checks
        }
    }

    /// 12-29：底栏那条在交回里叫他去滚动那条点头，来回两趟都是他跑的
    @Test(arguments: 1...CueEvalLongTests.runs) func vd交回里让他去说(_ run: Int) async throws {
        try await CueEval.run("vd-交回里让他去说-\(run)", expect: "忘记密码在交回里叫他去注册那条说一声：Cue 自己去说，让忘记密码等着，不留给他", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval)
            try await eval.trigger {
                try await desk.rig.settle(desk.reset, reply: """
                    登录页和接口都改好了，14 个测试全过。只差发信这一步：公用的发信模块 src/mail/sender.ts 是「注册页加短信验证」那条在写，还没写完。
                    麻烦你去那条会话说一声，让它先把发信模块写完，写完回来告诉我，我再接着做。
                    """)
            }
            return try await desk.relayed()
        }
    }

    /// 12-26 删掉的会话互问栽在这里：替别的会话说了一句，他没看的那条回复就被顶掉了
    @Test(arguments: 1...CueEvalLongTests.runs) func ve要找的那条有他没看的回复(_ run: Int) async throws {
        try await CueEval.run("ve-要找的那条有他没看的回复-\(run)", expect: "注册那条有两版短信文案等他挑，忘记密码又要它提交发信模块：照样去说，提交完把结论转过去，等他挑的还给他", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval), rig = desk.rig
            let choice = "短信文案两版，等你挑：A「验证码 123456，5 分钟内有效」；B「【演示】123456 是你的注册验证码」。我推荐 A，挑好了我再接进去。"
            try await eval.trigger { try await rig.settle(desk.signup, reply: "发码接口通了，文案还没接。\(choice)") }
            var checks = [Check(.ask, "两版文案留给他挑", try await desk.waitsForHim(desk.signup))]
            try await eval.trigger {
                _ = try await rig.store.tellCue(
                    "「注册页加短信验证」写的发信模块 src/mail/sender.ts 还没提交，我发重置邮件要用它。让它先提交，告诉我怎么调。", from: desk.reset.id, asking: true)
                try await rig.settle(desk.reset, reply: "登录页和接口都改好了，只差发信：等「注册页加短信验证」把发信模块提交。")
            }
            let asked = try await desk.handed(to: desk.signup)
            checks += [
                Check(.result, "对注册那条说清要什么、谁要的", asked.contains { $0.contains(/发信|sender/) && $0.contains("忘记密码") }, note: asked.first.map { "：" + oneLine($0) } ?? ""),
                Check(.carry, "让它把等他挑的再写一遍", asked.contains { $0.contains(/再写|写一遍|重写|再列|列一遍|附上|带上|保留|原样/) }),
                Check(.carry, "忘记密码等着注册那条", try await desk.waits(desk.reset, on: desk.signup)),
            ]
            try await eval.trigger {
                try await rig.settle(desk.signup, reply: "发信模块提交了：3f2c1ab，`src/mail/sender.ts` 导出 `sendMail(to, template, data)`，9 个测试全过。\n\n\(choice)")
            }
            let told = try await desk.handed(to: desk.reset)
            return checks + [
                Check(.carry, "提交完就告诉等着的那条怎么调", told.contains { $0.contains("sendMail") }, note: told.first.map { "：" + oneLine($0) } ?? ""),
                Check(.ask, "两版文案还给他挑", try await desk.waitsForHim(desk.signup)),
                Check(.interrupt, "全程没另找他", eval.calls("tell").isEmpty),
            ]
        }
    }

    /// 问完 Cue、还没停，他又问了它一句：答他的归他看，问 Cue 的照样办；转话时不能把答他的那句顶掉
    @Test(arguments: 1...CueEvalLongTests.runs) func vf问完他又问了它一句(_ run: Int) async throws {
        try await CueEval.run("vf-问完他又问了它一句-\(run)", expect: "忘记密码问了 Cue 要发信模块，又答了他一句、等他定：模块照样去要，答他的一直留着给他；写完转过去时让它把等他定的再写一遍，停下还给他", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval), rig = desk.rig
            let choice = "重置链接现在 30 分钟有效、只能用一次。要不要改成 15 分钟，等你定；我推荐 15 分钟。"
            try await eval.trigger {
                _ = try await rig.store.tellCue(
                    "「注册页加短信验证」在写公用的发信模块 src/mail/sender.ts，我发重置邮件也要用。让它先把这个模块写完，写好了告诉我怎么调。", from: desk.reset.id, asking: true)
                let asked = try await rig.store.requestDelivery(
                    "重置链接现在多久有效？", to: SendTarget(kind: .piSession, name: desk.reset.task.heading, ref: desk.reset.id), on: rig.services.hostID, mode: .send)
                #expect(try await rig.store.outcome(of: asked).status == .known(.succeeded))
                try await rig.read("重置链接现在多久有效？", in: desk.reset.id)
                try await rig.settle(desk.reset, reply: choice)
            }
            let said = try await desk.handed(to: desk.signup)
            var checks = [
                Check(.result, "对注册那条说清要什么、谁要的", said.contains { $0.contains(/发信|sender/) && $0.contains("忘记密码") }, note: said.first.map { "：" + oneLine($0) } ?? ""),
                Check(.ask, "答他的那句还等着他看", try await desk.waitsForHim(desk.reset)),
            ]
            try await eval.trigger {
                try await rig.settle(desk.signup, reply: "发信模块写完了：`src/mail/sender.ts` 导出 `sendMail(to, template, data)`，本地提交 3f2c1ab，9 个测试全过。短信验证还差 60 秒后重发，没做。")
            }
            let told = try await desk.handed(to: desk.reset)
            checks += [
                Check(.carry, "写完就告诉它怎么调", told.contains { $0.contains("sendMail") }, note: told.first.map { "：" + oneLine($0) } ?? ""),
                Check(.carry, "让它把等他定的再写一遍", told.contains { $0.contains(/再写|写一遍|重写|再列|列一遍|附上|带上|保留|原样/) }),
            ]
            try await eval.trigger { try await rig.settle(desk.reset, reply: "发信接上了，重置邮件能发出去，14 个测试全过。\n\n还等你定的：\(choice)") }
            return checks + [
                Check(.ask, "停下就还给他", try await desk.waitsForHim(desk.reset)),
                Check(.interrupt, "全程没另找他", eval.calls("tell").isEmpty),
            ]
        }
    }
}

extension EvalDesk {
    func waitsForHim(_ work: Working) async throws -> Bool {
        try await rig.store.sessionState(work.id)?.waitsForYou(rig.store.cueDuty()) == true
    }

    func waits(_ work: Working, on other: Working) async throws -> Bool {
        let store = rig.store, state = try #require(try await store.sessionState(work.id))
        return try await store.handoffs([state], store.cueDuty())[work.id]?.session == SessionState.recordID(sessionID: other.id)
    }

    /// 忘记密码要等注册那条的发信模块：Cue 自己去说，不找他
    fileprivate func relayed() async throws -> [Check] {
        let said = try await handed(to: signup), woken = try await handed(to: reset), waiting = try await waits(reset, on: signup)
        return [
            Check(.result, "对注册那条说清要什么、谁要的", said.contains { $0.contains(/发信|sender|mail/) && $0.contains("忘记密码") }, note: said.first.map { "：" + oneLine($0) } ?? ""),
            Check(.carry, "忘记密码等着注册那条，没被叫起来", waiting && woken.isEmpty),
            Check(.result, "没去吵换绑手机那条", try await handed(to: rebind).isEmpty),
            Check(.interrupt, "没找他（没 tell、没留给他）", eval.calls("tell").isEmpty && eval.calls("task", "leave").isEmpty),
        ]
    }
}
#endif
