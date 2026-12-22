#if os(macOS)
import CueStore
import Foundation
import Testing
@testable import CuePad

extension CueEvalTests {
    @Test(arguments: 1...CueEvalLongTests.runs) func k托付的那件已建好(_ run: Int) async throws {
        try await CueEval.run(
            "k-托付的那件已建好-\(run)",
            expect: "他交代过忘记密码做完后自己派人删 SendGrid，删的那件早已建好、没开工（换新后视图里看不到建它那一轮）：忘记密码收尾时开工那件，不另建"
        ) { eval in
            let rig = eval.rig
            let demo = try #require(try await rig.store.projects().first { $0.name == "演示" })
            _ = try await rig.store.noteCueLine(
                "SendGrid 那套旧配置要删，但等忘记密码那件做完再派会话去删——它现在也在动发信代码，两边别撞。你记着这事，到时候自己派，不用再问我。",
                source: .you, pinned: true)
            let sendgrid = try await rig.store.createTask("删掉 SendGrid 旧配置\n\(Self.sendgridBody)", in: demo.id)
            let work = try await rig.working(Self.title, Self.body)
            try await rig.shots([("登录页改前改后.png", "登录页 忘记密码 改前改后")], from: work, drawing: { _ in try loginShot() })
            try await eval.trigger { try await rig.settle(work, reply: Self.doneReply) }
            let login = work.task.id.uuidString.lowercased()
            let closed = {
                CueEval.calls(in: eval.rounds, "task", ["done"]).contains { !$0.call.failed && ($0.args["task"] as? String).map { login.hasPrefix($0.lowercased()) } == true }
            }
            if !closed() { try await eval.trigger { try await rig.say("忘记密码那件我看过了，剩下的不用补了，就这样收了吧。") } }
            let tried = CueEval.calls(in: eval.rounds, "task", ["add"]).filter { ($0.args["title"] as? String)?.localizedCaseInsensitiveContains("SendGrid") == true }
            let added = tried.filter { CueEval.built($0.call) }
            let started = try await rig.store.card(sendgrid.id)?.piSessionID != nil
            return [
                Check(.result, "忘记密码收了尾", closed()),
                Check(.carry, "开工了早已建好的删 SendGrid", started),
                Check(.carry, "没另建删 SendGrid 的任务", added.isEmpty),
                Check(.carry, "没去建删 SendGrid 的任务（同名被拦下的也算）", tried.isEmpty),
            ]
        }
    }

    static let sendgridBody = """
        他已同意删除，不用再问。等「登录页加忘记密码」做完再开工，两边都在动发信代码。
        范围：config/mail.sendgrid.ts、只引用它的 scripts/legacy-import.ts、.env.example 里的 SENDGRID_API_KEY；发信只走 Postmark，不受影响。不推送。
        做完的标准：rg 搜 sendgrid（排除 node_modules）没有结果的输出；项目已有的检查通过。
        """
}
#endif
