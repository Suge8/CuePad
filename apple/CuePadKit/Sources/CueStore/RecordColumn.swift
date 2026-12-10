import Foundation

/// 一张表的列，各表在自己的记录类型上声明一次（`Record.columns`）：建表语句、写入一条记录的值、读出一条记录、
/// 同步时进 CKRecord 的字段（名字同列名）与去向、同步字段集，都从这份声明推出。
///
/// 记录上带的列写键路径：SQL 类型与可空随属性的 Swift 类型（`ColumnValue`），写入时取它的值，读出时按它找列（`RecordRow`）。
/// 库自己维护、记录上不带的列（writeSeq、arrival 等）写 SQL 定义，读写它们的 SQL 在各自那处。
struct RecordColumn<R>: @unchecked Sendable {  // 键路径对象建好后不变，AnyKeyPath 只是没标 Sendable
  let name: String
  let storage: Field.Storage
  let definition: String
  fileprivate let path: AnyKeyPath?
  fileprivate let value: ((R) -> SQLValue)?
  /// 开库时核对声明用的一个读得出的值（`Record.checkDeclaration`）。
  fileprivate let sample: SQLValue

  static func plain<V: ColumnValue>(_ name: String, _ path: KeyPath<R, V>, nullable: Bool = false) -> Self {
    carried(name, .plain, path, nullable: nullable)
  }

  static func encrypted<V: ColumnValue>(_ name: String, _ path: KeyPath<R, V>, nullable: Bool = false) -> Self {
    carried(name, .encrypted, path, nullable: nullable)
  }

  static func local<V: ColumnValue>(_ name: String, _ path: KeyPath<R, V>, nullable: Bool = false) -> Self {
    carried(name, .local, path, nullable: nullable)
  }

  /// 主键 id：明文同步，CKRecord 的 recordName 就是它。
  static func id<V: ColumnValue>(_ path: KeyPath<R, V>, _ constraint: String = "PRIMARY KEY") -> Self {
    RecordColumn(
      name: "id", storage: .plain, definition: "\(V.sqlType) \(constraint) NOT NULL", path: path, value: { $0[keyPath: path].sqlValue },
      sample: V.sample)
  }

  /// 记录上不带、写它的 SQL 在别处的列；`storage` 不是 `.local` 的照样同步（读写同步行按列名，不经记录类型）。
  static func maintained(_ name: String, _ definition: String, _ storage: Field.Storage = .local) -> Self {
    RecordColumn(name: name, storage: storage, definition: definition, path: nil, value: nil, sample: .null)
  }

  /// `nullable`：属性不是可选型，库里这一列却可空（后加的列都可空）；读出时空值怎么办由读取处定（`RecordRow.optional`）。
  private static func carried<V: ColumnValue>(_ name: String, _ storage: Field.Storage, _ path: KeyPath<R, V>, nullable: Bool) -> Self {
    let null = V.nullable || nullable
    return RecordColumn(
      name: name, storage: storage, definition: V.sqlType + (null ? "" : " NOT NULL"), path: path, value: { $0[keyPath: path].sqlValue },
      sample: V.sample)
  }
}

/// 一个记录类型的全部列，按建表的次序。
struct RecordColumns<R>: @unchecked Sendable {
  /// 记录上带的列：读写一条记录时选出、写入的就是这几列，次序同 `all`。
  let names: [String]
  /// 全部的列，建表与同步用。
  let fields: [Field]
  private let carried: [RecordColumn<R>]
  private let positions: [AnyKeyPath: Int32]
  /// 同一个键路径字面量在模块里是同一个对象（实测，语言没有承诺），按对象认不用逐段比键路径；认不出再按 `positions` 比。
  private let identities: [ObjectIdentifier: Int32]

  init(_ all: RecordColumn<R>...) {
    carried = all.filter { $0.path != nil }
    names = carried.map(\.name)
    fields = all.map { Field(name: $0.name, storage: $0.storage, definition: $0.definition) }
    var positions: [AnyKeyPath: Int32] = [:], seen = Set<String>()
    for column in all where !seen.insert(column.name).inserted { preconditionFailure("\(R.self) 的列 \(column.name) 声明了两次") }
    for (position, column) in carried.enumerated() {
      guard positions.updateValue(Int32(position), forKey: column.path!) == nil else {
        preconditionFailure("\(R.self) 的列 \(column.name) 与前面的列用了同一个属性 \(column.path!)")
      }
    }
    self.positions = positions
    identities = Dictionary(uniqueKeysWithValues: positions.map { (ObjectIdentifier($0.key), $0.value) })
  }

  func values(of record: R) -> [SQLValue] { carried.map { $0.value!(record) } }

  var samples: [SQLValue] { carried.map(\.sample) }

  func position(of path: AnyKeyPath) -> Int32 {
    guard let position = identities[ObjectIdentifier(path)] ?? positions[path] else { preconditionFailure("\(R.self) 没声明 \(path) 这一列") }
    return position
  }
}

/// 一列存进库里的样子：`TEXT` / `INTEGER` / `BLOB` 之一，可选型可空。
protocol ColumnValue: SQLBindable {
  static var sqlType: String { get }
  static var nullable: Bool { get }
  /// 读不出（空值、坏数据）是 nil；可选型把它读成 nil。
  init?(column: SQLValue)
  /// 一个读得出的存储值，开库时核对声明用；只当可选型读的类型留空值。
  static var sample: SQLValue { get }
}

extension ColumnValue {
  static var nullable: Bool { false }
  static var sample: SQLValue { .null }
}

/// 读一条记录时的一行：按键路径找到声明里的那一列，按属性的类型读出。
struct RecordRow<R: Record> {
  private let row: Row?
  private let samples: [SQLValue]

  init(_ row: Row) {
    self.row = row
    samples = []
  }

  /// 开库核对声明用的一行：每列取样本值，不经 SQLite（`Record.checkDeclaration`）。
  init(samples: [SQLValue]) {
    row = nil
    self.samples = samples
  }

  subscript<V: ColumnValue>(_ path: KeyPath<R, V>) -> V {
    guard let value = optional(path) else { preconditionFailure("\(R.table).\(path) 读不出：\(value(at: R.columns.position(of: path)))") }
    return value
  }

  func optional<V: ColumnValue>(_ path: KeyPath<R, V>) -> V? { V(column: value(at: R.columns.position(of: path))) }

  /// 记录上的列表：读不懂的项丢掉，其余照读（别的版本写进来的新种类）。
  func lenient<T: Codable>(_ path: KeyPath<R, [T]>) -> [T] {
    guard case .text(let text) = value(at: R.columns.position(of: path)) else { return [] }
    return JSONColumn.decodeList(Lenient<T>.self, from: text).compactMap(\.value)
  }

  /// 选出时跟在记录的列后面的一列（`selection` 里 `AS` 起的名字）。
  func extra<V: ColumnValue>(_ name: String) -> V {
    let stored = if let row { row.index(of: name).map(row.value) } else { Optional(V.sample) }
    guard let stored, let value = V(column: stored) else { preconditionFailure("\(R.table) 没选出 \(name)") }
    return value
  }

  private func value(at position: Int32) -> SQLValue { row?.value(position) ?? samples[Int(position)] }
}

extension String: ColumnValue {
  static var sqlType: String { "TEXT" }
  static var sample: SQLValue { .text("") }
  init?(column: SQLValue) {
    guard case .text(let text) = column else { return nil }
    self = text
  }
}

extension Int64: ColumnValue {
  static var sqlType: String { "INTEGER" }
  static var sample: SQLValue { .int(0) }
  init?(column: SQLValue) {
    guard case .int(let number) = column else { return nil }
    self = number
  }
}

extension Int: ColumnValue {
  static var sqlType: String { "INTEGER" }
  static var sample: SQLValue { .int(0) }
  init?(column: SQLValue) { guard let number = Int64(column: column) else { return nil }; self = Int(number) }
}

extension Bool: ColumnValue {
  static var sqlType: String { "INTEGER" }
  static var sample: SQLValue { .int(0) }
  init?(column: SQLValue) { guard let number = Int64(column: column) else { return nil }; self = number != 0 }
}

extension Date: ColumnValue {
  static var sqlType: String { "INTEGER" }
  static var sample: SQLValue { .int(0) }
  init?(column: SQLValue) {
    guard let number = Int64(column: column) else { return nil }
    self = Date(timeIntervalSince1970: Double(number) / 1000)
  }
}

extension UUID: ColumnValue {
  static var sqlType: String { "TEXT" }
  static var sample: SQLValue { .text("00000000-0000-0000-0000-000000000000") }
  init?(column: SQLValue) { guard let text = String(column: column) else { return nil }; self.init(uuidString: text) }
}

extension Data: ColumnValue {
  static var sqlType: String { "BLOB" }
  static var sample: SQLValue { .blob(Data()) }
  init?(column: SQLValue) {
    guard case .blob(let data) = column else { return nil }
    self = data
  }
}

extension Optional: ColumnValue where Wrapped: ColumnValue {
  static var sqlType: String { Wrapped.sqlType }
  static var nullable: Bool { true }
  init?(column: SQLValue) { self = Wrapped(column: column) }
}

/// 列表存成 JSON 数组，空的存空值。
protocol ListItem: Codable, Sendable {}

extension Array: ColumnValue where Element: ListItem {
  static var sqlType: String { "TEXT" }
  static var nullable: Bool { true }
  var sqlValue: SQLValue { JSONColumn.encodeList(self).sqlValue }
  init?(column: SQLValue) { self = JSONColumn.decodeList(Element.self, from: String(column: column)) }
}

extension Array: SQLBindable where Element: ListItem {}

/// 存成原始值的枚举：认不出的原始值读成 nil（`Open` 认不出的也留着原文）。
protocol RawColumnValue: ColumnValue, RawRepresentable where RawValue == String {}

extension Open: RawColumnValue {
  static var sample: SQLValue { .text("") }
}

extension RawColumnValue {
  static var sqlType: String { "TEXT" }
  var sqlValue: SQLValue { .text(rawValue) }
  init?(column: SQLValue) { guard let text = String(column: column) else { return nil }; self.init(rawValue: text) }
}

extension StoredJSON {
  static var sqlType: String { "TEXT" }
  var sqlValue: SQLValue { .text(stored) }
  init?(column: SQLValue) { guard let text = String(column: column) else { return nil }; self.init(stored: text) }
}

extension CueRepeat: ColumnValue {
  static var sqlType: String { "TEXT" }
  var sqlValue: SQLValue { .text(rule) }
  init?(column: SQLValue) { guard let rule = String(column: column) else { return nil }; self.init(rule: rule) }
}

extension AgentKind: RawColumnValue, ListItem {
  static var sample: SQLValue { .text(AgentKind.pi.rawValue) }
}
extension String: ListItem {}
extension SubagentState: ListItem {}
extension ModelOption: ListItem {}
extension SlashCommand: ListItem {}
extension CueShot: ListItem {}
extension CueLeft: ListItem {}
extension MacAgent: ListItem {}
extension MacAgentProblem: ListItem {}
extension LibrarySkill: ListItem {}
extension LibraryInstruction: ListItem {}
extension LibraryTidy: ListItem {}
extension SelfManagedSkills: ListItem {}
extension AlertPush: RawColumnValue {}
extension CuePush: RawColumnValue {}
extension QuotaStatus: RawColumnValue {}
extension ModelKey: StoredJSON {}
extension ModelOption: StoredJSON {}
extension ModelAccount: StoredJSON {}
extension ContextUsage: StoredJSON {}
extension QuotaDetails: StoredJSON {}
extension CueActivity.Touch: StoredJSON {}
