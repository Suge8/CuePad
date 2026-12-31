# Architecture

CuePad is one Xcode project (`apple/CuePad.xcodeproj`) that builds the Mac, iPhone and iPad apps from the same sources, plus a Swift package of libraries (`apple/CuePadKit`) and a small relay server (`relay/`). Code comments are in Chinese; the glossary below maps the terms you will meet in comments, commit titles and the UI.

## Modules

```mermaid
flowchart TB
  subgraph App["apple/App (one multiplatform target)"]
    UI["UI/ — SwiftUI, Mac and iOS layouts"]
    Services["Services/ — AppServices, sync driver, relay, Cue keeper, voice"]
  end
  subgraph Extensions["iOS extensions"]
    Widget["Widget/ — widgets, Live Activity"]
    Share["ShareExtension/"]
    Notify["NotificationService/"]
  end
  subgraph Kit["apple/CuePadKit"]
    CueStore --> CueText
    CueSync --> CueStore
    CueAgent --> CueStore
    CueBridge --> CueStore
    CueBridge --> CueAgent
    CueEditor --> CueText
    CueScreen
    CueCLI["CueCLI (the cuepad command)"]
  end
  UI --> Services
  Services --> CueStore & CueSync & CueBridge & CueEditor
  Extensions --> CueStore
  CueCLI --> CueStore & CueAgent & CueScreen
  CueBridge --> CueCLI
```

| Module | Platforms | What it owns |
|---|---|---|
| `CueText` | all | Text rules shared by every layer: attachment references, inline Markdown, formatting. |
| `CueStore` | all | The library: one SQLite file per device (`LibraryLocation` decides where), its `Schema` and all reads and writes. Projects, tasks, ideas, sessions, Cue's memory and settings live here. |
| `CueSync` | all | iCloud sync through the user's private CloudKit database (`CloudSync`, `SyncCoordinator`), plus the shared secret the relay rooms are derived from (`RelaySecret`). `SimulatedCloud` stands in for CloudKit in tests. |
| `CueEditor` | all | The text editor (AppKit and UIKit backends) and attachment files. |
| `CueAgent` | all | Cue's tools and prompts, served to an agent over MCP by `cuepad mcp` (`CueMCPServer`, `CueTools`). |
| `CueBridge` | macOS | Talks to the coding agents: discovers and installs them, starts and drives sessions, reads their history files, tidies shared skills and global rules across their config folders when you ask (Skills & rules page), and keeps a copy of the project folders you opened on the phone (`FolderKeeper`). One runtime per agent (`AgentKind`, facts in each `*+Facts.swift`). |
| `CueScreen` | macOS | Turns a Simulator or app window into a local web page (`cuepad live`). |
| `CueScreenHost` | macOS | The library `cuepad live app` loads into the Mac app you are developing, so that app serves its own windows as the live preview. Not a package target: the Xcode project's `CuePadScreenHost` target builds it together with the `CueScreen` sources. |
| `CueCLI` | macOS | The `cuepad` command that agents call to read and write the library (`Sources/cuepad` is only its entry point). Each command says whether an agent in a hosted session may run it without asking the user (`Command.preapproved`); `CueBridge` reads that to answer for the user. |
| `App/Sources/Services` | all | `AppServices` wires everything for one process: store, sync, relay, Cue, notifications, updates. |
| `App/Sources/UI` | all | SwiftUI. `Workspace` is the UI-side state for one window. `UI/Debug` is compiled only into Debug builds (demo library, scripted scenes). |
| `relay/` | Linux server | Bun service behind `relay.cue-pad.com`; protocol in `relay/server.ts`. |
| `landing/` | web | The site at cue-pad.com. |

## How data flows

```mermaid
flowchart LR
  subgraph Mac
    MacUI["CuePad.app"] --> MacDB[("SQLite library")]
    MacUI <--> Bridge["CueBridge"]
    Bridge <--> Agents["Pi · Claude Code · Codex · OpenCode · Grok Build · dsh · Antigravity"]
    Agents -- "cuepad CLI / MCP" --> MacDB
  end
  subgraph Phone["iPhone / iPad"]
    PhoneUI["CuePad.app"] --> PhoneDB[("SQLite library")]
  end
  MacDB <--> CK[("User's private iCloud (CloudKit)")]
  PhoneDB <--> CK
  MacUI <-. "doorbell, call signaling" .-> Relay["relay.cue-pad.com"]
  PhoneUI <-. "doorbell, call signaling" .-> Relay
  MacUI -- "Live Activity content" --> Relay --> APNs["Apple Push"] --> PhoneUI
```

- **Local first.** Every device has its own SQLite library and works offline. The UI reads and writes only the local library.
- **iCloud is the only copy that crosses devices.** `CueSync` uploads local changes to the user's private CloudKit database and pulls others' changes; text fields are encrypted with CloudKit's encrypted values. Record types are in `apple/CloudKit/cuepad.ckdb`. Devices that are too old for the current data shape stop syncing and ask to update (`PeerFloor`).
- **A project's folder on the phone.** The files stay on the Mac; the phone reads a copy (`FolderCopy`) that only that Mac writes. Looking is state, editing is a command: the phone just says which folder it has open (`FolderSight`, part of `Viewer`), and `FolderKeeper` on the Mac keeps the copy current, file names first and their text right after. What git doesn't ignore is packed into one attachment (`FolderPack`); later changes stack on top as at most one more pack, with the newest inside the record itself. The repository's other worktrees, where agents often work, ride in the same copy: just the files changed or deleted since they branched off and not merged yet, each with the places that changed and what stood there before (`TextChange`). Their paths read `<worktree>//<path in the project folder>` (`FolderFile`), so nothing else has to say which file is which. Once merged they leave the copy, and a page open on one moves on to the same file in the project folder (`Workspace.current`). Code and Markdown share one page (`FileEditor`): the marks and the removed lines are drawn by its layout (`FileLayout`) as attributes of the text, so they move with it as you type and are never part of what gets sent; the small sheets in the folder are drawn by the same code. The Mac compares the folder with what it sent whenever a session stops, when you come to the phone, and every half second while the phone has it open; if it couldn't, the reason travels in the same record. Browsing and searching happen on the phone (`FolderView`). An edit goes back as a `LibraryEdit` with the version it started from. If that Mac is asleep the edit waits in iCloud for as long as it takes: what decides whether it can be written is that version, not the time (`DeliveryMode.timeless`). The draft on the phone (`FileDraft`) remembers the versions it sent; once the copy shows one of them, it has been saved. If the file has changed since, the two are merged by line (`TextMerge`) and sent again, and only a clash on the same lines asks you.
- **The relay carries no data.** When a device's changes land in iCloud it rings a "doorbell" in a room derived from `RelaySecret`; the other devices hear it and pull from iCloud at once instead of waiting for the next poll. The same connection carries voice-call signaling (end-to-end encrypted) and, from the Mac, Live Activity updates that the relay forwards to Apple Push (`ActivityPublisher`). The doorbell only makes things faster: a Mac that is online also pulls every 30 seconds, because a phone can reach iCloud and still fail to reach the relay.
- **Agents run on the Mac.** `CueBridge` starts each agent as a child process and speaks its native protocol: Pi through a bundled extension over a Unix socket (`PiWire`, see `apple/CuePadKit/Sources/CueBridge/README.md`), Claude Code through its stream-JSON mode, Codex through its app-server JSON-RPC (`CodexRPC`), OpenCode through its local HTTP server, and Grok Build, dsh and Antigravity through the Agent Client Protocol (`ACPConnection`). Agents write back through the `cuepad` command and the MCP tools. The phone never talks to an agent directly; it edits the library, and the Mac acts on the change.
- **Cue** is the assistant that watches sessions for you. It runs on one of the agents (its "brain", `BrainSession`) with CuePad's tools only; `CueKeeper` decides when to wake it, and `CueTier` is how much a session hands over to it.
- **The preview** shows a Mac dev server or window on the phone over the local network through an encrypted tunnel (`LiveTunnel`, `ScreenServer`).
- **The preview and the sandbox.** An agent in a hosted session opens and drives its preview without asking you (`cuepad live`, `live eval`, `live click` …; `Command.preapproved`). `cuepad live` opens only addresses on this Mac or the local network, read the way the web engine reads them (`LiveAddress.isLocal`). But the preview follows redirects, and scripts on a local page can request any URL, so "local addresses only" doesn't stop traffic leaving the Mac: for a Codex sandbox with networking off, the preview is a way out that nobody is asked about. The preview is a browser; that is what it is for. What it won't do is hand anything but web addresses to the system (no `file://`, no schemes an app claims), so a page can't start a program the agent built. The web addresses it does hand over open as any link would: in your default browser, signed in as you, or straight in an installed app that claims that domain (universal links).

## Glossary

| In comments and commits | English | In the UI / code |
|---|---|---|
| 资料库 / 库 | library | the SQLite database; `CueStore`, `LibraryLocation` |
| 正式版 / 本机构建 | released app / local build | release builds open the real library; local builds open `CuePad Dev` |
| 隔离实例 | isolated instance | an app started by `xc.sh run|shot|test` on a throwaway library |
| 项目 | project | Projects |
| 任务 | task | Tasks; a card with a status (`Card`). The owner of the work: its top-level title is the name shown everywhere (`TaskName`), and its sessions open and close with it |
| 灵感 | idea | Ideas; a card not yet turned into a task |
| 灵感文件夹 | idea folder | a card whose text is its name (`IdeaFolder`). An idea says which folder it is in (`Card.folderID`); the folder keeps no list, so deleting, archiving or restoring one writes only its own record (`CueStore.filed`). Not to be confused with a project's folder, the code directory bound to it |
| 项目文件夹 | project folder | the code directory bound to a project on one Mac (`DirectoryBinding`, `FolderPlace`). What the phone shows is a copy the Mac keeps current (`FolderCopy`) |
| 尚未合并 | not merged yet | another worktree of the project folder's repository with changes that aren't in the project folder yet, listed under its branch, or under its session's title when it is on none (`FolderBranch`) |
| 看板 | board | Board |
| 进展 | progress | Progress (iPhone tab) |
| 会话 | session | Sessions; one agent conversation working on a task. A session you open or talk to always has a task (an untitled one named after the session if you just opened it), belongs to one unfinished top-level task at a time, and goes to sleep when that task is done (`CueStore+SessionTask`). Only a new round moves its card back to In Progress: switching its model, renaming it, `/reload` and `/compact` don't, and neither does its process stopping or starting (`commandOpened`, `SessionNeed`). Switching the model of a session that has no process doesn't start one: its Mac notes the choice, which is what every device then shows, and switches the process before anything else when the session next wakes; a wake that can't switch doesn't count (`Bridge.wake`) |
| 帮手 / 点名 | helper / mention | a session called in by another one because you named its agent (`@Codex`, `AgentMention`; `cuepad call`, `CueStore+Call`). It has no task of its own: it belongs to its caller's task, stops with it and sleeps with it (`SessionState.calledBy`) |
| 问 Cue / 告诉 Cue | ask / tell Cue | sessions don't talk to each other: one that needs another asks Cue and ends its turn, and Cue talks to that one and brings the answer back (`cuepad cue`, `CueStore+CueHeard`). A session that asked is waiting for Cue, not for you. Cue can have it wait for another session (`CueStore.wait`) and is woken when that one next stops, whether or not anyone thinks to say so (`CueLeft.Wait`, `CueStore.owed`). What Cue says joins a running turn and never interrupts it (`SendPolicy.cue`) |
| 托管 | hosted | a session CuePad started and keeps alive in the background |
| 派活 / 投送 | dispatch / delivery | sending a prompt or card to a session (`DeliveryRequest`) |
| 等你 | needs you | Needs you; a task whose session has stopped and will not move until you act (it asked, replied, failed, was interrupted, or your message did not reach it) and that Cue is not handling |
| 断在源头 / 一处断 | halted / outage | a session stopped by something outside it: sign-in, quota, a busy service, no network (`Fault`, sorted once by `ErrorSummary` on its Mac). It stays in progress, faded, and isn't in 等你 by itself: every session stopped on the same source is one `Outage`, one card, one alert, and only when it needs you. Its Mac asks the source with a throwaway session and resumes them all when it answers (`Recovery`). Cue is woken only for quota, to switch models (`CueDuty.reroutes`) |
| 稍后 | later | Later; a waiting task you set aside. It goes last in 等你 and leaves the counts, the badge, alerts, the Dynamic Island and widgets, and comes back by itself the next time the task stops for you (`Mark.later`) |
| Cue | Cue | the assistant that watches sessions |
| 大脑 | brain | the agent and model Cue runs on |
| 放权（三档） | hand-over tier | how much a session lets Cue decide (`CueTier`) |
| 值班 | on duty | Cue keeping watch while you're away (`CueKeeper`) |
| 记忆 | memory | Memory; what Cue remembers across sessions |
| 定时 | schedule | Schedule; prompts sent at a set time |
| 技能 / 全局规则 | skills / global rules | Skills, Global rules; shared across agents |
| 额度 | usage / quota | Usage; the agent account's remaining quota |
| token 用量 | token use | tokens spent per day. Each Mac keeps the ledger per session file (`tokenUse`) and syncs only daily totals (`tokenDays`) |
| 门铃 | doorbell | relay message meaning "pull from iCloud now" (`Relay`) |
| 中转 | relay | `relay/` |
| 同步下界 | peer floor | oldest data shape a device must understand to keep syncing (`PeerFloor`) |
| 实时活动 / 灵动岛 | Live Activity / Dynamic Island | `CueLiveActivity` |
| 预览 | preview | the web page, Mac app or simulator screen a session's agent is building, live next to its conversation; the agent works in the same page (`LivePreview`, `cuepad live`). `CueScreen` turns apps and simulators into a page, `LiveTunnel` carries it to iPhone and iPad |
| 作品 | work | Work; a file an agent shows by writing `![name](/absolute/path)` in what it says, right where it talks about it. The Mac keeps a copy the moment it reads the line, so what you see is what the agent showed then (`WorkReference`, `AttachmentFiles.works`; a row in `previews`, `PreviewItem`) |
| 通话 | voice call | talking to Cue by voice |
| 合并前的门 | the gate | the checks run once on main plus every queued PR before they land (`xc.sh gate`, run by `xc.sh land`) |
| 冒烟 | smoke test | the per-agent subset of real-agent tests run by default |
| 台账 | ledger | issue #187, where CI failures on main and tests that only passed on retry are logged |
| 走查 | walkthrough | a manual review pass |
