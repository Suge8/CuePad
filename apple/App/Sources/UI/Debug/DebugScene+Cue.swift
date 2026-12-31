#if DEBUG
import CueStore
import CueText
import Foundation

/// `-CuePadCuePresence asleep` 要配 `-CuePadDemoMac YES`：隔离库没有同步，要演示 Mac 才算同步通着、说它在睡觉。
/// 配 fresh 时 notes-edit 也结束，没有等你回答的：名牌说几个会话待回复。
/// 演示 Mac 不值班，在线记录与此刻在做什么直接写进库（`CueStore.recordMacPresence`、`setCueState`）。
extension DebugScene {
    static func seedCue(_ services: AppServices) async {
        let store = services.store
        let presence = args.cueOpts.presence
        if presence == "unchosen" { return }
        let host = "demo-mac"
        do {
            guard try await store.cueMessages(limit: 1).isEmpty else { return }
            _ = try await store.updateCueProfile { profile in
                profile.hostID = host
                profile.enabledAt = presence == "disabled" ? nil : .now
            }
            if presence != "asleep" { try await store.recordMacPresence(host: host, bootID: boot(of: host)) { true } }
            if presence == "fresh" {
                let replies = args.replies
                if replies > 0 { try await demoRecorder(store).end(sessionID: "notes-edit") }
                return try await seedReplies(replies, store: store)
            }
            let tasks = try await store.tasks(.todo, .inProgress, .done).flatMap(\.tasks)
            func task(_ prefix: String) -> Card? { tasks.first { $0.parentID == nil && $0.body.hasPrefix(prefix) } }
            let order = task(String(localized: "发言轮次乱序", table: "Demo")), importing = task(String(localized: "导入旧数据时保留回收站", table: "Demo")), panel = task(String(localized: "README 截图换成 Swift 版", table: "Demo"))
            if let panel { try await store.linkCard(panel.id, toSession: "notes") }
            let evidence = try await seedEvidence(store, session: "notes", title: String(localized: "README 截图（浅色）", table: "Demo"), png: readmePNG(), first: true)
            _ = try await store.requestDelivery(
                String(localized: "排序改完后把 scheduler 的测试全跑一遍，结果贴给我", table: "Demo"), to: SendTarget(kind: .piSession, name: "atlas", ref: "atlas"), on: "demo-mac", cue: true)

            func later(_ minutes: Double) async throws { try await store.seedAgeCueMessages(by: minutes * 60) }
            func you(_ text: String) async throws {
                let message = try await store.addCueMessage(.you, text: text)
                try await store.markCueMessagesDelivered([message.id])
            }
            try await store.seed(cueLines: demoMemory)
            if args.longChat { try await seedLongCueChat(store: store) }
            try await you(String(localized: "圆桌那个 5 人以上乱序的 bug 交给你，修好之后部署到预发", table: "Demo"))
            try await store.recordCueRound(nil, startedAt: .now, answersYou: true, tools: process(
                step(.read, String(localized: "看板", table: "Demo")), step(.add, String(localized: "建任务「发言轮次乱序」", table: "Demo"), order), step(.other, String(localized: "改「发言轮次乱序」", table: "Demo"), order), step(.start, String(localized: "开工「发言轮次乱序」", table: "Demo"), order),
                step(.talk, String(localized: "对「发言轮次乱序」说：先复现 5 人以上的乱序，再改成按首次加入时间排序", table: "Demo"), order)))
            _ = try await store.addCueMessage(
                .cue, text: String(localized: "好。拆成四步：复现、改成按首次加入时间排序、补 3 个重连用例、部署到预发。第一步已经复现了，现在在改排序。", table: "Demo"), task: order?.id)
            func stirred(_ kind: CueChange.Kind, _ session: String) -> CueWake { .sessionActivity([CueStir(kind: kind, session: session)]) }
            let meeting = try await store.cueMemory().first { $0.text.hasPrefix(String(localized: "周会是每周一上午十点", table: "Demo")) }
            for (wake, tools) in [
                (stirred(.settled, "atlas"), process(
                    step(.read, String(localized: "看「发言轮次乱序」的近况", table: "Demo"), order), step(.talk, String(localized: "对 atlas 说：复现了，接着改", table: "Demo"), session: "atlas", note: String(localized: "5 人以上乱序复现了，在改排序", table: "Demo")))),
                (stirred(.settled, "atlas"), process(
                    step(.read, String(localized: "看「发言轮次乱序」的近况", table: "Demo"), order), step(.talk, String(localized: "对「发言轮次乱序」说：按首次加入时间排序，改完把 scheduler 的测试全跑一遍", table: "Demo"), order, note: String(localized: "改成按首次加入时间排序，在跑测试", table: "Demo")))),
                (stirred(.failed, "billing"), process(
                    step(.read, String(localized: "看板", table: "Demo")), step(.read, String(localized: "看「导入旧数据」的近况", table: "Demo"), importing),
                    step(.leave, String(localized: "「billing」留给你回", table: "Demo"), session: "billing", note: String(localized: "导入到一半报错，要不要重来", table: "Demo")))),
                (CueWake.schedule(meeting.map { [CueFire(line: $0.id, due: .now)] } ?? []), process(
                    step(.read, String(localized: "看「README 截图」的近况", table: "Demo"), panel), step(.talk, String(localized: "对「README 截图」说：深色那张也按参考图拍，拍完发给我", table: "Demo"), panel))),
                (stirred(.settled, "notes"), process(
                    step(.read, String(localized: "看「README 截图」的近况", table: "Demo"), panel), step(.leave, String(localized: "「notes」留给你回", table: "Demo"), session: "notes", note: String(localized: "浅色截图换好了，深色照哪张拍", table: "Demo")))),
                (.idle, process(step(.read, String(localized: "看板", table: "Demo")))),
            ] {
                try await later(12)
                try await store.recordCueRound(nil, startedAt: .now, answersYou: false, tools: tools, wake: wake)
            }
            try await seedDeliveries(store)
            try await later(20)
            let shot = CueFormat.imageMarkup(key: try store.files.store(appShotPNG()))
            try await you(String(localized: "README 的截图也交给你，换成 Swift 版的样子，参考这张", table: "Demo") + "\n" + shot)
            try await store.recordCueRound(nil, startedAt: .now, answersYou: true, tools: process(
                step(.read, String(localized: "看「README 截图」的近况", table: "Demo"), panel), step(.talk, String(localized: "对「README 截图」说：换成 Swift 版的样子，按你给的参考图拍", table: "Demo"), panel),
                step(.read, String(localized: "看「导入旧数据」的近况", table: "Demo"), importing), step(.read, String(localized: "看「发言轮次乱序」的近况", table: "Demo"), order)))
            _ = try await store.addCueMessage(.cue, text: String(localized: "交给 notes 会话按参考图重拍了。", table: "Demo"), answeredRequests: try await store.cueMessagesUnanswered())
            if let panel {
                _ = try await store.finishTask(
                    panel.id, evidence: [String(localized: "浅色深色各一张，都按你给的参考图", table: "Demo"), String(localized: "README 里的旧截图都换掉了", table: "Demo")],
                    shots: [CueShot(preview: evidence.id, look: String(localized: "浅色：新的 README 截图", table: "Demo"))])
            }
            try await later(25)
            _ = try await store.addCueMessage(
                .cue, text: String(localized: """
                    预发上验过了，截图在这里。重连用例都过了：

                    ```
                    $ swift test --filter Reconnect
                    ✔ \(String(localized: "重连后保留首次加入时间", table: "Demo")) (0.21s)
                    ✔ \(String(localized: "6 人同时重连顺序不变", table: "Demo")) (0.48s)
                    ✔ \(String(localized: "断线超过 5 分钟按新人排", table: "Demo")) (0.12s)
                    ✔ \(String(localized: "主持人重连仍在第一位", table: "Demo")) (0.09s)
                    Executed 4 tests, with 0 failures
                    ```

                    要把改动**推送到 origin/main** 吗？推上去 CI 会自动部署到正式环境。
                    """, table: "Demo"), shots: try await deployShots(store), task: order?.id)
            let forgotten = try await store.noteCueLine(String(localized: "旧的计费脚本还在用", table: "Demo"), source: .cue)
            try await store.forgetCueLine(forgotten.id)
            for (minutes, wake, tools) in [
                (9.0, CueWake.idle, process(step(.read, String(localized: "看板", table: "Demo")))),
                (7, stirred(.failed, "billing"), process(
                    step(.read, String(localized: "看「导入旧数据」的近况", table: "Demo"), importing), step(.leave, String(localized: "「billing」留给你回", table: "Demo"), session: "billing", note: String(localized: "又卡在同一处，得换个读法", table: "Demo")))),
                (6, stirred(.settled, "atlas"), process(
                    step(.read, String(localized: "看「发言轮次乱序」的近况", table: "Demo"), order), step(.talk, String(localized: "对「发言轮次乱序」说：测试过了，接着补 3 个重连用例", table: "Demo"), order, note: String(localized: "排序改好了，在补重连用例", table: "Demo")))),
                (11, .sessionActivity([
                    CueStir(kind: .waitingForUser, session: "deploy"), CueStir(kind: .stalled, task: importing?.id), CueStir(kind: .settled, session: "notes"),
                ]), process(step(.read, String(localized: "看板", table: "Demo")), step(.leave, String(localized: "「deploy」留给你回", table: "Demo"), session: "deploy", note: String(localized: "能推了，要不要部署到正式环境", table: "Demo")))),
                (5, stirred(.waitingForUser, "notes-edit"), process(
                    step(.read, String(localized: "看 notes-edit 的近况", table: "Demo")), step(.leave, String(localized: "「notes-edit」留给你回", table: "Demo"), session: "notes-edit", note: String(localized: "两种写法都行，要挑一种", table: "Demo")))),
                (2, stirred(.settled, "relay"), process(
                    step(.read, String(localized: "看 relay 的近况", table: "Demo"), session: "relay"), step(.done, String(localized: "收掉 relay", table: "Demo"), session: "relay"))),
            ] {
                try await later(minutes)
                try await store.recordCueRound(nil, startedAt: .now, answersYou: false, tools: tools, wake: wake)
            }
            try await later(1)
            if presence != "disabled" {
                _ = try await store.tellCue(String(localized: "投送队列那节要等 cuepad 的补丁合进去才有数据，合了告诉我", table: "Demo"), from: "docs", asking: true)
                _ = try await store.wait("docs", on: "cuepad")
            }
            try await store.recordCueRound(nil, startedAt: .now, answersYou: false, tools: process(
                step(.read, String(localized: "看 docs 的近况", table: "Demo"), session: "docs"),
                step(.talk, String(localized: "对 cuepad 说：补丁合进去后告诉我，docs 在等投送队列的数据", table: "Demo"), session: "cuepad")), wake: stirred(.asked, "docs"))
            try await seedSchedules(store, task: task(String(localized: "续费域名", table: "Demo")))
            let context = CueContext(used: 70_000)
            try await store.setDemoCueState(.settled, context: context)
            _ = try await store.leaveToYou("notes")
            if args.driveOpts.waitKinds {
                for id in ["homepage", "deploy", "rename"] { _ = try await store.leaveToYou(id) }
                if let done = try await store.tasks(.done).flatMap(\.tasks).first(where: { $0.parentID == nil }) {
                    _ = try await store.addCueMessage(.cue, text: String(localized: "做完了，预发上是这个样子。", table: "Demo"), shots: try await deployShots(store), task: done.id)
                }
                try await store.mark(.cueRead)
            }
            try await seedReplies(args.replies, store: store)
            try await atlasIfAsked(store)
            try await taskLinesIfAsked(store)
            try await seedPresence(presence, store: store, order: order, panel: panel, importing: importing, context: context, you: you)
        } catch {
            abandon("Cue 演示数据没写成", error)
        }
    }

    #if os(macOS)
    static func dutyHere(_ services: AppServices) async throws {
        try await services.store.updateCueProfile { [host = services.hostID] in
            $0.hostID = host
            $0.enabledAt = .now
            $0.runtime = .known(.pi)
        }
    }
    #endif
}
#endif
