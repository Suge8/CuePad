import CloudKit
import CueStore
import Foundation
import Testing

@testable import CueSync

/// Mac 上点开（别的设备要来）的步骤详情，跟着哪条记录、上传多少次。
@Suite struct OpenedStepTests {
  let clock = ManualTiming()

  /// 一台 Mac 开着会话 s1 的一轮，每次推送都推到这朵云
  private struct Walk {
    let mac: Rig
    let cloud = SimulatedCloud()

    /// 推一遍本机的改动，交回这一遍上传了多少字节（各条记录改过的字段的值）
    func push() async throws -> Int {
      var bytes = 0
      for lane in Lane.allCases {
        let batch = try await mac.coordinator.nextBatch(lane, limit: .max)
        guard !batch.isEmpty else { continue }
        bytes += batch.saves.map(Self.bytes).reduce(0, +)
        _ = await mac.coordinator.sent(await cloud.upload(saving: batch.saves, deleting: batch.deletes), for: batch)
      }
      return bytes
    }

    private static func bytes(_ record: CKRecord) -> Int {
      record.changedKeys().map { key in
        (record.encryptedValues[key] as String?)?.utf8.count ?? (record[key] as? String)?.utf8.count ?? 8
      }.reduce(0, +)
    }

    func running(_ steps: Int) async throws {
      let items = (0..<steps).map { index in
        var item = ChatMessage.Tools.Item(kind: .command, target: "cat log-\(index).txt")
        item.calls = ["c\(index)"]
        return item
      }
      try await mac.store.writeTranscript(
        SessionTranscript(sessionID: "s1", messages: [], recap: Recap(pendingPrompt: "把日志都打出来", pendingTools: ChatMessage.Tools(steps: steps, items: items))))
    }
  }

  /// 手机要会话 s1 在跑的那几次调用的详情：请求发给它看到的会话所在的那台 Mac（`seen` 是手机还按旧数据看到的那台）
  private func asking(_ calls: [String], in store: CueStore, seen host: String? = nil) async throws -> DeliveryRequest.ID {
    var session = try #require(try await store.sessionState("s1"))
    if let host { session.hostID = host }
    return try await store.requestStep(calls: calls, in: session).id
  }

  /// 满的一份：40 行、8000 个中文字，约 24KB
  private func fullOutput(_ index: Int) -> String {
    (0..<40).map { _ in String(repeating: "第\(index % 10)份", count: 100) }.joined(separator: "\n")
  }

  /// 点开 `opening` 个满输出的步，再走 20 步，交回这 20 步一共上传的字节数
  private func walk(opening: Int) async throws -> Int {
    let walk = Walk(mac: try Rig())
    try await StateRecorder(store: walk.mac.store, hostID: "mac", timing: clock.timing).update(sessionID: "s1", state: .thinking, title: "会话")
    try await walk.running(10)
    for index in 0..<opening {
      let request = try await asking(["c\(index)"], in: walk.mac.store)
      _ = try await walk.mac.store.fillStep(.running(session: "s1", calls: ["c\(index)"]), calls: ["c\(index)"], with: ToolCallDetail(output: fullOutput(index)).fitted(), for: request)
    }
    _ = try await walk.push()
    var sent = 0
    for steps in 11...30 {
      try await walk.running(steps)
      sent += try await walk.push()
    }
    return sent
  }

  /// 详情只在取回的那一次随答复上传；这一轮后面每走一步，在跑的那条会话记录照旧只带经过，不带点开过的详情
  @Test func 点开十个满输出的步之后再走二十步_上传的字节与没点开时一样多() async throws {
    let quiet = try await walk(opening: 0)
    let opened = try await walk(opening: 10)
    #expect(opened == quiet, "没点开时这 20 步上传 \(quiet) 字节；点开 10 份之后 \(opened) 字节")
  }

  enum Stop: CaseIterable { case ended, interrupted, otherMac }

  /// Mac 本机记的点开详情只在这一轮落成回答时并过去：这一轮没落成、会话就停了（之后这台不再读到它的新记录），那一栏要跟着清掉
  @Test(arguments: Stop.allCases) func 这一轮没落成回答会话就停了_Mac本机记的点开详情清掉(_ stop: Stop) async throws {
    let link = Loopback(a: try Rig(), b: try Rig())
    let mac = StateRecorder(store: link.a.store, hostID: "mac", timing: clock.timing)
    try await mac.update(sessionID: "s1", state: .tool, title: "会话")
    try await Walk(mac: link.a).running(1)
    let request = try await asking(["c0"], in: link.a.store)
    _ = try await link.a.store.fillStep(.running(session: "s1", calls: ["c0"]), calls: ["c0"], with: ToolCallDetail(output: fullOutput(0)).fitted(), for: request)
    func opened() throws -> String? { try RawDB(link.a.fixture.url).rows("SELECT openedSteps FROM piSessionStates WHERE sessionID = 's1'").first?[0] }
    #expect(try opened() != "NULL", "前提：Mac 本机记下了点开的那份")

    switch stop {
    case .ended: try await mac.end(sessionID: "s1")
    case .interrupted: try await mac.exited(sessionID: "s1", spoke: true)
    case .otherMac:
      try await StateRecorder(store: link.b.store, hostID: "mac2", timing: clock.timing).update(sessionID: "s1", state: .thinking, title: "会话")
      try await link.deliver(from: link.b, to: link.a)
    }
    #expect(try opened() == "NULL")
  }

  /// 已结束、最后一轮没落成回答的会话：那一轮在手机上照样摆着、照样能点开，Mac 照样取；状态与所在的 Mac 都不再变，记下的就没人清
  @Test func 已结束的会话上点开没落成的那一轮里的一步_本机那一栏不留东西() async throws {
    let walk = Walk(mac: try Rig())
    let recorder = StateRecorder(store: walk.mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .tool, title: "会话")
    try await walk.running(1)
    try await recorder.end(sessionID: "s1")
    let request = try await asking(["c0"], in: walk.mac.store)
    #expect(try await walk.mac.store.fillStep(.running(session: "s1", calls: ["c0"]), calls: ["c0"], with: ToolCallDetail(output: "输出"), for: request) == .written)
    #expect(try RawDB(walk.mac.fixture.url).rows("SELECT openedSteps FROM piSessionStates WHERE sessionID = 's1'").first?[0] == "NULL")
  }

  /// 手机按旧数据把请求发给会话原来那台 Mac：照样取、照样答复，但不记进那台的本机那一栏（触发器认不出哪台是本机，记下的没人清）；
  /// 会话就在办请求的这台时照样记
  @Test func 会话已不在这台Mac上_点开在跑的一步照样答复_本机那一栏不记() async throws {
    let walk = Walk(mac: try Rig())
    try await StateRecorder(store: walk.mac.store, hostID: "mac2", timing: clock.timing).update(sessionID: "s1", state: .tool, title: "会话")
    try await walk.running(1)
    func opened() throws -> String? { try RawDB(walk.mac.fixture.url).rows("SELECT openedSteps FROM piSessionStates WHERE sessionID = 's1'").first?[0] }
    let stale = try await asking(["c0"], in: walk.mac.store, seen: "mac")
    #expect(try await walk.mac.store.fillStep(.running(session: "s1", calls: ["c0"]), calls: ["c0"], with: ToolCallDetail(output: "输出"), for: stale) == .written)
    #expect(try opened() == "NULL", "会话在 mac2 上，mac 不记")
    let current = try await asking(["c0"], in: walk.mac.store)
    #expect(try await walk.mac.store.fillStep(.running(session: "s1", calls: ["c0"]), calls: ["c0"], with: ToolCallDetail(output: "输出"), for: current) == .written)
    #expect(try opened() != "NULL", "会话就在办请求的这台上，照样记")
  }

  /// 一个字符可以带任意多个组合符：按字符数截，这样的一份自己就过 1MB
  @Test func 一份详情自己就很大时_回答那条记录带的详情仍不超过预算() async throws {
    let walk = Walk(mac: try Rig())
    var item = ChatMessage.Tools.Item(kind: .command, target: "cat accents.txt")
    item.calls = ["c0"]
    let answer = ChatMessage(
      sessionID: "s1", entryID: "a1", seq: 1, role: .pi, text: "打出来了", at: Date(timeIntervalSince1970: 1_000),
      tools: ChatMessage.Tools(steps: 1, items: [item]))
    try await StateRecorder(store: walk.mac.store, hostID: "mac", timing: clock.timing).update(sessionID: "s1", state: .settled, title: "会话")
    try await walk.mac.store.writeTranscript(SessionTranscript(sessionID: "s1", messages: [answer], recap: Recap()))
    let heavy = String(repeating: "a" + String(repeating: "\u{0301}", count: 60), count: 8_000)
    let detail = ToolCallDetail(command: heavy, diff: heavy, output: heavy).fitted()
    let request = try await walk.mac.store.requestStep(0, of: answer.id, in: try #require(try await walk.mac.store.sessionState("s1"))).id
    #expect(try await walk.mac.store.fillStep(.answered(message: answer.id, item: 0), calls: ["c0"], with: detail, for: request) == .written)
    _ = try await walk.push()
    let record = try #require(try await walk.cloud.records([walk.mac.recordID(answer.id)]).first)
    let tools = try #require(record.encryptedValues["tools"] as String?)
    #expect(tools.utf8.count <= ChatMessage.Tools.detailBudget, "云上那条回答的经过 \(tools.utf8.count) 字节")
    #expect(tools.contains("\u{0301}"), "截短了，没整份丢掉")
  }
}
