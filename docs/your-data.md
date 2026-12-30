# Your data

**Export.** Settings › My data › "Export…" writes everything to a plain folder: one folder per project, tasks as a Markdown checklist, each idea as a Markdown file, attachments as the original files. On iPhone and iPad you get a .zip to save to Files or share. Agent session transcripts live in each agent's own files (`~/.claude`, `~/.codex`, …) and are not part of the export.

**Sent attachments.** Files you send to a session or to Cue are cleaned up 30 days after they were last sent, on all your devices and in iCloud. Settings › My data › “Clean up sent attachments” changes that to 7 days, 90 days, a year or never. Attachments in ideas and tasks always stay.

**Delete everything.** Settings › My data › "Delete…" removes the library, attachments and logs on this device and, when this device is syncing, every CuePad record in your iCloud (otherwise delete again from a device signed in to that iCloud account). Only the key your devices use to find each other stays: a random number with none of your content in it. Your other devices pause syncing at their next sync and ask whether to clear themselves too or upload their copy back; they never do either on their own.

**Uninstall on Mac.** Settings › This Mac › "Remove what CuePad installed" removes the two things CuePad puts into your system: the `cuepad` command link in `~/.local/bin` and the login item. If you also want your data gone, use "Delete…" above first. Then move CuePad to the Trash.

If you ever chose “Tidy up” for skills and rules (on the Skills & rules page or in first-run setup), the result stays, because it's how your agents now find your skills and rules: links to `~/.agents/skills` in agents' skills folders (e.g. `~/.claude/skills`), the shared rules file `~/.config/agents/AGENTS.md`, and each agent's rules file linked to it (e.g. `~/.claude/rules/AGENTS.md`). To undo it by hand, delete those links, copy the shared file back where you want it, and restore the merged originals from the Trash.

Your data stays in these fixed places until "Delete…" removes it:

- Library: `~/Library/Application Support/CuePad/`
- Attachments: `~/Library/Caches/CuePadAttachments/`
- Logs sent from your other devices: `~/Library/Logs/CuePad/`

Preferences (`~/Library/Preferences/com.sugeh.cuepad.plist`) are kept; delete the file by hand if you want them gone. Project folders under `~/CuePad/` are your files and are never touched.
