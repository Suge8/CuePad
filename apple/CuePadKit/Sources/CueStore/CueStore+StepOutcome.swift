import Foundation

public struct CueStepOutcome: Equatable, Sendable {
  public var leaf: Card
  public var session: SessionState?
  public var reply: ChatMessage?
  public var previews: [PreviewItem]
}

extension CueStore {
  /// 每一步的会话为这一步留下的。回答：做完的步骤取完成那刻及以前它最后一条回答，没做完的取最新一条；一条会话一起做完的几步共用同一条。
  /// 发给用户的文件（这件任务的 `deliverables`）每份只归一步：同一会话做的几步按完成时刻分段，一份落在发出之后最早完成的那步，没做完的那步收剩下的。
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
      let reply = try select(
        ChatMessage.self, where: "sessionID = ? AND role = '\(ChatRole.pi.rawValue)' AND at <= ?", [session.sessionID, end],
        orderBy: "seq DESC, id DESC", limit: 1
      ).first
      return CueStepOutcome(
        leaf: leaf.leaf, session: session, reply: reply,
        previews: delivered.filter { $0.sessionID == session.sessionID && $0.createdAt > begin && $0.createdAt <= end })
    }
    return (detail, steps)
  }
}
