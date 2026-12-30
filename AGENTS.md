# CuePad

Native Swift app for macOS, iOS and iPadOS. Module map and glossary: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Everyone

- Build, test, screenshot and measure only through `apple/scripts/xc.sh` (`xc.sh help` lists the commands). It runs in the foreground until done; queuing and time limits are inside it.
- Before committing, run only the tests that cover the change (`xc.sh test kit|mac|ios -only-testing:…`). Whole suites and both platforms run once, when the change lands (contributors: `xc.sh check` before the pull request).
- Read [apple/App/AGENTS.md](apple/App/AGENTS.md) before changing UI.
- Signing, CloudKit deployment, real data and logs, landing page deployment, the Pi bridge protocol and the relay each have a doc in the directory they govern (`AGENTS.md` or `README.md`); read it before touching that area.

## Maintainer only

This section is for people with push access to Suge8/CuePad (`gh api repos/Suge8/CuePad --jq .permissions.push` prints `true`). Everyone else delivers a pull request as described in [.github/CONTRIBUTING.md](.github/CONTRIBUTING.md) and skips this section: `xc.sh land`, `release`, `provision`, `real` and `diag` need the maintainer's credentials or data.

- Delivery is merging to main: push, open a PR, `xc.sh land`. It merges everything queued on this Mac onto main, checks the result once and pushes it, or hands your PR back with the failing tests and the command that reruns them. Don't merge main into the branch first unless it says so. Merging to main ships a Mac beta (to Macs that opted into beta updates); promoting a beta to everyone (`xc.sh release promote`), iOS and other public releases happen only when the user explicitly asks.
- When the user corrects a matter of taste: if the pattern is recognizable in code, add a rule to `apple/scripts/lint_forbid_look.sh`; otherwise record it in apple/App/AGENTS.md. Each rule lives in one place.
