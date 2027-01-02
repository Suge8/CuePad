# Privacy facts

What CuePad stores, where it goes and for how long, with the code that does it. How to export, delete or uninstall is in [your-data.md](your-data.md). This is the source for the privacy policy on cue-pad.com and for the privacy manifests in the app; when one of these facts changes, change it here first. Paths are relative to `apple/` unless they start with `relay/`.

CuePad installs no hooks and writes nothing into your agents' config folders on its own: hosted sessions get CuePad's bridge through launch arguments, and Cue's own agent config lives in a temporary folder deleted after use (`App/Sources/Services/AppServices+Footprint.swift`). The only writes there are the skills-and-rules tidy below, when you ask for it.

## Summary

- No CuePad account, no analytics, advertising or crash-reporting SDKs, no tracking. The only third-party code in the app is Sparkle (Mac updates) and WebRTC (voice calls), both pinned binary packages in `Vendor/`.
- The developer receives none of your content. Your library lives on your devices and in your own iCloud.
- One server is run by the developer: the relay at `relay.cue-pad.com`. It forwards messages between your own devices and to Apple Push, and keeps nothing.

## On your devices

| What | Where | How long | Code |
|---|---|---|---|
| Your library: projects, ideas, tasks, sessions and their transcripts, Cue's memory, settings | Mac: `~/Library/Application Support/CuePad/Library`. iPhone and iPad: `Application Support/CuePad/Library` in the app's own container; what the widgets show and what you share from other apps, until CuePad picks it up, sit in the App Group container | Until you delete it (deleted items sit in Trash first) or use Settings › My data › Delete, which also erases it from iCloud when this device is syncing (otherwise only this device; delete again from a device signed in to that iCloud account). On iPhone and iPad it also goes when the app is deleted; on the Mac it stays after the app is removed | `CuePadKit/Sources/CueStore/LibraryLocation.swift`, `App/AppGroup/ExchangeDirectory.swift`, `App/Sources/Services/AppServices+MyData.swift` |
| Attachments (images and files) | `Library/Caches/CuePadAttachments` (on the Mac in your home folder, on iPhone and iPad in the app's own container). Files missing on a device are fetched again from iCloud. A small preview of each image and video (320 pixels at most) is kept in the library itself and syncs with it | Same as the library, except the ones only a sent message mentions: they are deleted from every device and from iCloud 30 days after they were last sent, or after the time chosen in Settings › My data › “Clean up attachments” (7 days to never). iPhone and iPad keep at most 500 MB of files and drop the ones unused for longest | `CuePadKit/Sources/CueStore/AttachmentFiles.swift`, `AttachmentRetention.swift`, `AttachmentCache.swift`, `Thumb.swift` |
| Preferences | Mac: the app's standard defaults. iOS: the App Group's defaults, shared with the widget, share and notification extensions | Mac: kept after the app is removed and after Settings › My data › Delete; delete `~/Library/Preferences/com.sugeh.cuepad.plist` by hand ([your-data.md](your-data.md)). iPhone and iPad: removed with the app | `App/AppGroup/LibraryLocation+App.swift` (`makeDefaults`) |
| Diagnostics: hangs, crashes and daily MetricKit usage (foreground and background time, CPU, GPU, network, and how many records of each kind, and how many bytes, came from iCloud), with the minute of app log around a hang | Local archive on each device | Rolling archive; Settings › My data › Delete removes it. On the Mac, reports from your other devices land in `~/Library/Logs/CuePad` | `App/Sources/Services/Diagnostics.swift`, `DiagnosticArchive.swift`; `LibraryLocation.deviceLogs` |
| Mac only: the `cuepad` command (a link in `~/.local/bin`) and the login item, only if you turn them on in Settings (Agent › "cuepad command", This Mac › "Open at login") | Your home folder, macOS login items | Until you turn them off or use Settings › This Mac › "Remove what CuePad installed", which removes exactly these two | `App/Sources/Services/CommandLineToolInstaller.swift`, `App/Sources/Services/AppServices+Footprint.swift` |
| Mac only: a project folder under `~/CuePad` for a project that has none, made when it starts work | Your home folder | Your files; CuePad never removes them | `CuePadKit/Sources/CueStore/Workspaces.swift` |
| Mac only, and only when you choose “Tidy up” (on the Skills & rules page or in first-run setup, on the Mac or from your phone): your shared skills in `~/.agents/skills` linked into the skills folder of each agent that doesn't read it (e.g. `~/.claude/skills`); your global rules merged into one shared file, `~/.config/agents/AGENTS.md`, with each agent's rules file (e.g. `~/.claude/rules/AGENTS.md`) linked to it; the merged originals moved to the Trash. The tidy can be undone right after. Nothing is written at launch or in the background; otherwise the page only reads | Your home folder | Your files and the result you asked for, so they stay after uninstalling (removing them would cut your agents off from their skills and rules). To undo by hand: [your-data.md](your-data.md) | `CuePadKit/Sources/CueBridge/AgentLibraryPlaces.swift`, `AgentLibraryTidying.swift`, `AgentLibraryFiles.swift`, `RelativeLink.swift` |

## Your iCloud (Apple, private database)

- **What**: everything in the library syncs to your private CloudKit database so your devices share it. That includes how many tokens each agent used per day on each Mac, added up on the Mac from the agents' own session files; which session used them stays on the Mac (`CuePadKit/Sources/CueStore/TokenUse.swift`). Content fields (text, transcripts, account names, quota details, daily token counts, skills) use CloudKit encrypted values; identifiers, timestamps and statuses are plain. Which field is which is declared next to each table, e.g. `.encrypted("text")` in `CuePadKit/Sources/CueStore/ChatMessage.swift`; the mapping is in `CuePadKit/Sources/CueSync/RecordMapper.swift`.
- **Project folders you open on your iPhone or iPad**: nothing in a project's folder leaves the Mac until you first open that folder on the phone. From then on the Mac keeps a copy in your private database: file names, sizes and dates, the text files (not the very large ones) with the lines their latest change replaced or removed, and small previews of recent pictures; any other file goes up only when you open it. The repository's other working folders (git worktrees) are included when they are on a branch or have a session in them, but only the files changed there that aren't merged yet. What git ignores is never listed or copied; in a folder without git, hidden files and dependency folders aren't either. Links that point outside the folder are left out, and private keys show up by name only. The copy goes away when you unlink the folder or move the project to the Trash. (`CuePadKit/Sources/CueBridge/FolderKeeper.swift`, `FolderKeeper+Files.swift`, `FolderKeeper+Branches.swift`, `CuePadKit/Sources/CueStore/FolderCopy.swift`)
- **Also**: the key your devices use to find each other on the relay (record type `relaySecrets`, `CuePadKit/Sources/CueSync/RelaySecret.swift`), and the diagnostics above, which each iPhone and iPad sends to your own Mac through the same private database (`App/Sources/Services/DiagnosticOutbox.swift`, read on the Mac by `DiagnosticInbox`).
- **Who can read it**: only you. Apple: "Only the user can access their private database … Data in the private database isn't visible in the developer portal." ([CKContainer.privateCloudDatabase](https://developer.apple.com/documentation/CloudKit/CKContainer/privateCloudDatabase))
- **How long**: until you delete it in CuePad (from a device that is syncing with this iCloud account) or in iCloud settings.

## The relay (developer-operated)

Source in `relay/`; the app connects to the host in `App/Config/Signing.xcconfig` (`CUEPAD_RELAY_HOST`).

- **Doorbell**: "new changes are in iCloud". Carries no content. (`App/Sources/Services/Relay.swift`)
- **Voice call signaling** between your devices, end-to-end encrypted with a key from your iCloud; the relay can't read it. With the system voice, a call from an iPhone or iPad also carries what you said and what Cue answers this way, as text. (`App/Sources/Services/Relay+Voice.swift`, `relay/voice.ts`)
- **Live Activity updates**: the Mac sends the Lock Screen and Dynamic Island content (session names, the question waiting for you) through the relay to Apple Push Notification service. This content passes through the relay unencrypted; requests must be signed with your room key. (`App/Sources/Services/ActivityPublisher.swift`, `relay/activity.ts`, `relay/apns.ts`)
- **What the relay sees**: your devices' IP addresses, a room ID derived from your iCloud key (it links your own devices to each other), connection times, and the Live Activity content above while forwarding it.
- **How long**: nothing is written to disk. The service logs only its startup line (`relay/server.ts`), and the documented reverse-proxy setup has no access log (`relay/README.md`). Content exists in memory only while it is being forwarded.

## Third parties, and only when you use the feature

| When | Who | What | Code |
|---|---|---|---|
| Voice call with Cue, using one of the Codex voices | OpenAI, under your own ChatGPT/Codex login | Your voice and the call transcript. The audio goes straight from the device you talk on (Mac, iPhone or iPad) to OpenAI over WebRTC; the Mac sets up the call with your Codex login, and an iPhone or iPad reaches the Mac for that through the relay's encrypted signaling | `App/Sources/Services/CodexLine.swift`, `VoiceWire.swift`, `VoicePeer.swift`, `VoiceRemoteMedia.swift` |
| Voice call with Cue, using the system voice | Apple | A download request for the dictation language pack, the first time. Dictation and speech run on the device you talk on; the audio never leaves it | `App/Sources/Services/SpeechListener.swift`, `SpeechReader.swift` |
| Sessions you start | The agent you chose (Claude Code, Codex, Pi, OpenCode, Grok Build, dsh, Antigravity), each under your own login or API key | Your prompts, attachments and the files the agent reads in your project | `CuePadKit/Sources/CueBridge/` |
| Installing an agent from CuePad | The agent's official install script host (claude.ai, chatgpt.com, opencode.ai, pi.dev, x.ai, antigravity.google, nodejs.org) | A download request | each `*+Facts.swift` in `CuePadKit/Sources/CueBridge/`, `AgentInstaller.swift` |
| Mac update check, hourly, and update download | GitHub | IP address, app version in the request | `App/Config/CuePad-macOS-Info.plist` (`SUFeedURL`, `SUScheduledCheckInterval`) |
| A Markdown image link in your content is shown | The host in that link | A download request | `App/Sources/UI/Shared/Workspace/MarkdownRemoteImage.swift` |
| Opening a Mac from the phone with UU Remote | NetEase UU Remote app (CuePad hands over a device token from UU) | Whatever UU collects under its own policy | `App/Sources/UI/Shared/Rules/MacRemote.swift` |
| "Send feedback" (反馈问题), in Settings and the Help menu | GitHub, in your browser | An issue form prefilled with CuePad version, device model and OS version; you choose what to submit | `App/Sources/Shared/AppServices.swift` |
| TestFlight builds, and App Store builds if you opted in to share with developers | Apple, shown to the developer in App Store Connect | Crash reports and feedback you send | Apple's own |

Live preview (seeing a Mac dev server or window on your phone) stays on your local network, over TLS with a pre-shared key from your iCloud (`App/Sources/Services/LiveTunnel.swift`).

## Privacy manifests

`PrivacyInfo.xcprivacy` in the app (`App/Sources/`) and in each iOS extension (`App/ShareExtension/`, `App/Widget/`, `App/NotificationService/`) declares no tracking, no tracking domains and no collected data types. Apple counts data as collected when it leaves the device in a form that "you and/or your third-party partners" can access beyond servicing the request ([App privacy details](https://developer.apple.com/app-store/app-privacy-details/)); per the facts above, the developer and the relay keep nothing, iCloud data is readable only by the user, and OpenAI and the agents receive data under the user's own accounts, not as CuePad's partners. If App Review reads the voice call differently, the entry to add is Audio Data, purpose App Functionality. The required-reason APIs they declare:

| API category | Reason | Targets | Where |
|---|---|---|---|
| User defaults | CA92.1 (app's own) | app | `UserDefaults.standard` in `App/Sources/UI/Shared/Theme/Typography+Rounded.swift`, `App/Sources/UI/Shared/Components/LiteralText.swift` |
| User defaults | 1C8F.1 (App Group shared with the extensions) | app, share, widget, notification | `App/AppGroup/LibraryLocation+App.swift` (`makeDefaults`), `App/NotificationService/NotificationService.swift`, `CuePadKit/Sources/CueStore/WorkState.swift` |
| File timestamp | C617.1 (files in the app's or App Group's container) | app, share, widget, notification | `.contentModificationDateKey` in `App/AppGroup/CaptureQueue.swift`, `App/Sources/Services/DiagnosticArchive.swift` and `CuePadKit/Sources/CueStore/AttachmentCache.swift`; `stat`/`fstat` in `CuePadKit/Sources/CueStore/AttachmentHolds.swift` (linked into every target that links CueStore) |
| System boot time | 35F9.1 (elapsed time between in-app events) | app | `mach_absolute_time` in `App/Sources/Services/VoiceFixture.swift`; `ProcessInfo.systemUptime` in the Mac-only `App/Sources/UI/macOS/FirstClick.swift` |

No disk-space or active-keyboard APIs are used. WebRTC ships its own manifest inside `WebRTC.framework`. CloudKit's `creationDate` and `modificationDate` on records are server metadata, not file timestamps.
