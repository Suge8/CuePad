<p align="right">English | <a href="README.zh-CN.md">简体中文</a></p>

<p align="center">
  <img src="design/readme/hero-en.webp" alt="The CuePad Mac window rising out of a pixel-art sea of clouds, with Cue, the line-drawn mascot, standing on its top edge" width="880" />
</p>

<h1 align="center">CuePad</h1>

<p align="center">
  <b>Stop babysitting your agents. Say it once, Cue sees it through.</b><br />
  A native notebook for coding agents on Mac, iPhone and iPad.
</p>

<p align="center">
  <a href="https://github.com/Suge8/CuePad/releases/latest/download/CuePad-mac.zip"><b>Download for Mac</b></a> ·
  <a href="https://testflight.apple.com/join/JWSNdWyE"><b>Join the iPhone beta</b></a> (TestFlight) ·
  <a href="https://cue-pad.com">cue-pad.com</a>
</p>

## What it does

<p align="center">
  <a href="https://cue-pad.com/video/cuepad-demo-en.mp4"><img src="design/readme/film-en.webp" alt="Looping demo: on iPhone you tell Cue something, Cue hands it off to an agent and sees it through" width="720" /></a><br />
  <a href="https://cue-pad.com/video/cuepad-demo-en.mp4">▶ Watch the 30-second demo</a>
</p>

Tell Cue what you want, in the Cue panel on your Mac or from your phone. Then Cue:

- **Hands it off.** It turns your words into a task and opens a session with the agent you picked (Claude Code, Codex, Pi and four more). The session runs on your own Mac, on your own subscription.
- **Keeps it moving.** Interrupted? It resumes. Errors? It retries or switches models. Out of quota? It moves to another agent, or waits for the reset and carries on.
- **Wraps it up.** When the work is done, Cue checks the evidence and tells you how it went in a sentence or two.

You choose how much Cue handles, session by session: **Mine** (Cue stays out), **Cue nudges** (keeps it moving, makes no calls) or **Cue decides** (makes the calls the way you would). Pushing, releasing, deleting data, spending money and matters of taste stay yours at every level. They wait in “Needs you”, one tap to answer.

<p align="center">
  <img src="design/readme/phone-en.webp" alt="Cue on iPhone, with the expanded Dynamic Island on top, a Lock Screen Live Activity on one side and a Home Screen widget on the other" width="640" />
</p>

Know who’s waiting without opening the app: a Live Activity in the Dynamic Island and on the Lock Screen shows what’s running, what’s waiting and the exact question for you. Widgets sit on your Home Screen.

## Install

| | How | Requires |
| --- | --- | --- |
| Mac | Download [CuePad-mac.zip](https://github.com/Suge8/CuePad/releases/latest/download/CuePad-mac.zip), unzip, drag to Applications. Or `brew install --cask suge8/tap/cuepad`. Either way it updates itself. | macOS 26, Apple silicon |
| iPhone, iPad | [Join the public TestFlight beta](https://testflight.apple.com/join/JWSNdWyE) | iOS 26, iPadOS 26 |

No account to create. Your devices sync through your own iCloud.

Your data is yours to take or erase at any time: export everything to plain Markdown files, delete it all from your devices and your iCloud in one step, or uninstall cleanly on the Mac. See [Your data](docs/your-data.md).

## First run

1. Open CuePad on your Mac and pick the agent Cue should use. If it isn’t installed yet, CuePad can install it and sign you in.
2. Tell Cue something, like “Switch the homepage RSS feed to full text, run the tests, and show me when it passes.”
3. Open CuePad on an iPhone signed in to the same iCloud account and follow along from there.

The [quick start](docs/quickstart.md) covers the three levels, using CuePad next to your own worktree tool, the `cuepad` command, and what to check when something goes wrong.

## How it compares

| | CuePad | Orca, T3 Code and similar |
| --- | --- | --- |
| Centre of gravity | A manager agent watches your sessions and brings back only your calls | A workspace for watching many sessions side by side |
| Git | Not managed. Use it next to the worktree tool you like | Worktree isolation, diff review, pull requests |
| Client | Native Swift on Mac, iPhone and iPad | Mostly Electron; Windows and Linux too |
| Platforms | Apple only, macOS 26 and iOS 26 or later | Mac, Windows, Linux, iOS, Android |

If you want a dozen sessions on one screen and every diff in front of you, pick one of those. If you want to watch less, try CuePad. They work side by side.

## Before you try it

**Will it get my subscription banned?** We can’t speak for the providers. CuePad does what you’d do in a terminal: it launches the official CLIs you installed and signed in to yourself (claude, codex, pi and the rest), and your sessions run inside them. It doesn’t read their login files, call model APIs behind their backs, or alter their requests. The one exception is voice calls with Cue in a Codex voice: CuePad asks Codex for your ChatGPT sign-in token and connects straight to OpenAI’s realtime voice. With the system voice, or no calls, there is no exception.

**Where does my data go?** It stays on your devices and in your own private iCloud database. Notes, chats and memories are encrypted on the device before they reach iCloud. Besides iCloud, this is all that normally leaves your devices: doorbells through our relay (“there’s something new”, no content), what the Lock Screen and Dynamic Island show (passed through the relay to Apple’s push service, never stored), your voice during calls in a Codex voice (straight to OpenAI; with the system voice it never leaves the device), and an hourly update check against GitHub from the Mac app. Installing an agent, showing a web image in your content, UU Remote and “Send feedback” reach out only when you use them. The relay’s code is in [`relay/`](relay) if you’d rather run your own. Settings › My data exports everything or deletes it all, and turning off “Allow remote control” on the Mac leaves your phone able to look but not act.

**What does it report back?** CuePad itself sends us nothing: no analytics, no telemetry, no third-party crash reporting. Crash and hang reports stay on the device and, with iCloud on, travel through your own iCloud to your own Mac. To send one to us, open it and use “Export diagnostics”. The exception is Apple’s channel: on TestFlight builds, or if you share analytics with developers, Apple passes crash reports on to the developer.

The details are in the [privacy policy](https://cue-pad.com/privacy), and every fact with the code behind it in [privacy-facts](docs/privacy-facts.md).

## Supported agents

Pi, Claude Code, Codex, OpenCode, Grok Build, DeepSeek Harness, Antigravity.

CuePad stays out of git. If you isolate work in worktrees, keep using your worktree tool; CuePad works alongside it.

## Build from source

See [CONTRIBUTING](.github/CONTRIBUTING.md).

## License

[Apache 2.0](LICENSE). Third-party licenses are in [THIRD-PARTY-NOTICES](THIRD-PARTY-NOTICES.md).
