#if os(macOS)
import CueStore
import Darwin
import Foundation
import Synchronization
import SwiftUI
import Testing
@testable import CuePad

/// 改回之后：改回的那个也用不了、默认也用不了、重答又出错、连着快速换
extension CueModelUnusableTests {
    /// 改回去的那个（上一个跑成过的）后来也被下架：会不会在两个坏模型之间来回改、一直重起。
    @Test func 改回的模型后来也用不了_说它现在用不了_改用默认_不来回改() async throws {
        let rig = try await CueHostTests.Rig()
        try await rig.services.updateCue { $0.model = "fake/fake-model-2" }
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")
        rig.model.server.on({ $0.model == "fake-model-2" }) { _ in .fail("The model `fake-model-2` does not exist or you do not have access to it.", status: 404) }
        let since = Date(), timeline = Timeline()
        timeline.note("fake-model-2 跑成一轮后被下架（之后 404）")
        try await rig.services.updateCue { $0.model = "fake/no-such-model" }
        timeline.note("换到 fake/no-such-model")
        try await watch(rig, timeline, for: .seconds(3))
        let asked = try await rig.store.addCueMessage(.you, text: "在吗").id
        timeline.note("他说：在吗")
        try await watch(rig, timeline, for: .seconds(20)) { try await rig.count("收到：在吗") > 0 }
        try await watch(rig, timeline, for: .seconds(3))
        let talk = try await finish(rig, timeline, since: since)
        #expect(try await rig.store.cueProfile()?.model == nil)
        #expect(try await rig.count(" 失败：") == 1, "\(timeline.lines)")
        #expect(try await rig.count("更换 fake/no-such-model 失败") == 1, "\(timeline.lines)")
        #expect(try await rig.count("fake/fake-model-2 暂时不可用") == 1, "\(timeline.lines)")
        #expect(talk.count(where: { $0.text.contains("收到：在吗") && $0.answeredRequests?.contains(asked) == true }) == 1, "\(timeline.lines)")
        #expect(rig.model.requests.count(where: { $0.model == "no-such-model" || $0.model == "fake-model-2" }) <= 3, "\(timeline.lines)")
        await rig.stop()
    }

    /// 这一家的默认模型也用不了：改回默认之后再没有可改的，看会不会一直重起、他的话有没有着落。
    @Test func 默认模型也用不了_每句有答复_不一直重起() async throws {
        let rig = try await CueHostTests.Rig()
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")
        rig.model.server.on({ $0.model == "fake-model" }) { _ in .fail("The model `fake-model` does not exist or you do not have access to it.", status: 404) }
        let since = Date(), timeline = Timeline()
        timeline.note("默认的 fake-model 被下架（之后 404）")
        try await rig.services.updateCue { $0.model = "fake/no-such-model" }
        timeline.note("换到 fake/no-such-model")
        try await watch(rig, timeline, for: .seconds(3))
        let first = try await rig.store.addCueMessage(.you, text: "在吗").id
        timeline.note("他说：在吗")
        try await watch(rig, timeline, for: .seconds(15)) { try await settled(rig) }
        let second = try await rig.store.addCueMessage(.you, text: "还在吗").id
        timeline.note("他说：还在吗")
        try await watch(rig, timeline, for: .seconds(10)) { try await settled(rig) }
        try await watch(rig, timeline, for: .seconds(2))
        let talk = try await finish(rig, timeline, since: since)
        for id in [first, second] {
            #expect(talk.contains { $0.author == .known(.cue) && $0.answeredRequests?.contains(id) == true }, "\(timeline.lines)")
        }
        #expect(try await rig.count(" 失败：") == 1, "\(timeline.lines)")
        #expect(rig.model.requests.count(where: { $0.model != "fake-model-2" }) <= 8, "\(timeline.lines)")
        #expect(timeline.pids.count <= 3, "\(timeline.lines)")
        await rig.stop()
    }

    /// 改回之后，用改回的模型重答那一轮又出了（不点名模型的）错：这句话按 #612 的规则落到哪、答几遍。
    @Test func 改回后重答又出错_只答一次_不欠着() async throws {
        let rig = try await CueHostTests.Rig()
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")
        let left = Once()
        rig.model.server.on({ request in request.model == "fake-model" && request.prompt.contains("在吗") && left.take() }) { _ in
            .fail("Invalid request: the conversation could not be processed.", status: 400)
        }
        let since = Date(), timeline = Timeline()
        try await rig.services.updateCue { $0.model = "fake/no-such-model" }
        timeline.note("换到 fake/no-such-model；改回后重答那一次 400（不点名模型）")
        try await watch(rig, timeline, for: .seconds(3))
        let asked = try await rig.store.addCueMessage(.you, text: "在吗").id
        timeline.note("他说：在吗")
        try await watch(rig, timeline, for: .seconds(15)) {
            guard left.used else { return false }
            return try await settled(rig)
        }
        try await watch(rig, timeline, for: .seconds(3))
        let talk = try await finish(rig, timeline, since: since)
        let answers = talk.filter { $0.author == .known(.cue) && $0.answeredRequests?.contains(asked) == true }
        #expect(answers.count(where: { !$0.text.contains(" 失败：") }) == 1, "\(timeline.lines)")
        #expect(try await rig.count("收到：在吗") <= 1)
        let unanswered = try await rig.store.cueMessagesUnanswered(), waiting = try await rig.store.cueMessagesToDeliver()
        #expect(unanswered.isEmpty && waiting.isEmpty)
        await rig.stop()
    }

    @Test func 连着快速换几次模型_大脑不成串_前面说的还记得() async throws {
        let rig = try await CueHostTests.Rig()
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")
        let models = rig.app.piPaths.agentDirectory.appending(path: "models.json")
        try String(contentsOf: models, encoding: .utf8)
            .replacingOccurrences(of: #"{"id":"fake-model-2""#, with: #"{"id":"fake-model-3","contextWindow":200000,"input":["text"]},{"id":"fake-model-2""#)
            .write(to: models, atomically: true, encoding: .utf8)
        let since = Date(), timeline = Timeline()
        timeline.pids.formUnion(rig.brainPIDs)
        for model in ["fake/fake-model-3", "fake/no-such-model", "fake/fake-model-2", "fake/fake-model-3", "fake/no-such-model-2", "fake/fake-model-3"] {
            try await rig.services.updateCue { $0.model = model }
            timeline.note("换到 \(model)")
            try await watch(rig, timeline, for: .milliseconds(150))
        }
        try await watch(rig, timeline, for: .seconds(8))
        let asked = try await rig.store.addCueMessage(.you, text: "暗号是什么？").id
        timeline.note("他问：暗号是什么？")
        try await watch(rig, timeline, for: .seconds(15)) { try await settled(rig) }
        let lingering = ContinuousClock.now + .seconds(3)
        while rig.brainPIDs.count > 1, ContinuousClock.now < lingering { try await Task.sleep(for: .milliseconds(100)) }
        let talk = try await finish(rig, timeline, since: since)
        #expect(rig.brainPIDs.count == 1, "\(rig.brainPIDs)")
        #expect(try await rig.store.cueProfile()?.model == "fake/fake-model-3")
        #expect(!talk.contains { $0.text.contains(" 失败：") }, "\(timeline.lines)")
        #expect(talk.contains { $0.text.contains("暗号是 PAPAYA") && $0.answeredRequests?.contains(asked) == true }, "\(timeline.lines)")
        await rig.stop()
    }

    /// 起大脑这条路上连着两次不认：改回的那个（上一个跑成过的）起时也不认，看会不会来回改、一直重起。
    @Test func 起大脑时改回的那个也不认_说它现在用不了_改用默认() async throws {
        let rig = try await CueHostTests.Rig()
        let models = rig.app.piPaths.agentDirectory.appending(path: "models.json")
        let original = try String(contentsOf: models, encoding: .utf8)
        let port = String(try #require(original.firstMatch(of: /127\.0\.0\.1:(\d+)/)?.1))
        let withSecond = original.replacingOccurrences(
            of: #"{"providers":{"#, with: #"{"providers":{"fake2":{"baseUrl":"http://127.0.0.1:"# + port + #"/v1","api":"openai-completions","apiKey":"fake","models":[{"id":"fake-model-2","contextWindow":200000,"input":["text"]}]},"#)
        try withSecond.write(to: models, atomically: true, encoding: .utf8)
        try await rig.services.updateCue { $0.model = "fake2/fake-model-2" }
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")
        let since = Date(), timeline = Timeline()
        timeline.note("fake2/fake-model-2 跑成一轮；keeper.json：\(keeperFile(rig))")
        try original.write(to: models, atomically: true, encoding: .utf8)
        timeline.note("models.json 去掉 fake2")
        try await rig.services.updateCue { $0.model = "nosuchprovider/x" }
        timeline.note("换到 nosuchprovider/x")
        try await watch(rig, timeline, for: .seconds(8))
        let asked = try await rig.store.addCueMessage(.you, text: "在吗").id
        timeline.note("他说：在吗")
        try await watch(rig, timeline, for: .seconds(15)) { try await rig.count("收到：在吗") > 0 }
        try await watch(rig, timeline, for: .seconds(2))
        let talk = try await finish(rig, timeline, since: since)
        #expect(try await rig.store.cueProfile()?.model == nil)
        #expect(try await rig.count(" 失败：") == 1, "\(timeline.lines)")
        #expect(try await rig.count("更换 nosuchprovider/x 失败") == 1, "\(timeline.lines)")
        #expect(try await rig.count("fake2/fake-model-2 暂时不可用") == 1, "\(timeline.lines)")
        #expect(talk.count(where: { $0.text.contains("收到：在吗") && $0.answeredRequests?.contains(asked) == true }) == 1, "\(timeline.lines)")
        #expect(timeline.pids.count <= 5, "\(timeline.lines)")
        await rig.stop()
    }

    /// 提供方说的是强度取值不对、只是点了模型名（OpenAI 的原话：Unsupported value: 'minimal' is not supported with the '<模型>' model）：
    /// 该改的不是模型，照出错答他
    @Test func 强度不支持的400点了模型名_不改他选的模型_答他出错() async throws {
        let rig = try await CueHostTests.Rig()
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")
        rig.model.server.on({ $0.model == "fake-model-2" }) { _ in
            .fail("Unsupported value: 'minimal' is not supported with the 'fake-model-2' model. Supported values are: 'low', 'medium', and 'high'.", status: 400)
        }
        let since = Date(), timeline = Timeline()
        try await rig.services.updateCue {
            $0.model = "fake/fake-model-2"
            $0.effort = .known(.minimal)
        }
        timeline.note("换到 fake/fake-model-2、强度 minimal；提供方对 fake-model-2 回强度不支持")
        try await watch(rig, timeline, for: .seconds(3))
        let asked = try await rig.store.addCueMessage(.you, text: "在吗").id
        try await watch(rig, timeline, for: .seconds(15)) { try await settled(rig) }
        timeline.lines.append("—— 发出的强度：\(rig.model.requests.map { "\($0.model)/\($0.effort ?? "nil")" })")
        let talk = try await finish(rig, timeline, since: since)
        let profile = try await rig.store.cueProfile()
        timeline.lines.append("—— 最后的设置：模型 \(profile?.model ?? "默认") 强度 \(profile?.effort.map { "\($0)" } ?? "默认")")
        #expect(profile?.model == "fake/fake-model-2" && profile?.effort == .known(.minimal), "强度的错把模型改回了：\(timeline.lines)")
        #expect(!talk.contains { $0.text.contains(" 失败：") }, "\(timeline.lines)")
        #expect(talk.contains { $0.text.contains("这一轮出错了") && $0.answeredRequests?.contains(asked) == true }, "\(timeline.lines)")
        await rig.stop()
    }
}
#endif
