@testable import CueStore
import Foundation
import Testing

/// 等你的一件他先放下：放到稍后（`setLater`）的排到最后、有新动静自己回来，不用谁来清；移回待办的不再等他，撤得回来。
@Suite struct LaterTests {
  let clock = ManualTiming()
  let fixture: Fixture
  var store: CueStore { fixture.store }
  let recorder: StateRecorder

  init() throws {
    fixture = try Fixture(timing: clock.timing)
    recorder = StateRecorder(store: fixture.store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id)
  }

  private func asks(_ session: String, _ text: String) async throws {
    clock.advance(.seconds(60))
    try await recorder.update(sessionID: session, state: .waitingForUser, question: Question(promptID: text, kind: .confirm, text: text))
  }

  private func works(_ session: String) async throws {
    clock.advance(.seconds(60))
    try await recorder.update(sessionID: session, state: .thinking, turnStartedAt: clock.now)
  }

  /// 一件任务，它的会话停在一问上。
  private func waiting(_ session: String, under parent: UUID? = nil) async throws -> UUID {
    let task = if let parent { try await store.createTask(session, under: parent).id } else { try await store.createTask(session).id }
    try await works(session)
    try await store.bindSession(session, to: task)
    try await asks(session, "\(session)吗？")
    return task
  }

  /// 等你的几件，照排的次序；放着的前面带一横
  private func line() async throws -> [String] { try await store.cueTally().waitingWorks.map { ($0.later ? "-" : "") + $0.name.title } }

  @Test func 放下的排到最后_又来问就自己回来_拿回来与再放都算数() async throws {
    let deploy = try await waiting("部署"), _ = try await waiting("改名")
    #expect(try await line() == ["部署", "改名"], "前提：先等的在前")

    try await store.setLater(deploy, true)
    #expect(try await line() == ["改名", "-部署"])

    try await works("部署")
    try await asks("部署", "再部署一次吗？")
    #expect(try await line() == ["改名", "部署"], "新的一问，不是他放下的那一问")

    try await store.setLater(deploy, true)
    try await store.setLater(deploy, false)
    #expect(try await line() == ["改名", "部署"], "移回等你")
    try await store.setLater(deploy, true)
    #expect(try await line() == ["改名", "-部署"], "同一问再放一次")
  }

  @Test func 手机的钟慢五分钟_放下照样算数_新的一问照样回来() async throws {
    let deploy = try await waiting("部署"), _ = try await waiting("改名")
    clock.advance(.seconds(-300))
    try await store.setLater(deploy, true)
    #expect(try await line() == ["改名", "-部署"])
    clock.advance(.seconds(300))
    try await works("部署")
    try await asks("部署", "再部署一次吗？")
    #expect(try await line() == ["改名", "部署"])
  }

  @Test func 同一件里另一步来问_整件回来() async throws {
    let release = try await store.createTask("发版").id
    _ = try await waiting("写说明", under: release)
    _ = try await waiting("改名")
    try await store.setLater(release, true)
    #expect(try await line() == ["改名", "-发版"])
    _ = try await waiting("传包", under: release)
    #expect(try await line() == ["发版", "改名"])
  }

  @Test func 移回待办再撤销_原来那一问接着等他() async throws {
    let deploy = try await waiting("部署"), _ = try await waiting("改名")
    let change = try await store.returnToTodo(deploy)
    #expect(try await line() == ["改名"])
    try await store.undo(change)
    #expect(try await line() == ["部署", "改名"])
  }
}
