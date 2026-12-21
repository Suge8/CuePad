import CueText
import Foundation

extension CueStore {
  public func wantsSuggestedName(_ sessionID: String) throws -> Bool {
    guard try latestRenames(to: [sessionID]).isEmpty else { return false }
    return try !tasks(boundTo: sessionID).contains { $0.task.piSessionID == sessionID && !$0.task.heading.isEmpty }
  }

  /// 宿主对齐会话标题时它该叫的名字：它那件事（顶层任务）的名字。只在三个时机问，都在宿主的 Mac 上直接改：接上或恢复它的进程时、
  /// 把一句话交给它之前（一轮开始）、一轮停下时（记下停下、发通知之前：这一轮中途才到的改名，通知里已是新名字）；
  /// 任务改名本身不触发，Agent 那边的标题到下一次才跟上（界面上的名字本来就取任务名）。
  /// 不是这台的会话、正要休眠、这家不能改名（`AgentCapabilities.rename`）、事没起名时为 nil。
  public func alignedTitle(of sessionID: String) throws -> String? {
    guard let host, let session = try sessionState(sessionID), session.hostID == host, session.capabilities.contains(.rename),
      try !ending(sessionID), let owner = try sessionOwners([sessionID])[sessionID] else { return nil }
    let title = CueSummary.plainTitle(of: owner.task.body)
    return title.isEmpty ? nil : CueName.clipped(title)
  }
}
