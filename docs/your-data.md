# Your data

**Export.** Settings › My data › "Export…" writes everything to a plain folder: one folder per project, tasks as a Markdown checklist, each idea as a Markdown file, attachments as the original files. On iPhone and iPad you get a .zip to save to Files or share. Agent session transcripts live in each agent's own files (`~/.claude`, `~/.codex`, …) and are not part of the export.

**Delete everything.** Settings › My data › "Delete…" removes the library, attachments and logs on this device and every CuePad record in your iCloud. Your other devices pause syncing at their next sync and ask whether to clear themselves too or upload their copy back; they never do either on their own.

**Uninstall on Mac.** Settings › This Mac › "Remove what CuePad installed" lists and removes what CuePad installed. If you also want your data gone, use "Delete…" above first. Then move CuePad to the Trash.

Your data stays in these fixed places until "Delete…" removes it:

- Library: `~/Library/Application Support/CuePad/`
- Attachments: `~/Library/Caches/CuePadAttachments/`
- Logs sent from your other devices: `~/Library/Logs/CuePad/`

Preferences (`~/Library/Preferences/com.sugeh.cuepad.plist`) are kept; delete the file by hand if you want them gone. Project folders under `~/CuePad/` are your files and are never touched.
