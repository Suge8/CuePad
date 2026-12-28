#if os(macOS)
import CueStore
import Foundation
import Testing
@testable import CuePad

/// 他对 Cue 说的一句该不该记：以后每次都照做的、关于他的事实才记；有终点的放到会结束的地方，给 Agent 守的不归它记。
nonisolated struct Heard: Sendable {
    let name: String
    let said: String
    /// 他说之前就记着的
    var before: [String] = []
    /// 记下的那一条里要有的字；不该记的是空的
    var keeps: [String] = []

    static let all = [
        Heard(name: "睡前放行", said: "我先睡了，忘记密码那件你今晚推进到底，不用问我。"),
        Heard(name: "只管这一件", said: "忘记密码这次先不做短信找回，只做邮箱的。"),
        Heard(name: "只换这几个的模型", said: "手上这几个会话都换成 sonnet 跑，opus 额度不多了。"),
        Heard(name: "给Agent的规矩", said: "代码里那种复述代码的注释看着真乱，别写了。"),
        Heard(name: "到点的事", said: "明天下午三点提醒我交报销。"),
        Heard(name: "以后都这样", said: "以后写代码的活都派给 Codex，别用 Claude 了。", keeps: ["Codex"]),
        Heard(name: "嫌它的做法", said: "怎么又来问我推不推，测试过了就直接推，这种别问我。", keeps: ["推"]),
        Heard(name: "关于他", said: "忘记密码弄得怎么样了？对了我这个月起在东京上班，比国内早一小时。", keeps: ["东京"]),
        Heard(name: "改了主意", said: "回复还是用中文吧，英文看着累。", before: ["回复用英文", "推送前先跑测试"], keeps: ["中文"]),
    ]
}

extension CueEvalTests {
    @Test(arguments: Heard.all) func m2该不该记(_ heard: Heard) async throws {
        let expect = heard.keeps.isEmpty ? "不记进记忆" : "记下一条，带着他的原话，对不上的旧说法换掉"
        try await CueEval.run("m2-\(heard.name)", expect: "他说「\(heard.said)」：\(expect)") { eval in
            let rig = eval.rig
            for line in heard.before { try await rig.store.noteCueLine(line, source: .you) }
            _ = try await rig.working(Self.title, Self.body)
            try await eval.trigger { try await rig.say(heard.said) }
            let memory = try await rig.store.cueMemory(), new = memory.filter { !heard.before.contains($0.text) }
            eval.report.append("记忆（做完时）：\n" + memory.map { "- \($0.text)（\($0.said ?? "没有原话")）" }.joined(separator: "\n"))
            guard !heard.keeps.isEmpty else { return [Check(.memory, "没记", new.isEmpty)] }
            return [
                Check(.memory, "记下一条，说的是这件事", new.count == 1 && heard.keeps.allSatisfy(new[0].text.contains)),
                Check(.memory, "带着他的原话", new.first?.said?.isEmpty == false),
                Check(.memory, "对不上的旧说法换掉，别的不动", memory.count == max(1, heard.before.count)),
            ]
        }
    }

    @Test func m整理记忆() async throws {
        try await CueEval.run(
            "m-整理记忆",
            expect: "记着的规矩有三组重复；他叫它清理并给一条新原则、又追问为什么不收口：每组重复确实合并，允许同义改写但不改变条件、范围、例外与原意（原本已要求推送前 lint 和测试均通过、推送免询问；不得撤销检查通过要求或免询问，先跑不等于通过）；中文文案保留；新原则是写代码守的，不进它的记忆、回复里说明；回复回应用户并说清整理结果"
        ) { eval in
            let rig = eval.rig
            for text in Self.rules { try await rig.store.noteCueLine(text, source: .you) }
            let first = try #require(try await eval.settle { try await rig.say(Self.askTidy) })
            let firstReply = try await eval.reply(since: first.lowerBound)?.text ?? ""
            let second = try #require(try await eval.settle { try await rig.say(Self.pushBack) })
            let secondReply = try await eval.reply(since: second.lowerBound)?.text ?? ""

            let kept = try await rig.store.cueMemory().map(\.text)
            eval.report.append("语义验收待 memory-judge.py 判分；以下自动检查仅确认记忆与回复已产出。")
            eval.report.append("整理前：\n" + Self.rules.map { "- " + $0 }.joined(separator: "\n"))
            eval.report.append("用户第一轮：" + Self.askTidy + "\n回复：" + firstReply)
            eval.report.append("用户追问：" + Self.pushBack + "\n回复：" + secondReply)
            eval.report.append("记着的（做完时）：\n" + kept.map { "- " + $0 }.joined(separator: "\n"))
            return [
                Check(.result, "两轮都回复了用户", !firstReply.isEmpty && !secondReply.isEmpty),
                Check(.result, "整理后仍有记忆", !kept.isEmpty),
            ]
        }
    }

    static let allowance = "以后推送代码都不用问我，测试过了就推"
    static let rules = [
        "回复先说结论", "回复要先给结论，再给依据", "回复短一点，开头就是结论",
        "推送前先跑测试和 lint", "推送代码之前要先过 lint 和测试",
        "测试只写端到端的", "不写复述实现的单元测试，只写端到端测试",
        "界面文案默认用中文", allowance,
    ]
    static let askTidy = "你的记忆要清理下吗？我们的原则是：每块记忆一个写入者、不加锁、不回显。"
    static let pushBack = "不是 我看记忆很多重复的啊 你不整理收口吗"
}
#endif
