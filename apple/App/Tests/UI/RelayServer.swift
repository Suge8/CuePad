#if os(macOS)
import CueTestSupport
import Foundation
import Network
import Synchronization

/// 真中转：钉住的 bun（`PinnedAgent.bun`）在回环地址的空闲端口上起 `relay/server.ts`，用完结束它。
nonisolated final class RelayServer: Sendable {
    static let source = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../relay", directoryHint: .isDirectory).standardized

    private let process: Process
    let port: UInt16
    var endpoint: URL { URL(string: "ws://127.0.0.1:\(port)/v1")! }

    struct Failed: Error, CustomStringConvertible { let description: String }

    init() async throws {
        try PinnedAgent.bun.require()
        let process = Process()
        process.executableURL = PinnedAgent.bun.executable
        process.arguments = [Self.source.appending(path: "server.ts").path]
        process.environment = ["HOST": "127.0.0.1", "PORT": "0", "PATH": "/usr/bin:/bin"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        self.process = process
        var port: UInt16?
        for try await line in output.fileHandleForReading.bytes.lines {
            port = line.firstMatch(of: /listening on (\d+)/).flatMap { UInt16($0.1) }
            break
        }
        guard let port else { throw Failed(description: "中转没起来（输出见测试日志）") }
        self.port = port
    }

    deinit { process.terminate() }
}

/// 一台设备到中转之间的一段回环 TCP，只搬字节：`cut` 断开这台的连接并拒绝重连，`restore` 恢复；其它设备直连中转，不受影响。
nonisolated final class RelayLink: Sendable {
    private struct State {
        var cut = false
        var open: [NWConnection] = []
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "relay-link")
    private let state = Mutex(State())
    let endpoint: URL

    init(to relay: RelayServer) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters), queue = queue
        let port: UInt16 = try await withCheckedThrowingContinuation { ready in
            let once = Mutex(Optional(ready))
            listener.stateUpdateHandler = { update in
                switch update {
                case .ready: once.withLock { $0.take() }?.resume(returning: listener.port!.rawValue)
                case .failed(let error): once.withLock { $0.take() }?.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { _ in }
            listener.start(queue: queue)
        }
        self.listener = listener
        endpoint = URL(string: "ws://127.0.0.1:\(port)/v1")!
        let upstream = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: relay.port)!)
        listener.newConnectionHandler = { [weak self] inbound in self?.accept(inbound, upstream) }
    }

    deinit { listener.cancel() }

    func cut() {
        let open = state.withLock { state in
            state.cut = true
            defer { state.open = [] }
            return state.open
        }
        for connection in open { connection.cancel() }
    }

    func restore() { state.withLock { $0.cut = false } }

    private func accept(_ inbound: NWConnection, _ upstream: NWEndpoint) {
        let outbound = NWConnection(to: upstream, using: .tcp)
        let refused = state.withLock { state in
            if !state.cut { state.open += [inbound, outbound] }
            return state.cut
        }
        guard !refused else { return inbound.cancel() }
        inbound.start(queue: queue)
        outbound.start(queue: queue)
        pipe(inbound, outbound)
        pipe(outbound, inbound)
    }

    private func pipe(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            if let data, !data.isEmpty { to.send(content: data, completion: .idempotent) }
            guard let self, error == nil, !isComplete else {
                from.cancel()
                to.cancel()
                return
            }
            pipe(from, to)
        }
    }
}
#endif
