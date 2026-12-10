struct Arguments {
  private(set) var positionals: [String] = []
  private(set) var flags: Set<String> = []
  private(set) var values: [String: [String]] = [:]

  var json: Bool { flags.contains("json") }
  var help: Bool { flags.contains("help") }

  func has(_ name: String) -> Bool { flags.contains(name) }
  func value(_ name: String) -> String? { values[name]?.last }
  func all(_ name: String) -> [String] { values[name] ?? [] }

  init(_ tokens: [String], options: [Opt]) throws {
    let declared = Dictionary(uniqueKeysWithValues: options.map { ($0.name, $0) })
    let shorts = Dictionary(uniqueKeysWithValues: options.compactMap { option in option.short.map { ("-\($0)", option.name) } })
    var rest = tokens[...]
    var literal = false
    while let token = rest.popFirst() {
      if literal || !token.hasPrefix("--") && token != "-h" && shorts[token] == nil {
        positionals.append(token)
      } else if token == "--" {
        literal = true
      } else if token == "-h" {
        flags.insert("help")
      } else if let name = shorts[token] {
        flags.insert(name)
      } else {
        try parseOption(String(token.dropFirst(2)), declared: declared, rest: &rest)
      }
    }
  }

  private mutating func parseOption(
    _ text: String, declared: [String: Opt], rest: inout ArraySlice<String>
  ) throws {
    let parts = text.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
    let name = String(parts[0])
    let inline = parts.count > 1 ? String(parts[1]) : nil
    if name == "json" || name == "help" {
      guard inline == nil else { throw CLIError.usage("--\(name) takes no value") }
      flags.insert(name)
      return
    }
    guard let option = declared[name] else { throw CLIError.usage("unknown option --\(name)") }
    guard let label = option.value else {
      guard inline == nil else { throw CLIError.usage("--\(name) takes no value") }
      flags.insert(name)
      return
    }
    guard let value = inline ?? rest.popFirst() else { throw CLIError.usage("--\(name) needs a value (<\(label)>)") }
    values[name, default: []].append(value)
  }

  func expect(_ names: String...) throws {
    guard positionals.count == names.count else {
      let need = names.isEmpty ? "takes no positional arguments" : "needs " + names.map { "<\($0)>" }.joined(separator: " ")
      throw CLIError.usage("\(need), got \(positionals.count)")
    }
  }

  func integer(_ name: String, minimum: Int) throws -> Int? {
    guard let text = value(name) else { return nil }
    guard let number = Int(text), number >= minimum else {
      throw CLIError.usage("--\(name) needs an integer of at least \(minimum), got \"\(text)\"")
    }
    return number
  }
}
