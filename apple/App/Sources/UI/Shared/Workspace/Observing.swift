import CueStore
import SwiftUI

/// 这一页在前台、它所在的窗口看得见：为假时页里的订阅、常驻动效都停（`Observing`、`LoopHost`、`LoopsPlay`）。
/// Agent 干活时 CuePad 多半在后台，没人看的出字与重排照跑的话一个在出字的会话占四成核。
/// 容器（窗口根、页栈、栏、抽屉、浮层）各挂一节（`pageActive(_:)`），一节为真要它和外面各节都为真；读的地方用 `@PageActive`。
/// 环境里放的是这一节对象、开合不换它：开合只叫醒真读它的那几处。按值放进环境时，一页进出前台整页的按钮、文字、玻璃都跟着环境重算一遍
/// （AttributeGraph 的 profile：收起 Cue 那一下 Cue 栏 7.7ms 的图更新，一直开着时 0.7ms）。
@Observable final class PageActivity {
    fileprivate var shown: Bool
    fileprivate var parent: PageActivity?
    @ObservationIgnored private let follows: (() -> Bool)?

    fileprivate init(shown: Bool, follows: (() -> Bool)? = nil) {
        self.shown = shown
        self.follows = follows
    }

    var active: Bool { (follows?() ?? shown) && parent?.active != false }

    static let root = PageActivity(shown: true)
}

extension EnvironmentValues {
    @Entry var pageActivity = PageActivity.root
    @Entry var pagePrefetch = false
}

@propertyWrapper struct PageActive: DynamicProperty {
    @Environment(\.pageActivity) private var activity

    var wrappedValue: Bool { activity.active }
}

extension View {
    /// `inherits` 为假时这一节不看外面（系统的 sheet 把呈现它的那一页的环境带进来，sheet 开着就算在前台）。
    func pageActive(_ shown: Bool, inherits: Bool = true) -> some View { modifier(PageScope(PageActivity(shown: shown), shown: shown, inherits: inherits)) }

    /// 露不露从一份可观察的状态算得出来时给算法：读它的那几处与换页在同一次更新里一起变。按值给的要等换完再写进这一节，整棵图多更新一轮。
    func pageActive(when shown: @escaping () -> Bool) -> some View { modifier(PageScope(PageActivity(shown: true, follows: shown), shown: true, inherits: true)) }
}

private struct PageScope: ViewModifier {
    let shown: Bool
    let inherits: Bool
    @Environment(\.pageActivity) private var outer
    @State private var node: PageActivity

    init(_ node: PageActivity, shown: Bool, inherits: Bool) {
        self.shown = shown
        self.inherits = inherits
        _node = State(initialValue: node)
    }

    func body(content: Content) -> some View {
        // 第一次排时里面还没有读它的，接上外面那一节不叫醒谁；之后外面换了节（极少）与开合都在 onChange 里改
        if node.parent == nil, inherits { node.parent = outer }
        return content
            .environment(\.pageActivity, node)
            .onChange(of: shown) { node.shown = shown }
            .onChange(of: inherits ? ObjectIdentifier(outer) : nil) { node.parent = inherits ? outer : nil }
    }
}

extension View {
    /// `waits`：第一份也在后台读，到了再换上（读得慢、在主线程上当场读会卡一下的那几处）；默认出现时当场读一份，第一帧就有内容。
    func observing<T: Sendable & Equatable>(
        _ store: CueStore, id: some Equatable = 0, into value: Binding<T?>, from seed: Snapshot<T>? = nil, animation: Animation? = nil, waits: Bool = false,
        onError: @escaping (any Error) -> Void,
        _ read: @escaping @Sendable (isolated CueStore) throws -> T
    ) -> some View {
        modifier(Observing(store: store, id: id, value: value, start: seed, animation: animation, waits: waits, onError: onError, read: read))
    }
}

private struct Observing<T: Sendable & Equatable, ID: Equatable>: ViewModifier {
    let store: CueStore
    let id: ID
    @Binding var value: T?
    @State fileprivate var start: Snapshot<T>?
    let animation: Animation?
    let waits: Bool
    let onError: (any Error) -> Void
    let read: @Sendable (isolated CueStore) throws -> T
    @PageActive private var active
    @Environment(\.pagePrefetch) private var prefetch

    private struct Run: Equatable {
        let id: ID
        let active: Bool
    }

    func body(content: Content) -> some View {
        content
            .onAppear(perform: readNow)
            .onChange(of: Run(id: id, active: active), readNow)
            .onReceive(NotificationCenter.default.publisher(for: CueStore.reread, object: store)) { _ in
                if active, value != nil, let now = try? store.snapshot(read) { value = now.value }
            }
            .task(id: Run(id: id, active: active)) {
                guard active || prefetch && value == nil else { return }
                let updates = start.map { store.observe(from: $0, read) } ?? store.observe(after: value, read)
                start = nil
                await follow(updates)
            }
    }

    private func readNow() {
        guard active, !waits, value == nil, let snapshot = try? store.snapshot(read) else { return }
        start = snapshot
        var transaction = Transaction(animation: animation)
        transaction.disablesAnimations = animation == nil
        withTransaction(transaction) { value = snapshot.value }
        DebugHooks.observed(snapshot.value)
    }

    private func follow(_ updates: AsyncThrowingStream<T, any Error>) async {
        do {
            for try await next in updates {
                // 读好了、还在等主线程时换了 `id`：这一份是上一个 `id` 的，写上去的话接着来的那一路读出的与它的起点一样，不会再改回来
                guard !Task.isCancelled else { return }
                if let animation { withAnimation(animation) { value = next } } else { value = next }
                DebugHooks.observed(next)
                if !active { return }
            }
        } catch where !Task.isCancelled {
            onError(error)
        } catch {}
    }
}
