import CueStore
import SwiftUI

/// 停在云上的纸飞机：一件待办一架，最前面那架是列表的头一件。真开始做的那架（它进了进行中或等你）带着尾迹飞走，空出来的位子由最远那架补、最前面的由新的头一件补，新来的从左上滑进来；删掉的不飞，直接不在了。
/// 只有这几下在动时才逐帧画，停着时一帧不画。
struct PaperFleet: View {
    let board: TaskBoard
    let period: SkyPeriod
    let size: CGSize
    let seats: [Fleet.Seat]
    @Environment(Workspace.self) private var workspace

    var body: some View {
        // 换了只看哪个项目是整块换内容，不是谁飞走了
        FleetView(
            planes: board.todo.map { Fleet.Task(id: $0.id, project: $0.project?.color ?? ProjectColor.gray.rawValue) },
            started: Set(board.advancing.map(\.item.id) + board.held.map(\.item.id)), period: period, size: size, seats: seats
        ).id(workspace.scopedProject)
    }
}

/// 停着的几架，与正飞着的。
struct FleetView: View {
    let planes: [Fleet.Task]
    /// 已经开始的：停着的里没了的，在这里面才飞
    let started: Set<UUID>
    let period: SkyPeriod
    let size: CGSize
    let seats: [Fleet.Seat]
    /// 都停住了、飞走的飞没了
    var rests: () -> Void = {}
    @State private var fleet = Fleet()
    @Environment(\.displayScale) private var scale

    private struct Lineup: Equatable {
        let planes: [Fleet.Task]
        let seats: [Fleet.Seat]
    }

    var body: some View {
        TimelineView(.animation(paused: fleet.until == nil)) { [fleet, period, scale] time in
            Canvas { canvas, size in fleet.draw(on: canvas, size: size, at: time.date.timeIntervalSinceReferenceDate, period: period, pixel: PaperPlane.pixel(scale)) }
        }
        .frame(width: size.width, height: size.height)
        .onChange(of: Lineup(planes: planes, seats: seats), initial: true) { old, new in
            fleet.follow(new.planes, started: started, seats: new.seats, at: old == new || Motion.reduced ? nil : Date.now.timeIntervalSinceReferenceDate)
            if fleet.until == nil { rests() }
        }
        .task(id: fleet.until) {
            guard let until = fleet.until, (try? await Task.sleep(for: .seconds(until - Date.now.timeIntervalSinceReferenceDate))) != nil else { return }
            fleet.settle()
            rests()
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

    /// 停在哪（占这一片天的几成）、离得多近（`PaperPlane.Face`）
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
        let count = min(todo.count, seats.count)
        // 头一件坐最前面，原来坐那儿的换到它的位子
        if let first = todo.first {
            let ahead = parked.firstIndex { $0.seat == 0 && $0.task.id != first.id }
            if let own = parked.firstIndex(where: { $0.task.id == first.id }) {
                if let ahead { parked[ahead].seat = parked[own].seat }
                parked[own].seat = 0
            } else if let ahead {
                parked[ahead].seat = seats.count
            }
        }
        // 空出来的位子由最远的那几架补，别的不动；补不上的不在了
        var free = Set(0..<count).subtracting(parked.map(\.seat)).sorted()
        let opening = todo.first.map { first in !parked.contains { $0.task.id == first.id } } == true ? free.first : nil
        if opening != nil { free.removeFirst() }
        for index in parked.indices where parked[index].seat >= count { parked[index].seat = free.isEmpty ? seats.count : free.removeFirst() }
        parked.removeAll { $0.seat >= count }
        if let opening { free.insert(opening, at: 0) }
        for index in parked.indices {
            let place = Self.place(parked[index].seat, of: count, in: seats)
            guard place != parked[index].place else { continue }
            parked[index].move = now.map { .shifting(from: parked[index].place, since: $0) } ?? .rest
            parked[index].place = place
        }
        let here = Set(parked.map(\.task.id))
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

    /// 只有一架时站到正中
    private static func place(_ seat: Int, of count: Int, in seats: [Seat]) -> Seat {
        count == 1 ? Seat(x: 0.46, y: seats[0].y, near: seats[0].near) : seats[seat]
    }

    func draw(on canvas: GraphicsContext, size: CGSize, at now: Double, period: SkyPeriod, pixel: CGFloat) {
        let width = Double(size.width), height = Double(size.height)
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
            guard let (pose, depth) = plane.pose(at: now, width: width, height: height) else { continue }
            let across = PaperPlane.width(pose.near, pixel: pixel)
            if depth > 0 {
                var shaded = canvas
                shaded.opacity = depth
                Self.stamp(PaperPlane.shade(across), at: pose.x, pose.y + Double(across) * pixel * PaperPlane.tall * 0.62, on: shaded, pixel: pixel)
            }
            Self.stamp(PaperPlane.image(PaperPlane.Face(near: pose.near, turn: pose.turn, project: plane.task.project, period: period, pixel: pixel)), at: pose.x, pose.y, on: canvas, pixel: pixel)
        }
    }

    /// 中心落在这一点，边对齐到粒
    private static func stamp(_ image: CGImage, at x: Double, _ y: Double, on canvas: GraphicsContext, pixel: CGFloat) {
        let size = CGSize(width: CGFloat(image.width) * pixel, height: CGFloat(image.height) * pixel)
        let corner = CGPoint(x: ((x - size.width / 2) / pixel).rounded() * pixel, y: ((y - size.height / 2) / pixel).rounded() * pixel)
        canvas.draw(Image(decorative: image, scale: 1).interpolation(.none), in: CGRect(origin: corner, size: size))
    }

    private static let dust: CGFloat = 4 / 3

    private static func puff(at pose: Pose, age: Double, into path: inout Path) {
        let spread = 1.5 + age * 3.6, reach = Int(spread.rounded(.up)), x = Int(((pose.x - 22 * pose.near) / dust).rounded()), y = Int((pose.y / dust).rounded()) + 1
        for column in x - reach...x + reach {
            for row in y - reach...y + reach where Double((column - x) * (column - x) + (row - y) * (row - y)) <= spread * spread {
                if DotField.noise(column, row) < (1 - age) * 0.62 { path.addRect(CGRect(x: CGFloat(column) * dust, y: CGFloat(row) * dust, width: dust, height: dust)) }
            }
        }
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
