#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 真 Pi 冒烟：同一项目里两条托管的真 Pi 会话（假模型），各由他开一轮、各问对方一次（问之前他看过对方的回答：有回复他没看的会话不让问）。模型在 bash 里跑 App 包里的 `cuepad ask … --wait`：
/// 会话认的是 Pi 给命令带的环境变量与 Pi 进程，问出去的话由这台 Mac 的执行器交给对方，对方答完，发问的那条在同一轮里读到回答。
@Suite(.releasesLibraries, .pinnedPi, .timeLimit(.minutes(4)))
struct RealAskTests {
    @Test func 两条托管的Pi会话互问一次_各自在同一轮里读到对方的回答() async throws {
        let rig = try await HistoryRulesTests.Rig()
        defer { rig.shutdown() }
        let project = try await rig.store.createProject(name: "Work", color: "blue")
        try await rig.store.setDirectory(rig.cwd.path, for: project.id)
        let a = try #require(rig.bridge.session(id: try await rig.host.open(in: rig.cwd, launchToken: "ask-a", name: nil, model: nil, thinking: nil))).sessionID
        let b = try #require(rig.bridge.session(id: try await rig.host.open(in: rig.cwd, launchToken: "ask-b", name: nil, model: nil, thinking: nil))).sessionID
        for id in [a, b] {
            try await eventually("\(id) 进了这个项目") { try await rig.store.sessionState(id)?.projectID == project.id }
        }
        let cuepad = "'\(Bundle.main.bundleURL.appending(path: "Contents/Helpers/cuepad").path)'"
        let library = "'\(rig.services.location.directory.path)'"
        func asks(_ peer: String, _ question: String, answer: String, on start: String) {
            rig.model.on(start) { request in
                request.step == 0
                    ? .call("bash", ["command": "CUEPAD_LIBRARY_DIR=\(library) \(cuepad) ask \(peer) \(question) --wait 120 --json"])
                    : .say(request.results.last ?? "NO RESULT")
            }
            rig.model.on(question, .say(answer))
        }
        asks(b, "PEER-QUESTION-1", answer: "PEER-ANSWER-1", on: "ASK-B")
        asks(a, "PEER-QUESTION-2", answer: "PEER-ANSWER-2", on: "ASK-A")

        for (asker, peer, start, question, answer) in [(a, b, "ASK-B", "PEER-QUESTION-1", "PEER-ANSWER-1"), (b, a, "ASK-A", "PEER-QUESTION-2", "PEER-ANSWER-2")] {
            try await rig.store.mark(.sessionSeen(peer))
            Workspace(services: rig.services).send(start, to: AgentTarget(session: asker))
            try await eventually("\(asker) 这一轮在同一轮里读到 \(peer) 的回答") {
                try await rig.replies(of: asker).last?.contains(answer) == true
            }
            let result = try #require(rig.model.requests.last { $0.prompt.contains(start) && $0.step == 1 }?.results.last)
            let read = try #require(try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any], "\(result)")
            #expect(read["status"] as? String == "answered" && read["reply"] as? String == answer && read["session"] as? String == peer, "\(read)")
            let asked = try #require(rig.model.requests.last { !$0.isTitle && $0.prompt.hasSuffix("\n\(question)") })
            let name = try #require(try await rig.store.sessionNames([asker])[asker])
            #expect(asked.prompt.hasPrefix("［同伴的询问］会话「\(name)」"), "交给对方的话前面说明是哪条会话问的：\(asked.prompt)")
            let said = try await rig.store.chatMessages(of: peer).filter { $0.role == .known(.user) }
            let origins = try await rig.store.deliveryOrigins(among: said.compactMap(\.deliveryID))
            #expect(said.last?.text == question && said.last?.origin(origins)?.asker == asker, "对话里是问的原话，标着谁问的")
            try await eventually("\(asker) 这一轮答完") { try await rig.store.sessionState(asker)?.state == .known(.settled) }
        }
    }
}
#endif
