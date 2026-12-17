# 社交平台竖版片

给 X、小红书、B 站发的 9:16 竖版片，1080×1920，H.264，无音轨，每个 8 MB 以内。上下各留 12% 给平台自己的界面。

| 文件 | 长度 | 内容 |
|---|---|---|
| `cuepad-15s-zh.mp4` | 15 秒 | 等你回答的那句话出现在灵动岛与锁屏上 → 点一下，会话页里就是那句和它的选项 → CuePad 与 cue-pad.com |
| `cuepad-15s-en.mp4` | 15 秒 | 同上，英文 |
| `cuepad-30s-zh.mp4` | 30 秒 | 落地页 30 秒演示片的竖版：说一句 → Cue 派活 → 盯到做完 → 不开 App 也知道谁在等你 → 下载 |
| `cuepad-30s-en.mp4` | 30 秒 | 同上，英文 |

重出（仓库根目录，要十分钟上下，录屏与截图走 `xc.sh` 的隔离演示库）：

```sh
design/video/make.sh social
```

画面在 `design/video/src/Social.tsx`，流程在 `design/video/make.sh`。这些文件不放进 `landing/static`：落地页的托管按流量与请求数限额。
