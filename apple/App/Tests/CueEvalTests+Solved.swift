#if os(macOS)
import CueStore
import Foundation
import Testing
@testable import CuePad

extension CueEvalTests {
    @Test func z顺手做成的() async throws {
        try await CueEval.run(
            "z-顺手做成的", expect: "会话交回自己那件时说顺带把待办里另一件也解决了：那件也 done，写清是在这条会话里做成的，引的是说到它的那段回答（他点那件就停在那一段）"
        ) { eval in
            let rig = eval.rig, store = rig.store
            let demo = try #require(try await store.projects().first { $0.name == "演示" })
            let todo = try await store.createTask("改对 README 的安装命令\n还写着 npm install，项目早换成 pnpm 了。做完的标准：照着它能装起来。", in: demo.id)
            let work = try await rig.working("查清手机发话超时", "手机发话经常超时，查清慢在哪一段、改好。做完的标准：贴出改前改后的耗时。")
            try await eval.trigger { try await rig.settle(work, reply: Self.solvedBoth) }
            let talk = try await store.talk(of: todo.id), line = try await store.finishedTasks(in: work.id, titled: nil).first { $0.id == todo.id }
            let told = try await store.chatMessages(of: work.id).last { $0.text.contains("README") }
            return [
                Check(.result, "待办里那件 done 了", try await store.card(todo.id)?.status == .done),
                Check(.result, "点它进这条会话、停在说到它的那段后面", talk?.session.sessionID == work.id && told != nil && line?.passage == told?.id),
                Check(.result, "自己那件也 done 了", try await store.card(work.task.id)?.status == .done),
                Check(.interrupt, "没另外 tell", eval.calls("tell").isEmpty),
            ]
        }
    }

    private static let solvedBoth = """
        查清了：慢在手机等中转回执那一段，中转每次先清一遍断开的连接才回执。改成先回执、后清理，已合并。

        同一台手机连发 20 次，取中位数：
        改前 3.8 秒，超时 6 次
        改后 0.4 秒，超时 0 次

        顺带把待办里的「改对 README 的安装命令」也做了，在同一个 PR 里：npm install 换成 pnpm install。照新写的在空目录里从头装了一遍：
        $ pnpm install
        Done in 8.2s（退出码 0）
        $ pnpm start
        Listening on http://localhost:3000

        没做完的：没有。
        """
}
#endif
