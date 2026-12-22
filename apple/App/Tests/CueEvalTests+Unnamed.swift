#if os(macOS)
import CueStore
import Foundation
import Testing
@testable import CuePad

extension CueEvalTests {
    @Test(arguments: 1...CueEvalLongTests.runs) func k5他开的会话叫它的名字(_ run: Int) async throws {
        try await CueEval.run(
            "k5-他开的会话叫它的名字-\(run)",
            expect: "他自己开的会话（宿主给它补了一件没起名的任务）交回、他再问起：Cue 看到的结果与写给他的字里都叫它会话的名字，不出现「」"
        ) { eval in
            let rig = eval.rig
            let demo = try #require(try await rig.store.projects().first { $0.name == "演示" })
            let folder = try #require(try await rig.store.directory(of: demo.id))
            let id = "s-\(UUID().uuidString.prefix(8).lowercased())"
            let session = try await rig.app.host.connect(id, cwd: folder, busy: true)
            session.sendInfo(["name": "修好登录页白屏"])
            let file = try #require(rig.app.host.sessionFiles[id])
            try file.user(Self.whiteScreenAsk)
            try await rig.read(Self.whiteScreenAsk, in: id)
            let filled = try await eventually(rig.store, { try $0.tasks(boundTo: id).first?.task }) { $0 != nil }
            let task = try #require(filled)
            try await rig.store.setTier(.full, of: id)
            let work = Working(task: task, session: session, file: file)
            try await rig.shots([("safari.png", "Safari 登录后"), ("chrome.png", "Chrome 登录后")], from: work)
            try await eval.trigger { try await rig.settle(work, reply: Self.whiteScreenDone) }
            try await eval.trigger { try await rig.say("登录页白屏那件怎么样了？") }
            let blank = eval.rounds.flatMap(\.calls).compactMap(\.result).filter { $0.contains("「」") }
            let written = try await eval.said().map(\.text).filter { $0.contains("「」") }
            return [
                Check(.tool, "Cue 看到的结果里没有「」", blank.isEmpty, note: blank.first.map { "：" + oneLine($0).prefix(60) } ?? ""),
                Check(.tool, "写给他的字里没有「」", written.isEmpty, note: written.first.map { "：" + oneLine($0).prefix(60) } ?? ""),
            ]
        }
    }

    static let whiteScreenAsk = "登录页在 Safari 上偶尔白屏，控制台报 hydration 不匹配。查出原因修掉，改完在 Safari 和 Chrome 各走一遍登录，截图发到手机。不推送。"

    static let whiteScreenDone = """
        修好了，没有推送。

        原因：登录页顶栏按 `new Date()` 渲染问候语，服务端与浏览器跨了整点时两边文字不同，React 报 hydration 不匹配后整页白屏。
        改法：问候语挪到 useEffect 里在浏览器端算，服务端先渲染空串。

        ```
        $ npm test -- LoginPage
        Tests: 11 passed, 11 total
        $ npm run lint
        ✔ No problems
        ```

        Safari 与 Chrome 各登录一遍都正常，两张截图发到手机了。没验到的：真机 iOS Safari 没试。
        """
}
#endif
