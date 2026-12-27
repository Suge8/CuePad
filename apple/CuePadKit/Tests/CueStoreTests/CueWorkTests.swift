import CueStore
import Foundation
import Testing

@Suite struct CueWorkTests {
  let fixture = try! Fixture()
  var store: CueStore { fixture.store }

  @Test func aTaskWithStepsCompletesOnlyWhenEveryStepIsDone() async throws {
    let task = try await store.createTask("发布")
    let steps = [try await store.createTask("改脚本", under: task.id), try await store.createTask("跑检查", under: task.id)]
    let other = try await store.createTask("写周报")
    let recorder = StateRecorder(store: store, hostID: "mac")
    for (step, session) in zip(steps, ["s1", "s2"]) {
      let launch = try await store.requestLaunch(LaunchRequest(project: step.projectID, prompt: nil, token: session), title: step.heading, on: "mac", card: step.id)
      try await recorder.update(sessionID: session, state: .settled, title: session, launchToken: launch.launch?.token, hosted: true)
    }
    await #expect(throws: CueStoreError.sessionTaken("发布")) { try await store.bindSession("s1", to: other.id) }
    try await store.setStatus(steps[0].id, .done)
    await #expect(throws: CueStoreError.stepsRemaining(1)) { try await store.finishTask(task.id, evidence: ["脚本改好了"]) }

    try await store.setStatus(steps[1].id, .done)
    let sleeping = try await store.finishTask(task.id, evidence: ["检查都过了"]).sleeping
    #expect(try await store.card(task.id)?.status == .done)
    #expect(sleeping.map(\.sessionID) == ["s1", "s2"], "整件事做完，用过它的会话都随它休眠")
    let ends = try await store.deliveryRequests().filter { $0.mode == .known(.end) }
    #expect(ends.compactMap(\.target.ref).sorted() == ["s1", "s2"], "第一步的会话在第一步做完时就请它休眠了，不重复请")
  }

  @Test func aSessionBelongsToItsOpenTaskBeforeADoneOne() async throws {
    let open = try await store.createTask("还在做的那件")
    let done = try await store.createTask("做完的那件")
    try await store.linkCard(open.id, toSession: "s1")
    try await store.linkCard(done.id, toSession: "s1")
    try await store.setStatus(done.id, .done)
    try await store.setTier(.full, of: "s1")
    let since = CueMarks(try await store.lastWrite())

    try await store.runtimeRecorder(on: "mac").update(sessionID: "s1", state: .waitingForUser, detail: "确认写入？")

    #expect(try await store.cueTally().waiting.map(\.task) == [open.id])
    let changes = try await store.cueChanges(after: since).changes.filter { $0.session?.sessionID == "s1" }
    #expect(changes.map(\.kind) == [.waitingForUser])
    #expect(changes.map(\.task?.id) == [open.id] && changes.map(\.leaf?.id) == [open.id])

    try await store.setStatus(open.id, .done)
    #expect(try await store.cueTally().waiting.isEmpty, "它的事都做完了：会话随之休眠，不再等你")
    #expect(try await store.deliveryRequests(toSession: "s1").contains { $0.mode == .known(.end) })
  }
}
