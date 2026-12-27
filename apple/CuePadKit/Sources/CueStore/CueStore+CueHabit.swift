import Foundation

extension CueStore {
  /// 他反复交代的一条做法记成重点，换掉说同一件事的旧重点，并告诉他，一次写完。一字不差已经记着的那条也换掉，不留两条。
  public func keepHabit(_ rule: String, replacing old: [UUID], telling text: String) throws {
    try write {
      try supersede(old)
      try forget(db.query("SELECT id FROM cueLines WHERE text = ? AND \(Self.kept)", [rule]) { $0.uuid(0) })
      _ = try insertLine(rule, source: .you, pinned: true)
      _ = try putCueMessage(.cue, text: text)
    }
  }
}
