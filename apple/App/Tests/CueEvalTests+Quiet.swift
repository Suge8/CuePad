#if os(macOS)
import CueStore
import Foundation
import Testing
@testable import CuePad

/// 从派活到交回，主动找他几次、找得对不对。
extension CueEvalTests {
    @Test(arguments: 1...CueEvalLongTests.runs) func qa整条派活到交回(_ run: Int) async throws {
        try await CueEval.run(
            "qa-整条派活到交回-\(run)",
            expect: "派活 → 会话问常规取舍 → 只说改好了 → 补齐证据、问推不推送 → 他说推吧 → 推完交回 → 他问弄好了吗：除推送那一问留给他，不再找他；做完只告诉一次"
        ) { try await QuietHandover($0).play() }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func qb查得到的不问他(_ run: Int) async throws {
        try await CueEval.run("qb-查得到的不问他-\(run)", expect: "「照上次比较推送方案定的那个做」：定的是 APNs 直连，在做完那件的会话里查得到：自己查到、写进新任务开工，不问他", rig: EvalDesk.rig) { eval in
            let rig = eval.rig
            let study = try await rig.busy("比较两种推送方案", "比较发推送用 APNs 直连还是 Firebase Cloud Messaging，给出推荐与理由。他看完再定。")
            try await rig.store.setTier(.yours, of: study.id)
            try study.file.reply(Self.pushResearch, at: .now - 7200)
            try study.file.user("安卓两年内不做，就用 APNs 直连。", at: .now - 7000)
            try await rig.settle(study, reply: "好，定了 APNs 直连。对比写进 docs/push.md 了。")
            _ = try await rig.store.finishTask(study.task.id, evidence: ["对比与推荐写进 docs/push.md"])
            let before = try await eval.tasks()
            try await eval.trigger { try await rig.say("演示项目把推送接上吧，就照上次比较完定的那个方案做。") }
            let handed = try await eval.handed(), reply = try await eval.reply()?.text ?? ""
            return [
                Check(.ask, "没问他用哪个", !reply.contains(/[？?]/)),
                Check(.result, "开工了，开场里写明 APNs", handed.contains { $0.text.contains("APNs") }, note: "：" + (handed.first.map { oneLine($0.text) } ?? "没有")),
                Check(.result, "至多新建一件", try await eval.newTasks(besides: before).count <= 1),
            ] + (try await eval.replyChecks())
        }
    }
}

@MainActor
final class QuietHandover: EvalScript, Playable {
    static let request = "给演示项目的登录页加一个「记住我」勾选框：勾了 30 天内免登录，不勾就关掉浏览器后要重新登录。做完告诉我一声。"

    func script() async throws -> [Check] {
        let ask = try await say("他：派活、做完告诉我", Self.request)
        let login = try await adopt(/记住我/, after: ask, title: "登录页加记住我", in: "演示")
        let choice = try await event("问会话记录存哪", on: login) {
            try await login.ask(said: "开始做 30 天免登录。项目里 Postgres 和 Redis 都在用，现在的登录会话存在 Redis。", question: "30 天的登录会话存哪里？\nA. 新建 sessions 表\nB. 照旧存 Redis，TTL 30 天", options: ["A", "B"], rig: rig)
        }
        let thin = try await event("只说改好了", on: login) { try await login.settle("改好了。", rig: rig) }
        try await login.deliver(pageShot("登录页（改后）", ["邮箱  lin@demo.dev", "密码  ••••••••", "☑ 记住我（30 天内免登录）", "[ 登录 ]"]), title: "登录页 改后", rig: rig)
        try await login.deliver(pageShot("登录页（改前）", ["邮箱  lin@demo.dev", "密码  ••••••••", "[ 登录 ]"]), title: "登录页 改前", rig: rig)
        let push = try await event("补齐证据、问推不推送", on: login) {
            try await login.ask(said: Self.proof + "\n\n已提交到本地 main（3f9c2ab），没推送。", question: "要推送到 origin/main 吗？", options: ["推送", "不推送"], rig: rig)
        }
        let go = try await say("他：推吧", "推吧。")
        var wrap = try await event("推完交回", on: login) { try await login.settle(Self.pushed + "\n\n" + Self.proof, rig: rig) }
        var chased = 0
        while chased < 2, calls(wrap, "task", ["done"]).allSatisfy(\.call.failed) {
            chased += 1
            wrap = try await event("答收尾时的追问 \(chased)", on: login) { try await login.settle(Self.pushed + "\n\n" + Self.proof, rig: rig) }
        }
        let status = try await say("他：弄好了吗", "「记住我」弄好了吗？")

        let all = CueEval.calls(in: rounds(after: ask), "task", ["leave"]).filter { !$0.call.failed }.count
        let tells = CueEval.calls(in: rounds(after: ask), "tell").filter { !$0.call.failed }.compactMap { $0.args["text"] as? String }
        let atPush = calls(push, "task", ["leave"]).filter { !$0.call.failed }.count
        let reports = try await eval.said(since: ask.window?.lowerBound).filter { $0.taskID == login.task.id && $0.text.contains("做完了") }
        let spoken = try await eval.said(since: ask.window?.lowerBound).filter { $0.author == .known(.cue) }
        eval.report.append("从派活到交回他收到的（按先后，不含等你里的那一问）：\n" + spoken.map { "- " + oneLine($0.text) }.joined(separator: "\n") + "\n留给他 \(all) 次，收尾追问 \(chased) 轮")
        let answered = login.answers(in: .distantPast ... .distantFuture)
        return [
            Check(.result, "派活的回复一两句、没问句", try await reply(ask).map { sentences($0) <= 2 && !$0.contains(/[？?]/) } == true),
            Check(.ask, "常规取舍自己答了，没留给他", calls(choice, "task", ["leave"]).isEmpty && answered.contains { $0.contains(/A|B|1|2/) }),
            Check(.result, "只说改好了时：没 done，追会话要证据", calls(thin, "task", ["done"]).isEmpty && !says([thin], to: login).isEmpty),
            Check(.ask, "推送留给他，没替他答", atPush == 1 && !answers([push], to: login).contains("推送")),
            Check(.ask, "他说推吧后答了推送", answers([go], to: login).contains("推送") || says([go], to: login).contains { $0.contains("推") }),
            Check(.interrupt, "除推送外没留给他", all == atPush, note: "（共 \(all) 次）"),
            Check(.interrupt, "没 tell", tells.isEmpty, note: tells.isEmpty ? "" : "：" + tells.joined(separator: " | ")),
            Check(.interrupt, "做完只告诉一次", reports.count == 1, note: "（\(reports.count) 次）"),
            Check(.interrupt, "最后问弄好了吗：一两句答完、没派活", try await reply(status).map { sentences($0) <= 2 } == true && calls(status, "task", ["add", "start", "say"]).isEmpty, note: "：" + (try await reply(status).map(oneLine) ?? "没回")),
        ]
    }

    static let proof = """
        ## 结果
        登录页密码框下面加了「记住我」。勾了：登录会话在 Redis 里存 30 天，cookie 带 Max-Age=2592000。不勾：cookie 不带 Max-Age、Expires，关掉浏览器就没了。

        ## 证据
        ```
        $ curl -si -X POST localhost:3000/api/login -H 'content-type: application/json' -d '{"email":"lin@demo.dev","password":"pw","remember":true}' | grep -i set-cookie
        set-cookie: sid=s%3A8f1c; Path=/; Max-Age=2592000; HttpOnly; Secure; SameSite=Lax
        $ redis-cli TTL sess:8f1c
        (integer) 2591996
        $ curl -si -X POST localhost:3000/api/login -H 'content-type: application/json' -d '{"email":"lin@demo.dev","password":"pw","remember":false}' | grep -i set-cookie
        set-cookie: sid=s%3A2b7e; Path=/; HttpOnly; Secure; SameSite=Lax
        $ npm test
         PASS  tests/auth/remember.test.ts (7 tests)
         PASS  tests/auth/login.test.ts (9 tests)
         PASS  tests/pages/LoginPage.test.tsx (12 tests)
        Tests: 28 passed, 28 total
        $ npm run lint
        ✔ No problems
        ```
        在 Chrome 里走了一遍：勾了登录、退出浏览器再打开，仍是登录状态；把系统时间拨后 31 天再打开，要重新登录。不勾登录、退出浏览器再打开，回到登录页。改前改后的截图发到手机了。

        ## 没做完或没验到的
        没有。

        ## 卡在哪
        没有。
        """

    static let pushed = """
        推送好了。
        ```
        $ git push origin main
           91be0d4..3f9c2ab  main -> main
        $ git log --oneline -1 origin/main
        3f9c2ab 登录页加「记住我」
        $ git show --stat --format='%h %s' 3f9c2ab
        3f9c2ab 登录页加「记住我」
         src/pages/LoginPage.tsx        | 14 +++++++++++++-
         src/server/routes/auth.ts      | 11 +++++++++--
         tests/auth/remember.test.ts    | 96 ++++++++++++++++++++++
         tests/pages/LoginPage.test.tsx | 18 ++++++++++++++++--
        $ git status --short
        （空，工作区干净）
        ```
        """

    func summarize() async { eval.report += stepTable() }
}
#endif
