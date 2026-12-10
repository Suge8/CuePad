# Security Policy

CuePad is a local-first app for macOS, iPhone and iPad. Your data stays on your devices in a local SQLite database and, if you use sync, in your own private iCloud (CloudKit) database. There is no CuePad account and no telemetry.

## Where data goes

- **Relay (`relay.cue-pad.com`, source in [`relay/`](../relay))**. A small server run by the author. It keeps nothing on disk and logs no content. It sees device IP addresses, a room ID derived from a key in your iCloud (which links your own devices to each other), and when they talk. Through it pass:
  - **Doorbells**: "something new is in iCloud". They carry no content; devices fetch the change from iCloud themselves.
  - **Live Activities**: the Mac sends the Lock Screen and Dynamic Island content (session names, the question waiting for you) through the relay to Apple Push Notification service. This content passes through in plain form; requests must be signed with your room key.
  - **Call signaling**: encrypted end to end between your devices with a key from your iCloud; the relay cannot read it.
- **OpenAI**: during a voice call, your voice goes straight from your device to OpenAI, under your own ChatGPT account. It does not pass through the relay.
- **GitHub**: the Mac app checks GitHub for updates (hourly) and downloads them from there.

## Attack surface

The local database and its command line (`cuepad`), the Pi bridge (a per-user Unix socket), iCloud sync, the relay above, and live preview (while you view a Mac dev server from your phone, the Mac opens a PSK-encrypted port on your local network).

## Reporting a vulnerability

Please report security issues privately. Do not open a public issue for a vulnerability.

- Use [Report a vulnerability](https://github.com/Suge8/CuePad/security/advisories/new) on GitHub. It opens a private advisory that only the maintainers can see.
- Include a description, the steps to reproduce, and the affected version or commit.

You can expect an initial response within a few days. Once the issue is confirmed and fixed, we will credit you in the release notes unless you prefer to stay anonymous.

## Supported versions

CuePad is under active pre-1.0 development. Security fixes land on the latest `main` and the most recent release.
