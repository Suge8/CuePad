import Foundation

/// 最近两周每天做完几件（`TaskBoard.doneDays`），早的在前，最后一天是今天。
nonisolated struct DoneDays: Equatable, Sendable {
    struct Day: Equatable, Sendable {
        let date: Date
        let count: Int
    }

    let days: [Day]

    static let span = 14

    static func first(before today: Date, calendar: Calendar = .current) -> Date { calendar.date(byAdding: .day, value: 1 - span, to: today) ?? today }

    var today: Int { days.last?.count ?? 0 }
    /// 今天以前的一共几件
    var past: Int { days.dropLast().reduce(0) { $0 + $1.count } }
    var isEmpty: Bool { days.allSatisfy { $0.count == 0 } }

    /// 浪底下写的是几号，这里也写几号，不写周几
    static func name(_ day: Date) -> String { Calendar.current.isDateInYesterday(day) ? DateLabel.day(day) : day.formatted(.dateTime.month().day()) }

    func last(_ count: Int) -> DoneDays { DoneDays(days: days.suffix(count)) }

    /// 只拿今天跟过去比出好的那一面：是两周里最多的就说，不是就说一周一共几件。
    var line: String {
        let most = days.dropLast().map(\.count).max() ?? 0
        return today > max(1, most) ? String(localized: "两周里最多的一天") : String(localized: "近 7 天 \(last(7).days.reduce(0) { $0 + $1.count }) 件")
    }
}

extension TaskBoard {
    /// 置顶的早做完了也留在做完那一列的最前（`done`），件数算在它做完的那天。
    nonisolated var doneDays: DoneDays {
        let calendar = Calendar.current
        var counts = earlier.values.reduce(into: [Date: Int]()) { $0.merge($1, uniquingKeysWith: +) }
        for item in done { if let at = item.task.completedAt { counts[calendar.startOfDay(for: at), default: 0] += 1 } }
        return DoneDays(days: (0..<DoneDays.span).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }.map { .init(date: $0, count: counts[$0] ?? 0) })
    }
}
