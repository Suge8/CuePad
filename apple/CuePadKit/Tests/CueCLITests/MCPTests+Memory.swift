#if os(macOS)
import CueStore
import Foundation
import Testing

extension MCPTests {
  /// 他对 Cue 说一句，正交在它手上。
  private func hears(_ text: String, _ store: CueStore) async throws {
    let said = try await store.addCueMessage(.you, text: text)
    try await store.markCueMessagesDelivered([said.id])
  }

  @Test func 记忆只跟着他的话变_带上原话_照编号换掉与忘掉() async throws {
    let sandbox = try Fixture()
    let store = sandbox.store
    try await Server.run(library: sandbox.directory) { server in
      let rule = ["action": "save", "text": "推送前先跑测试", "said": "以后推送前 先跑一遍测试"]
      #expect(try await server.refused("memory", rule).contains("他这会儿没在跟你说话"))
      try await hears("登录页那件推了吧，以后推送前先跑一遍测试。\n对了我一般早上九点到", store)
      #expect(try await server.refused("memory", rule.merging(["said": "每次都要跑测试"]) { $1 }).contains("不在他的原话里"))
      try await server.call("memory", rule)
      try await server.call("memory", ["action": "save", "text": "他早上九点到", "said": "我一般早上九点到"])
      #expect(try await store.cueMemory().map(\.said) == ["以后推送前 先跑一遍测试", "我一般早上九点到"])

      let changed: [String: Any] = ["action": "save", "text": "推送前先跑测试和 lint", "said": "推送前先跑一遍测试"]
      let before = try await store.cueMemory()
      // 编号抄成旁边那条的：两条都不动
      let slipped = ["id": before[1].id.shortID, "text": "推送前先跑测试"]
      #expect(try await server.refused("memory", changed.merging(["replaces": [slipped]]) { $1 }).contains("是「他早上九点到」，不是「推送前先跑测试」"))
      #expect(try await server.refused("memory", ["action": "forget"].merging(slipped) { $1 }).contains("什么都没动"))
      #expect(try await store.cueMemory().map(\.text) == ["推送前先跑测试", "他早上九点到"])
      let old = ["id": before[0].id.shortID, "text": "推送前 先跑测试"]
      #expect(try await server.call("memory", changed.merging(["replaces": [old]]) { $1 }).contains("换掉了「推送前先跑测试」"))
      #expect(try await store.cueMemory().map(\.text) == ["他早上九点到", "推送前先跑测试和 lint"])

      // 同一句再记不会多出一条；它自己概括的那句不算他的原话
      try await server.call("memory", changed)
      let kept = try await store.cueMemory()
      #expect(kept.map(\.text) == ["他早上九点到", "推送前先跑测试和 lint"])
      let own = ["action": "save", "text": "先跑检查再推送", "said": "推送前先跑测试和 lint", "replaces": [["id": kept[1].id.shortID, "text": kept[1].text]]] as [String: Any]
      #expect(try await server.refused("memory", own).contains("不在他的原话里"))
      #expect(try await server.call("memory", ["action": "forget", "id": kept[0].id.shortID, "text": kept[0].text]).contains("忘掉了「他早上九点到」"))
      #expect(try await store.cueMemory().map(\.text) == ["推送前先跑测试和 lint"])
    }
  }

  @Test func Cue自己醒来时_定时能定能撤_记忆忘不掉() async throws {
    let sandbox = try Fixture()
    let store = sandbox.store
    let task = try await store.createTask("整理周报")
    try await store.noteCueLine("回复要短", source: .you)
    try await Server.run(library: sandbox.directory) { server in
      #expect(try await server.call("memory", ["action": "schedules"]) == "没有定时。")
      try await server.call("memory", ["action": "remind", "text": "提醒他交周报", "at": Self.tomorrow(hour: 9), "repeat": "FREQ=DAILY", "task": task.id.uuidString])
      try await server.call("memory", ["action": "remind", "text": "续费域名", "at": Self.tomorrow(hour: 18)])
      let lines = try await server.call("memory", ["action": "schedules"]).split(separator: "\n").map(String.init)
      #expect(lines.count == 2)
      #expect(lines[0].hasPrefix("- 提醒他交周报（") && lines[0].contains("每天 9:00") && lines[0].contains("挂在「整理周报」（\(task.id.shortID)）"))
      #expect(lines[1].hasPrefix("- 续费域名（") && lines[1].contains("18:00") && lines[1].contains("一次"))

      // 同一句、同一刻的两条，撤哪条就是哪条
      try await server.call("memory", ["action": "remind", "text": "续费域名", "at": Self.tomorrow(hour: 18), "repeat": "FREQ=DAILY"])
      let twins = try await store.cueScheduleLines().filter { $0.text == "续费域名" }
      let daily = try #require(twins.first { $0.repeats != nil }), once = try #require(twins.first { $0.repeats == nil })
      try await server.call("memory", ["action": "forget", "id": daily.id.shortID, "text": daily.text])
      #expect(try await store.cueScheduleLines().map(\.id).contains(once.id))
      #expect(try await server.refused("memory", ["action": "forget", "id": daily.id.shortID, "text": daily.text]).contains("什么都没动"))
      try await server.call("memory", ["action": "forget", "id": once.id.shortID, "text": once.text])
      #expect(try await store.cueScheduleLines().map(\.text) == ["提醒他交周报"])

      let memory = try #require(try await store.cueMemory().first)
      #expect(try await server.refused("memory", ["action": "forget", "id": memory.id.shortID, "text": memory.text]).contains("记忆没动"))
      #expect(try await store.cueMemory().map(\.text) == ["回复要短"])
    }
  }

  static func tomorrow(hour: Int) -> String {
    let day = Calendar.current.date(byAdding: .day, value: 1, to: .now)!
    let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.string(from: date)
  }
}
#endif
