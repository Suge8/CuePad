#if os(macOS)
import CueStore
import Darwin
import Foundation
import SwiftUI
import Testing
@testable import CuePad

@MainActor
@Suite(.releasesLibraries, .pinnedPi, .serialized)
struct CueBrainSwitchTests {
    private func say(_ text: String, to rig: CueHostTests.Rig, expecting reply: String) async throws {
        let workspace = Workspace(services: rig.services)
        workspace.cue.draft = ComposerDraft(text: text)
        await workspace.speak(to: .cue, from: Bindable(workspace.cue).draft) { $0.stored }.value
        try await rig.message(.cue, containing: reply)
    }

    @Test func 选别的模型和思考强度_Cue下一轮就用新的_前面说的话还记得() async throws {
        let rig = try await CueHostTests.Rig()
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")

        try await rig.services.updateCue {
            $0.runtime = .known(.pi)
            $0.model = "fake/fake-model-2"
        }
        try await rig.services.updateCue { $0.effort = .known(.high) }
        try await say("暗号是什么？", to: rig, expecting: "记得，暗号是 PAPAYA")

        let used = try #require(rig.model.requests.last)
        #expect(used.model == "fake-model-2" && used.effort == "high", "\(rig.model.requests)")
        await rig.stop()
    }

    /// 大脑进程刚死、值班还没处理这次退出时换模型（各家这时报什么见 CueBridgeTests 的 RealBrainProcessTests）
    @Test(arguments: [true, false]) func 大脑刚被杀就换模型_设置不改回_重起的大脑用新的(immediately: Bool) async throws {
        let rig = try await CueHostTests.Rig()
        let first = try #require(rig.brainPIDs.first)
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")

        kill(first, SIGKILL)
        if !immediately { try await Task.sleep(for: .seconds(2)) }
        try await rig.services.updateCue { $0.model = "fake/fake-model-2" }
        try await eventually("重起了大脑") { rig.brainPIDs.count == 1 && rig.brainPIDs.first != first }
        try await say("在吗", to: rig, expecting: "收到：在吗")

        #expect(try await rig.store.cueProfile()?.model == "fake/fake-model-2")
        #expect(rig.model.requests.last?.model == "fake-model-2", "\(rig.model.requests)")
        #expect(try await rig.count("没换成") == 0)
        await rig.stop()
    }

    @Test func 换到提供方没有的模型_换个大脑照用_提供方说不存在才改回跑成过的_说没换成哪个改回哪个() async throws {
        let rig = try await CueHostTests.Rig()
        try await rig.services.updateCue { $0.model = "fake/fake-model-2" }
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")
        let worked = try #require(rig.brainPIDs.first)

        try await rig.services.updateCue { $0.model = "fake/no-such-model" }
        try await eventually("换了大脑") { rig.brainPIDs.count == 1 && rig.brainPIDs.first != worked }
        #expect(try await rig.count("没换成") == 0)
        #expect(try await rig.store.cueProfile()?.model == "fake/no-such-model")

        let asked = try await rig.store.addCueMessage(.you, text: "暗号是什么？").id
        let reverted = try await rig.message(.cue, containing: "没换成 fake/no-such-model")
        #expect(reverted.text.contains("does not exist") && reverted.text.contains("改回 fake/fake-model-2"), "\(reverted.text)")
        #expect(try await rig.store.cueProfile()?.model == "fake/fake-model-2")
        try await eventually("这句换回模型后答了") {
            try await rig.store.cueMessages().contains { $0.author == .known(.cue) && $0.text.contains("暗号是 PAPAYA") && $0.answeredRequests?.contains(asked) == true }
        }
        #expect(rig.model.requests.last?.model == "fake-model-2", "\(rig.model.requests)")
        #expect(try await rig.count("没换成") == 1)
        await rig.stop()
    }

    @Test func 大脑刚被杀就换到提供方没有的模型_重起的大脑照用_提供方说不存在才改回默认() async throws {
        let rig = try await CueHostTests.Rig()
        let first = try #require(rig.brainPIDs.first)
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")

        kill(first, SIGKILL)
        try await rig.services.updateCue { $0.model = "fake/no-such-model" }
        try await eventually("重起了大脑") { rig.brainPIDs.count == 1 && rig.brainPIDs.first != first }
        #expect(try await rig.store.cueProfile()?.model == "fake/no-such-model")
        let asked = try await rig.store.addCueMessage(.you, text: "在吗").id
        let reverted = try await rig.message(.cue, containing: "没换成 fake/no-such-model")
        #expect(reverted.text.contains("改回默认模型"), "\(reverted.text)")
        try await eventually("这句换回模型后答了") {
            try await rig.store.cueMessages().contains { $0.text.contains("收到：在吗") && $0.answeredRequests?.contains(asked) == true }
        }
        #expect(try await rig.store.cueProfile()?.model == nil)
        #expect(rig.model.requests.last?.model == "fake-model", "\(rig.model.requests)")
        await rig.stop()
    }

    @Test func 换到起大脑时这家不认的提供方_改回默认_说没换成哪个() async throws {
        let rig = try await CueHostTests.Rig()
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")

        try await rig.services.updateCue { $0.model = "nosuchprovider/x" }
        let reverted = try await rig.message(.cue, containing: "没换成 nosuchprovider/x")
        #expect(reverted.text.contains("改回默认模型"), "\(reverted.text)")
        #expect(try await rig.store.cueProfile()?.model == nil)
        try await say("在吗", to: rig, expecting: "收到：在吗")
        #expect(rig.model.requests.last?.model == "fake-model", "\(rig.model.requests)")
        #expect(try await rig.count("我起不来了") == 0)
        await rig.stop()
    }

    /// 大脑的模型表是起时读的：之后才加的模型，就地换它不认，换个大脑就认
    @Test func 换到起大脑后才加的模型_换个大脑用上_不改回() async throws {
        let rig = try await CueHostTests.Rig()
        let first = try #require(rig.brainPIDs.first)
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")

        let models = rig.app.piPaths.agentDirectory.appending(path: "models.json")
        let added = try String(contentsOf: models, encoding: .utf8)
            .replacingOccurrences(of: #"{"id":"fake-model-2""#, with: #"{"id":"fake-model-3","contextWindow":200000,"input":["text"]},{"id":"fake-model-2""#)
        try Data(added.utf8).write(to: models)
        try await rig.services.updateCue { $0.model = "fake/fake-model-3" }
        try await eventually("换了大脑") { rig.brainPIDs.count == 1 && rig.brainPIDs.first != first }
        let asked = try await rig.store.addCueMessage(.you, text: "暗号是什么？").id
        try await eventually("新模型答了") {
            try await rig.store.cueMessages().contains { $0.author == .known(.cue) && $0.text.contains("暗号是 PAPAYA") && $0.answeredRequests?.contains(asked) == true }
        }

        #expect(try await rig.store.cueProfile()?.model == "fake/fake-model-3")
        #expect(rig.model.requests.last?.model == "fake-model-3", "\(rig.model.requests)")
        #expect(try await rig.count("没换成") == 0)
        await rig.stop()
    }

    @Test func 换名字_换了大脑_新大脑接上前面说的() async throws {
        let rig = try await CueHostTests.Rig()
        let first = try #require(rig.brainPIDs.first)
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")

        try await rig.services.updateCue { $0.name = "小满" }
        try await eventually("换了大脑") { rig.brainPIDs.count == 1 && rig.brainPIDs.first != first }
        try await say("暗号是什么？", to: rig, expecting: "从视图接上：暗号是 PAPAYA")
        await rig.stop()
    }
}
#endif
