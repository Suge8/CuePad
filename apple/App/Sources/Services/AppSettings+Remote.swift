extension AppSettings {
    /// 只留最后一次（UU 也只处理最新的一次，旧的回 superseded）。落盘：去 UU 选电脑时系统可能把 CuePad 收掉，回跳由冷启动后的这一个接到。
    struct RemoteBinding: Equatable {
        let nonce: String
        let host: String
        var viewing: String?

        var stored: [String: String] { ["nonce": nonce, "host": host, "viewing": viewing].compactMapValues(\.self) }
    }
}

extension AppSettings.RemoteBinding {
    init?(stored: [String: Any]?) {
        guard let stored = stored as? [String: String], let nonce = stored["nonce"], let host = stored["host"] else { return nil }
        self.init(nonce: nonce, host: host, viewing: stored["viewing"])
    }
}
