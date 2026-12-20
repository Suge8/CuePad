import Foundation

public struct CueStepOutcome: Equatable, Sendable {
  public var leaf: Card
  public var session: SessionState?
  public var reply: ChatMessage?
  public var previews: [PreviewItem]
}

extension CueStore {
  /// 每一步的会话为这一步留下的。同一会话做的几步按完成时刻分段：一段从它做完的上一步起，到这一步完成为止（没做完的到现在）。
  /// 回答：做完的步骤取完成那刻及以前它最后一条（一起做完的几步共用同一条）；没做完的只取这一段里的，上一步的收尾回答不算这一步的进展。
  /// 发给用户的文件（这件任务的 `deliverables`）按段归，每份只落在一步。
  public func cueStepOutcomes(of task: UUID) throws -> (detail: CueTaskDetail, steps: [CueStepOutcome]) {
    let detail = try cueTaskDetail(task, rounds: 0)
    let delivered = try deliverables(of: detail.task.id)
    let steps = try detail.leaves.map { leaf in
      guard let session = leaf.session?.session else { return CueStepOutcome(leaf: leaf.leaf, previews: []) }
      let end = leaf.leaf.completedAt ?? .distantFuture
      let begin = detail.leaves.compactMap { other -> Date? in
        guard other.session?.session.sessionID == session.sessionID, let done = other.leaf.completedAt, done < end else { return nil }
        return done
      }.max() ?? .distantPast
      let after = leaf.leaf.completedAt == nil ? begin : .distantPast
      let reply = try select(
        ChatMessage.self, where: "sessionID = ? AND role = '\(ChatRole.pi.rawValue)' AND at > ? AND at <= ?", [session.sessionID, after, end],
        orderBy: "seq DESC, id DESC", limit: 1
      ).first
      return CueStepOutcome(
        leaf: leaf.leaf, session: session, reply: reply,
        previews: delivered.filter { $0.sessionID == session.sessionID && $0.createdAt > begin && $0.createdAt <= end })
    }
    return (detail, steps)
  }
}
