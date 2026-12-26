import Foundation

extension CueStore {
  /// 本机动了手（加一步、挪、删、恢复）之后的修整。手上那一步有自己的会话的，任务原来那条自成一件事，由动手的这台在同一次写入里记。
  func settle(around tasks: [UUID]) throws {
    guard !tasks.isEmpty else { return }
    let repairs = try CardLinks(db, around: tasks).repairs(touching: Set(tasks))
    for (task, home) in repairs.handoffs {
      if let parent = try find(Card.self, task), let step = try find(Card.self, home), step.piSessionID != parent.piSessionID,
        try hasSessionOfItsOwn(step) { try detachSession(from: parent) }
    }
    try apply(repairs)
  }

  /// 修整本身，哪台做都是同一个结果。收同步时只做它、不记会话离开：那是别的设备做过的事又走了一遍，这里不知道它发生在几时。
  /// 任务有了子任务，会话接着做手上那一步；那一步有自己的会话的，不抢它的。
  func apply(_ repairs: CardLinks.Repairs) throws {
    let now = stamp
    for (id, link) in repairs.links.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
      try db.run(
        "UPDATE cards SET parentID = ?, projectID = ?, modifiedAt = ? WHERE id = ?", [link.parent, link.project, now, id])
    }
    for (task, home) in repairs.handoffs {
      guard let parent = try find(Card.self, task), let session = parent.piSessionID, let step = try find(Card.self, home) else { continue }
      if try !hasSessionOfItsOwn(step) {
        try db.run(
          "UPDATE cards SET piSessionID = ?, sessionBindingRevision = ?, startedAt = COALESCE(startedAt, ?), modifiedAt = ? WHERE id = ?",
          [session, parent.sessionBindingRevision?.stored, parent.startedAt, now, home])
      }
      try db.run("UPDATE cards SET piSessionID = NULL, modifiedAt = ? WHERE id = ?", [now, task])
    }
  }
}
