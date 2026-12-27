#if os(macOS)
import CueStore
import Foundation
import Testing

extension MCPTests {
  @Test func aChangedRuleReplacesTheOldOneInsteadOfPilingUp() async throws {
    let sandbox = try Fixture()
    let store = sandbox.store
    try await Server.run(library: sandbox.directory) { server in
      try await server.call("memory", ["action": "note", "text": "推送前先跑测试", "pin": true, "his": true])
      try await server.call("memory", ["action": "note", "text": "周会在周一"])
      let before = try await store.recentCueMemory()
      let old = try #require(before.first { $0.text == "推送前先跑测试" })
      let meeting = try #require(before.first { $0.text == "周会在周一" })
      let reply = try await server.call("memory", ["action": "note", "text": "推送前先跑测试和 lint", "his": true, "replaces": [old.id.uuidString]])
      let replacement = try #require(try await store.recentCueMemory().first { $0.text == "推送前先跑测试和 lint" })
      #expect(reply.contains(replacement.id.uuidString.lowercased()) && reply.contains("重点") && reply.contains(old.id.uuidString.lowercased()))

      let kept = try await store.recentCueMemory()
      #expect(kept.map(\.text).sorted() == ["周会在周一", "推送前先跑测试和 lint"])
      #expect(kept.first { $0.text == "推送前先跑测试和 lint" }?.pinned == true)
      #expect(kept.first { $0.text == "推送前先跑测试和 lint" }?.source == .known(.you))

      try await server.call("memory", ["action": "remind", "text": "看周报", "at": Self.tomorrow(hour: 9)])
      let reminder = try #require(try await store.cueScheduleLines().first)
      #expect(try await server.refused("memory", ["action": "note", "text": "看月报", "replaces": [reminder.id.uuidString, meeting.id.uuidString]]).contains("定时"))
      #expect(try await store.cueScheduleLines().map(\.text) == ["看周报"])
      #expect(try await store.cueMemoryCount() == 2)
    }
  }

  /// 忘掉的（手动忘掉、到点做完、换掉的旧说法）再多，也不冒出来、不挤掉没忘掉的
  @Test func whatIsForgottenNeverComesBack() async throws {
    let sandbox = try Fixture()
    let store = sandbox.store
    let old = try await store.noteCueLine("周五交周报", source: .you)
    let kept = try await store.noteCueLine("周四交周报", source: .you, replacing: [old.id])
    for _ in 1...20 { try await store.forgetCueLine(store.noteCueLine("交周报", source: .cue, remindAt: .now).id) }
    try await Server.run(library: sandbox.directory) { server in
      let found = try await server.call("memory", ["action": "recall", "query": "交周报"]).split(separator: "\n")
      #expect(found.count == 1 && found[0].hasPrefix(kept.id.uuidString.lowercased()) && found[0].hasSuffix("周四交周报"), "\(found)")
    }
  }

  @Test func cueListsAllItsSchedules() async throws {
    let sandbox = try Fixture()
    let store = sandbox.store
    let task = try await store.createTask("整理周报")
    try await Server.run(library: sandbox.directory) { server in
      #expect(try await server.call("memory", ["action": "schedules"]) == "没有定时。")
      try await server.call("memory", ["action": "note", "text": "回复要短"])
      try await server.call("memory", ["action": "remind", "text": "提醒他交周报", "at": Self.tomorrow(hour: 9), "repeat": "FREQ=DAILY", "task": task.id.uuidString])
      try await server.call("memory", ["action": "remind", "text": "续费域名", "at": Self.tomorrow(hour: 18)])

      let reminders = try await store.cueScheduleLines()
      let lines = try await server.call("memory", ["action": "schedules"]).split(separator: "\n").map(String.init)
      #expect(lines.count == 2)
      #expect(lines[0].hasPrefix("\(reminders[0].id.uuidString.lowercased()) 提醒他交周报") && lines[0].contains("9:00") && lines[0].contains("每天 9:00"))
      #expect(lines[0].contains("挂在「整理周报」（\(task.id.shortID)）"))
      #expect(lines[1].hasPrefix("\(reminders[1].id.uuidString.lowercased()) 续费域名") && lines[1].contains("18:00") && lines[1].contains("一次"))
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
