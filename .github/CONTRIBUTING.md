# Contributing to CuePad

CuePad builds from a fresh clone with no Apple developer account. Code comments and most internal docs are in Chinese; issues, PRs and questions in English are welcome. [docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md) maps the modules and translates the project's terms.

## Requirements

| | |
|---|---|
| Mac | Apple silicon. CuePad and one of the pinned test agents (Grok) only ship for arm64. |
| macOS | 26.6 or later (Xcode 27's minimum). |
| Xcode | 27.0 (27A266a), the version the project and CI build with. Later 27.x releases are untested: `xc.sh check` fails on any compiler warning in our own code, so a newer compiler's new warnings turn it red. |
| iOS platform | Install iOS 27 in Xcode › Settings › Components (or `xcodebuild -downloadPlatform iOS`). `xc.sh check` compiles the iPhone app even if you only touch the Mac. |
| Tools | `brew install ripgrep` (the lint step needs it). `python3` comes with Xcode. |
| Network | The first build downloads two checksum-pinned binary packages (Sparkle, WebRTC). |

## Build and run

```bash
git config include.path ../apple/scripts/gitconfig   # repo settings: pre-commit gate, per-key merge of string catalogs
apple/scripts/xc.sh build mac                        # builds, tests and screenshots all go through xc.sh
apple/scripts/xc.sh run mac -- -CuePadOnTop YES      # an isolated instance (see below) that quits after 5 minutes; without the flag its window stays hidden, for scripts to drive
```

Opening `apple/CuePad.xcodeproj` and pressing ⌘R on the CuePad scheme with My Mac also works. `apple/scripts/xc.sh help` lists every command; the ones you need are `build`, `run`, `shot`, `check` and `test`.

## What a source build touches

A source build never opens the released app's library: it uses `~/Library/Application Support/CuePad Dev`. It can still reach your real agents.

- **⌘R in Xcode on a Mac without the released CuePad installed** behaves like the released app. It reads your agents' sessions and config, makes project folders under `~/CuePad` for projects without one, asks for notification permission the first time it has a banner to show, links the `cuepad` command into `~/.local/bin` and adds the login item only if you turn them on in Settings, writes skills and rules into agents' folders only when you choose “Tidy up” (Skills & rules page or first-run setup), and sessions it starts run your agents with your own logins and quota.
- **With the released CuePad installed**, a source build stays isolated: it leaves the agents' config folders, `~/.local/bin`, `~/CuePad` and notifications alone.
- **`apple/scripts/xc.sh run mac`** (and `shot`, `test`) is always isolated: a throwaway library under `apple/.derived/`, with every agent's config folder inside it, so agents there are not signed in.
- To run from Xcode isolated, add the environment variable `CUEPAD_LIBRARY_DIR=/tmp/cuepad-dev` to the scheme. Integrations stay off, but a session you start still runs the agent on your PATH with your login.

## Without an Apple developer account

Local builds are ad-hoc signed, and the Mac app's local entitlements leave out iCloud because restricted capabilities don't launch under ad-hoc signing.

| Works | Needs your own team, App ID and iCloud container |
|---|---|
| The whole Mac app on one Mac: agents, sessions, Cue, board, editor, `cuepad` CLI | iCloud sync between Mac, iPhone and iPad, and pairing them |
| The iPhone and iPad apps in the Simulator, on a local library | Running on a real iPhone or iPad |
| All tests (`xc.sh test kit|mac|ios`) | Doorbell relay (its room key lives in iCloud), push notifications, Live Activities (these also need your own relay and APNs key) |

To build those yourself, switch the project to your own identity: [apple/App/Config/AGENTS.md](../apple/App/Config/AGENTS.md) (section 换成自己的身份, "use your own identity").

## Before you open a pull request

1. Run `apple/scripts/xc.sh check` and the tests that cover your change: `xc.sh test kit` for the shared package, `xc.sh test mac` for the app. Tests that drive real agents are skipped unless you run `xc.sh agents install`; the summary lists them as not run, which is fine for a PR.
2. Keep the diff to one change and match the surrounding style. Lint messages say what to use instead.
3. Tests are end-to-end flows; don't add unit tests that restate the implementation.

When you open the PR, a cloud check (`.github/workflows/pr.yml`) runs `check`, `test kit` and `test mac` on a GitHub-hosted runner with no secrets. A maintainer has to approve the first run for a new contributor. The iPhone simulator tests and the ones that drive real agents run on the maintainer's Mac when your PR lands.

## Commits and PRs

- Commit titles use [Conventional Commits](https://www.conventionalcommits.org) with a scope where it helps: `feat(mac): …`, `fix(ios): …`, `chore: …`. One logical change per commit.
- The PR title and its first paragraph become the note for the Mac beta build, so write them for users: what changes for them, not how. Official releases take their notes from `CHANGELOG.md`. Then explain what changed in the code and how you verified it.

## Issues

Bugs and feature requests go to [issues](https://github.com/Suge8/CuePad/issues/new/choose); questions and ideas to [Discussions](https://github.com/Suge8/CuePad/discussions). Report vulnerabilities privately, as described in [SECURITY.md](SECURITY.md).

Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md).
