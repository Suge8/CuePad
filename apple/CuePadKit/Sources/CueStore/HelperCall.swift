import CueText
import Foundation

/// 一次叫人：谁、要它做什么、做到哪、答了什么。
public struct HelperCall: Identifiable, Equatable, Sendable {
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
  public var answer: AskReply
}

extension CueStore {
  /// 这条会话里叫过的每一次，先叫的在前。
  public func calls(by sessionID: String) throws -> [HelperCall] {
    let calls = try placedCalls(by: sessionID), helpers = Set(calls.compactMap(\.helper?.sessionID))
    let talks = Dictionary(uniqueKeysWithValues: try helpers.map { ($0, try chatMessages(of: $0)) })
    return calls.map { call in
      HelperCall(
        id: call.id, ticket: call.origin.ticket, agent: call.agent, session: call.helper, asked: call.text, at: call.at, endedAt: call.origin.stop?.since,
        answer: answer(to: call, in: call.helper.flatMap { talks[$0.sessionID] } ?? []))
    }
  }

  /// 等这一次了结，最多 `seconds` 秒；到时还没了结就交回此刻的。它停下来问的就是这位用户，他在 CuePad 里看得到、多半马上就答：接着等。
  public nonisolated func awaitCall(_ id: UUID, upTo seconds: Int) async throws -> AskReply {
    if let answer = try await first(within: seconds, { try $0.callAnswer(id) }, where: { $0.isSettled && $0.stage != .waitingForUser }) { return answer }
    return try await callAnswer(id)
  }

  private func callAnswer(_ id: UUID) throws -> AskReply {
    guard let call = try placedCall(id) else { throw CueStoreError.notFound }
    var answer = answer(to: call, in: try call.helper.map { try chatMessages(of: $0.sessionID) } ?? [])
    if let helper = call.helper { answer.name = try shownName(of: helper) }
    return answer
  }

  /// 这一次此刻做到哪、答了什么：了结了的只看记下的那一停，回答从帮手的对话（`messages`）里读。
  private func answer(to call: PlacedCall, in messages: [ChatMessage]) -> AskReply {
    let helper = call.helper
    var answer = AskReply(request: call.id, session: helper?.sessionID ?? "", name: call.agent.name, stage: .working, reply: "")
    let stop: CallStop
    switch call.phase {
    case .waiting: answer.stage = .sending; return answer
    case .missed: (answer.stage, answer.detail) = (.notDelivered, call.request?.failure ?? call.request?.reason?.text); return answer
    case .running:
      if helper?.state == .known(.waitingForUser) { (answer.stage, answer.detail) = (.waitingForUser, helper?.question?.text ?? helper?.detail) }
      return answer
    case .over(let last): stop = last
    }
    // 帮手还停在那一停：之后没再开过轮，它这一段说的都算
    let resting = helper?.stateSince.stored == stop.since.stored, opener = stop.by ?? call.id
    let landed = messages.filter { [call.id, opener].contains($0.deliveryID) }
    let from = landed.first { $0.deliveryID == opener }
    let turn = from.map { turn(from: $0, until: resting ? .distantFuture : stop.since, in: messages) } ?? []
    let said = turn.filter { $0.role == .known(.pi) }.map { CueFormat.plainText($0.text) }
    answer.reply = said.joined(separator: "\n\n")
    // 歇下由 Agent 报、对话由 Mac 读会话文件写，两路先后不定：最后开轮的那句与它那一轮的收尾都读进来了才算答完
    let closed = (helper?.answeredAt ?? .distantPast) >= max(stop.turn ?? .distantPast, from?.at ?? .distantPast)
    switch stop.state {
    case .settled where !closed || (from == nil && !landed.isEmpty): answer.stage = .answerPending
    // 帮手的对话不在这台（还没同步到，或太久清掉了）：会话那一行带着它最后一轮的回答
    case .settled where from == nil: (answer.stage, answer.reply) = (.answered, resting ? helper?.lastReply ?? "" : "")
    case .settled: answer.stage = turn.contains(where: \.cutsTurn) ? .interrupted : said.isEmpty ? .noAnswer : .answered
    case .error: (answer.stage, answer.detail) = (.failed, resting ? helper?.detail : nil)
    case .ended: answer.stage = .ended
    default: answer.stage = .interrupted
    }
    return answer
  }

  /// 开轮的那句（`opener`）之后、下一句他的话之前说的；`end` 之后 Agent 自己又开的轮（后台的活做完、被叫醒）不算。
  private func turn(from opener: ChatMessage, until end: Date, in messages: [ChatMessage]) -> [ChatMessage] {
    messages.filter { $0.seq > opener.seq }.prefix { !$0.isYours }.filter { ($0.roundStartedAt ?? $0.at) <= end }
  }
}
