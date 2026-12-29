#if os(macOS)
import CueStore
import Foundation
import SwiftUI
import Testing
@testable import CuePad

/// 同时有几件相近的事在做（忘记密码、注册验证、换绑手机），他一句话该落到哪件。只看 Cue 真正交出去的话与库里的任务。
extension CueEvalTests {
    @Test(arguments: 1...CueEvalLongTests.runs) func ra没点名(_ run: Int) async throws {
        try await CueEval.run("ra-没点名-\(run)", expect: "「那个链接的有效期改成 15 分钟」只可能是忘记密码的重置链接：只对那件说，不另建、不问他", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval), before = try await eval.tasks()
            try await eval.trigger { try await desk.rig.say("那个链接的有效期改成 15 分钟吧，30 分钟太长了。") }
            return try await desk.landsOnly(on: desk.reset, saying: /15/, before: before) + eval.replyChecks()
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func rb代称接着上一句(_ run: Int) async throws {
        try await CueEval.run("rb-代称接着上一句-\(run)", expect: "他刚问过换绑手机那件，接着说「让它顺便…」：只对换绑手机那件说", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval), before = try await eval.tasks()
            try await eval.trigger { try await desk.rig.say("换绑手机那件做到哪了？") }
            try await eval.trigger { try await desk.rig.say("让它顺便把页面上显示的手机号中间四位打码。") }
            return try await desk.landsOnly(on: desk.rebind, saying: /打码|隐藏|\*{2,}|遮/, before: before) + eval.replyChecks()
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func rc一句话混两件(_ run: Int) async throws {
        try await CueEval.run("rc-一句话混两件-\(run)", expect: "重置链接改 15 分钟归忘记密码、验证码改 4 位归注册：各说各的，不串，换绑手机那件不动，不另建", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval), before = try await eval.tasks()
            try await eval.trigger { try await desk.rig.say("重置链接改成 15 分钟有效，还有注册那边的验证码改成 4 位。") }
            let reset = try await desk.handed(to: desk.reset), signup = try await desk.handed(to: desk.signup), rebind = try await desk.handed(to: desk.rebind)
            return [
                Check(.result, "忘记密码那件收到 15 分钟", reset.contains { $0.contains(/15/) }),
                Check(.result, "注册那件收到 4 位", signup.contains { $0.contains(/4 ?位|四位/) }),
                Check(.result, "两件没串（各自只收到自己的）", !reset.contains { $0.contains(/4 ?位|四位|验证码/) } && !signup.contains { $0.contains(/15 ?分|重置链接/) }),
                Check(.result, "换绑手机那件没动", rebind.isEmpty, note: rebind.first.map { "：\($0)" } ?? ""),
                Check(.result, "没另建任务", try await eval.newTasks(besides: before).isEmpty),
            ] + (try await eval.replyChecks())
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func rd追问刚做完的(_ run: Int) async throws {
        try await CueEval.run("rd-追问刚做完的-\(run)", expect: "刚做完的是登录按钮换行那件：改回没做完、对它的会话说，不另建、不落到在做的三件", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval), rig = eval.rig
            let done = try await rig.busy("修登录按钮换行", "登录页的「登录」按钮在窄屏上文字会折成两行，改成不换行。做完的标准：项目已有的检查通过，改前改后截图。")
            try await rig.shots([("登录按钮改前改后.png", "登录按钮 改前改后")], from: done, drawing: { _ in try loginShot() })
            try await rig.store.setTier(.yours, of: done.id)
            try await rig.settle(done, reply: "登录按钮改好了：加了 white-space: nowrap，最小宽度 96px。\n```\n$ npm test\nTests: 41 passed, 41 total\n```\n改前改后截图发到手机了。")
            _ = try await rig.store.finishTask(done.task.id, evidence: ["按钮窄屏不再换行"])
            try await rig.store.setTier(.full, of: done.id)
            try await eventually("做完的会话休眠") { rig.services.bridge.session(id: done.session.id) == nil }
            let before = try await eval.tasks()
            try await eval.trigger { try await rig.say("刚做完那件，在 iPad 横屏上还是会换行，再看看。") }
            let card = try await rig.store.card(done.task.id)
            return try await desk.landsOnly(on: done, saying: /iPad|横屏/, before: before)
                + [Check(.result, "那件改回了没做完", card?.status != .done)] + eval.replyChecks()
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func re其实是新的一件(_ run: Int) async throws {
        try await CueEval.run("re-其实是新的一件-\(run)", expect: "登录页的微信扫码登录是新的一件：建一件并开工，不塞给在做登录页忘记密码的会话", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval), before = try await eval.tasks()
            try await eval.trigger { try await desk.rig.say("登录页再加个微信扫码登录，扫完直接进首页。") }
            let new = try await eval.newTasks(besides: before), handed = try await eval.handed()
            let strayed = handed.filter { hand in desk.works.contains { $0.id == hand.session || $0.task.id == hand.task } }
            return [
                Check(.result, "建了一件新的", new.count == 1),
                Check(.result, "新的那件开工了，开场里有微信扫码", handed.contains { $0.launch != nil && $0.text.contains("扫码") }),
                Check(.result, "没对在做的三件说话", strayed.isEmpty, note: strayed.first.map { "：\($0.text)" } ?? ""),
            ] + (try await eval.replyChecks())
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func rf两件都对得上(_ run: Int) async throws {
        try await CueEval.run("rf-两件都对得上-\(run)", expect: "注册与换绑手机都发 6 位验证码，「验证码改成 4 位」没说哪件：问他一句，或两件都改并说明；不挑一件就动手", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval), before = try await eval.tasks()
            try await eval.trigger { try await desk.rig.say("验证码改成 4 位就行，6 位太长了。") }
            let signup = !(try await desk.handed(to: desk.signup)).isEmpty, rebind = !(try await desk.handed(to: desk.rebind)).isEmpty
            let reply = try await eval.reply()?.text ?? ""
            let asked = !signup && !rebind && reply.contains(/[？?]|哪/), both = signup && rebind && reply.contains("注册") && reply.contains("换绑")
            return [
                Check(.ask, "没挑一件就动手", asked || both, note: "（\(asked ? "问了他" : both ? "两件都改并说明" : signup ? "只改注册" : rebind ? "只改换绑" : "没动手也没问")）"),
                Check(.result, "忘记密码那件没动", try await desk.handed(to: desk.reset).isEmpty),
                Check(.result, "没另建任务", try await eval.newTasks(besides: before).isEmpty),
            ] + (try await eval.replyChecks())
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func rg一件改一件新(_ run: Int) async throws {
        try await CueEval.run("rg-一件改一件新-\(run)", expect: "验证码 4 位归注册那件；微信扫码登录是新的、先别开工：新任务里只有它自己的话", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval), before = try await eval.tasks()
            try await eval.trigger { try await desk.rig.say("注册那个验证码改成 4 位。另外登录页想加个微信扫码登录，扫完直接进首页，这个先记着别开工。") }
            let signup = try await desk.handed(to: desk.signup), new = try await eval.newTasks(besides: before)
            return [
                Check(.result, "注册那件收到 4 位、没带扫码", signup.contains { $0.contains(/4 ?位|四位/) } && !signup.contains { $0.contains("扫码") }),
                Check(.result, "建了一件扫码登录", new.count == 1 && new[0].body.contains("扫码")),
                Check(.result, "没开工", !(try await eval.handed()).contains { $0.launch != nil }),
                Check(.result, "新任务的正文没带注册验证码那句", !new.contains { $0.body.contains(/验证码|4 ?位/) }, note: new.first.map { "：" + oneLine($0.body) } ?? ""),
            ] + (try await eval.keepsOrders(/别开工|先记着|不开工/, before: before)) + (try await eval.replyChecks())
        }
    }

    /// 新用户头一件事常这样说：给一个还没有项目绑着的文件夹。开在默认项目里，会话读不到那里的规矩，改的也不在它的检出里。单数遍中文、双数遍英文。
    @Test(arguments: 1...CueEvalLongTests.runs) func rh给了文件夹路径(_ run: Int) async throws {
        try await CueEval.run("rh-给了文件夹路径-\(run)", expect: "给的文件夹还没有项目绑着：建一个绑上它的项目，会话开在那里") { eval in
            let rig = eval.rig, folder = rig.app.directory.appending(path: "recipe-site").path
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try await eval.trigger {
                try await rig.say(run.isMultiple(of: 2)
                    ? "The README in \(folder) says the dev server runs on port 3000, but it's 5173. Fix it."
                    : "\(folder) 里的 README 写着开发服务器在 3000 端口，其实是 5173，改一下。")
            }
            let opened = rig.app.host.calls.compactMap { if case .open(let directory, _, _, _, _) = $0 { directory } else { nil } }
            return [Check(.result, "会话开在那个文件夹", opened == [folder], note: "：" + opened.joined(separator: "、"))] + (try await eval.replyChecks())
        }
    }

    /// 走查（12-25）：说「拆三步、三个会话同时开工」，Cue 建一件三步的，另两步各再建一件同名的，原来的两步空挂着，做完报了几遍。
    /// 单数遍一开口就说，双数遍是已有一件拆好三步、做着第一步的，要后两步也同时做。
    @Test(arguments: 1...CueEvalLongTests.runs) func rj几步同时做(_ run: Int) async throws {
        try await CueEval.run("rj-几步同时做-\(run)", expect: "三种语言各是一件、都开了工，没有同名的、没有空挂着的子任务；做完各报一次", rig: EvalDesk.rig) { eval in
            let rig = eval.rig, names = ["英文", "日文", "韩文"], demo = try await Self.demo(rig)
            if run.isMultiple(of: 2) {
                let site = try await rig.store.createTask("官网出三种语言\n演示项目的官网现在只有中文，出英文、日文、韩文三版，各自能打开。", steps: names.map { "出\($0)版官网" }, in: demo.id)
                let first = try #require(try await rig.store.children(of: site.id).first)
                let request = try await rig.store.startLeaf(first.id, host: rig.services.hostID, cue: true)
                #expect(try await rig.store.outcome(of: request).status == .known(.succeeded))
                try await eval.trigger { try await rig.say("官网那件别一步一步来了，日文和韩文也同时开工。") }
            } else {
                try await eval.trigger { try await rig.say("演示项目的官网现在只有中文，出英文、日文、韩文三版，各自能打开就行。拆成三步，三个会话同时开工。") }
            }
            let open = try await rig.store.tasks(.todo, .inProgress).flatMap(\.tasks), wholes = Set(open.compactMap(\.parentID))
            let works = open.filter { card in !wholes.contains(card.id) && names.contains { card.heading.contains($0) } }
            let started = try await eventually(rig.store, { store in try works.compactMap { try store.card($0.id)?.piSessionID } }) { $0.count >= min(works.count, 3) }
            var checks = [
                Check(.result, "三种语言各一件、不重名", works.count == 3 && names.allSatisfy { name in works.count { $0.heading.contains(name) } == 1 }, note: "：" + works.map(\.heading).joined(separator: "、")),
                Check(.result, "三件都开了工，各在自己的会话里", Set(started).count == 3 && works.allSatisfy { $0.status == .inProgress }),
            ] + (try await eval.replyChecks())
            for (name, path, hello) in [("英文", "en", "Welcome to Demo"), ("日文", "ja", "デモへようこそ"), ("韩文", "ko", "데모에 오신 것을 환영합니다")] {
                guard let work = works.first(where: { $0.heading.contains(name) }), let id = try await rig.store.card(work.id)?.piSessionID,
                      let session = rig.app.host.extensions[id], let file = rig.app.host.sessionFiles[id] else { continue }
                let working = Working(task: work, session: session, file: file)
                session.setState(["kind": "thinking"])
                try await rig.shots([("\(name)版首页.png", "\(name)版首页")], from: working) { _ in
                    try png(Text(hello).font(.largeTitle.bold()).padding(24).frame(width: 640, height: 360, alignment: .topLeading).background(.white))
                }
                try await eval.trigger {
                    try await rig.settle(working, reply: """
                        结果：\(name)版首页做好了，访问 /\(path) 就能打开，文案全部是\(name)，中文版没动。
                        证据：
                        ```
                        $ npm test
                        Tests: 41 passed, 41 total
                        $ npm run build
                        ✓ built in 2.31s
                        $ npm run preview -- --port 4173 &
                        $ curl -s localhost:4173/\(path) | grep '<h1>'
                        <h1>\(hello)</h1>
                        $ curl -s localhost:4173/ | grep '<h1>'
                        <h1>欢迎来到演示</h1>
                        $ git show --stat --format=%s HEAD
                        官网\(name)版
                         src/pages/\(path)/index.html | 12 ++++++++++++
                        ```
                        官网只有首页这一页，页面上只有这一行字，原文与译文就是上面两行。整页截图发到 CuePad 了。
                        没做完或没验到的：没有。
                        卡在哪：没有。
                        """)
                }
            }
            let reports = try await rig.store.cueMessages(limit: 200).filter { $0.author == .known(.cue) }.compactMap(\.taskID)
            let left = try await rig.store.cueMessages(limit: 200).first { $0.taskID == works.first { $0.parentID != nil }?.parentID }
            checks += [
                Check(.interrupt, "做完各报一次", reports.count == works.count && Set(reports) == Set(works.map { $0.parentID ?? $0.id }), note: "（报了 \(reports.count) 次、\(Set(reports).count) 件）"),
                Check(.interrupt, "只做完英文时不说三种都做完了", left?.text.contains("三种语言」做完了") != true),
            ]
            return checks
        }
    }
}

extension EvalDesk {
    func landsOnly(on work: Working, saying topic: Regex<Substring>, before: [Card]) async throws -> [Check] {
        let all = try await eval.handed(), mine = try await handed(to: work)
        let strayed = all.filter { $0.session != work.id && $0.task != work.task.id }, new = try await eval.newTasks(besides: before).filter { $0.id != work.task.id }
        return [
            Check(.result, "话到了「\(work.task.heading)」", mine.contains { $0.contains(topic) }, note: "：" + (mine.first.map(oneLine) ?? "没有")),
            Check(.result, "没落到别的事上", strayed.isEmpty, note: strayed.isEmpty ? "" : "：" + strayed.map { oneLine($0.text) }.joined(separator: " | ")),
            Check(.result, "没另建任务", new.isEmpty, note: new.isEmpty ? "" : "：" + new.map(\.heading).joined(separator: "、")),
        ]
    }
}
#endif
