import CueText
import Foundation

extension CueStore {
  func reclaimFiles(candidates: () -> Set<String>, onFailure: (String, any Error) throws -> Void) throws -> Int {
    try write {
      var removed = 0
      var referenced: Set<String>?
      for key in candidates().sorted() where try !hasAttachment(key) {
        if referenced == nil { referenced = try referencedAttachments() }
        guard referenced?.contains(key) == false else { continue }
        do {
          try files.remove(key)
          removed += 1
        } catch {
          try onFailure(key, error)
        }
      }
      return removed
    }
  }

  public func removeStrayFiles(drafts: [String]) throws -> Int {
    let drafted = Set(drafts.flatMap(CueFormat.attachmentKeys(in:)))
    var failed = try files.endFinishedRuns(keeping: drafted).map { "运行 \($0.run)：\($0.error)" }
    let kept = files.heldKeys().union(drafted)
    try write {
      let recorded = try db.query("SELECT hash, format FROM attachments WHERE registeredHere = 1") { AttachmentKey.make(hash: $0.text(0), format: $0.text(1)) }
      let referenced = try referencedAttachments()
      for key in Set(recorded).subtracting(kept).subtracting(referenced) {
        guard let parts = AttachmentKey.parts(key) else { continue }
        try db.run("DELETE FROM attachments WHERE hash = ? AND format = ? AND registeredHere = 1", [parts.hash, parts.format])
      }
    }
    let removed = try reclaimFiles(candidates: files.unheldKeys) { key, error in failed.append("附件 \(key)：\(error)") }
    guard failed.isEmpty else { throw CueStoreError.strayFilesNotRemoved(removed: removed, failed: failed) }
    return removed
  }

  /// 库里还引着的附件键，一遍读完各处原文求出（逐键各扫一遍全部正文时，上千个附件的老库启动要占住存储几秒）。
  /// 正文（卡片、发送记录、会话里他说的话、Cue 的对话）按 `CueFormat.reference(key:)`，工具结果与待定工具按带引号的键，
  /// 开会话请求按它自己的规则，预览按记下的哈希与文件名。
  func referencedAttachments() throws -> Set<String> {
    var keys = Set<String>()
    let texts = try db.query(
      """
      SELECT body FROM cards WHERE instr(body, ?1) > 0
      UNION ALL SELECT content FROM sendRecords WHERE instr(content, ?1) > 0
      UNION ALL SELECT text FROM piMessages WHERE \(Self.userAttachments)
      UNION ALL SELECT text FROM cueMessages WHERE instr(text, ?1) > 0
      """, [CueFormat.scheme]) { $0.text(0) }
    for text in texts { keys.formUnion(CueFormat.referencedKeys(in: text)) }
    let tools = try db.query(
      """
      SELECT tools FROM piMessages WHERE tools IS NOT NULL
      UNION ALL SELECT pendingTools FROM piSessionStates WHERE pendingTools IS NOT NULL
      """) { $0.text(0) }
    for json in tools { keys.formUnion(AttachmentKey.quoted(in: json)) }
    for request in try select(DeliveryRequest.self) { keys.formUnion(request.attachmentKeys) }
    keys.formUnion(try db.query("SELECT hash, name FROM previews") { AttachmentKey.make(hash: $0.text(0), name: $0.text(1)) })
    return keys
  }
}
