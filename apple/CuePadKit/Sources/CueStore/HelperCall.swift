import CueText
import Foundation

/// 一次叫人：谁、要它做什么、做到哪、答了什么。
public struct HelperCall: Identifiable, Equatable, Sendable {
  public enum Stage: String, Sendable {
    /// 还没交到它手上
    case sending
    case notDelivered
    case working
    /// 停下了，收尾的那条消息还没读进对话：回答说不定，稍后再读
    case answerPending
    /// 停下来问他（`detail` 是问题）
    case waitingForUser
    case answered
    /// 收尾了，一句回答也没有
    case noAnswer
    /// 出错了（`detail` 是原因）
    case failed
    case interrupted
    case ended
  }

  /// 叫它的那句话的投送编号
  public var id: UUID
  /// 他点名的那句话的投送编号
  public var ticket: UUID
  public var agent: AgentKind
  /// 还没开出来时没有
  public var session: SessionState?
  public var asked: String
  public var at: Date
  public var endedAt: Date?
  public var stage = Stage.working
  public var reply = ""
  public var detail: String?

  /// 还等得来更多的。停下来问他的不算：他什么时候答说不准。
  public var isUnderway: Bool { [.sending, .working, .answerPending].contains(stage) }
}

extension CueStore {
  /// 这条会话里叫过的每一次，先叫的在前。
  public func calls(by sessionID: String) throws -> [HelperCall] {
    let calls = try placedCalls(by: sessionID), helpers = Set(calls.compactMap(\.helper?.sessionID))
    let talks = Dictionary(uniqueKeysWithValues: try helpers.map { ($0, try chatMessages(of: $0)) })
    return calls.map { helperCall(of: $0, in: $0.helper.flatMap { talks[$0.sessionID] } ?? []) }
  }

  /// 等这一次了结，最多 `seconds` 秒；到时还没了结就交回此刻的。它停下来问的就是这位用户，他在 CuePad 里看得到、多半马上就答：接着等。
  public nonisolated func awaitCall(_ id: UUID, upTo seconds: Int) async throws -> HelperCall {
    try await withThrowingTaskGroup(of: HelperCall?.self) { group in
      group.addTask { [self] in
        for try await call in observe({ try $0.helperCall(id) }) where !call.isUnderway && call.stage != .waitingForUser { return call }
        return nil
      }
      group.addTask {
        try await Task.sleep(for: .seconds(seconds))
        return nil
      }
      defer { group.cancelAll() }
      if let over = try await group.next() ?? nil { return over }
      return try await helperCall(id)
    }
  }

  private func helperCall(_ id: UUID) throws -> HelperCall {
    guard let call = try placedCall(id) else { throw CueStoreError.notFound }
    return helperCall(of: call, in: try call.helper.map { try chatMessages(of: $0.sessionID) } ?? [])
  }

  /// 这一次此刻做到哪、答了什么：了结了的只看记下的那一停，回答从帮手的对话（`messages`）里读。
  private func helperCall(of call: PlacedCall, in messages: [ChatMessage]) -> HelperCall {
    let helper = call.helper
    var shown = HelperCall(
      id: call.id, ticket: call.origin.ticket, agent: call.agent, session: helper, asked: call.text, at: call.at, endedAt: call.origin.stop?.since)
    let stop: CallStop
    switch call.phase {
    case .waiting: shown.stage = .sending; return shown
    case .missed: (shown.stage, shown.detail) = (.notDelivered, call.request?.failure ?? call.request?.reason?.text); return shown
    case .running:
      if helper?.state == .known(.waitingForUser) { (shown.stage, shown.detail) = (.waitingForUser, helper?.question?.text ?? helper?.detail) }
      return shown
    case .over(let last): stop = last
    }
    // 帮手还停在那一停：之后没再开过轮，它这一段说的都算
    let resting = helper?.stateSince.stored == stop.since.stored, opener = stop.by ?? call.id
    let landed = messages.filter { [call.id, opener].contains($0.deliveryID) }
    let from = landed.first { $0.deliveryID == opener }
    let turn = from.map { turn(from: $0, until: resting ? .distantFuture : stop.since, in: messages) } ?? []
    let said = turn.filter { $0.role == .known(.pi) }.map { CueFormat.plainText($0.text) }
    shown.reply = said.joined(separator: "\n\n")
    // 歇下由 Agent 报、对话由 Mac 读会话文件写，两路先后不定：最后开轮的那句与它那一轮的收尾都读进来了才算答完
    let closed = (helper?.answeredAt ?? .distantPast) >= max(stop.turn ?? .distantPast, from?.at ?? .distantPast)
    switch stop.state {
    case .settled where !closed || (from == nil && !landed.isEmpty): shown.stage = .answerPending
    // 帮手的对话不在这台（还没同步到，或太久清掉了）：会话那一行带着它最后一轮的回答
    case .settled where from == nil: (shown.stage, shown.reply) = (.answered, resting ? helper?.lastReply ?? "" : "")
    case .settled: shown.stage = turn.contains(where: \.cutsTurn) ? .interrupted : said.isEmpty ? .noAnswer : .answered
    case .error: (shown.stage, shown.detail) = (.failed, resting ? helper?.detail : nil)
    case .ended: shown.stage = .ended
    default: shown.stage = .interrupted
    }
    return shown
  }

  /// 开轮的那句（`opener`）之后、下一句他的话之前说的；`end` 之后 Agent 自己又开的轮（后台的活做完、被叫醒）不算。
  private func turn(from opener: ChatMessage, until end: Date, in messages: [ChatMessage]) -> [ChatMessage] {
    messages.filter { $0.seq > opener.seq }.prefix { !$0.isYours }.filter { ($0.roundStartedAt ?? $0.at) <= end }
  }
}
