import SwiftUI

nonisolated struct Dotted: Hashable, Sendable {
    static let separator = " · "

    let parts: [String]

    init(_ parts: [String?]) { self.parts = parts.compactMap { $0 }.filter { !$0.isEmpty } }
    init(_ parts: String?...) { self.init(parts) }

    var isEmpty: Bool { parts.isEmpty }
    var visible: String { parts.joined(separator: Self.separator) }
    var spoken: String { parts.joined(separator: String(localized: "，", comment: "读屏在分段处停顿的标点")) }

    var nonEmpty: Dotted? { isEmpty ? nil : self }

    static func + (lhs: Dotted, rhs: Dotted) -> Dotted { Dotted(lhs.parts + rhs.parts) }
}

extension Text {
    init(_ dotted: Dotted) { self = Text(verbatim: dotted.visible).accessibilityLabel(dotted.spoken) }
}

extension Dotted {
    static var inline: Text { Text(separator) }
}

/// 一行放得下就一行，放不下一段一行：不断在词中间。
struct DottedLines: View {
    private let dotted: Dotted
    private let alignment: HorizontalAlignment

    init(_ dotted: Dotted, alignment: HorizontalAlignment = .leading) { (self.dotted, self.alignment) = (dotted, alignment) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(verbatim: dotted.visible).lineLimit(1)
            VStack(alignment: alignment, spacing: 0) { ForEach(dotted.parts, id: \.self) { Text(verbatim: $0) } }
                .multilineTextAlignment(alignment == .center ? .center : .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(dotted.spoken)
    }
}
