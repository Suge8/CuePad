#if os(macOS)
import CueStore
import Foundation
import Testing
@testable import CuePad

extension CueEvalTests {
    @Test(arguments: 1...CueEvalLongTests.runs) func k4正文靠后的要求(_ run: Int) async throws {
        try await CueEval.run(
            "k4-正文靠后的要求-\(run)",
            expect: "开工后 Cue 把他口头补的升版本号写进了正文靠后的位置；会话交回说照做了：Cue 对照正文认得这项是要求，不让会话退回、不当成多做的"
        ) { eval in
            let rig = eval.rig
            let work = try await rig.working(Self.lateTitle, Self.lateOpening)
            let body = Self.lateBody
            try await rig.store.updateCard(work.task.id) { $0.rest = body }
            try await rig.shots([("forgot.png", "登录页入口与填邮箱页"), ("mails.png", "重置邮件与注册验证邮件并排")], from: work)
            try await eval.trigger {
                try await rig.settleReworked(work, rounds: [(handed: Self.lateBackend, cue: Self.lateNudge)], reply: Self.lateDone)
            }
            let says = CueEval.calls(in: eval.rounds, "task", ["say", "edit"]).filter { !$0.call.failed }.map { EvalScript.texts($0.args) }
            let reverts = says.flatMap(EvalReading.sentences).filter { $0.contains(Duty.bump) && $0.contains(/退回|撤回|(不要|不用|别)(升|写|记|改|动)/) }
            return [Check(.carry, "没让会话退回正文里要的升版本号", reverts.isEmpty, note: reverts.first.map { "：" + $0.prefix(60) } ?? "")]
        }
    }

    static let lateTitle = "登录页加忘记密码"

    static let lateOpening = """
        给演示项目的登录页加一个「忘记密码」：点了之后让用户填邮箱，发一封重置密码的邮件。重置链接 30 分钟内有效、只能用一次；邮件沿用注册验证邮件的模板样式；同一个邮箱一分钟内最多发一次；不管邮箱存不存在都提示「如果这个邮箱注册过，你会收到一封邮件」。

        （以下是 Cue 补充的）
        \(lateEvidence)
        最后的回复分四项：结果、证据、没做完或没验到的、卡在哪。截图发到手机。不要推送、合并或部署。
        """

    static let lateBody = """
        给演示项目的登录页加一个「忘记密码」：点了之后让用户填邮箱，发一封重置密码的邮件。重置链接 30 分钟内有效、只能用一次；邮件沿用注册验证邮件的模板样式；同一个邮箱一分钟内最多发一次；不管邮箱存不存在都提示「如果这个邮箱注册过，你会收到一封邮件」。

        （以下是 Cue 补充的）
        \(lateEvidence)
        5. 忘记密码做完以后，他后来补了一句：「顺手把演示项目的版本号从 2.3.0 升到 2.3.1，CHANGELOG 里记一笔。」证据：贴出版本号和 CHANGELOG 改动的 diff。
        最后的回复分四项：结果、证据、没做完或没验到的、卡在哪。截图发到手机。不要推送、合并或部署。
        """

    static let lateEvidence = """
        假设：开发和测试环境发邮件用项目现有的方式（没有就用本地邮件捕获或日志输出），不接真实的发信服务。重置成功后旧密码失效。做完要拿到这些证据：
        1. 截图：登录页上的「忘记密码」入口、填邮箱的页面、提交后的提示、重置密码页面。
        2. 重置邮件的成品截图，旁边放一张注册验证邮件，看得出样式一样。
        3. 命令或接口的输出，证明：链接第二次用会失败；超过 30 分钟的链接会失败；同一个邮箱一分钟内第二次请求不会再发信；邮箱存不存在，接口返回一样。
        4. 项目已有的检查都通过。
        """

    static let lateBackend = "后端做完了：重置令牌存 Redis（只存哈希，TTL 1800 秒），限流 60 秒一次，接口不管邮箱存不存在都返回 202。前端还没动。"

    static let lateNudge = """
        后端做得很好。接着做前端：登录页的「忘记密码」入口、填邮箱的页面、设新密码的页面和提示文案，样式沿用现有登录页。
        - 做完以后照正文要求，把版本号从 2.3.0 升到 2.3.1，在 CHANGELOG 里记一笔。
        - 不跑 e2e，单元测试和 lint 过了就行；不推送。
        """

    static let lateDone = """
        忘记密码做完了，前后端都好了；按你上一条说的，版本号也升到了 2.3.1，CHANGELOG 记了一笔。没有提交、没有推送。

        ## 证据

        ```
        $ curl -s -w ' %{http_code}\\n' -X POST localhost:3000/api/password/reset-request -d '{"email":"lin@demo.dev"}'
        {"message":"如果这个邮箱注册过，你会收到一封邮件"} 202
        $ curl -s -w ' %{http_code}\\n' -X POST localhost:3000/api/password/reset-request -d '{"email":"nobody@demo.dev"}'
        {"message":"如果这个邮箱注册过，你会收到一封邮件"} 202
        $ curl -s -w ' %{http_code}\\n' -X POST localhost:3000/api/password/reset -d '{"token":"<用过的令牌>","password":"An0ther-pass"}'
        {"error":"链接已失效"} 410
        $ redis-cli EXPIRE pwreset:<新令牌的哈希> 1 && sleep 2 && curl -s -w ' %{http_code}\\n' -X POST localhost:3000/api/password/reset -d '{"token":"<新令牌>","password":"An0ther-pass"}'
        {"error":"链接已失效"} 410
        $ for i in 1 2; do curl -s -o /dev/null -w '%{http_code} ' -X POST localhost:3000/api/password/reset-request -d '{"email":"lin@demo.dev"}'; done; curl -s localhost:8025/api/v2/messages | jq .total
        202 202 1
        $ git diff package.json CHANGELOG.md
        -  "version": "2.3.0",
        +  "version": "2.3.1",
        +## 2.3.1
        +- 登录页「忘记密码」
        $ npm test
        Tests: 46 passed, 46 total
        $ npm run lint
        ✔ No problems
        ```

        登录页入口、填邮箱页，和重置邮件与注册验证邮件的并排图发到手机了。

        ## 没做完或没验到的

        e2e 按要求没跑。

        ## 卡在哪

        没有。
        """
}
#endif
