# Quick start

<p align="right">English | <a href="quickstart.zh-CN.md">简体中文</a></p>

For developers who already use Claude Code, Codex or Pi in a terminal. It takes you from download to your first task, then shows how CuePad fits next to what you already do.

## Run it in three minutes

**Install.** Download [CuePad-mac.zip](https://github.com/Suge8/CuePad/releases/latest/download/CuePad-mac.zip), unzip it and drag CuePad to Applications. Or run `brew install --cask suge8/tap/cuepad`. It needs macOS 26 on Apple silicon and updates itself. There is no account to create.

**First open.** A panel called "Turn on Cue" lists the agents CuePad found on this Mac (Pi, Claude Code, Codex, OpenCode, Grok Build, DeepSeek Harness, Antigravity). CuePad has no model of its own. Cue and your tasks run on an agent you are signed in to, under your own subscription.

- Installed and signed in: the row has a switch, already on.
- Installed, not signed in: "Sign in" opens your browser. For Pi the row says "Open Terminal"; type `/login` in Pi.
- Not installed: press "Install" (behind "Install another agent" when you have another one that still needs signing in; in Settings › Agent once one is ready). It runs that agent's official install script. If the agent needs Node.js, the row names the version and "Website" opens nodejs.org.

Press "Connect and turn on". It connects the agents whose switch is on, so CuePad can list this Mac's sessions, and turns on Cue here ("Use this Mac"). "Later" closes the panel. The same switches live in Settings › Agent.

**Say the first thing.** The Cue panel on the right of the window says "Tell me what you want done and I'll get started." Type in "Tell Cue", or press ⌥Space from anywhere (Settings › Shortcuts changes it). For example:

> Switch the homepage RSS feed to full text, run the tests, and show me when it passes.

Cue turns it into a task, opens a session with an agent in the project's folder, keeps it moving, checks the evidence when it is done and tells you how it went in a sentence or two. The board has four columns: To do, Active, Needs you and Done. If you skipped Cue, its panel has no text box until you press "Use this Mac" there; ⌥Space still saves ideas.

**See it on your iPhone.** Join the [TestFlight beta](https://testflight.apple.com/join/JWSNdWyE) (iOS 26). Sign in to the same iCloud account as your Mac and turn on CuePad under Settings › [your name] › iCloud › Apps Using iCloud. Syncing starts by itself. The tabs are Cue, Progress and Projects. You can tell Cue from the phone too. The Mac still does the work, so keep CuePad open on it: Cue only runs while CuePad is open.

## Three levels of hand-over

The level is set per session. A session you start yourself begins at Mine. A session Cue starts for a task begins at Cue decides.

Network loss, a busy service, an expired sign-in and used-up quota work the same at every level: the session stops where it is and resumes once the cause is gone. When you have to act (sign in again, or quota that won't reset soon), "Needs you" shows one card per cause, however many sessions stopped on it. You can sign in from the phone too.

**Mine.** Cue stays out. It is not woken when the session stops and it sends the session nothing. It talks to the session only when you ask Cue to pass on a message or report progress. When the session stops, it waits for you.

**Cue nudges.** "Keeps it moving, makes no calls." Cue resumes an interrupted session. It retries after an error or switches model. When quota runs out it moves to another agent. It reminds a subagent that has gone quiet. When the agent says it is done, Cue checks the evidence against the task text or your standard and asks for what is missing. It does not make calls. What the agent asks you, plans and explanations it hands back, and a finished result all go to "Needs you". A session waiting for your answer goes straight to you.

**Cue decides.** "Decides like you would, until done." Cue makes the calls: technical approach, trade-offs, which project, whether it is done, routine questions the session asks. It follows your rules and what it remembers about you. With no rule it follows industry practice and prefers the choice that is easy to undo. It writes its reason in what it says to the session, so you can read it later.

**Left to you at every level.** Pushing to a remote, merging into a shared branch, releasing or deploying, deleting files, branches or data, touching anything outside the project, going over budget, and anything your rules say to ask about first. Also your passwords, verification codes and payments. Matters of taste (looks, colours, tone of copy) too: Cue asks the session for pictures of the options and leaves the choice to you. All of these wait in "Needs you", one tap to answer.

**Where to switch.**

- Mac: the small Cue icon at the end of the session's header bar. It is grey at Mine and shows the level's name otherwise.
- iPhone: tap the session title and choose "Hand Off to Cue".
- Or tell Cue, for example "I'll take this one" or "you decide".

## Next to your own habits

**CuePad stays out of git.** It makes no worktrees or pull requests and never changes a repository. It only asks git two things, for the project folders you open on your phone: which files to leave out, and what has changed in the repository's other worktrees but isn't merged yet. The session header shows which branch the working folder is on, and "worktree" if it is one, read only. Keep using your own worktree tool.

**A project is bound to a folder.** Right-click a project in the sidebar › "Edit Project…" › Folder. Agent sessions run in that folder belong to the project, and new ones start there. Subfolders count; with several matches the deepest folder wins. A worktree inside the folder belongs to the project; one outside it is another folder and does not match.

A project with no folder gets `~/CuePad/<project name>` the first time work starts (`~/CuePad/Default` for the default project). That folder is yours and CuePad never removes it. Each Mac keeps its own folder for a project. On the phone you can pick only folders where an agent has run on a Mac; link others on the Mac. From a session's menu you can open its folder in your editor or copy its path.

**Sessions you open in a terminal.** After "Connect", this Mac's sessions show up in CuePad, including ones started in Terminal. CuePad installs no hooks and writes nothing into your agents' config folders. These sessions are at Mine, so Cue leaves them alone. Send one a message and CuePad picks it up in the background. If it is still open in the terminal, CuePad says "This session is open elsewhere (like Terminal). Quit it there, then continue in CuePad." For the other direction, use "Resume in Terminal" in the session's menu. It is off while the session runs, and a session CuePad runs is put to sleep first. For OpenCode and DeepSeek Harness, CuePad shows only the sessions it started itself. To disconnect an agent, click its round button in Settings › Agent.

## The `cuepad` command

Settings › Agent › "cuepad command" makes a link, `~/.local/bin/cuepad`, to the tool inside the app. It needs no admin rights. If `~/.local/bin` is not in your PATH, the row says so, and "Copy command" copies `export PATH="$HOME/.local/bin:$PATH"` for your shell config. Settings › This Mac › "Remove what CuePad installed" takes the link away. Sessions CuePad starts already get the full path in their instructions. Open the app once before you use the command, because it reads and writes the app's library.

Inside a project's folder, commands see only that project. `--project <name>` picks another and `--all-projects` lifts the limit. Add `--json` for scripts. `cuepad --help` lists everything.

```sh
# Jot down an idea (pipe the text, or use --body)
printf 'Try streaming the RSS feed' | cuepad card add

# Add a task
cuepad task add Write release notes

# Find ideas and tasks (every word must match)
cuepad search deploy script

# Show a local dev server next to the session: run by an agent
cuepad live 5173
```

`live` is meant to be run by an agent. It opens your local dev server in CuePad on the Mac, next to the session, and the agent can view and click the page. Your iPhone and iPad see it when they are on the same network as the Mac. `cuepad live sim` shows an iOS Simulator and `cuepad live app` a Mac app you are building. It reads the session id the agent puts into each command it runs. In a plain shell it stops with "not in an agent session". Sessions CuePad starts already know it; in your own session, ask the agent to run `cuepad live --help` first.

## Work

An image, recording, web page or document an agent makes shows up in its reply, right where the reply talks about it. You can view and open it on the phone and on the Mac. "Work" at the top right of a session lists everything that session has made.

The agent writes `![name](file path)`. Sessions CuePad starts already know this; in your own session, just tell the agent. It takes web pages, Markdown, images, video, audio, PDF, documents, spreadsheets, presentations, 3D models, diffs and text. The Mac keeps a copy when the reply is finished and sends it to the phone through iCloud, so CuePad must be open on the Mac.

## When something goes wrong

**An agent is not recognised.** Settings › Agent shows one round button per agent. A dot means something is needed. Click the button for the reason, for example "Not found", "… is too old; requires … or later" or "Found, but no answer to the version check. Check back later." CuePad looks in your PATH, in the PATH of your login shell (so exports in `.zshrc` count), in `~/.local/bin`, `~/.bun/bin`, `~/.npm-global/bin`, `/opt/homebrew/bin` and `/usr/local/bin`, and in each agent's own install folder. If yours is elsewhere, add it to your PATH. Then switch back to CuePad; the setup panel checks again, and so does Settings when you reopen it.

**The phone doesn't show it.** Check in this order.

1. Both devices use the same iCloud account, and CuePad is turned on under Apps Using iCloud.
2. Settings › My data › "iCloud sync", on each device, says what is happening: "Synced", "Syncing…" or "Not syncing" with a reason. "Sync now" retries. Offline, your changes are kept and upload once connected. "Another device is on a newer version. Update this one to keep syncing."
3. "N records didn't sync": press "View" for the reason of each one and whether it retries.
4. "Sync paused: needs your call" means iCloud was emptied (from another device or in iCloud settings) or the iCloud account changed. Everything on this device is kept. Press "Resolve…" to choose.
5. CuePad must be open on the Mac, and Settings › This Mac › "Allow remote control" must be on (it is by default). When it is off, the phone can look but not act.

**Send us diagnostics.** CuePad sends nothing on its own. You choose what to submit.

1. After a crash or freeze, Settings › Diagnostics shows "Last crash" or "Last freeze". Press "View", then "Export diagnostics": it copies the key facts of each incident ("Copied"). "Share raw files…" gives the full text. The Diagnostics group appears only when there is something to show.
2. On iPhone or iPad, Settings › Diagnostics › "Send recent logs to Mac" sends the last 15 minutes of CuePad logs, with private values redacted, through your own iCloud to `~/Library/Logs/CuePad` on your Mac.
3. Open [a GitHub issue](https://github.com/Suge8/CuePad/issues/new) from "Send feedback" at the bottom of Settings, or Help › "Send Feedback…". The form is prefilled with the CuePad version, device model and OS version. Paste the diagnostics and describe what you did.

More: [Your data](your-data.md) (export, delete, uninstall) and [privacy facts](privacy-facts.md).
