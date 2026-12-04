# CuePad

Swift 原生应用（macOS / iOS / iPadOS）。

- 构建、测试、截图、录屏、测量、合并、发布只经 `apple/scripts/xc.sh`，`xc.sh help` 列出全部命令。它在前台跑到结束，排队与时限都在里面。
- 交付是合进主干：推送、开 PR、`xc.sh signoff`、`xc.sh land`。合进主干就是发 Mac 版；iOS 与别的对外发布只在用户明确要求时做。
- 改界面前先读 [apple/App/AGENTS.md](apple/App/AGENTS.md)。用户纠正了口味：认得出写法的在 `apple/scripts/lint_forbid.sh` 加一条，认不出的记进那份文档；一条只写在一处。
- 签名、CloudKit 部署、真实数据与日志、落地页部署、Pi 桥协议、中转部署各有一份文档，在它管的那个目录里（`AGENTS.md` 或 `README.md`），动那里之前先读。
