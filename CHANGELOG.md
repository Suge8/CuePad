# Changelog

Each official Mac release is one [GitHub release](https://github.com/Suge8/CuePad/releases) tagged `v<version>`, and its update window and release page show the section below whose heading ends with that version. Beta builds (Macs that opted in) carry notes taken from the titles and first paragraphs of the pull requests merged since the previous build. Every Mac build is tagged `mac/<build>` and every iPhone build `ios/<build>`, so `git log mac/<old>..mac/<new>` shows exactly what changed between two builds.

## January 2027 — 0.10

In progress. Beta builds carry this version.

## December 2026 — 0.9

The app now reports version 0.9 everywhere; builds are numbered by date (`2612101825` is 10 Dec 2026, 18:25).

- **Progress, redesigned.** What needs you comes first, each with the one sentence you have to decide; below it, what every running session is doing right now. Opening one takes you straight to the question. Not ready to answer? Set it aside with Later.
- **Conversations.** A finished turn folds into one line showing how long it took; open it to see the steps. Files an agent makes appear right where it mentions them, and Work lists everything the session made. Long conversations open faster and stay where you put them.
- **Project files on iPhone and iPad.** Read, search and edit the files of a project on your Mac, and review an agent's changes before they are merged. Both devices need this version.
- **Ask another agent for help.** Write @Codex or @Claude in a message, and the session brings that agent in and reads its answer in the same turn.
- **Calls without Codex.** Cue can use the system voice, so calls work without a ChatGPT account.
- **Idea folders and a new archive.** Drag one idea onto another to make a folder. Finished tasks can be archived too.
- **Cue remembers only what you told it** to keep doing. Each memory can be edited and shows your own words behind it.
- **Attachments are cleaned up.** Files you sent in conversations are deleted from your devices and iCloud 30 days after they were last sent. Attachments in ideas, tasks and sessions you still keep are not touched. Change the time, or choose never, in Settings.
- **Apple silicon only.** Macs with an Intel processor stay on the build they have and no longer receive updates.
- **Seven agents.** Antigravity CLI joins Pi, Claude Code, Codex, OpenCode, Grok Build and dsh. Each agent reports its own usage and quota.
- **First launch.** The setup panel says what it is doing, and with no agent set up CuePad takes you to set one up instead of failing.
- **iPhone and iPad run on iOS 26**, down from iOS 27. The iPhone moves to a bottom bar with a sidebar.
- **A new Cue**, drawn as a vector line figure with a short animation per state.
- **Failures are reported.** Interrupted sessions, a stalled background, messages that couldn't be sent, conflicts and call errors now say what happened and what to do next. When a login, quota or network problem stops several sessions, you see it once, and they carry on by themselves when it clears.
- **Sync safety.** Mixing app versions across devices no longer clears fields written by the newer one; records that fail to save are fetched again and shown as errors. A library too old to open can be set aside and downloaded again from iCloud.
- **First sync on a new device** goes page by page and keeps its place when the app closes, so it moves forward even if you only open the app for a few seconds. While catching up, the sync status shows a percentage. New messages and delivery receipts no longer wait behind it.
- **iCloud account changes.** Switching iCloud accounts, or erasing iCloud data from another device, no longer loses cards, asks twice, or names the wrong cause.
- **Trust.** Removed the Pi extension that billed Claude subscription usage as Claude Code. Live Activity requests to the relay must be signed. Third-party licenses ship inside the app. [SECURITY.md](https://github.com/Suge8/CuePad/blob/main/.github/SECURITY.md) lists where data goes.
- **English.** Interface copy rewritten in English as UI text, layouts fixed for long strings, large text and small windows. The `cuepad` command's help and output are in English.
- **iPhone.** Lists and conversations fade out at the top and bottom of the page instead of stopping at an edge, and the first switch to a tab, a session or a panel no longer builds the page on the spot.
- **Keyboard and session actions** for heavier use, and handing a session to another agent when quota runs out.
- **Faster**: session list reads, streaming in long conversations, Live Activities and widgets, and opening or closing Cue on the Mac.
- **Mac updates** go to a beta channel first; a chosen build is then released to everyone as it is, in daily batches. Install with the download or with `brew install --cask suge8/tap/cuepad`.
- iPhone builds go to a TestFlight public beta. Daily MetricKit reports from iPhone and iPad reach your own Mac through iCloud diagnostics.

## November 2026

- **Voice calls with Cue**, first on the Mac, then on iPhone with native WebRTC that keeps going in the background and on the Lock Screen. Pick Cue's voice in Settings.
- **Live preview.** Watch the web page a session is building right next to it, let the agent look at and click it, and open it from iPhone or iPad on the same network, or through UU Remote when away. `cuepad live sim` and `cuepad live app` stream a Simulator or Mac app window.
- **Live Activities and Dynamic Island**, started remotely by the Mac and redesigned for compact and expanded layouts.
- **Cue's stage**: what Cue is doing now and its suggestions (finished work you haven't looked at, ideas, tomorrow's schedule) shown on the Cue page.
- **Wide layouts** on Mac and iPad: Cue floats as a glass panel, up to three panes side by side (session, live preview, idea), and a board you can drag cards across.
- Sessions can see what other sessions are doing; Claude Code, Codex, OpenCode and Grok Build only manage sessions CuePad hosts, and leave terminal sessions alone.
- Mac builds are tagged `mac/<build>` and released automatically after each merge.

## October 2026

- **More agents.** Claude Code and Codex alongside Pi, then OpenCode, Grok Build (through the Agent Client Protocol) and dsh.
- **Cue**, an assistant that watches your sessions, decides who should take over when one stops, keeps memory across sessions and can work on a schedule. Choose which agent and model Cue runs on.
- **Hosted sessions**: the Mac keeps agent sessions running in the background and resumes finished ones when you send them something.
- **Ideas and tasks become one kind of card.** A task is what you tell an agent; attach ideas, photos and files to it. Tasks nest three levels deep, with drag and drop.
- **Answer from the phone**: questions an agent is waiting on can be answered from the iPhone, with Lock Screen notifications when one comes up.
- Skills and global rules shared across agents, with a page to tidy them.
- Full-screen previews for images and PDFs; tables, quotes and nested lists in answers.
- Mac auto-updates through Sparkle from this repository's release.

## September 2026

- **Native rewrite** in Swift for Mac, iPhone and iPad, replacing the earlier desktop app: a local SQLite library with full-text search, a TextKit 2 editor, iCloud sync between devices, a share extension and widgets.
- The `cuepad` command for agents to read and write the library.
- A bridge to Pi coding-agent sessions: status, history and sending prompts from the Mac or the phone.

## v0.1.0 — July 2026

The first public release: a prompt scratchpad for coding agents, built before the native rewrite.
