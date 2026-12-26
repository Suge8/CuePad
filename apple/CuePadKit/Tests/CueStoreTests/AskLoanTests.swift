#if os(macOS)
import CueStore
import Foundation
import Testing

@Suite struct AskLoanTests {
  /// 库里的时刻存到毫秒，桥报的带微秒：同一轮再报一次近况（用量、标题变了）时，开始时刻看着晚了零点几毫秒，不是又开了一轮。
  @Test func 同伴答完之后桥再报一次它的近况_仍归问它的那条_不算他的新回复_不推() async throws {
    let store = try Fixture().store, recorder = try await store.runtimeRecorder(on: "mac")
    let project = try await store.createProject(name: "Work", color: "blue").id
    let said = try await store.requestDelivery("问问 peer", to: SendTarget(kind: .piSession, name: "asker", ref: "asker"), on: "mac")
    try await store.seedLanded([said.id])
    try await recorder.update(
      sessionID: "asker", state: .thinking, title: "asker", projectID: project, turnStartedAt: .now, turnOpener: TurnOpener(delivery: said.id, cue: false),
      hosted: true, process: SessionProcess.running(pid: getpid()))
    try await recorder.update(sessionID: "peer", state: .settled, title: "peer", projectID: project, hosted: true)
    let asked = try await store.ask("要不要分页？", to: "peer", from: "asker", caller: getpid())
    try await store.seedLanded([asked.id])

    let began = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.up) + 0.0004)
    func peer(_ state: WorkState, title: String) async throws {
      try await recorder.update(
        sessionID: "peer", state: state, title: title, projectID: project, turnStartedAt: began, turnOpener: TurnOpener(delivery: asked.id, cue: false), hosted: true)
    }
    try await peer(.thinking, title: "peer")
    try await peer(.settled, title: "peer")
    try await peer(.settled, title: "分页")

    let answered = try #require(try await store.sessionState("peer"))
    #expect(answered.askedBy == "asker" && answered.notify == nil)
    #expect(!answered.isUnread(nil, at: .now))
  }
}
#endif
