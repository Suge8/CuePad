import CueStore
import CueTestSupport
import CueText
import Foundation
import Testing

/// 你对 Cue 最后说的那句有没有着落（`CueStore.cueTalkSettled`）：没着落时，等你的几件不举给你看。
/// 这一轮办完了、没另外答话，也算有着落，不管两台设备的钟差多少、那句是不是干到一半才说的。
@Suite struct CueTalkTests {
  let clock = JumpTiming()
  let store: CueStore

  init() throws { store = try Fixture(timing: clock.timing).store }

  private func say(_ text: String) async throws -> UUID {
    let said = try await store.addCueMessage(.you, text: text).id
    try await store.markCueMessagesDelivered([said])
    return said
  }

  private func finish(_ row: UUID?, startedAt: Date, reply: String? = nil, answering: [UUID]) async throws {
    _ = try await store.finishCueRound(
      row, startedAt: startedAt, answersYou: true, tools: ChatMessage.Tools(items: []), reply: reply, as: .cue, context: nil, answeredRequests: answering)
  }

  @Test(arguments: [nil, "标好了"])
  func 手机钟快几秒_经过排在你那句后面_办完就有着落(_ reply: String?) async throws {
    clock.jump(by: .seconds(5))
    let said = try await store.addCueMessage(.you, text: "把登录那件标成做完").id
    clock.jump(by: .seconds(-4))
    try await store.markCueMessagesDelivered([said])
    try await finish(nil, startedAt: clock.now, reply: reply, answering: [said])
    let rows = try await store.cueMessages()
    if reply != nil { try await store.mark(.cueRead, at: rows.last?.createdAt) }

    #expect(try await store.cueTalkSettled())
    #expect(rows.map(\.author) == [.known(.you), .known(.round)] + (reply == nil ? [] : [.known(.cue)]))
    #expect(Set(rows.map(\.createdAt)).count == rows.count, "各记各的时刻：同一毫秒的两行，别的设备上可能排反")
  }

  @Test func 干到一半又说一句_办完没另外答话_那句也有着落() async throws {
    let first = try await say("把登录那件标成做完"), started = clock.now
    let row = try await store.recordCueRound(nil, startedAt: started, answersYou: true, tools: ChatMessage.Tools(items: []))
    clock.jump(by: .seconds(2))
    let second = try await say("注册那件也是")
    #expect(try await store.cueMessages().map(\.id) == [first, row, second], "还在干，经过不挪")
    try await finish(row, startedAt: started, answering: [first, second])
    #expect(try await store.cueTalkSettled())
  }
}
