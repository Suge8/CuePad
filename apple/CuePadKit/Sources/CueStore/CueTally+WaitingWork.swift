import Foundation

extension CueTally {
  /// 等你的一件：一件顶层任务里在问你、停下来留给你的会话合成一件（几步都在等也是一件），没归任务的会话各是一件。
  /// 会话条与看板的等你卡一件一张；写在它们旁边的"等你"个数（会话条的分组、看板的列头、手机底栏的角标、Cue 的页头与小组件）数件数。
  /// Cue 逐条的提醒按会话走（`waiting`、`replies`），不读这里。
  public struct WaitingWork: Identifiable, Equatable, Sendable {
    public enum ID: Hashable, Sendable {
      case task(UUID)
      case session(String)

      public init(task: UUID?, session: String) {
        self = task.map(ID.task) ?? .session(session)
      }
    }

    public let id: ID
    /// 在问你的，先等的在前
    public fileprivate(set) var asking: [SessionState] = []
    /// 停下来留给你的
    public fileprivate(set) var replies: [SessionState] = []

    public var sessions: [SessionState] { asking + replies }
  }

  /// 按最先等你的那一条排：在问你的按等起的时刻，其后是留给你的。
  public var waitingWorks: [WaitingWork] {
    var works: [WaitingWork] = []
    func add(_ session: SessionState, task: UUID?, asks: Bool) {
      let id = WaitingWork.ID(task: task, session: session.sessionID)
      let index = works.firstIndex { $0.id == id } ?? works.endIndex
      if index == works.endIndex { works.append(WaitingWork(id: id)) }
      if asks { works[index].asking.append(session) } else { works[index].replies.append(session) }
    }
    for wait in waiting.sorted(by: { ($0.session.stateSince, $0.session.sessionID) < ($1.session.stateSince, $1.session.sessionID) }) {
      add(wait.session, task: wait.task, asks: true)
    }
    for reply in replies { add(reply.session, task: reply.task, asks: false) }
    return works
  }
}
