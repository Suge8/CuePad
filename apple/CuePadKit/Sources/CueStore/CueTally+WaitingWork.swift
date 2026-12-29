import Foundation

extension CueTally {
  /// 等你的一件：一件顶层任务里在问你、停下来留给你的会话合成一件（几步都在等也是一件）。
  /// 会话条与看板的等你卡一件一张；灵动岛、锁屏卡与小组件一件一行；
  /// 写在它们旁边的"等你"个数（会话条的分组、看板的列头、手机底栏的角标、Cue 的页头、岛与小组件）数件数。
  /// Cue 逐条的提醒按会话走（`waiting`、`replies`），不读这里。
  public struct WaitingWork: Identifiable, Equatable, Sendable {
    /// 顶层任务
    public let id: UUID
    /// 最先等你的那一条会话的名字：标题是这件任务的
    public let name: TaskName
    /// 在问你的，先等的在前
    public fileprivate(set) var asking: [SessionState] = []
    /// 停下来留给你的
    public fileprivate(set) var replies: [SessionState] = []
    /// 他先放着：排在最后，不催他（不算进件数，不上灵动岛、小组件与角标）
    public fileprivate(set) var later = false

    public var sessions: [SessionState] { asking + replies }
  }

  /// 按最先等你的那一条排：在问你的按等起的时刻，其后是留给你的。活着的会话都有任务；任务卡还没同步到的那一会儿不列（同看板）。
  public var waitingWorks: [WaitingWork] {
    var works: [WaitingWork] = []
    func add(_ session: SessionState, _ name: TaskName, task: UUID?, asks: Bool) {
      guard let task else { return }
      let index = works.firstIndex { $0.id == task } ?? works.endIndex
      if index == works.endIndex { works.append(WaitingWork(id: task, name: name)) }
      if asks { works[index].asking.append(session) } else { works[index].replies.append(session) }
    }
    for wait in waiting { add(wait.session, wait.name, task: wait.task, asks: true) }
    for reply in replies { add(reply.session, reply.name, task: reply.task, asks: false) }
    for index in works.indices {
      works[index].later = laters[works[index].id].map { until in works[index].sessions.allSatisfy { $0.waitsSince <= until } } ?? false
    }
    return works.filter { !$0.later } + works.filter(\.later)
  }
}
