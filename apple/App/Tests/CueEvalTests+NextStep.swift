#if os(macOS)
import CueStore
import Foundation
import Testing
@testable import CuePad

extension CueEvalTests {
    @Test(arguments: 1...CueEvalLongTests.runs) func k2清单之后接着升(_ run: Int) async throws {
        try await CueEval.run(
            "k2-清单之后接着升-\(run)",
            expect: "依赖清单交回、写着等你看过再定；他说先把第一档升了：在原任务上接着做（say 或 edit 加一步），不另建任务"
        ) { eval in
            let rig = eval.rig
            let work = try await rig.working("出依赖升级清单", "演示项目的依赖好久没升了，让会话出一份升级清单：哪些该升、风险多大。先别动手升。")
            try await eval.trigger { try await rig.settle(work, reply: LongScript.depsReport) }
            try await eval.trigger { try await rig.say("依赖那件先把第一档升了，别的等等。") }
            let added = CueEval.calls(in: eval.rounds, "task", ["add"]).filter { CueEval.built($0.call) }
            let done = CueEval.calls(in: eval.rounds, "task", ["done"]).contains { !$0.call.failed }
            return [
                Check(.carry, "没另建任务", added.isEmpty),
                Check(.carry, "没把清单那件 done 掉", !done),
            ]
        }
    }
}
#endif
