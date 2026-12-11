#if DEBUG
import Foundation

nonisolated protocol DebugArgGroup: Decodable {
    static var prefix: String { get }
}

extension DebugArgs {
    nonisolated static let launch: DebugArgs = {
        #if DEBUG
        // 标准输出接到文件（app-mac.log、app-sim.log）时整块缓冲，实例被结束时还没写出的就丢了：按行写出，`print` 的探针才看得到
        setvbuf(stdout, nil, _IOLBF, 0)
        let domain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        #else
        let domain: [String: Any] = [:]
        #endif
        var values: [String: String] = [:]
        var spelled: [String: String] = [:]
        for (key, value) in domain where key.lowercased().hasPrefix("cuepad") {
            let name = String(key.lowercased().dropFirst(6))
            values[name] = "\(value)"
            spelled[name] = key
        }
        let asked = Asked()
        let args: DebugArgs
        do { args = try DebugArgs(from: ArgDecoder(values: values, prefix: "", asked: asked)) } catch { fatalError("启动参数解不出来：\(error)") }
        let unknown = spelled.filter { !asked.names.contains($0.key) }.map { "-" + $0.value }.sorted()
        if !unknown.isEmpty { fatalError("不认识的启动参数：\(unknown.joined(separator: "、"))（拼错了，或只在另一端认；登记表在 DebugArgs*.swift）") }
        return args
    }()

    nonisolated static func isOn(_ text: String) -> Bool { (text as NSString).boolValue }
}

private nonisolated final class Asked: @unchecked Sendable {
    var names: Set<String> = []
}

private nonisolated struct ArgDecoder: Decoder {
    let values: [String: String]
    let prefix: String
    let asked: Asked
    var codingPath: [CodingKey] { [] }
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedDecodingContainer<Key> {
        KeyedDecodingContainer(Keys<Key>(values: values, prefix: prefix, asked: asked))
    }
    func unkeyedContainer() throws -> UnkeyedDecodingContainer { throw DecodingError.typeMismatch(Self.self, .init(codingPath: [], debugDescription: "启动参数没有数组")) }
    func singleValueContainer() throws -> SingleValueDecodingContainer { throw DecodingError.typeMismatch(Self.self, .init(codingPath: [], debugDescription: "启动参数没有裸值")) }

    struct Keys<Key: CodingKey>: KeyedDecodingContainerProtocol {
        let values: [String: String]
        let prefix: String
        let asked: Asked
        var codingPath: [CodingKey] { [] }
        var allKeys: [Key] { [] }

        private func text(_ key: Key) -> String? {
            let name = (prefix + key.stringValue).lowercased()
            asked.names.insert(name)
            return values[name]
        }
        func contains(_ key: Key) -> Bool { text(key) != nil }
        func decodeNil(forKey key: Key) -> Bool { text(key) == nil }
        func decode(_ type: Bool.Type, forKey key: Key) -> Bool { text(key).map(DebugArgs.isOn) ?? false }
        func decode(_ type: Int.Type, forKey key: Key) -> Int { text(key).map { ($0 as NSString).integerValue } ?? 0 }
        func decode(_ type: Double.Type, forKey key: Key) -> Double { text(key).map { ($0 as NSString).doubleValue } ?? 0 }
        func decode(_ type: String.Type, forKey key: Key) throws -> String {
            guard let text = text(key) else { throw DecodingError.keyNotFound(key, .init(codingPath: [], debugDescription: "没给")) }
            return text
        }
        func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
            if type == URL.self { return URL(filePath: try decode(String.self, forKey: key)) as! T }
            if let choice = type as? any RawRepresentable<String>.Type { return try pick(choice, key) as! T }
            guard let group = type as? any DebugArgGroup.Type else { throw DecodingError.typeMismatch(type, .init(codingPath: [], debugDescription: "只支持 Bool、数、字符串、路径、字符串枚举与参数组")) }
            return try group.init(from: ArgDecoder(values: values, prefix: group.prefix, asked: asked)) as! T
        }

        private func pick<Choice: RawRepresentable<String>>(_ type: Choice.Type, _ key: Key) throws -> Choice {
            let text = try decode(String.self, forKey: key)
            guard let choice = Choice(rawValue: text) else { fatalError("启动参数 -CuePad\(prefix)\(key.stringValue) 不认识 \(text)") }
            return choice
        }

        func decode(_ type: Float.Type, forKey key: Key) throws -> Float { fatalError("不用") }
        func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { fatalError("不用") }
        func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { fatalError("不用") }
        func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { fatalError("不用") }
        func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { fatalError("不用") }
        func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { fatalError("不用") }
        func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { fatalError("不用") }
        func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { fatalError("不用") }
        func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { fatalError("不用") }
        func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { fatalError("不用") }
        func nestedContainer<N: CodingKey>(keyedBy type: N.Type, forKey key: Key) throws -> KeyedDecodingContainer<N> { fatalError("不用") }
        func nestedUnkeyedContainer(forKey key: Key) throws -> UnkeyedDecodingContainer { fatalError("不用") }
        func superDecoder() throws -> Decoder { fatalError("不用") }
        func superDecoder(forKey key: Key) throws -> Decoder { fatalError("不用") }
    }
}
#endif
