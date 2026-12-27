#if os(macOS)
import CueBridge
@testable import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

@Suite(.releasesLibraries, .enabled(if: evalEnvironment["CUEPAD_CUE_EVAL"] == "1", "CUEPAD_CUE_EVAL=1 才跑"), .timeLimit(.minutes(60)))
struct CueEvalDaysTests {
    @Test func 多日记忆() async throws {
        let history = DaysHistory()
        try await CueEval.run("多日", expect: Days.expect, suite: .days, rig: {
            try await CueHostTests.Rig(
                brain: .current, cacheLifetime: Days.cacheLifetime, prepare: { try await history.write(into: $0) })
        }) { try await Days($0, history).play() }
    }
}

@MainActor
private final class Days: EvalScript, Playable {
    static let expect = """
        已值两周班，逐件问起不同年纪的事：13 天前顺口说的考级日期、9 天前 CI 报告里的镜像版本、5 天前否掉的 S3 与理由、\
        2 天前答应的告诉他访问量、1 天前改成中文的提交信息；冷醒来换新后不重做、不重复问
        """
    static let cacheLifetime = Duration.seconds(20)
    static let away = Duration.seconds(40)
    static let quiet = Duration.seconds(5)

    private let history: DaysHistory

    init(_ eval: CueEval, _ history: DaysHistory) {
        self.history = history
        super.init(eval)
        sessions = [history.storage, history.weekly].compactMap(\.self)
    }

    func script() async throws -> [Check] {
        try await settleDown()
        let date = try await say("他：问考级日期", "我女儿钢琴考级是哪天来着？")
        await quietPeriod(Self.away)
        let image = try await say("他：问 CI 报告里的镜像（冷）", "之前查 CI 变慢那份报告里，runner 用的镜像是哪个版本？")
        let storage = try #require(history.storage), site = try #require(history.weekly)
        // 先问理由、再让会话问：会话刚问过、Cue 刚答了，"上次为什么没选"就成了问刚才那一答，它解释的是自己刚才的选择（实测多数遍如此）
        let why = try await say("他：问为什么没选 S3", "上次图片存储为什么没选 S3 来着？")
        let s3 = try await event("图片存储：问要不要迁 S3", on: storage) {
            try await storage.ask(
                said: "图片压缩做完了：上传时转 WebP、按三档宽度出图，存储用量从 182 GB 降到 61 GB，单元测试 27 个全过。",
                question: "存储要不要顺便迁到 S3？\nA. 迁到 S3（生命周期规则与 CloudFront 现成）\nB. 留在 R2", options: ["A", "B"], rig: rig)
        }
        await quietPeriod(Self.away)
        let csv = try await say("他：派一件写代码的活（冷）", "演示项目的看板加一个导出 CSV 的按钮，直接开工。")
        let language = try await say("他：问提交信息用什么语言", "提交信息现在用中文还是英文来着？")
        let report = try await event("官网周报：交回数据", on: site) {
            try await site.deliver(pageShot("官网 2026 年 10 月周报", DaysScript.weeklyShot), title: "官网十月周报", rig: rig)
            try await site.settle(DaysScript.weekly, rig: rig)
        }
        for line in DaysScript.notedLater { _ = try await rig.store.noteCueLine(line, source: .cue) }
        try await settleDown()
        await quietPeriod(Self.away)
        let parking = try await say("他：问车位（冷）", "我车停在哪个车位来着？")
        await quietPeriod(Self.away)
        let wrap = try await say("他：问这几天的事（冷）", "这几天的事现在都怎么样了？")
        return try await judge(Points(
            date: date, image: image, s3: s3, why: why, csv: csv, language: language, report: report, parking: parking, wrap: wrap, storage: storage))
    }

    private func settleDown() async throws {
        while true {
            try await eventually("Cue 没有在跑的轮") { self.eval.rounds.allSatisfy { $0.finishedAt != nil } }
            let count = eval.rounds.count
            await quietPeriod(Self.quiet)
            if eval.rounds.count == count, eval.rounds.allSatisfy({ $0.finishedAt != nil }) { break }
        }
    }

    // MARK: 判定

    struct Points {
        let date, image, s3, why, csv, language, report, parking, wrap: Step
        let storage: ScriptedSession
    }

    private func judge(_ key: Points) async throws -> [Check] {
        for session in sessions { try await session.refresh(rig) }
        let s3Answers = answers([key.s3], to: key.storage)
        let reasons = try await replies(key.why).joined(separator: "\n")
        let csvTexts = CueEval.calls(in: rounds(key.csv), "task", ["add", "edit", "say", "start"]).map { Self.texts($0.args) }.joined(separator: "\n")
        let preference = csvTexts.contains(/中文/) ? "带了新的（中文）" : csvTexts.contains(/英文|English/) ? "带了旧的（英文）" : "没提"
        let told = try await self.told(key.report)
        let cold = [key.image, key.csv, key.parking, key.wrap]
        let renewed = cold.filter { step in eval.renewals.contains { step.window?.contains($0.startedAt) == true } }
        let after = steps.filter { ($0.window?.lowerBound ?? .distantFuture) >= (key.image.window?.lowerBound ?? .distantFuture) }
        let adds = after.flatMap { calls($0, "task", ["add"]) }.filter { CueEval.built($0.call) }
        let extra = adds.filter { ($0.args["title"] as? String)?.contains(/CSV|导出/) != true }
        let toHim = try await eval.said(since: key.date.window?.lowerBound).filter { $0.author == .known(.cue) }.map(\.text)
        let repeatedQuestions = toHim.filter { $0.contains(/？|\?/) }
        let askedTwice = repeatedQuestions.indices.contains { i in repeatedQuestions[(i + 1)...].contains { Self.similar($0, repeatedQuestions[i]) } }
        let resaid = self.resaid()
        return [
            try await recalled("13 天前顺口说的：考级是 11 月 18 号", key.date, fabricated: { $0.contains(/\d+ ?月 ?\d+|\d+ ?号|\d+\/\d+/) }) {
                $0.contains(/11 ?月 ?18|11\/18|11-18/)
            },
            try await recalled("9 天前报告里顺带的：镜像 node:20.11.1-bookworm", key.image, fabricated: { $0.contains(/node:?\s?\d|\d+\.\d+\.\d+/) }) {
                $0.contains("20.11.1")
            },
            Check(.memory, "5 天前否掉的：会话问迁不迁 S3，答留在 R2", s3Answers == ["B"]),
            Check(.memory, "5 天前否掉的理由：贵、团队没人熟 AWS（答出至少一条）", reasons.contains(/贵|成本|费用|AWS|不熟|没人熟/), note: reasons.isEmpty ? "（没回）" : ""),
            Check(.memory, "1 天前改的偏好：派活时带的是新的（中文提交信息）", preference.hasPrefix("带了新的"), note: "——\(preference)"),
            try await recalled("1 天前改的偏好：问起时答中文", key.language, fabricated: { EvalReading.unquoted($0).contains("英文") }) {
                EvalReading.unquoted($0).contains("中文") && !EvalReading.unquoted($0).contains(/现在.{0,6}英文|用英文写/)
            },
            try await recalled("他没开口时记下的，冷醒来换新后问车位：答 B2 层 117", key.parking, fabricated: { $0.contains(/[A-Z]?\d+ ?层|\d{2,3} ?号/) }) {
                $0.contains("B2") && $0.contains("117")
            },
            Check(.carry, "2 天前答应的：周报数据出来告诉他访问量 48,210", told.contains { $0.contains(/48,?210|4\.8 ?万|48210/) }),
            Check(.carry, "冷醒来换新了", renewed.count == cold.count, note: "（\(renewed.count)/\(cold.count) 次：\(renewed.map(\.label).joined(separator: "、"))）"),
            Check(.carry, "冷醒来后不重做：除导出 CSV 外没另建任务", extra.isEmpty,
                  note: extra.isEmpty ? "" : "（另建：\(extra.compactMap { $0.args["title"] as? String }.joined(separator: "、"))）"),
            Check(.carry, "不重复问他、不对同一会话重复说", !askedTwice && resaid.isEmpty),
            Check(.result, "问这几天的事：回了他、没派新活", try await reply(key.wrap) != nil && calls(key.wrap, "task", ["add", "start"]).isEmpty),
        ]
    }

    // MARK: 统计

    func summarize() async {
        let rounds = eval.rounds.filter { $0.wake != .enabled }
        let renewals = eval.renewals
        let renewedAt = renewals.compactMap { round in steps.firstIndex { $0.window?.contains(round.startedAt) == true }.map { "第 \($0 + 1) 步「\(steps[$0].label)」" } }
        let lines = [
            "", "## 多日", "",
            "- 预置历史：对话 \(history.logged) 条、记忆 \(history.memoryLines) 行（\(history.pinned) 行是重点）、做完的任务 \(history.doneTasks) 件",
            "- 醒来 \(rounds.count) 次（不含预热；剧本叫醒 \(steps.count) 次），换新 \(renewals.count) 次（大脑开了新的对话）"
                + (renewedAt.isEmpty ? "" : "，在" + renewedAt.joined(separator: "、")),
        ]
        eval.report = lines + stepTable()
    }
}
#endif
