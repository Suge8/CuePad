#if os(macOS)
import CueStore
import CueTestSupport
import Darwin
import Foundation
import Testing
@testable import CuePad

extension CueHostTests {
    /// 你那句从交出去到有结果，各台设备上它依次显示成什么（同一个样子只记一次）
    private final class Shown {
        private(set) var all: [CuePresence] = []

        init(_ rig: Rig) {
            _ = rig.services.cueFeed.watch { [weak self, weak services = rig.services] read, _ in
                guard let self, let services, read.digest.lastYou != nil else { return }
                let now = CuePresence.derive(read.digest, at: services.speech)
                if all.last != now { all.append(now) }
            }
        }

        /// 还没结果就显示成歇着
        var lapsed: Bool { all.dropLast().contains(.idle) }
        var ended: Bool { all.last == .idle && all.contains(where: \.isWorking) }
    }

    @Test(arguments: ["你好", "只办事", "请什么都别说", "模型不认"])
    func 交到它手里起一直在想_答了_只办事_没给答复_出错都有结束(_ text: String) async throws {
        let rig = try await Rig()
        rig.model.server.on({ $0.prompt.contains("只办事") }) { $0.step == 0 ? .call("task", ["action": "add", "title": "看看日志", "project": "演示", "said": ["none"]]) : .say("") }
        rig.model.server.on({ $0.prompt.contains("模型不认") }) { _ in .fail("Invalid request: the conversation could not be processed.", status: 400) }
        let shown = Shown(rig)
        try await rig.say(text)
        try await eventually("「\(text)」有了结束") { shown.ended }
        #expect(!shown.lapsed, "\(shown.all)")
        #expect(try await rig.store.cueMessagesUnanswered().isEmpty)
        await rig.stop()
    }

    @Test func 想到一半被杀_退回再交出_最后有结束() async throws {
        let rig = try await Rig()
        let shown = Shown(rig), first = try #require(rig.brainPIDs.first)
        try await rig.say("请慢慢想")
        try await eventually("请求挂在模型那里") { rig.model.hanging }
        try await eventually("显示在想") { shown.all.last?.isWorking == true }
        kill(first, SIGKILL)
        try await rig.message(.cue, containing: "收到：请慢慢想")
        try await eventually("有了结束") { shown.ended }
        #expect(!shown.lapsed, "退回后是等着送到，不是歇着：\(shown.all)")
        await rig.stop()
    }
}

private extension CuePresence {
    var isWorking: Bool { if case .working = self { true } else { false } }
}
#endif
