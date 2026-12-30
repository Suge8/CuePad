import CueText
import Foundation

extension CueStore {
  func reclaimFiles(candidates: () -> Set<String>, onFailure: (String, any Error) throws -> Void) throws -> Int {
    try write {
      var referenced: Set<String>?
      let scan = {
        if referenced == nil { referenced = try self.referencedAttachments() }
        return referenced!
      }
      return try removeFiles(candidates(), referenced: scan, onFailure: onFailure)
    }
  }

  private func removeFiles(_ candidates: Set<String>, referenced: () throws -> Set<String>, onFailure: (String, any Error) throws -> Void) throws -> Int {
    var removed = 0
    for key in candidates.sorted() where try !hasAttachment(key) {
      guard try !referenced().contains(key) else { continue }
      do {
        try files.remove(key)
        removed += 1
      } catch {
        try onFailure(key, error)
      }
    }
    return removed
  }

  /// 每天一次的清扫：没用上的文件，与发过、已经到期的附件（`AttachmentRetention`）。别的设备写的都到了再调：留多久可能刚在那边改长。
  /// 没人引的只收这台登记的（`registerAttachment`）；到期的不论谁登记都收，不然换掉的设备登记的那些没有谁会来清。
  /// 引用要扫全部正文：在写事务外扫，不占着写锁（别的进程，如命令行、分享扩展，这期间照写）；
  /// 写事务里只在扫完之后没有别的连接提交过（`data_version` 没变）时照它删，变了就在写事务里重扫一遍——
  /// 这期间别处新写的引用不会被当成没人引而删掉。本进程的写都排在这个 actor 上，扫与删之间插不进来。
  public func removeStrayFiles(drafts: [String]) throws -> Int {
    let drafted = Set(drafts.flatMap(CueFormat.attachmentKeys(in:)))
    var failed = try files.endFinishedRuns(keeping: drafted).map { "运行 \($0.run)：\($0.error)" }
    let version = try dataVersion()
    let scanned = try referencedAttachments(), expired = try expiredAttachments()
    let kept = files.heldKeys().union(drafted)
    let removed = try write {
      let referenced = try dataVersion() == version ? scanned : referencedAttachments()
      let recorded = try db.query("SELECT hash, format FROM attachments WHERE registeredHere = 1") { AttachmentKey.make(hash: $0.text(0), format: $0.text(1)) }
      for key in Set(recorded).subtracting(kept).subtracting(referenced) {
        guard let parts = AttachmentKey.parts(key) else { continue }
        try db.run("DELETE FROM attachments WHERE hash = ? AND format = ? AND registeredHere = 1", [parts.hash, parts.format])
      }
      for key in expired.subtracting(kept).subtracting(referenced) {
        guard let parts = AttachmentKey.parts(key) else { continue }
        try db.run("DELETE FROM attachments WHERE hash = ? AND format = ?", [parts.hash, parts.format])
      }
      return try removeFiles(files.unheldKeys(), referenced: { referenced }) { key, error in failed.append("附件 \(key)：\(error)") }
    }
    guard failed.isEmpty else { throw CueStoreError.strayFilesNotRemoved(removed: removed, failed: failed) }
    return removed
  }

  private func dataVersion() throws -> Int64? { try db.first("PRAGMA data_version") { $0.int(0) } }

  private func attachmentCutoff() throws -> Date { try attachmentRetention().cutoff(at: timing.now()) }

  /// 到期之前发过的；之后又发过的、别处还引着的，由 `referencedAttachments` 留下。
  private func expiredAttachments() throws -> Set<String> {
    Set(try db.query(
      """
      SELECT content FROM sendRecords WHERE instr(content, ?1) > 0 AND sentAt <= ?2
      UNION ALL SELECT text FROM cueMessages WHERE instr(text, ?1) > 0 AND createdAt <= ?2
      """, [CueFormat.scheme, attachmentCutoff()]) { $0.text(0) }.flatMap(CueFormat.referencedKeys(in:)))
  }

  /// 库里还引着的附件键，一遍读完各处原文求出（逐键各扫一遍全部正文时，上千个附件的老库启动要占住存储几秒）。
  /// 正文（卡片、发送记录、会话里他说的话、Cue 的对话）按 `CueFormat.scheme` + 键 + ")"，工具结果与待定工具按带引号的键，
  /// 开会话请求按它自己的规则，预览按记下的哈希与文件名。发送记录与 Cue 的对话一直留着，里面的附件到期（`AttachmentRetention`）就不算引着。
  func referencedAttachments() throws -> Set<String> {
    var keys = Set<String>()
    let texts = try db.query(
      """
      SELECT body FROM cards WHERE instr(body, ?1) > 0
      UNION ALL SELECT content FROM sendRecords WHERE instr(content, ?1) > 0 AND sentAt > ?2
      UNION ALL SELECT text FROM piMessages WHERE \(Self.userAttachments)
      UNION ALL SELECT text FROM cueMessages WHERE instr(text, ?1) > 0 AND createdAt > ?2
      """, [CueFormat.scheme, attachmentCutoff()]) { $0.text(0) }
    for text in texts { keys.formUnion(CueFormat.referencedKeys(in: text)) }
    let tools = try db.query(
      """
      SELECT tools FROM piMessages WHERE tools IS NOT NULL
      UNION ALL SELECT pendingTools FROM piSessionStates WHERE pendingTools IS NOT NULL
      """) { $0.text(0) }
    for json in tools { keys.formUnion(AttachmentKey.quoted(in: json)) }
    for request in try select(DeliveryRequest.self) { keys.formUnion(request.attachmentKeys) }
    keys.formUnion(try db.query("SELECT hash, name FROM previews WHERE hash != ''") { AttachmentKey.make(hash: $0.text(0), name: $0.text(1)) })
    return keys
  }
}
