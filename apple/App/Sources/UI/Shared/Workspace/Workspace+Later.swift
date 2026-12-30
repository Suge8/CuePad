import CueStore
import SwiftUI

/// 正放到稍后的那一件走到哪了：先是卡底的浪退下去，再是整张卡沉到底下去。
struct Parking: Equatable {
    let task: UUID
    var sinks = false
}

extension Workspace {
    /// 等你的这一件；不在等你的是 nil。会话行、会话页标题、任务卡的菜单都问它。
    func held(_ task: UUID) -> TaskBoard.Held? { lineup.board.held.first { $0.item.id == task } }

    /// 这张卡此刻在哪：能对它做什么只看这个（`CardMenu`）。
    func place(of card: Card) -> CardMenu.Place { held(card.id).map { .waiting(later: $0.later) } ?? CardMenu.Place(card) }

    /// 放到稍后，或拿回来。放过去时先等菜单收走，浪退下去、卡再沉：看得见它歇了、去了哪。
    func setLater(_ task: UUID, _ on: Bool) {
        let store = services.store
        attempt {
            defer { if self.parking?.task == task { self.parking = nil } }
            if on, !Motion.reduced {
                try await Task.sleep(for: .milliseconds(200))
                withAnimation(Motion.travel) { self.parking = Parking(task: task) }
                try await Task.sleep(for: .milliseconds(240))
                withAnimation(Motion.travel) { self.parking?.sinks = true }
            }
            guard try await store.setLater(task, on) else { return }
            self.say(on ? "已放到稍后" : "已移回等你", tone: .plain(on ? .recent : .waiting), next: .undo(on ? "稍后" : "移回等你") { try await store.setLater(task, !on) })
            // 沉下去的那张等看板换上新的一份才放开，不然它在原处闪一下
            for await moved in Observations({ self.held(task)?.later ?? on }) where moved == on { break }
            #if os(iOS)
            if on { await CueLiveActivity.skip(task) }
            #endif
        }
    }
}

extension View {
    /// 总览里横着翻的那几张：放到稍后的那张沉进底下那一条。挂在长按菜单里层：菜单收走的那一阵，画着的是系统照着这张卡映出来的一份，挂在外层的淡出、缩小它不跟
    func sinks(_ sinks: Bool) -> some View {
        scaleEffect(sinks ? 0.92 : 1, anchor: .bottom).offset(y: sinks ? 64 : 0).opacity(sinks ? 0 : 1)
    }
}
