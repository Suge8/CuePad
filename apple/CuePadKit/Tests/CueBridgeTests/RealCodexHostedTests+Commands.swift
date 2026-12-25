#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

extension RealCodexHostedTests {
    @Test func aSkillLineIsSpokenWithItsDelivery() async throws {
        try await withCodexRig { rig in
            let skill = rig.codex.home.appending(path: "skills/kiwi-echo", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
            try "---\nname: kiwi-echo\ndescription: Echo the user's word with a fixed tag\n---\nReply with exactly KIWI-7 followed by a space and the user's word in uppercase, nothing else.\n"
                .write(to: skill.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
            let id = try await open(rig, "token-skill")
            try await eventually("命令清单里有这个技能") { rig.bridge.session(id: id)?.commands.contains { $0.name == "skill:kiwi-echo" } == true }

            let delivery = UUID()
            try await rig.bridge.send(SessionMessage(text: "/skill:kiwi-echo banana", deliveryID: delivery.uuidString), to: id)
            let session = try #require(rig.bridge.session(id: id))
            try await eventually("模型收到了技能的内容") { rig.model.requests.contains { $0.messages.contains { $0.text.contains("Reply with exactly KIWI-7") } } }
            try await eventually("这一轮做完") { rig.bridge.session(id: id)?.state == .settled && !rig.replies(session).isEmpty }
            let mine = try #require(try rig.transcript(session).messages.first { $0.role == .known(.user) })
            #expect(mine.deliveryID == delivery)
            #expect(mine.text == "/skill:kiwi-echo banana")
        }
    }

    @Test func aPlanModeQuestionIsAnsweredFromCuePad() async throws {
        try await withCodexRig { rig in
            rig.model.on("Ask me which drink") { request in
                request.step == 0
                    ? .call("request_user_input", ["questions": [[
                        "id": "drink", "header": "Drink", "question": "Tea or Coffee?",
                        "options": [["label": "Tea", "description": "hot leaves"], ["label": "Coffee", "description": "hot beans"]],
                    ] as [String: any Sendable]]])
                    : .say("You chose: \(request.results.last ?? "")")
            }
            let id = try await open(rig, "token-ask")
            try await eventually("命令清单里有 /plan") { rig.bridge.session(id: id)?.commands.contains { $0.name == "plan" } == true }

            try await rig.bridge.command("/plan Ask me which drink I want, Tea or Coffee.", in: id)
            try await eventually("等你回答") { rig.bridge.session(id: id)?.question?.promptID != nil }
            let question = try #require(rig.bridge.session(id: id)?.question)
            #expect(rig.bridge.session(id: id)?.state == .waitingForUser)
            #expect(question.kind == .known(.select) && question.allowsOther)
            #expect(question.text.hasPrefix("Drink：Tea or Coffee?"), "外层只写头一行：\(question.text)")
            let coffee = try #require(question.options.first { $0.lowercased().contains("coffee") })

            try await rig.bridge.answer(.option(coffee), to: try #require(question.promptID), in: id)

            try await eventually("拿到答案接着说，说完落盘") {
                rig.bridge.session(id: id).map { $0.state == .settled && rig.replies($0).last?.contains("Coffee") == true } == true
            }
            #expect(rig.bridge.session(id: id)?.question == nil)
            try await rig.bridge.command("/default", in: id)
        }
    }

    /// 一次问两题：逐题问、都答完才一起交回。
    @Test func twoPlanModeQuestionsAreAnsweredOneByOne() async throws {
        try await withCodexRig { rig in
            @Sendable func ask(_ id: String, _ question: String, _ options: [String]) -> [String: any Sendable] {
                ["id": id, "header": id, "question": question, "options": options.map { ["label": $0, "description": "take \($0)"] }]
            }
            rig.model.on("Ask me two things") { request in
                request.step == 0
                    ? .call("request_user_input", ["questions": [ask("drink", "Tea or Coffee?", ["Tea", "Coffee"]), ask("size", "Small or Large?", ["Small", "Large"])]])
                    : .say("You chose: \(request.results.last ?? "")")
            }
            let id = try await open(rig, "token-ask-two")
            try await eventually("命令清单里有 /plan") { rig.bridge.session(id: id)?.commands.contains { $0.name == "plan" } == true }
            try await rig.bridge.command("/plan Ask me two things.", in: id)
            try await eventually("问第一题") { rig.bridge.session(id: id)?.question?.text.hasPrefix("Tea or Coffee?") == true }
            let first = try #require(rig.bridge.session(id: id)?.question?.promptID)
            try await rig.bridge.answer(.option("Coffee"), to: first, in: id)
            try await eventually("接着问第二题") { rig.bridge.session(id: id)?.question?.text.hasPrefix("Small or Large?") == true }
            let second = try #require(rig.bridge.session(id: id)?.question?.promptID)
            #expect(second != first)
            try await rig.bridge.answer(.option("Large"), to: second, in: id)
            try await eventually("两个答案都拿到") {
                rig.bridge.session(id: id).map { $0.state == .settled && rig.replies($0).last.map { $0.contains("Coffee") && $0.contains("Large") } == true } == true
            }
            #expect(rig.bridge.session(id: id)?.question == nil)
        }
    }

    /// 不挡着这一轮的提问（gpt-6 一档 Plan 模式的 `request_user_input_async`）：这一轮照常答完，问题留着等你；从 CuePad 作答就是说下一句。
    @Test func aStandingPlanModeQuestionIsAnsweredWithTheNextMessage() async throws {
        try await withCodexRig(model: "gpt-6-luna") { rig in
            rig.model.on("Ask me which drink") { request in
                request.step == 0
                    ? .call("request_user_input_async", ["questions": [["title": "Tea or Coffee?", "options": ["Tea", "Coffee"]] as [String: any Sendable]]])
                    : .say("ASKED")
            }
            rig.model.on("Coffee", .say("ENJOY"))
            let id = try await open(rig, "token-standing")
            try await eventually("命令清单里有 /plan") { rig.bridge.session(id: id)?.commands.contains { $0.name == "plan" } == true }

            try await rig.bridge.command("/plan Ask me which drink I want.", in: id)
            try await eventually("这一轮答完，问题留着等你") {
                rig.bridge.session(id: id).map { $0.state == .waitingForUser && rig.replies($0).last == "ASKED" } == true
            }
            let question = try #require(rig.bridge.session(id: id)?.question)
            #expect(question.kind == .known(.select) && question.text == "Tea or Coffee?" && question.options == ["Tea", "Coffee"])

            try await rig.bridge.answer(.option("Coffee"), to: try #require(question.promptID), in: id)
            try await eventually("答案当下一句说出，答完歇下") {
                rig.bridge.session(id: id).map { $0.state == .settled && rig.replies($0).last == "ENJOY" } == true
            }
            #expect(rig.bridge.session(id: id)?.question == nil)
        }
    }
}
#endif
