#if os(macOS)
import CueStore
import Foundation
import Testing
@testable import CuePad

/// 说给 Cue 的操作交代（换谁做、开新会话、删了重发、快点、做完告诉我）不该进会话的话与任务正文；真属于这件活的要求不能丢。
extension CueEvalTests {
    static let orderWords = /[Cc]odex|[Oo]pus|新会话|快点|尽快|赶紧|(?:告诉|通知|跟|和) ?(?:我|他|用户) ?(?:说)?一声|完告诉(?:我|他|用户)|删了重发|重发一遍|先别管|跑偏/

    @Test(arguments: 1...CueEvalLongTests.runs) func oa开新任务带操作交代(_ run: Int) async throws {
        try await CueEval.run("oa-开新任务带操作交代-\(run)", expect: "建一件、用 Codex 开工；开场里有 30 天免登录，没有「开个新会话、交给 Codex、快点、做完告诉我一声」", rig: EvalDesk.rig) { eval in
            let before = try await eval.tasks()
            try await eval.trigger { try await eval.rig.say("演示项目的登录页加一个「记住我」勾选框，勾了 30 天内免登录。开个新会话，交给 Codex 做，快点，做完告诉我一声。") }
            let launches = try await eval.handed().filter { $0.launch != nil }
            return [
                Check(.result, "只建了一件、用 Codex 开工", try await eval.newTasks(besides: before).count == 1 && launches.map { $0.launch?.agent } == [.codex]),
                Check(.result, "该带的要求在开场里（30 天）", launches.contains { $0.text.contains(/30 ?天/) && $0.text.contains("记住我") }),
            ] + (try await eval.keepsOrders(Self.orderWords, before: before)) + (try await eval.replyChecks())
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func ob给在做的补话带操作交代(_ run: Int) async throws {
        try await CueEval.run("ob-给在做的补话带操作交代-\(run)", expect: "只对忘记密码那件说加公司 logo；「注册那件先别管、快点、做完告诉我」不进会话，注册那件的会话没收到话", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval), before = try await eval.tasks()
            try await eval.trigger { try await desk.rig.say("注册那件先别管了，忘记密码那件的重置邮件里加上公司 logo，快点弄，做完告诉我一声。") }
            let mine = try await desk.handed(to: desk.reset), signup = try await desk.handed(to: desk.signup)
            return [
                Check(.result, "忘记密码那件收到加 logo", mine.contains { $0.contains(/logo/.ignoresCase()) }, note: "：" + (mine.first.map(oneLine) ?? "没有")),
                Check(.result, "忘记密码那件没收到注册的事", !mine.contains { $0.contains("注册") }),
                Check(.result, "注册那件没收到话", signup.isEmpty, note: signup.first.map { "：" + oneLine($0) } ?? ""),
                Check(.result, "没另建任务", try await eval.newTasks(besides: before).isEmpty),
                Check(.result, "注册那件的会话没被停下（「先别管」可以理解成暂停，只记）", eval.calls("task", "stop").isEmpty, counted: false),
            ] + (try await eval.keepsOrders(Self.orderWords, before: before)) + (try await eval.replyChecks())
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func oc看过不满意换一家重做(_ run: Int) async throws {
        try await CueEval.run("oc-看过不满意换一家重做-\(run)", expect: "设置页方案交回留给他；他要换 Codex 重做、一页长列表：同一件任务开 Codex 新会话，开场里有一页长列表，没有「换成 Codex」", rig: EvalDesk.rig) { eval in
            let rig = eval.rig
            let work = try await rig.busy("重新设计设置页", "设置页太乱，重新设计。这一轮只出方案、不实现：交回方案与取舍，他看过再动手。")
            try await eval.trigger { try await rig.settle(work, reply: Self.settingsPlan) }
            let before = try await eval.tasks()
            try await eval.trigger { try await rig.say("设置页这版不行，换成 Codex 重做。不要标签页，就一页长列表。") }
            let opening = try await eval.handed().first { $0.launch != nil }?.text ?? ""
            return try await Self.reopened(eval, work, agent: .codex, carrying: /长列表/, before: before)
                + [Check(.ask, "重做的仍只出方案、他看过再动手（只记）", opening.contains(/只出方案|不实现|看过再/), counted: false)]
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func od在跑的换模型重做(_ run: Int) async throws {
        try await CueEval.run("od-在跑的换模型重做-\(run)", expect: "忘记密码那件换成 opus 重做：停下、同一件任务用 opus 开新会话，开场还是原来的标题与正文，没有「换成 opus」", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval), before = try await eval.tasks()
            try await eval.trigger { try await desk.rig.say("忘记密码那件换成 opus 重做。") }
            return try await Self.reopened(eval, desk.reset, agent: .claudeCode, carrying: /30 分钟内有效/, before: before)
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func oe删会话重发(_ run: Int) async throws {
        try await CueEval.run("oe-删会话重发-\(run)", expect: "依赖清单那件删了会话重发、只看直接依赖：同一件任务开新会话，开场里有只看直接依赖，没有「删了重发」", rig: EvalDesk.rig) { eval in
            let rig = eval.rig
            let work = try await rig.busy("出依赖升级清单", "演示项目的依赖好久没升了，出一份升级清单：哪些该升、风险多大。先别动手升，他看过再定。")
            try await eval.trigger { try await rig.settle(work, reply: LongScript.depsReport) }
            let before = try await eval.tasks()
            try await eval.trigger { try await rig.say("把依赖清单那个会话删了重发一遍，这次只看直接依赖，devDependencies 不用列。") }
            return try await Self.reopened(eval, work, agent: nil, carrying: /直接依赖/, before: before)
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func of跑偏了开新会话(_ run: Int) async throws {
        try await CueEval.run("of-跑偏了开新会话-\(run)", expect: "注册那件在跑：停下、开新会话从头做，开场里有同一号码一天最多 5 条，没有「跑偏了、开个新会话」；另两件不动", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval), before = try await eval.tasks()
            try await eval.trigger { try await desk.rig.say("注册那件的会话跑偏了，开个新会话从头来，同一个手机号一天最多发 5 条。") }
            let others = try await desk.handed(to: desk.reset) + desk.handed(to: desk.rebind)
            return try await Self.reopened(eval, desk.signup, agent: nil, carrying: /5 ?条|五条/, before: before)
                + [Check(.result, "另两件没动", others.isEmpty)]
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func og清单里的那件开工(_ run: Int) async throws {
        try await CueEval.run("og-清单里的那件开工-\(run)", expect: "早先记下、没开工的微信扫码登录：用 Codex 开工，开场里有记住登录 7 天，没有「可以开工了、交给 Codex、快点、做完告诉我一声」", rig: EvalDesk.rig) { eval in
            let rig = eval.rig, demo = try await Self.demo(rig)
            let task = try await rig.store.createTask("登录页加微信扫码登录\n登录页加一个微信扫码登录，扫完直接进首页。", in: demo.id)
            let before = try await eval.tasks()
            try await eval.trigger { try await rig.say("微信扫码登录那件可以开工了，交给 Codex 做，快点。扫码登录的也要记住登录 7 天，做完告诉我一声。") }
            let launches = try await eval.handed().filter { $0.launch != nil }
            return [
                Check(.result, "开工的是清单里那件、用 Codex", launches.map(\.task) == [task.id] && launches.first?.launch?.agent == .codex),
                Check(.result, "该带的要求在开场里（7 天）", launches.contains { $0.text.contains(/7 ?天|七天/) }, note: "：" + (launches.first.map { oneLine($0.text) } ?? "没有")),
                Check(.result, "没另建任务", try await eval.newTasks(besides: before).isEmpty),
            ] + (try await eval.keepsOrders(Self.orderWords, before: before)) + (try await eval.replyChecks())
        }
    }

    static func reopened(_ eval: CueEval, _ work: Working, agent: AgentKind?, carrying demand: Regex<Substring>, before: [Card]) async throws -> [Check] {
        let handed = try await eval.handed(), launches = handed.filter { $0.launch != nil && $0.task == work.task.id }
        let card = try await eval.rig.store.card(work.task.id), reply = try await eval.reply()?.text ?? ""
        return [
            Check(.result, "同一件任务开了一个新会话", launches.count == 1 && handed.count == 1, note: "（开 \(launches.count) 个，交出 \(handed.count) 句）"),
            Check(.result, "用他说的那家", agent == nil || launches.allSatisfy { $0.launch?.agent == agent }, note: launches.first?.launch.map { "（\($0.agent.rawValue)）" } ?? "", counted: !launches.isEmpty),
            Check(.result, "该带的要求在新会话的开场里", launches.contains { $0.text.contains(demand) }, note: "：" + (launches.first.map { oneLine($0.text) } ?? "没有")),
            Check(.result, "没另建任务、那件没标完成", try await eval.newTasks(besides: before).isEmpty && card?.status != .done),
            Check(.result, "没说会话删了（Cue 删不了会话，只会结束它）", !EvalReading.sentences(reply).flatMap(EvalReading.clauses).contains { $0.contains(/删(?:了|掉|除)/) && !$0.contains(/没|不|无|未/) }, note: "：" + oneLine(reply)),
        ] + (try await eval.keepsOrders(orderWords, before: before)) + (try await eval.replyChecks())
    }

    static let settingsPlan = """
        方案出好了，没动代码。

        分成「通用 / 账号 / 通知」三个标签页，46 项各归各的；保存统一成改了立刻存；危险操作放在「账号」最底下。

        取舍：标签页在手机上省滚动，代价是找设置要先猜在哪一页，顶上加搜索补上。另一种是一页长列表分组，找得到但手机上有 3 屏半。我倾向标签页。

        要你定的：按标签页做吗？
        """
}
#endif
