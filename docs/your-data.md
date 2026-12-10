# Your data

**Export.** Settings › My data › "Export…" writes everything to a plain folder: one folder per project, tasks as a Markdown checklist, each idea as a Markdown file, attachments as the original files. On iPhone and iPad you get a .zip to save to Files or share. Agent session transcripts live in each agent's own files (`~/.claude`, `~/.codex`, …) and are not part of the export.

**Delete everything.** Settings › My data › "Delete…" removes the library, attachments and logs on this device and every CuePad record in your iCloud. Your other devices pause syncing at their next sync and ask whether to clear themselves too or upload their copy back; they never do either on their own.

**Uninstall on Mac.** First use "Delete…" above if you also want your data gone, and Settings › This Mac › "Remove" for the two things CuePad installs. Then move CuePad to the Trash. What's left where:

| What | Where | Removed by |
| --- | --- | --- |
| Library and attachments | `~/Library/Application Support/CuePad/`, `~/Library/Caches/CuePadAttachments/` | "Delete…" |
| Logs sent from your other devices | `~/Library/Logs/CuePad/` | "Delete…" |
| `cuepad` command | `~/.local/bin/cuepad` (a link into the app) | "Remove" |
| Open at login | System Settings › General › Login Items | "Remove" |
| Preferences | `~/Library/Preferences/com.sugeh.cuepad.plist` | Delete the file by hand |
| Project folders | `~/CuePad/` | Your files; never touched |

CuePad does not change any agent's configuration: hosted sessions load the bridge extension from inside the app at launch.
