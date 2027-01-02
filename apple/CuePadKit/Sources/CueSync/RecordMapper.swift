import CloudKit
import CueStore
import Foundation

enum RecordMapper {
  static let fileKey = "file"

  /// 已下线的类型：iCloud 里还留着旧记录，整份重拉时照样送来。字段声明在 `CloudKitSchema.retiredTypes`
  static let retired = ["cueRead", "tags", "cardTags", "probes", "tasks"]

  static func table(named recordType: String) -> Table? {
    Table(rawValue: recordType).flatMap { Table.synced.contains($0) ? $0 : nil }
  }

  /// `base` 是上次从服务器拿到的记录（带系统字段），在它上面改字段才能通过服务器的版本校验；没有则新建。上传是整条，
  /// 只有 `unpulled`（本机还没拉到的列）里为空的不发：发了就是把服务器上的值清掉。
  static func record(from row: SyncRow, zoneID: CKRecordZone.ID, base: CKRecord? = nil, unpulled: Set<String> = []) -> CKRecord {
    let record = base ?? CKRecord(
      recordType: row.table.rawValue, recordID: CKRecord.ID(recordName: row.id, zoneID: zoneID))
    for field in row.table.syncedFields where field.name != "id" {
      let column = field.name, value = row.fields[column] ?? .null
      if value == .null, unpulled.contains(column) { continue }
      if field.storage == .encrypted {
        switch value {
        case .text(let text): record.encryptedValues[column] = text
        case .int(let number): record.encryptedValues[column] = number
        case .blob(let data): record.encryptedValues[column] = data
        case .null: record.encryptedValues[column] = nil
        }
      } else {
        switch value {
        case .text(let text): record[column] = text as NSString
        case .int(let number): record[column] = number as NSNumber
        case .blob(let data): record[column] = data as NSData
        case .null: record[column] = nil
        }
      }
    }
    return record
  }

  static func row(from record: CKRecord) -> SyncRow? {
    guard let table = table(named: record.recordType) else { return nil }
    var fields: [String: SQLValue] = ["id": .text(record.recordID.recordName)]
    for field in table.syncedFields where field.name != "id" {
      let raw: Any? = field.storage == .encrypted ? record.encryptedValues[field.name] : record[field.name]
      switch raw {
      case var text as String:
        // CloudKit 给的是 NSString 桥接来的，内存不连着，之后每比一次、写一次都要转：在这里转一次
        text.makeContiguousUTF8()
        fields[field.name] = .text(text)
      case let number as NSNumber: fields[field.name] = .int(number.int64Value)
      case let data as Data: fields[field.name] = .blob(data)
      default: fields[field.name] = .null
      }
    }
    return SyncRow(table: table, fields: fields)
  }

  static func encodeSystemFields(_ record: CKRecord) -> Data {
    let coder = NSKeyedArchiver(requiringSecureCoding: true)
    record.encodeSystemFields(with: coder)
    coder.finishEncoding()
    return coder.encodedData
  }

  static func decodeSystemFields(_ data: Data) -> CKRecord? {
    guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
    coder.requiresSecureCoding = true
    defer { coder.finishDecoding() }
    return CKRecord(coder: coder)
  }
}
