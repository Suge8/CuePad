#if DEBUG
import CueStore
import CueText
import SwiftUI

extension DebugScene {
    static func seedChats(_ store: CueStore) async throws {
        let now = Date.now
        func chat(_ sessionID: String, _ turns: [(you: String, pi: String?, tools: ChatMessage.Tools?, minutes: Double)], startedMinutesAgo: Double) async throws {
            var clock = now.addingTimeInterval(-startedMinutesAgo * 60)
            var rounds: [ChatTurn] = []
            for turn in turns {
                let asked = clock
                clock = asked.addingTimeInterval(turn.minutes * 60)
                rounds.append(ChatTurn(you: turn.you, pi: turn.pi, tools: turn.tools, asked: asked, answered: clock))
                clock = clock.addingTimeInterval(120)
            }
            try await writeChat(sessionID, rounds, store: store)
        }
        try await chat("notes", [
            (String(localized: "整理一下这周的会议记录", table: "Demo"), String(localized: "整理好了，放在 `notes/2026-W40.md`。三件待办：\n\n- **续费域名**（周五前）\n- 评审计费额度\n- 补 scheduler 测试", table: "Demo"), Self.notesWeek, 1.5),
            (String(localized: "续费域名那条加上负责人和链接", table: "Demo"), String(localized: "加好了：负责人写的是你，链接指向注册商的续费页。", table: "Demo"), .init(steps: 1, items: [.init(kind: .edit, target: "notes/2026-W40.md", added: 2, removed: 1)]), 0.4),
            (String(localized: "再把评审计费额度拆成两步", table: "Demo"), String(localized: "拆成了两步：\n\n1. 先对一遍额度表和账单的口径\n2. 再看超额时的提示文案\n\n都放在待办的同一节下面。", table: "Demo"), .init(steps: 2, items: [.init(kind: .read, target: "notes/2026-W40.md"), .init(kind: .edit, target: "notes/2026-W40.md", added: 5, removed: 1)]), 0.8),
            (String(localized: "把三个排序方案的对比做成表格", table: "Demo"), String(localized: """
            ## 对比结果

            | 方案 | 延迟 (p95) | 内存 | 说明 |
            |:---|---:|:---:|---|
            | `queue.sort` 按首次加入 | 12 ms | 38 MB | 改动最小，重连的人不会插队 |
            | 按 rejoinAt 排序并去重 | 9 ms | 41 MB | 需要迁移旧数据；**不建议**本周上 |
            | LinkedHashMap + lazy eviction of stale participants | 7 ms | 52 MB | 最快，但最复杂，出错时很难查 |

            > 注意：p95 是在 8 人房间里测的，16 人以上还没测。

            ### 下一步
            1. 先合第一个方案
               - 补 3 个重连用例
               - 跑一遍压测
            2. 再评估第三个

            详见 [调度设计说明](https://example.com/scheduler)。

            ```ts
            export function sortQueue(queue: Participant[]): Participant[] { return [...queue].sort((a, b) => a.firstJoinedAt - b.firstJoinedAt) }
            ```
            """, table: "Demo"), .init(steps: 3, items: [.init(kind: .read, target: "bench/sorting.md"), .init(kind: .read, target: "bench/results.csv"), .init(kind: .edit, target: "notes/sorting-compare.md", added: 24)]), 1.0),
        ], startedMinutesAgo: 20)
        try await seedPreviews(store, now: now)
        try await seedStepFile(store, host: "demo-mac")
        try await chat("atlas", [
            (String(localized: "跑一下 scheduler 的测试，失败的话先别改代码，告诉我原因", table: "Demo"), String(localized: "12 个用例里有 **2 个失败**：\n\n1. 发言轮次在 5 人以上时，第 6 位被排到了最前——队列按加入时间排序，但重连的人会拿到新的时间戳。\n2. 登录回调走了旧网关，超时后没有重试。\n\n第一个建议改成按首次加入时间排序，改动在 `scheduler/queue.ts`：\n\n```ts\nqueue.sort((a, b) => a.firstJoinedAt - b.firstJoinedAt)\n```\n\n要我先改第一个吗？", table: "Demo"), Self.testRun, 2),
            (String(localized: "按你说的改成首次加入时间排序，把断言也改了，再跑一遍", table: "Demo"), nil, called(.init(
                steps: 4,
                items: [
                    .init(kind: .read, target: "scheduler/queue.ts"), .init(kind: .edit, target: "scheduler/queue.ts", added: 3, removed: 1),
                    .init(kind: .said, target: String(localized: "排序改成按 `firstJoinedAt` 了，接着改断言。", table: "Demo")),
                    .init(kind: .edit, target: "scheduler/queue.test.ts", added: 8, removed: 2), .init(kind: .command, target: "pnpm tsc --noEmit", failed: true),
                    .init(kind: .said, target: String(localized: "类型检查说 `firstJoinedAt` 可能为空：旧数据里没有这个字段。先拿 `joinedAt` 兜底，再跑测试。", table: "Demo")),
                ]), "demo-live"), 0),
        ], startedMinutesAgo: 6)
        let peer = String(localized: "简历里投送队列那段的数据，现在能填了吗？周会纪要要引用", table: "Demo")
        let docsAsked = now.addingTimeInterval(-40 * 60)
        try await writeChat("docs", [
            ChatTurn(
                you: peer, pi: String(localized: "还不能：投送队列的补丁还没合进去，数据是合完才测的。合进去后我把数字填上，纪要先写「待补」。", table: "Demo"),
                tools: .init(steps: 1, items: [.init(kind: .read, target: "resume/projects.md")]), asked: docsAsked, answered: docsAsked.addingTimeInterval(50),
                delivery: try await store.seedAsked(peer, to: "docs", on: "demo-mac", from: "notes")),
            ChatTurn(
                you: String(localized: "把简历里的项目经历按时间重排", table: "Demo"),
                pi: String(localized: "排好了，最近的在前。投送队列那段的数据要等补丁合进去再填。", table: "Demo"),
                tools: .init(
                    steps: 1, items: [.init(kind: .edit, target: "resume/projects.md", added: 12, removed: 12)],
                    cache: .init(context: 48_000, warmUntil: now.addingTimeInterval(42 * 60))),
                asked: now.addingTimeInterval(-7 * 60), answered: now.addingTimeInterval(-6 * 60)),
        ], store: store)
        try await chat("homepage", [
            (String(localized: "把 RSS 输出改成全文", table: "Demo"), nil, nil, 0),
        ], startedMinutesAgo: 3)
        try await chat("relay", [
            (String(localized: "看一下线上库的迁移有没有卡住", table: "Demo"), String(localized: "迁移跑到第 14 步停住了：`add_index_on_cards` 在等锁。现在没有别的写入，可以安全重跑。", table: "Demo"), .init(steps: 3, items: [.init(kind: .command, target: "psql -c 'select * from schema_migrations order by id desc limit 3'"), .init(kind: .command, target: "psql -c 'select pid, state, query from pg_stat_activity'"), .init(kind: .command, target: "psql -c 'select * from pg_locks where not granted'")]), 1.2),
            (Self.skillSaid, String(localized: "就像排队上厕所：建索引要把整张表锁一下，可前面有人一直占着没出来，它只能在门口等。占着的人走了，它马上就能进去。", table: "Demo"), nil, 0.3),
        ], startedMinutesAgo: 10)
    }

    static func relayLaterTurn(_ store: CueStore) async throws {
        let now = Date.now
        try await store.writeTranscript(SessionTranscript(
            sessionID: "relay",
            messages: [
                ChatMessage(sessionID: "relay", entryID: "u2", seq: 4, role: .user, text: String(localized: "迁移重跑了吗", table: "Demo"), at: now),
                ChatMessage(
                    sessionID: "relay", entryID: "p2", seq: 5, role: .pi, text: String(localized: "重跑过了：第 14 步已经过去，迁移全部完成。", table: "Demo"),
                    at: now.addingTimeInterval(0.5), roundStartedAt: now),
            ],
            recap: Recap(lastPrompt: String(localized: "迁移重跑了吗", table: "Demo"), lastReply: String(localized: "重跑过了：第 14 步已经过去，迁移全部完成。", table: "Demo"))))
    }

    private static var skillSaid: String { """
        <skill name="eli5" location="/Users/demo/.agents/skills/eli5/SKILL.md">
        References are relative to /Users/demo/.agents/skills/eli5.

        # 用大白话讲

        - 先给一句结论，再打一个生活里的比方
        - 不用术语；非用不可时当场解释
        - 三句话以内讲完
        </skill>

        \(String(localized: "为什么在等锁", table: "Demo"))
        """ }
}
#endif
