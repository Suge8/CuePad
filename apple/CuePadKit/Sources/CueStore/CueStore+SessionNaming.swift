import CueText
import Foundation

/// 这条会话的标题该从哪来（`CueStore.titling`）。
public enum SessionTitling: Equatable, Sendable {
  /// 它那件事（顶层任务）有名字：对齐到它（`Bridge.alignTitle`），不自动起名。
  case task(String)
  /// 那件事还没起名、也没人请过改名：由 Agent 按第一句话起名（`SessionNamer`），不对齐。
  case suggested
}

extension CueStore {
  /// 这条会话该叫什么，只在这一处定，对齐标题与自动起名都问它、按条件互斥，不靠谁先跑完。宿主在三个时机对齐，都在它的 Mac 上直接改：
  /// 接上或恢复它的进程时、把一句话交给它之前（一轮开始）、一轮停下时（记下停下、发通知之前：这一轮中途才到的改名，通知里已是新名字）；
  /// 任务改名本身不触发，Agent 那边的标题到下一次才跟上（界面上的名字本来就取任务名）。
  /// 不是这台的会话、正要休眠、这家不能改名（`AgentCapabilities.rename`）时为 nil。
  public func titling(of sessionID: String) throws -> SessionTitling? {
    guard let host, let session = try sessionState(sessionID), session.hostID == host, session.capabilities.contains(.rename),
      try !ending(sessionID) else { return nil }
    let title = try sessionOwners([sessionID])[sessionID].map { CueSummary.plainTitle(of: $0.task.body) } ?? ""
    if !title.isEmpty { return .task(CueName.clipped(title)) }
    return try latestRenames(to: [sessionID]).isEmpty ? .suggested : nil
  }
}
