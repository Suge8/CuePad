import CueStore
import CueTestSupport
import Foundation
import Testing

@testable import CueSync

/// 「改动还没告诉 Agent」跨设备：送没送到由办这件事的 Mac 说了算（`CueStore.untold`）。
@Suite struct HandedSyncTests {
  /// Mac 先报没送到、后来在会话里认出了它；手机还没拉到更正，他就把那句划掉了。
  @Test func 手机划掉的那句其实送到了_两台都不再提醒() async throws {
    let devices = try HostAndPhone(), mac = devices.mac.store, phone = devices.phone.store
    let task = try await mac.createTask("修登录\n按钮蓝色").id
    try await StateRecorder(store: mac, hostID: "mac").update(sessionID: "x", state: .settled, title: "x", hosted: true)
    try await mac.bindSession("x", to: task)
    try await devices.sync()
    try await phone.updateCard(task) { $0.rest = "按钮绿色" }
    let sent = try await phone.speak("以这一版为准：\n\n" + (try #require(try await phone.card(task))).handout, to: "x", card: task, host: "mac")
    try await devices.sync()

    let executor = DeliveryExecutor(store: mac, hostID: "mac", onIssue: { Issue.record("\($0)") }) { _, _ in .failed(ShownText("断开")) }
    try await executor.start()
    try await eventually("没送到") { try await mac.deliveryRequest(sent.id)?.status == .known(.failed) }
    await executor.stop()
    try await devices.sync()
    #expect(try await untold(task, on: phone), "前提：手机上看到没送到")

    let said = ChatMessage(sessionID: "x", entryID: "said", seq: 1, role: .user, text: sent.content, at: .now, deliveryID: sent.id)
    try await mac.writeTranscript(SessionTranscript(sessionID: "x", messages: [said], recap: Recap(lastPrompt: sent.content)))
    #expect(try await phone.withdrawFailedDelivery(sent.id), "前提：他划掉了")
    try await devices.sync()
    #expect(try await !untold(task, on: phone))
    #expect(try await !untold(task, on: mac))
  }

  private func untold(_ task: UUID, on store: CueStore) async throws -> Bool { try await store.untold(try #require(try await store.card(task))) }
}
