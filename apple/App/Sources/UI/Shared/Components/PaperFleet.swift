import CueStore
import SwiftUI

/// 停在云上的纸飞机：一件待办一架。真开始做的那架（它进了进行中或等你）带着尾迹飞走，最远那架补上空出来的位子，新来的从左上滑进来；删掉的不飞，直接不在了。
/// 只有这几下在动时才逐帧画，停着时一帧不画。
struct PaperFleet: View {
    let board: TaskBoard
    let period: SkyPeriod
    let size: CGSize
    let seats: [Fleet.Seat]
    @Environment(Workspace.self) private var workspace

    var body: some View {
        // 换了只看哪个项目是整块换内容，不是谁飞走了
        Flying(todo: board.todo, started: Set(board.advancing.map(\.item.id) + board.held.map(\.item.id)), period: period, size: size, seats: seats).id(workspace.scopedProject)
    }
}

private struct Flying: View {
    let todo: [TaskBoard.Item]
    /// 已经开始的：从待办里没了的，在这里面才飞
    let started: Set<UUID>
    let period: SkyPeriod
    let size: CGSize
    let seats: [Fleet.Seat]
    @State private var fleet = Fleet()

    var body: some View {
        TimelineView(.animation(paused: fleet.until == nil)) { [fleet, period] time in
            Canvas { canvas, size in fleet.draw(on: canvas, size: size, at: time.date.timeIntervalSinceReferenceDate, period: period) }
        }
        .frame(width: size.width, height: size.height)
        .onChange(of: todo.map { Fleet.Task(id: $0.id, project: $0.project?.color ?? ProjectColor.gray.rawValue) }, initial: true) { old, new in
            fleet.follow(new, started: started, seats: seats, at: old == new || Motion.reduced ? nil : Date.now.timeIntervalSinceReferenceDate)
        }
        .task(id: fleet.until) {
            guard let until = fleet.until, (try? await Task.sleep(for: .seconds(until - Date.now.timeIntervalSinceReferenceDate))) != nil else { return }
            fleet.settle()
        }
        .allowsHitTesting(false)
        .readerHidden(true)
    }
}

struct Fleet {
    struct Task: Equatable {
        let id: UUID
        let project: String
    }

    /// 停在哪（占这一片天的几成）、离得多近（最近是 1）
    struct Seat: Equatable {
        let x, y, near: Double
    }

    fileprivate struct Plane {
        let task: Task
        var seat: Int
        var place: Seat
        var move = Move.rest
    }

    fileprivate enum Move {
        case rest
        case landing(since: Double)
        case shifting(from: Seat, since: Double)
        case leaving(since: Double)
    }

    fileprivate struct Pose {
        var x, y, near: Double
        var turn = 0
    }

    private var planes: [Plane] = []
    /// 动到什么时候；停着时是 nil
    private(set) var until: Double?

    fileprivate static let landing = 0.9, shifting = 0.52, leaving = 1.5, trail = 0.9

    /// `now` 是 nil：直接到位，不演
    mutating func follow(_ todo: [Task], started: Set<UUID>, seats: [Seat], at now: Double?) {
        let waiting = Dictionary(uniqueKeysWithValues: todo.map { ($0.id, $0) })
        planes = planes.compactMap { plane in
            if case .leaving = plane.move { return now == nil ? nil : plane }
            if waiting[plane.task.id] == plane.task { return plane }
            guard let now, started.contains(plane.task.id) else { return nil }
            var gone = plane
            gone.move = .leaving(since: now)
            return gone
        }
        var parked = planes.filter { if case .leaving = $0.move { false } else { true } }.sorted { $0.seat < $1.seat }
        let gone = planes.filter { if case .leaving = $0.move { true } else { false } }
        let here = Set(parked.map(\.task.id)), count = min(todo.count, seats.count)
        // 空出来的位子由最远的那几架补，别的不动
        var free = Set(0..<count).subtracting(parked.map(\.seat)).sorted()
        for index in parked.indices where parked[index].seat >= count { parked[index].seat = free.removeFirst() }
        for index in parked.indices {
            let place = Self.place(parked[index].seat, of: count, in: seats)
            guard place != parked[index].place else { continue }
            parked[index].move = now.map { .shifting(from: parked[index].place, since: $0) } ?? .rest
            parked[index].place = place
        }
        for task in todo where !here.contains(task.id) && !free.isEmpty {
            let seat = free.removeFirst()
            parked.append(Plane(task: task, seat: seat, place: Self.place(seat, of: count, in: seats), move: now.map { .landing(since: $0) } ?? .rest))
        }
        planes = (gone + parked).sorted { $0.place.y < $1.place.y }
        until = planes.compactMap(\.ends).max()
    }

    mutating func settle() {
        planes.removeAll { if case .leaving = $0.move { true } else { false } }
        for index in planes.indices { planes[index].move = .rest }
        until = nil
    }

    /// 只剩一两架时站到正前面
    private static func place(_ seat: Int, of count: Int, in seats: [Seat]) -> Seat {
        let front = seats[0]
        return switch count {
        case 1: Seat(x: 0.46, y: front.y, near: front.near)
        case 2: Seat(x: [0.25, 0.69][seat], y: front.y, near: front.near)
        default: seats[seat]
        }
    }

    func draw(on canvas: GraphicsContext, size: CGSize, at now: Double, period: SkyPeriod) {
        let width = size.width / PaperPlane.pixel, height = size.height / PaperPlane.pixel
        // 尾迹先画，从停着的那几架后面过
        for case let (plane, .leaving(since)) in planes.map({ ($0, $0.move) }) {
            var puffs = Path()
            for born in stride(from: max(since, now - Self.trail), to: min(now, since + Self.leaving), by: 1.0 / 60) {
                let pose = plane.leaving((born - since) / Self.leaving, width: width, height: height), age = (now - born) / Self.trail
                Self.puff(at: pose, age: age, into: &puffs)
            }
            canvas.fill(puffs, with: .color(Palette.planePaper(period)[0]))
        }
        for plane in planes {
            guard let (pose, shade) = plane.pose(at: now, width: width, height: height) else { continue }
            let cut = PaperPlane.cut(pose.near)
            if shade > 0 { canvas.fill(Self.shade(under: pose, cut: PaperPlane.cuts[cut], depth: shade), with: .color(Palette.planeShade)) }
            let center = PaperPlane.center(cut), side = CGFloat(PaperPlane.side(cut)) * PaperPlane.pixel
            let image = PaperPlane.image(cut: cut, turn: pose.turn, project: plane.task.project, period: period)
            canvas.draw(
                Image(decorative: image, scale: 1).interpolation(.none),
                in: CGRect(x: (pose.x - center.x).rounded() * PaperPlane.pixel, y: (pose.y - center.y).rounded() * PaperPlane.pixel, width: side, height: side))
        }
    }

    private static func puff(at pose: Pose, age: Double, into path: inout Path) {
        let spread = 1 + age * 2.4, reach = Int(spread.rounded(.up)), x = (pose.x - 11 * pose.near).rounded(), y = pose.y.rounded() + 1
        for dx in -reach...reach {
            for dy in -reach...reach where Double(dx * dx + dy * dy) <= spread * spread {
                let column = Int(x) + dx, row = Int(y) + dy
                if Halftone.bayer(column, row) < (1 - age) * 0.62 { path.addRect(cell(column, row)) }
            }
        }
    }

    /// 投在云上的影子：一粒粒的，中间密、边上稀
    private static func shade(under pose: Pose, cut: PaperPlane.Cut, depth: Double) -> Path {
        let across = cut.width * 0.46, down = max(1.6, cut.width * 0.085), y = pose.y + cut.wing.y * 0.6
        var path = Path()
        for row in Int((y - down).rounded(.down))...Int((y + down).rounded(.up)) {
            for column in Int((pose.x - across).rounded(.down))...Int((pose.x + across).rounded(.up)) {
                let off = pow((Double(column) + 0.5 - pose.x) / across, 2) + pow((Double(row) + 0.5 - y) / down, 2)
                if off < 1, grit(column, row) < (1 - off) * 1.15 * depth { path.addRect(cell(column, row)) }
            }
        }
        return path
    }

    private static func cell(_ column: Int, _ row: Int) -> CGRect {
        CGRect(x: CGFloat(column) * PaperPlane.pixel, y: CGFloat(row) * PaperPlane.pixel, width: PaperPlane.pixel, height: PaperPlane.pixel)
    }

    private static func grit(_ x: Int, _ y: Int) -> Double {
        let value = sin(Double(x) * 12.9898 + Double(y) * 78.233) * 43758.5453
        return value - value.rounded(.down)
    }
}

private extension Fleet.Plane {
    var ends: Double? {
        switch move {
        case .rest: nil
        case .landing(let since): since + Fleet.landing
        case .shifting(_, let since): since + Fleet.shifting
        case .leaving(let since): since + Fleet.leaving + Fleet.trail
        }
    }

    /// 此刻在哪、影子几成深；飞出去了是 nil
    func pose(at now: Double, width: Double, height: Double) -> (Fleet.Pose, Double)? {
        let home = Fleet.Pose(x: place.x * width, y: place.y * height, near: place.near)
        switch move {
        case .rest: return (home, 1)
        case .landing(let since):
            let near = 1 - pow(1 - min(1, max(0, (now - since) / Fleet.landing)), 3), far = 1 - near
            return (Fleet.Pose(x: home.x - far * width * 0.7, y: home.y - far * height * 0.34, near: home.near * (0.6 + 0.4 * near), turn: Int((far * 0.3 / PaperPlane.step).rounded())), near)
        case .shifting(let from, let since):
            let part = 1 - pow(1 - min(1, max(0, (now - since) / Fleet.shifting)), 4)
            return (Fleet.Pose(x: (from.x + (place.x - from.x) * part) * width, y: (from.y + (place.y - from.y) * part) * height, near: from.near + (place.near - from.near) * part), 1)
        case .leaving(let since):
            let part = (now - since) / Fleet.leaving
            return part < 1 ? (leaving(max(0, part), width: width, height: height), max(0, 1 - part / 0.3)) : nil
        }
    }

    /// 先贴着云滑一小段，再抬头往右上飞出去，越飞越小
    func leaving(_ part: Double, width: Double, height: Double) -> Fleet.Pose {
        let x = place.x * width, y = place.y * height
        let along = part * part * (1.6 - 0.6 * part), lift = part < 0.16 ? 0 : pow((part - 0.16) / 0.84, 1.35)
        let tilt = 0.22 - 0.5 * sin(min(1, lift * 1.15) * .pi * 0.86)
        return Fleet.Pose(x: x + (width * 1.12 - x) * along, y: y - (y - height * 0.16) * lift, near: place.near * (1 - part * 0.72), turn: Int((tilt / PaperPlane.step).rounded()))
    }
}
